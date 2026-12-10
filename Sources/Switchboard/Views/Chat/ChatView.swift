import SwiftUI

struct ChatView: View {
    @Environment(AppStore.self) private var store
    let chat: ChatSession

    var body: some View {
        VStack(spacing: 0) {
            ChatHeader(chat: chat)
            ChatDock(chat: chat)
            Divider()
            TranscriptView(chat: chat)
            if let banner = chat.doneBanner { DoneBanner(chat: chat, banner: banner) }
            if chat.thread?.consult == "ended" {
                ConsultEndedNote(chat: chat)
            } else {
                ComposerView(chat: chat)
            }
        }
        .modifier(DockFeed(chat: chat))
        .navigationTitle(title)
        .navigationSubtitle(subtitle)
        .dropDestination(for: URL.self) { urls, _ in
            chat.attach(urls: urls.filter(\.isFileURL)); return true
        }
        .sheet(isPresented: Binding(get: { store.showModelPicker }, set: { store.showModelPicker = $0 })) {
            ModelPicker(chat: chat)
        }
    }

    private var title: String {
        guard let t = chat.thread else { return "Switchboard" }
        if chat.isMain { return store.project(t.projectID)?.name ?? t.label }
        return t.parentID.isEmpty ? t.label : (t.role.isEmpty ? t.label : t.label)
    }

    private var subtitle: String {
        guard let t = chat.thread, !chat.isMain else { return "" }
        return store.project(t.projectID)?.name ?? ""
    }
}

// MARK: - Header

struct ChatHeader: View {
    @Environment(AppStore.self) private var store
    let chat: ChatSession

    var body: some View {
        if let t = chat.thread {
            // The fullest bar that fits: a narrow column (the panels open beside an agent's chat)
            // drops the branch and machine first, then the controls' words, keeping their icons.
            ViewThatFits(in: .horizontal) {
                bar(t, level: 0)
                bar(t, level: 1)
                bar(t, level: 2)
            }
            .padding(.horizontal, 16).padding(.vertical, 8)
            // never ask the window for more room than there is: with the inspector open the
            // chat column can be narrower than all the header's controls, and a minimum width
            // the split view can't meet makes AppKit re-run layout until it gives up (a crash)
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            .clipped()
            .background(.bar)
        }
    }

