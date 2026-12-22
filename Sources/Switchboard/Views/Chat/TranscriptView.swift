import SwiftUI

struct TranscriptView: View {
    @Environment(AppStore.self) private var store
    let chat: ChatSession
    @State private var position = ScrollPosition(edge: .bottom)
    /// At the end, by the scroll geometry or because the end marker is on screen. The geometry
    /// alone isn't enough: a LazyVStack's content height is partly estimated (rows not drawn yet,
    /// thoughts that open and close), so it can say "not at the bottom" when the end is in view.
    @State private var nearEnd = true
    @State private var endVisible = true
    private var atBottom: Bool { nearEnd || endVisible }
    /// Keeps the end in view as the chat grows (new messages, a reply as it streams). Scrolling
    /// away turns it off, coming back to the end or sending turns it on again.
    @State private var follow = true

    struct Scroll: Equatable { var y: CGFloat; var height: CGFloat; var nearEnd: Bool }
    @State private var nearTop = false
    @State private var showSkeleton = false

    static let column: CGFloat = 760

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 14) {
                if chat.olderLoading {
                    ProgressView().controlSize(.small).frame(maxWidth: .infinity)
                } else if !chat.olderError.isEmpty {
                    HStack(spacing: 8) {
                        Text("Couldn't load earlier messages.").foregroundStyle(.secondary)
                        Button("Try Again") { Task { await chat.loadOlder() } }
                    }
                    .font(.callout).frame(maxWidth: .infinity)
                }
                let joins = GitJoin.of(chat.rows)
                ForEach(chat.rows) { row in
                    RowView(row: row, chat: chat, join: joins[row.id] ?? (false, false))
                        // pull requests' and pushes' rows next to each other draw as one card
                        .padding(.top, joins[row.id]?.prev == true ? -15 : 0)
                        .id(row.id)
                        .transition(.opacity.combined(with: .offset(y: 8)))
                }
                if let s = chat.start, chat.thread?.status == "starting", StartCard.shows(s, now: chat.serverNow) {
                    StartCard(chat: chat).frame(maxWidth: .infinity)
                } else if chat.working && chat.rows.last?.work.map({ !$0.done }) != true {
                    WorkingIndicator(chat: chat)
                        .transition(.opacity)
                }
                BrowserCantCard(threadID: chat.threadID)
                ResourceCard(threadID: chat.threadID)
                if chat.rows.isEmpty && !chat.historyLoading && chat.isMain && chat.thread?.isWorking == false {
                    Suggestions(chat: chat)
                }
                if !chat.loadError.isEmpty && chat.rows.isEmpty {
                    Label(chat.loadError, systemImage: "exclamationmark.triangle").foregroundStyle(.secondary)
                }
                Color.clear.frame(height: 4).id("bottom")
                    .onScrollVisibilityChange(threshold: 0.01) { endVisible = $0 }
            }
            .frame(maxWidth: Self.column)
            .padding(.horizontal, 24)
            .padding(.vertical, 18)
            .frame(maxWidth: .infinity)
            // a row coming or going at the end (a message, a step folding into its run) moves the
            // others smoothly; older pages loading at the top don't animate
            .animation(.smooth(duration: 0.3), value: chat.rows.suffix(12).map(\.id))
        }
        .scrollPosition($position)
        .defaultScrollAnchor(.bottom, for: .initialOffset)
        .defaultScrollAnchor(.bottom, for: .sizeChanges)
        .onScrollGeometryChange(for: Scroll.self) { g in
            Scroll(y: g.contentOffset.y, height: g.contentSize.height,
                   nearEnd: g.contentSize.height - (g.contentOffset.y + g.containerSize.height) < 40)
        } action: { old, new in
            nearEnd = new.nearEnd
            // Moving up while the chat didn't shrink is the user scrolling away (wheel, scroller
            // or keys): stop following. Coming back down to the end follows again.
            if new.y < old.y - 2 && new.height >= old.height - 1 && !new.nearEnd { follow = false }
            else if new.nearEnd && new.y > old.y { follow = true }
            // The chat grew: if it's following, the end stays in view.
            if follow && new.height > old.height { position.scrollTo(edge: .bottom) }
        }
        .onChange(of: chat.sends) { _, _ in toEnd() }
        .onScrollGeometryChange(for: Bool.self) { g in
            g.contentOffset.y < g.containerSize.height
        } action: { _, near in
            nearTop = near
            if near && chat.historyOlder && !chat.olderLoading && chat.olderError.isEmpty { Task { await chat.loadOlder() } }
        }
        // A page that added little (or a view the pages don't fill) reads the next one at once.
        .onChange(of: chat.olderLoading) { _, loading in
            if !loading, nearTop, chat.historyOlder, chat.olderError.isEmpty {
                Task { try? await Task.sleep(for: .milliseconds(150)); if nearTop, chat.historyOlder, !chat.olderLoading { await chat.loadOlder() } }
            }
        }
        .overlay {
            if chat.historyLoading && chat.rows.isEmpty && showSkeleton { TranscriptSkeleton() }
        }
        .overlay(alignment: .bottom) {
            if !atBottom && !follow {
                Button { toEnd() } label: {
                    Label("Latest", systemImage: "arrow.down")
                }
                .buttonStyle(.glass)
                .padding(.bottom, 12)
                .transition(.opacity)
            }
        }
        .task {
            try? await Task.sleep(for: .milliseconds(150))
            showSkeleton = true
        }
    }
}