    /// Level 0 is everything; 1 leaves out the branch, machine and coordinator line; 2 also
    /// shortens the controls to their icons.
    @ViewBuilder
    private func bar(_ t: ChatThread, level: Int) -> some View {
            HStack(spacing: 10) {
                if !chat.isMain, let p = store.project(t.projectID) {
                    Button { store.openMainChat() } label: {
                        HStack(spacing: 2) {
                            if level < 2 { Text(p.name).lineLimit(1) } else { Image(systemName: "chevron.left").font(.caption) }
                            if level < 2 { Image(systemName: "chevron.right").font(.caption2) }
                        }
                        .fixedSize()
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
                    .help("Open \(p.name)'s coordinator")
                }
                if level < 2, t.role == "consult" || !t.consult.isEmpty, let asker = store.threads[t.parentID] {
                    Button { store.openChat(asker.id) } label: {
                        HStack(spacing: 2) { Text(store.chatLabel(asker)).lineLimit(1); Image(systemName: "chevron.right").font(.caption2) }
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
                    .help("Open the chat that asked it")
                }
                StatusPill(chat: chat, compact: level == 2)
                if !t.consult.isEmpty {
                    Label(t.consult == "ended" ? "Consult agent · ended" : "Consult agent",
                          systemImage: t.consult == "ended" ? "lock" : "bubble.left.and.bubble.right")
                        .font(.caption).padding(.horizontal, 6).padding(.vertical, 2)
                        .background(.quaternary, in: .capsule)
                    if t.consult != "ended" {
                        Button("End") {
                            Task {
                                do { _ = try await store.api().call("POST", "/threads/\(t.id)/end-consult") }
                                catch { store.toast(error.localizedDescription, error: true) }
                            }
                        }
                        .controlSize(.small)
                        .help("End this consult agent: it reports back and everything of it is freed")
                    }
                }
                if level > 0 {
                    EmptyView()
                } else if chat.isMain {
                    Text("plans and delegates · base sb/main").font(.callout).foregroundStyle(.secondary).lineLimit(1)
                        .layoutPriority(-1)
                } else if !t.branch.isEmpty {
                    Text(t.branch).font(.callout.monospaced()).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        .textSelection(.enabled)
                        .layoutPriority(-1)
                }
                if level == 0, let m = store.machines.first(where: { $0.id == t.machineID }), !t.machineID.isEmpty, m.name != "" {
                    Text("on \(m.name)").font(.callout).foregroundStyle(.secondary).lineLimit(1)
                        .layoutPriority(-1)
                }
                if level < 2, let s = chat.stats, s.limit > 0 { ContextGauge(stats: s) }
                TimersChip(chat: chat)
                Spacer(minLength: 8)
                PlanPanel(chat: chat, compact: level == 2)
                if let m = store.models.first(where: { $0.id == t.modelID }), m.untested || m.testing {
                    Button { store.testModel(m.id) } label: {
                        Label(m.testing ? "testing model" : "model untested", systemImage: m.testing ? "hourglass" : "exclamationmark.circle")
                            .font(.caption)
                    }
                    .buttonStyle(.bordered).tint(.sbYellow).controlSize(.small)
                    .disabled(m.testing)
                    .help("This model hasn't been tested yet, so this chat can't see images. Switchboard tests it on its own; click to test it now.")
                }
                EffortChip(chat: chat, compact: level == 2)
                Button { store.showModelPicker = true } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "cpu")
                        if level < 2 { Text(store.modelLabel(t.modelID)).lineLimit(1) }
                    }
                    .fixedSize()
                }
                .buttonStyle(.bordered).controlSize(.small)
                .help("\(store.modelLabel(t.modelID)): switch model (⌘K)")
                if !t.parentID.isEmpty && !t.isWorking && t.doneBy.isEmpty && !chat.isMain && t.consult.isEmpty {
                    Button { chat.markDone() } label: {
                        if level < 2 { Text("Mark Done") } else { Image(systemName: "checkmark.circle") }
                    }
                        .controlSize(.small)
                        .help("Archive this agent with its agents and free their containers and files. Its transcript, artifacts and committed branch stay.")
                }
                if t.isWorking {
                    Button { chat.stop(tree: chat.isMain) } label: {
                        if level < 2 { Label("Stop", systemImage: "stop.fill") } else { Image(systemName: "stop.fill") }
                    }
                        .controlSize(.small)
                        .help(chat.isMain ? "Stop this chat and its agents (⇧⌘.)" : "Stop this chat (⌘.)")
                }
            }
    }
}

struct StatusPill: View {
    @Environment(AppStore.self) private var store
    let chat: ChatSession
    var compact = false

    var body: some View {
        if let t = chat.thread {
            let st = store.stateOf(t)
            let words = text(st, t)
            HStack(spacing: 6) {
                StateGlyph(state: st)
                Text(compact ? String(words.prefix(while: { $0 != " " || words.hasPrefix("Needs") })) : words)
                    .font(.callout.weight(st == .needs ? .semibold : .regular))
                    .monospacedDigit()
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .padding(.horizontal, 10).padding(.vertical, 4)
            .frame(maxWidth: compact ? 140 : 280, alignment: .leading).fixedSize(horizontal: true, vertical: false)
            .background(tint(st).opacity(0.12), in: .capsule)
            .foregroundStyle(tint(st) == .secondary ? Color.primary : tint(st))
            .help(words)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Status: \(words)")
        }
    }

    private func tint(_ s: AgentState) -> Color {
        switch s {
        case .needs, .error: return .sbRed
        case .queued: return .sbYellow
        case .done: return .sbGreen
        case .working, .starting: return .sbAccent
        default: return .secondary
        }
    }

    private func text(_ st: AgentState, _ t: ChatThread) -> String {
        switch st {
        case .needs: return "Needs you"
        case .starting:
            if let s = chat.start { return StartWords.pill(s) }
            return "Starting"
        case .working:
            let a = store.activity[t.id]
            if let a, !a.stage.isEmpty { return a.subject.isEmpty ? a.stage : "\(a.stage) \(a.subject)" }
            return "Working"
        case .queued: return "Queued"
        case .idle: return "Idle"
        case .done: return "Done"
        case .stopped: return "Stopped"
        case .error: return "Error"
        }
    }
}

enum StartWords {
    static func pill(_ s: StartPhase) -> String {
        switch s.phase {
        case "machine": return s.machine.isEmpty ? "Waiting for a machine" : "Waiting for \(s.machine)"
        case "image": return s.built ? "Building image" : "Checking image"
        case "sending": return "Sending image"
        case "repos": return "Fetching repositories"
        case "pulling": return s.total > 0 ? "Downloading image \(s.done)/\(s.total)" : "Downloading image"
        case "building": return "Building image"
        case "workspace": return "Preparing workspace"
        case "agent": return "Starting agent"
        default: return "Starting"
        }
    }