extension TranscriptView {
    /// Goes to the end and follows from there. The rows not drawn yet only have estimated
    /// heights, so an animated scroll can stop short of the end: a second, plain one finishes it.
    func toEnd() {
        follow = true
        withAnimation(.smooth(duration: 0.3)) { position.scrollTo(edge: .bottom) }
        Task {
            try? await Task.sleep(for: .milliseconds(380))
            if follow && !atBottom { position.scrollTo(edge: .bottom) }
        }
    }
}

struct TranscriptSkeleton: View {
    @State private var breathe = false
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            ForEach(0..<5, id: \.self) { i in
                HStack {
                    if i % 2 == 0 { Spacer() }
                    RoundedRectangle(cornerRadius: 12).fill(.quaternary)
                        .frame(width: i % 2 == 0 ? 260 : 520, height: i % 2 == 0 ? 40 : 70)
                    if i % 2 == 1 { Spacer() }
                }
            }
        }
        .frame(maxWidth: TranscriptView.column)
        .padding(24)
        .opacity(breathe ? 0.5 : 1)
        .onAppear { withAnimation(.easeInOut(duration: 1).repeatForever()) { breathe = true } }
        .accessibilityLabel("Loading the chat")
    }
}

struct WorkingIndicator: View {
    @Environment(AppStore.self) private var store
    let chat: ChatSession
    var body: some View {
        HStack(spacing: 8) {
            PulseDots()
            let a = store.activity[chat.threadID]
            if chat.thread?.status == "starting" {
                Text(chat.start.map(StartWords.pill) ?? "Starting").foregroundStyle(.secondary)
            } else if let c = chat.command {
                // a shell command running now: "Running bin/test · 2m 10s", ticking (CHAT-019)
                Text(c.stage).foregroundStyle(.secondary)
                if !c.subject.isEmpty { Text(c.subject).font(.callout.monospaced()).foregroundStyle(.tertiary).lineLimit(1).truncationMode(.middle) }
                TimelineView(.periodic(from: .now, by: 1)) { ctx in
                    Text("· " + chat.commandTime(now: ctx.date)).font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                }
            } else {
                Text(a?.stage.isEmpty == false ? a!.stage : "Working").foregroundStyle(.secondary)
                if let s = a?.subject, !s.isEmpty { Text(s).font(.callout.monospaced()).foregroundStyle(.tertiary).lineLimit(1) }
            }
        }
        .accessibilityElement(children: .combine)
    }
}

struct PulseDots: View {
    @State private var phase = 0
    let timer = Timer.publish(every: 0.35, on: .main, in: .common).autoconnect()
    var body: some View {
        HStack(spacing: 3) {
            ForEach(0..<3, id: \.self) { i in
                Circle().fill(Color.sbAccent).frame(width: 5, height: 5)
                    .offset(y: phase == i ? -3 : 0)
            }
        }
        .animation(.easeInOut(duration: 0.3), value: phase)
        .onReceive(timer) { _ in phase = (phase + 1) % 3 }
        .accessibilityHidden(true)
    }
}