    static func line(_ phase: String, _ s: StartPhase) -> String {
        let m = s.machine
        switch phase {
        case "machine": return m.isEmpty ? "Waiting for a machine to come online" : "Waiting for \(m) to come online"
        case "image": return s.imageBuilt ? "Built the project's image" : (s.built && s.phase == "image" ? "Building the project's image" : "Project image")
        case "sending": return "Sending the image to \(m)"
        case "repos": return "Fetching the repositories"
        case "pulling": return "Downloading the image"
        case "building": return "Building the image on \(m)"
        case "workspace": return "Preparing the workspace"
        case "agent": return "Starting the agent"
        default: return phase
        }
    }
}

struct ContextGauge: View {
    let stats: ChatStats
    @State private var hover = false

    var body: some View {
        let used = min(1, Double(stats.context) / Double(max(1, stats.limit)))
        let tint: Color = used > 0.85 ? .sbRed : used > 0.6 ? .sbYellow : .sbAccent
        HStack(spacing: 6) {
            ZStack(alignment: .leading) {
                Capsule().fill(.quaternary)
                Capsule().fill(tint).frame(width: max(6, 46 * used))
            }
            .frame(width: 46, height: 6)
            Text(label).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
        }
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .popover(isPresented: $hover, arrowEdge: .bottom) { ContextPanel(stats: stats, tint: tint, used: used) }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Context \(Int(used * 100)) percent used, \(label)")
    }

    private var label: String {
        var s = "\(Steps.k(stats.context)) / \(Steps.k(stats.limit))"
        if !stats.known { s += "?" }
        if stats.tps > 0 { s += "  ·  \(Int(stats.tps.rounded())) tok/s" }
        return s
    }
}

struct ContextPanel: View {
    let stats: ChatStats
    let tint: Color
    let used: Double

    static let categories: [(key: String, name: String, color: Color)] = [
        ("system", "System prompt", Color.primary.opacity(0.25)),
        ("instructions", "Instructions (AGENTS.md, memory)", Color.primary.opacity(0.45)),
        ("agent_tools", "Agent tools", Color.sbCyan),
        ("mcp_tools", "Switchboard & MCP tools", Color.sbCyan.opacity(0.55)),
        ("conversation", "Conversation", Color.primary.opacity(0.7)),
        ("tool_results", "Tool results", Color.sbGreen),
        ("output", "Last answer", Color.sbPink),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text("\(stats.context.formatted()) / \(stats.limit.formatted()) tokens").font(.headline.monospacedDigit())
                Spacer()
                Text("\(Int((used * 100).rounded()))%").font(.headline).foregroundStyle(.tint)
            }
            if !stats.known {
                Text("This model's context size isn't known: set it in Settings → Models.").font(.caption).foregroundStyle(.secondary)
            }
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(.quaternary)
                    Capsule().fill(tint).frame(width: max(6, g.size.width * used))
                    if stats.compactAt > 0 {
                        Rectangle().fill(.sbYellow).frame(width: 2)
                            .offset(x: g.size.width * min(1, Double(stats.compactAt) / Double(max(1, stats.limit))))
                    }
                }
            }
            .frame(height: 6)
            if stats.compactAt > 0 {
                Text(stats.compactKind == "refresh" ? "starts afresh at ≈\(Steps.k(stats.compactAt))" : "summarises at ≈\(Steps.k(stats.compactAt))")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if stats.breakdown.exists {
                let vals = Self.categories.map { c in (c, c.key == "output" ? stats.output : stats.breakdown[c.key].int) }
                let sum = max(1, vals.reduce(0) { $0 + $1.1 })
                GeometryReader { g in
                    HStack(spacing: 0) {
                        ForEach(vals.filter { $0.1 > 0 }, id: \.0.key) { c, v in
                            Rectangle().fill(c.color).frame(width: g.size.width * Double(v) / Double(sum))
                        }
                    }
                    .clipShape(Capsule())
                }
                .frame(height: 7)
                if stats.breakdown["cached"].int > 0 {
                    Text("≈\(Steps.k(stats.breakdown["cached"].int)) of the input came from cache"
                         + (stats.breakdown["new"].int > 0 ? " · ≈\(Steps.k(stats.breakdown["new"].int)) new" : ""))
                        .font(.caption).foregroundStyle(.secondary)
                }
                VStack(spacing: 2) {
                    ForEach(vals.sorted { $0.1 > $1.1 }, id: \.0.key) { c, v in
                        HStack(spacing: 8) {
                            RoundedRectangle(cornerRadius: 2).fill(c.color).frame(width: 10, height: 10)
                            Text(c.name).lineLimit(1)
                            Spacer()
                            ZStack(alignment: .leading) {
                                Capsule().fill(.quaternary)
                                Capsule().fill(c.color).frame(width: 60 * Double(v) / Double(max(1, stats.context)))
                            }.frame(width: 60, height: 4)
                            Text((c.key == "output" ? "" : "≈") + Steps.tokens(v)).monospacedDigit().frame(width: 60, alignment: .trailing)
                            Text("\(Int((Double(v) * 100 / Double(max(1, stats.context))).rounded()))%").monospacedDigit()
                                .foregroundStyle(.secondary).frame(width: 36, alignment: .trailing)
                        }
                        .font(.callout)
                        .frame(height: 22)
                    }
                }
            }
            let meta = [stats.tps > 0 ? "\(Int(stats.tps.rounded())) tok/s" : nil,
                        stats.ttftMs > 0 ? String(format: "first token %.1f s", locale: Locale(identifier: "en_US_POSIX"), Double(stats.ttftMs) / 1000) : nil,
                        stats.compactions > 0 ? "summarised \(stats.compactions)×" : nil].compactMap { $0 }
            if !meta.isEmpty { Text(meta.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary) }
        }
        .padding(16)
        .frame(width: 440)
    }
}

struct EffortChip: View {
    @Environment(AppStore.self) private var store
    let chat: ChatSession
    var compact = false

    var body: some View {
        if let t = chat.thread, let m = store.models.first(where: { $0.id == t.modelID }), let levels = m.caps.efforts, !levels.isEmpty {
            let proj = store.project(t.projectID)?.defaultEffort ?? ""
            let inEffect = !t.effort.isEmpty && levels.contains(t.effort) ? t.effort : (!proj.isEmpty && levels.contains(proj) ? proj : "")
            Menu {
                Section("Reasoning effort") {
                    Toggle(isOn: Binding(get: { t.effort.isEmpty }, set: { _ in chat.setEffort("") })) {
                        Text("Default") + Text(proj.isEmpty || !levels.contains(proj) ? "  the model's own" : "  project's: \(Steps.effortName(proj))").foregroundStyle(.secondary)
                    }
                    ForEach(levels, id: \.self) { l in
                        Toggle(Steps.effortName(l).capitalized, isOn: Binding(get: { t.effort == l }, set: { _ in chat.setEffort(l) }))
                    }
                }
                Text("Changing it re-reads the conversation once.")
            } label: {
                if compact {
                    Image(systemName: "gauge.with.dots.needle.50percent")
                } else {
                    Label(inEffect.isEmpty ? "Default" : Steps.effortName(inEffect), systemImage: "gauge.with.dots.needle.50percent")
                }
            }
            .menuStyle(.button).buttonStyle(.bordered).controlSize(.small).fixedSize()
            .help("Reasoning effort")
        }
    }
}