struct Suggestions: View {
    let chat: ChatSession
    static let items = ["Explain how this codebase is organised", "Find and fix failing tests",
                        "Plan a new feature as a plan artifact", "Review recent changes for bugs"]
    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "sparkles").font(.system(size: 36)).foregroundStyle(.tint)
            Text("What should we work on?").font(.title2.weight(.semibold))
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                ForEach(Self.items, id: \.self) { s in
                    Button { chat.draft = s } label: {
                        Text(s).frame(maxWidth: .infinity, alignment: .leading).padding(12)
                    }
                    .buttonStyle(.plain)
                    .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
                }
            }
        }
        .padding(.top, 60)
        .frame(maxWidth: .infinity)
    }
}

/// The start of a chat, step by step (client contract §4, "Start steps").
struct StartCard: View {
    let chat: ChatSession

    static func shows(_ s: StartPhase, now: Int64) -> Bool {
        if ["sending", "pulling", "building", "machine"].contains(s.phase) || (s.phase == "image" && s.built) || s.copying { return true }
        return s.began > 0 && now - s.began > 4000
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            if let s = chat.start {
                let now = chat.serverNow
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        ProgressView().controlSize(.small)
                        Text(s.machine.isEmpty || !s.remote ? "Starting" : "Starting on \(s.machine)").font(.headline)
                        Spacer()
                        Text(mmss(now - s.began)).font(.callout.monospaced()).foregroundStyle(.secondary)
                    }
                    if let note = note(s) { Text(note).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
                    let steps = phases(s)
                    let cur = steps.firstIndex(of: s.phase) ?? 0
                    ForEach(Array(steps.enumerated()), id: \.offset) { i, ph in
                        HStack(spacing: 8) {
                            if i < cur { Image(systemName: "checkmark.circle.fill").foregroundStyle(.sbGreen) }
                            else if i == cur { ProgressView().controlSize(.mini) }
                            else { Image(systemName: "circle").foregroundStyle(.quaternary) }
                            Text(StartWords.line(ph, s)).foregroundStyle(i == cur ? .primary : .secondary)
                            Spacer()
                            if i == cur {
                                Text(ph == "pulling" && s.total > 0 ? "\(s.done) of \(s.total) layers · \(mmss(now - s.since))"
                                     : ph == "workspace" && s.copying ? "\(s.done) of \(s.total) repositories · \(UploadText.fileSize(s.bytes)) · \(mmss(now - s.since))"
                                     : mmss(now - s.since))
                                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                            } else if i < cur, let took = s.took[ph], took >= 1000 {
                                Text(mmss(took)).font(.caption.monospacedDigit()).foregroundStyle(.tertiary)
                            }
                        }
                    }
                    if (s.phase == "pulling" || s.copying) && s.total > 0 {
                        ProgressView(value: Double(s.done), total: Double(s.total))
                    }
                }
                .padding(16)
                .frame(maxWidth: 520)
                .background(.background.secondary, in: RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.quaternary))
            }
        }
    }

    private func phases(_ s: StartPhase) -> [String] {
        var out: [String] = []
        if s.phase == "machine" || s.took["machine"] != nil { out.append("machine") }
        out.append("image")
        let builds = s.phase == "building" || s.took["building"] != nil
        if s.remote && !builds { out.append("sending") }
        out.append("repos")
        if s.remote { out.append(builds ? "building" : "pulling") }
        out += ["workspace", "agent"]
        return out
    }

    private func note(_ s: StartPhase) -> String? {
        let m = s.machine
        switch s.phase {
        case "image" where s.built:
            return "The project's image changed (a Switchboard update or a new bootstrap script), so it is built again. This happens once; later starts reuse it."
        case "sending", "pulling": return "\(m) gets the new image once; its later starts reuse it."
        case "workspace" where s.copying:
            return "\(m.isEmpty ? "The machine" : m) gets the project's repositories once; its later starts fetch only what's new."
        case "building": return "\(m) can't run this computer's images (another kind of CPU), so it builds its own. This happens once; later starts reuse it."
        case "machine":
            return m.isEmpty ? "No machine that can run this chat is online. It starts as soon as one is." : "\(m) is offline. The chat starts as soon as it is back."
        default: return nil
        }
    }

    private func mmss(_ ms: Int64) -> String {
        let s = max(0, ms / 1000)
        return String(format: "%d:%02d", s / 60, s % 60)
    }
}

// MARK: - The plan panel

/// The chat's plan, or its agents' progress: a chip in the chat's header that opens the list
/// in a popover, so nothing floats over the transcript.
/// The chat's plan, in words (the desktop's and Android's PlanRibbon labels): the steps that
/// stand (dropped ones apart), the current one, and the status line.
struct PlanSummary: Equatable {
    let team: Bool
    let items: [TodoItem]
    var steps: [TodoItem] { items.filter { $0.status != "cancelled" } }
    var dropped: Int { items.count - steps.count }
    var completed: Int { steps.filter { $0.status == "completed" }.count }
    /// The step in progress, else the first not done.
    var currentIndex: Int? { steps.firstIndex { $0.status == "in_progress" } ?? steps.firstIndex { $0.status != "completed" } }
    var current: TodoItem? { currentIndex.map { steps[$0] } }
    var allDone: Bool { !steps.isEmpty && completed == steps.count }
    var progress: Double { steps.isEmpty ? 0 : Double(completed) / Double(steps.count) }
    var stepText: String { current?.content ?? (allDone ? "All done" : items.isEmpty ? "" : "Every step dropped") }
    var statusText: String {
        var parts: [String] = []
        let n = steps.count
        if n > 0 {
            parts.append(team ? "\(completed) of \(n) agents done" : allDone ? "All \(n) done" : "Step \((currentIndex ?? 0) + 1) of \(n)")
        }
        if dropped > 0 { parts.append("\(dropped) dropped") }
        else if completed > 0 && !team && !allDone { parts.append("\(completed) done") }
        return parts.joined(separator: " · ")
    }
}

/// The plan as a ribbon above the composer: a ring, the current step and "Step 3 of 4 · 1 dropped".
/// A click opens the stepper over the transcript: a segmented bar, done steps muted, the current
/// one lit, dropped ones folded behind one line.
struct PlanRibbon: View {
    let chat: ChatSession
    @State private var open = false
    @State private var showDropped = false
    @State private var hover = false

    var body: some View {
        let plan = chat.plan
        let sum = PlanSummary(team: plan.team, items: plan.items)
        if !plan.items.isEmpty {
            Button { open.toggle() } label: {
                HStack(spacing: 10) {
                    ProgressRing(value: sum.progress, size: 22, line: 3)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(sum.stepText).font(.system(size: 13, weight: .semibold)).lineLimit(1).truncationMode(.tail)
                        Text(sum.statusText).font(.system(size: 11).monospacedDigit()).foregroundStyle(sum.allDone ? Color.sbGreen : .secondary).lineLimit(1)
                    }
                    Spacer(minLength: 6)
                    Image(systemName: "chevron.up").font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
                        .rotationEffect(.degrees(open ? 180 : 0)).animation(.easeOut(duration: 0.2), value: open)
                }
                .padding(.horizontal, 14).frame(height: 46)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(hover || open ? Color.primary.opacity(0.07) : Color.primary.opacity(0.035)))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.primary.opacity(0.1)))
                .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            .buttonStyle(.plain)
            .onHover { hover = $0 }
            .help(open ? "" : (plan.team ? "Show the agents" : "Show the plan"))
            .accessibilityLabel(sum.stepText + ", " + sum.statusText)
            .popover(isPresented: $open, arrowEdge: .top) { stepper(sum) }
            .onChange(of: chat.threadID) { _, _ in open = false; showDropped = false }
            .padding(.horizontal, 16).padding(.top, 6)
            .frame(maxWidth: TranscriptView.column + 32)
            .frame(maxWidth: .infinity)
            .transition(.opacity.combined(with: .move(edge: .bottom)))
        }
    }

    private func stepper(_ sum: PlanSummary) -> some View {
        let shown = sum.items.filter { $0.status != "cancelled" || showDropped }
        let rows = VStack(alignment: .leading, spacing: 2) {
            ForEach(shown) { item in
                StepRow(item: item, current: item.id == sum.current?.id && item.status != "completed")
                    .transition(.asymmetric(insertion: .opacity.combined(with: .offset(x: 12)), removal: .opacity.combined(with: .offset(x: -12))))
            }
        }
        .animation(.easeOut(duration: 0.25), value: shown.map { $0.id + $0.status })
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(sum.team ? "Agents" : "Plan").font(.headline)
                Spacer()
                Text("\(sum.completed) of \(sum.steps.count) done").font(.caption.monospacedDigit()).foregroundStyle(sum.allDone ? Color.sbGreen : .secondary)
            }
            // one segment a step: done, now, to do
            HStack(spacing: 4) {
                ForEach(Array(sum.steps.enumerated()), id: \.offset) { i, st in
                    Capsule().fill(st.status == "completed" ? Color.sbGreen : i == sum.currentIndex ? Color.sbAccent : Color.primary.opacity(0.12))
                        .frame(height: 5)
                }
            }
            .animation(.easeOut(duration: 0.3), value: sum.steps.map(\.status))
            if shown.count > 10 { ScrollView { rows }.frame(maxHeight: 400) } else { rows }
            if sum.dropped > 0 {
                Button {
                    withAnimation { showDropped.toggle() }
                } label: {
                    Text(showDropped ? (sum.dropped == 1 ? "Fold the dropped step" : "Fold the dropped steps")
                         : (sum.dropped == 1 ? "1 dropped step folded" : "\(sum.dropped) dropped steps folded"))
                        .font(.caption)
                }
                .buttonStyle(.link)
            }
        }
        .padding(14)
        .frame(width: 420)
    }
}