struct TimersChip: View {
    let chat: ChatSession
    @State private var show = false
    var body: some View {
        let live = chat.timers.filter { $0["active"].boolOrNil != false }
        if !live.isEmpty {
            Button { show.toggle() } label: {
                Label("\(live.count)", systemImage: "alarm").font(.caption)
            }
            .buttonStyle(.bordered).controlSize(.small)
            .help(live.count == 1 ? "1 timer" : "\(live.count) timers")
            .popover(isPresented: $show) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Timers").font(.headline)
                    ForEach(Array(live.enumerated()), id: \.offset) { _, tm in
                        let due = tm["due"].int64 - Int64(Date().timeIntervalSince1970 * 1000)
                        HStack {
                            VStack(alignment: .leading) {
                                Text(tm["note"].string.isEmpty ? "Timer" : "«\(oneLine(tm["note"].string, 80))»").lineLimit(2)
                                Text("in " + Steps.timeSpan(due) + (tm["every_s"].int64 > 0 ? ", then every " + Steps.timeSpan(tm["every_s"].int64 * 1000) : ""))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("Cancel") {
                                Task {
                                    try? await AppStore.shared.client?.call("DELETE", "/threads/\(chat.threadID)/timers/\(tm["id"].string)")
                                    await chat.loadTimers()
                                }
                            }
                        }
                    }
                }
                .padding(16).frame(width: 340)
            }
        }
    }
}

struct DoneBanner: View {
    let chat: ChatSession
    let banner: JSON
    @State private var armed: Date? = nil

    var body: some View {
        let uncommitted = banner["uncommitted"].array
        VStack(alignment: .leading, spacing: 8) {
            if uncommitted.isEmpty {
                Text(banner["error"].string).textSelection(.enabled)
                HStack { Spacer(); Button("Dismiss") { chat.doneBanner = nil } }
            } else {
                Text("\(chat.thread?.label ?? "This agent") has work that isn't committed. Marking it done deletes its workspace, so this would be lost:")
                ForEach(Array(uncommitted.enumerated()), id: \.offset) { _, u in
                    let who = u["chat"].string != chat.threadID ? (AppStore.shared.threads[u["chat"].string]?.label ?? "agent") + " · " : ""
                    Text(who + u["repo"].string + ":  " + u["files"].strings.joined(separator: ", "))
                        .font(.callout.monospaced()).textSelection(.enabled)
                }
                Text("Ask the agent to commit it, or discard it.").foregroundStyle(.secondary)
                HStack {
                    Spacer()
                    Button("Keep It") { chat.doneBanner = nil }
                    Button(armed == nil ? "Discard and Mark Done" : "Discard for Good?", role: .destructive) {
                        if let a = armed {
                            if Date().timeIntervalSince(a) < 0.5 { return }
                            chat.markDone(discard: true)
                        } else { armed = Date() }
                    }
                }
            }
        }
        .padding(12)
        .background(Color.sbYellow.opacity(0.15), in: RoundedRectangle(cornerRadius: 10))
        .padding(.horizontal, 16).padding(.bottom, 8)
    }
}

struct ConsultEndedNote: View {
    @Environment(AppStore.self) private var store
    let chat: ChatSession
    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "lock").foregroundStyle(.secondary)
            Text("This consult agent has ended: its chat is a read-only record. Its report and changes are with the chat that asked it.")
                .font(.callout).foregroundStyle(.secondary)
            Spacer()
            if let asker = chat.thread?.parentID, store.threads[asker] != nil {
                Button("Open that chat") { store.openChat(asker) }
            }
        }
        .padding(12)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 12))
        .padding(.horizontal, 16).padding(.bottom, 12)
        .frame(maxWidth: TranscriptView.column + 32)
    }
}