/// A step in the stepper: done (a check, muted), now (lit, a ring with a breathing core), to do or
/// dropped (a circle).
private struct StepRow: View {
    let item: TodoItem
    let current: Bool
    @State private var pulse = false

    var body: some View {
        let done = item.status == "completed", dropped = item.status == "cancelled"
        HStack(alignment: .firstTextBaseline, spacing: 9) {
            Group {
                if done {
                    Image(systemName: "checkmark").foregroundStyle(.sbGreen).fontWeight(.semibold).transition(.scale)
                } else if current {
                    ZStack {
                        Circle().strokeBorder(Color.sbAccent, lineWidth: 1.5).frame(width: 14, height: 14)
                        Circle().fill(Color.sbAccent).frame(width: 5, height: 5).scaleEffect(pulse ? 1.25 : 0.7)
                    }
                    .onAppear { withAnimation(.easeInOut(duration: 0.7).repeatForever()) { pulse = true } }
                } else {
                    Image(systemName: dropped ? "xmark.circle" : "circle").foregroundStyle(.secondary.opacity(0.7))
                }
            }
            .frame(width: 16)
            Text(item.content)
                .font(.callout.weight(current ? .semibold : .regular))
                .strikethrough(dropped)
                .foregroundStyle(done || dropped ? .secondary : .primary)
                .lineLimit(3)
            Spacer(minLength: 4)
            if current { Text("now").font(.caption2.weight(.semibold)).foregroundStyle(.sbAccent) }
        }
        .padding(.vertical, current ? 8 : 6).padding(.horizontal, 8)
        .background(current ? Color.sbAccent.opacity(0.08) : .clear, in: RoundedRectangle(cornerRadius: 7))
        .accessibilityElement(children: .combine)
        .accessibilityLabel((done ? "Done: " : dropped ? "Dropped: " : current ? "Now: " : "To do: ") + item.content)
    }
}

struct ProgressRing: View {
    let value: Double
    var size: CGFloat = 14
    var line: CGFloat = 2.5
    var body: some View {
        ZStack {
            Circle().stroke(.quaternary, lineWidth: line)
            Circle().trim(from: 0, to: value).stroke(value >= 1 ? Color.sbGreen : Color.sbAccent, style: StrokeStyle(lineWidth: line, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
        .frame(width: size, height: size)
        .animation(.easeOut, value: value)
    }
}


/// Which git rows touch another one above or below (they share their edges).
enum GitJoin {
    static func of(_ rows: [Row]) -> [String: (prev: Bool, next: Bool)] {
        var out: [String: (prev: Bool, next: Bool)] = [:]
        for (i, r) in rows.enumerated() where r.kind == .git {
            let prev = i > 0 && rows[i - 1].kind == .git
            let next = i + 1 < rows.count && rows[i + 1].kind == .git
            if prev || next { out[r.id] = (prev, next) }
        }
        return out
    }
}
