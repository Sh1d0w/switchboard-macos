import SwiftUI

/// The Dashboard, Operator and Automations, then the projects (closed until opened with their
/// chevron); what's wrong or due is a line at the foot, only while it lasts.
struct SidebarView: View {
    @Environment(AppStore.self) private var store

    enum Entry { static let dashboard = "e:dashboard", op = "e:operator" }

    var body: some View {
        let tree = store.sidebar()
        List(selection: Binding(get: {
            store.showDashboard ? Entry.dashboard : store.showOperator ? Entry.op : store.showsWork ? nil : store.openThreadID
        }, set: { id in
            guard let id else { return }
            if id == Entry.dashboard { store.showDashboard = true }
            else if id == Entry.op { store.showOperator = true }
            else if id.hasPrefix("p:") { store.openProject(String(id.dropFirst(2))) }
            else if store.threads[id] != nil { store.openChat(id) }
        })) {
            Section {
                EntryRow(title: "Dashboard", symbol: "square.grid.2x2", badge: store.needsCount).tag(Entry.dashboard)
                    .help(store.needsCount == 0 ? "Every project at a glance (⇧⌘H)" : "\(store.needsCount == 1 ? "1 needs you" : "\(store.needsCount) need you") (⌘I)")
                if store.op.supported {
                    EntryRow(title: "Operator", symbol: "headset", badge: store.op.waiting, busy: store.op.anyRunning).tag(Entry.op)
                        .help(store.op.waiting > 0 ? "\(store.op.waiting == 1 ? "1 change waits" : "\(store.op.waiting) changes wait") for you (⇧⌘O)"
                                                   : "Ask the server's assistant about agents, models and machines (⇧⌘O)")
                }
                EntryRow(title: "Automations", symbol: "calendar.badge.clock", badge: store.automations.filter { $0.raw["failing"].bool }.count,
                         busy: store.automations.contains { !$0.raw["running_thread"].string.isEmpty })
                    .contentShape(Rectangle())
                    .onTapGesture { store.showAutomations = true }
                    .accessibilityAddTraits(.isButton).accessibilityAction { store.showAutomations = true }
                    .help("Automations (⇧⌘T)")
            }
            Section {
                ForEach(tree) { sp in ProjectSection(sp: sp) }
                if tree.isEmpty && store.everLoaded { Text("No projects yet").foregroundStyle(.secondary) }
            } header: {
                HStack {
                    Text("Projects")
                    Spacer()
                    Button { store.showNewProject = true } label: { Image(systemName: "plus") }
                        .buttonStyle(.borderless).help("New project (⌘N)").accessibilityLabel("New project")
                }
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom) { SidebarFoot() }
    }
}

private struct EntryRow: View {
    let title: String
    let symbol: String
    var badge = 0
    var busy = false
    var body: some View {
        HStack(spacing: 8) {
            Label(title, systemImage: symbol).lineLimit(1)
            Spacer(minLength: 4)
            if busy && badge == 0 { ProgressView().controlSize(.mini).accessibilityLabel("At work") }
            if badge > 0 { CountBadge(count: badge, color: .sbRed) }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }
}

/// One thing that is wrong or due, said at the sidebar's foot while it lasts.
struct SidebarLine: Identifiable, Equatable {
    enum Tone { case bad, warn, info }
    var id: String
    var symbol: String
    var tone: Tone
    var text: String
    var tip = ""
    /// The Settings pane where it's settled.
    var pane: String

    /// A reading that is too high: the processor or memory over 90% used.
    static func tooMuch(_ u: JSON) -> Bool {
        u["cpu"]["percent"].double >= 90 || (u["memory"]["total"].double > 0 && u["memory"]["used"].double / u["memory"]["total"].double >= 0.9)
    }

    /// `loads`: how many readings in a row were too high, by machine.
    static func machines(_ list: [Machine], loads: [String: Int], now: Int64) -> [SidebarLine] {
        list.compactMap { m in
            let name = m.id == "local" ? "The server" : m.displayName
            func line(_ tone: Tone, _ text: String, _ tip: String = "") -> SidebarLine {
                SidebarLine(id: "m/" + m.id, symbol: "server.rack", tone: tone, text: "\(name) \(text)", tip: tip, pane: "machines")
            }
            let o = m.raw["outdated"], reason = o["reason"].string
            if !o.object.isEmpty {
                if !o["self_update"].bool { return line(.bad, "is outdated", "Update it by hand" + (reason.isEmpty ? "" : ": " + reason)) }
                return reason.isEmpty ? line(.warn, "is updating itself") : line(.bad, "is waiting for its update", reason)
            }
            if !m.online {
                let ago = m.lastSeen > 0 ? Steps.ago(m.lastSeen, now: now) : ""
                return line(.bad, "is offline", m.lastSeen > 0 ? "Last seen \(ago.isEmpty ? "just now" : ago + " ago")" : "")
            }
            let disk = m.raw["disk"]
            if disk["low"].bool {
                return line(.warn, "is low on disk", "\(ByteCountFormatter.string(fromByteCount: Int64(disk["free"].double), countStyle: .file)) free; new chats start on other machines")
            }
            if (loads[m.id] ?? 0) >= 2 { return line(.warn, "is overloaded", "Its processor or memory is over 90% used") }
            let running = m.raw["running"].int
            if m.capacity > 0 && running >= m.capacity { return line(.warn, "is full", "\(running) of \(m.capacity) chats; new ones prefer other machines") }
            return nil
        }
    }

    @MainActor static func all(_ store: AppStore) -> [SidebarLine] {
        guard store.everLoaded else { return [] }
        guard store.connected else {  // (that alone: the rest is from before)
            return [SidebarLine(id: "connection", symbol: "bolt.horizontal.circle", tone: .bad, text: "Not connected, trying again", tip: store.connectionError, pane: "server")]
        }
        var out = machines(store.machines, loads: store.machineLoads, now: Int64(Date().timeIntervalSince1970 * 1000))
        let warning = store.backup["warning"].string
        if !warning.isEmpty {
            out.append(SidebarLine(id: "backup", symbol: "exclamationmark.triangle", tone: .warn,
                                   text: store.backup["settings"]["paused"].bool ? "Backups are paused" : "Backups need attention", tip: warning, pane: "backups"))
        }
        if ServerUpdate.offer(store) == .update {
            out.append(SidebarLine(id: "update", symbol: "arrow.down.circle", tone: .info, text: "Update the server to \(ReleasePin.version)", pane: "server"))
        }
        return out
    }
}

private struct SidebarFoot: View {
    @Environment(AppStore.self) private var store
    @Environment(\.openSettings) private var openSettings
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(SidebarLine.all(store)) { l in
                Button { store.settingsPane = l.pane; openSettings() } label: {
                    HStack(spacing: 8) {
                        Image(systemName: l.symbol).foregroundStyle(l.tone == .bad ? Color.sbRed : l.tone == .warn ? .sbOrange : .sbAccent).frame(width: 16)
                        Text(l.text).lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .font(.callout).padding(.horizontal, 8).padding(.vertical, 5).contentShape(Rectangle())
                }
                .buttonStyle(.plain).help(l.tip)
            }
            Button { openSettings() } label: {
                HStack(spacing: 8) { Image(systemName: "gearshape").frame(width: 16); Text("Settings"); Spacer(minLength: 0) }
                    .padding(.horizontal, 8).padding(.vertical, 5).contentShape(Rectangle())
            }
            .buttonStyle(.plain).help("Settings (⌘,)")
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        // overloaded is this app's own reading, once a minute
        .task(id: store.connected) {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(60))
                if Task.isCancelled { return }
                if store.connected, NSApp.windows.contains(where: { $0.isVisible && !$0.isMiniaturized }) { await store.readLoads() }
            }
        }
    }
}

struct ProjectSection: View {
    @Environment(AppStore.self) private var store
    let sp: SidebarProject

    var body: some View {
        let expanded = Binding(get: { store.expanded.contains(sp.id) }, set: { open in
            if open { store.expanded.insert(sp.id) } else { store.expanded.remove(sp.id) }
            Prefs.expanded = store.expanded.sorted()
        })
        // Flat rows rather than an outline: the chevron sits on the row's trailing edge, as in
        // Mail and Finder, instead of pressed against the project's monogram.
        ProjectRow(sp: sp, expanded: expanded)
            .tag(sp.main?.id ?? "p:" + sp.id)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { store.openProject(sp.id) }
        if expanded.wrappedValue {
            ForEach(sp.rows) { r in
                if r.kind == .pending, let s = r.spawn {
                    PendingSpawnRow(spawn: s, depth: r.depth)
                } else if let t = r.thread {
                    ChatRow(thread: t, depth: r.depth, muted: r.kind == .other)
                        .tag(t.id)
                }
            }
        }
    }
}

/// How far a project's rows sit in from its own: under its name, past the monogram.
enum SidebarIndent {
    static let child: CGFloat = 26
    static let level: CGFloat = 14
}

/// A collapse chevron for a sidebar row's trailing edge.
struct SidebarChevron: View {
    @Binding var expanded: Bool
    var body: some View {
        Button { withAnimation(.snappy(duration: 0.2)) { expanded.toggle() } } label: {
            Image(systemName: "chevron.right")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(.secondary)
                .rotationEffect(.degrees(expanded ? 90 : 0))
                .frame(width: 16, height: 16)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(expanded ? "Collapse" : "Expand")
        .accessibilityLabel(expanded ? "Collapse" : "Expand")
    }
}

struct ProjectRow: View {
    @Environment(AppStore.self) private var store
    let sp: SidebarProject
    @Binding var expanded: Bool

    var body: some View {
        let current = store.currentProjectID == sp.id
        let unread = sp.main?.unread ?? false
        HStack(spacing: 8) {
            Monogram(name: sp.project.name, size: 22)
            Text(sp.project.name)
                .fontWeight(current ? .semibold : .regular)
                .lineLimit(1)
            if unread { Circle().fill(Color.sbAccent).frame(width: 7, height: 7).accessibilityLabel("Unread") }
            Spacer(minLength: 4)
            if sp.needs > 0 {
                CountBadge(count: sp.needs, color: .sbRed).help("\(sp.needs) need you")
            } else if sp.working > 0 {
                CountBadge(count: sp.working, color: .sbAccent).help("\(sp.working) working")
            } else if let m = sp.main {
                StateGlyph(state: store.stateOf(m))
            }
            if !sp.rows.isEmpty {
                SidebarChevron(expanded: $expanded)
            }
        }
        .padding(.vertical, 2)
        .contentShape(Rectangle())
        .onTapGesture { store.openProject(sp.id) }
        .contextMenu {
            Button("Open") { store.openProject(sp.id) }
            Button("Archived Chats…") { store.openArchived(sp.id) }
            Divider()
            Button("Project Settings…") { store.projectSettingsFor = sp.project }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(sp.project.name)\(sp.needs > 0 ? ", \(sp.needs) need you" : "")\(sp.working > 0 ? ", \(sp.working) working" : "")")
        .accessibilityAction(named: expanded ? "Collapse" : "Expand") { expanded.toggle() }
    }
}

struct Monogram: View {
    let name: String
    var size: CGFloat = 20
    var body: some View {
        let letter = name.first.map { String($0).uppercased() } ?? "?"
        let hue = Palette.hue(name)
        let shape = RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
        Text(letter)
            .font(.system(size: size * 0.52, weight: .bold, design: .rounded))
            .foregroundStyle(.white)
            .shadow(color: .black.opacity(0.15), radius: 0.5, y: 0.5)
            .frame(width: size, height: size)
            .background(LinearGradient(colors: [Color(hue: hue, saturation: 0.50, brightness: 0.90),
                                                Color(hue: hue, saturation: 0.70, brightness: 0.68)],
                                       startPoint: .topLeading, endPoint: .bottomTrailing), in: shape)
            .overlay(shape.strokeBorder(.white.opacity(0.2), lineWidth: 0.5))
            .accessibilityHidden(true)
    }
}

struct CountBadge: View {
    let count: Int
    let color: Color
    var body: some View {
        Text("\(count)")
            .font(.caption2.weight(.bold)).monospacedDigit()
            .foregroundStyle(.white)
            .padding(.horizontal, 6).padding(.vertical, 1)
            .background(color.gradient, in: .capsule)
    }
}

struct ChatRow: View {
    @Environment(AppStore.self) private var store
    let thread: ChatThread
    let depth: Int
    var muted = false
    @State private var hover = false
    @State private var armedAt: Date? = nil

    var body: some View {
        let st = store.stateOf(thread)
        let agents = store.descendants(of: thread.id)
        HStack(spacing: 7) {
            StateGlyph(state: st)
            VStack(alignment: .leading, spacing: 1) {
                Text(thread.label)
                    .fontWeight(thread.unread ? .semibold : .regular)
                    .foregroundStyle(muted && store.openThreadID != thread.id ? .secondary : .primary)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            if hover && armedAt == nil && !(st == .working || st == .starting || st == .needs) {
                Button { store.setArchived(thread.id, !thread.archived) } label: {
                    Image(systemName: thread.archived ? "tray.and.arrow.up" : "archivebox")
                }
                .buttonStyle(.borderless)
                .help(thread.archived ? "Restore from archive" : "Archive")
                .accessibilityLabel(thread.archived ? "Restore from archive" : "Archive")
            }
            if thread.kind != "orchestrator" && (hover || armedAt != nil) {
                Button { deleteTapped(agents) } label: {
                    if armedAt != nil {
                        Text(deleteWords(agents)).font(.caption.weight(.semibold))
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(.sbRed, in: .capsule).foregroundStyle(.white)
                    } else {
                        Image(systemName: "trash")
                    }
                }
                .buttonStyle(.borderless)
                .help("Deletes this chat (and its agents): transcripts, branches, workspaces and the attachments only they used." +
                      (anyUnsaved(agents) ? " It may hold work that isn't saved anywhere else." : ""))
                .accessibilityLabel("Delete chat")
            } else if !hover {
                let tone: Color? = switch st {
                case .needs, .error: .sbRed
                case .working, .starting: .sbAccent
                case .done: .sbGreen
                case .queued: .sbOrange
                default: nil
                }
                Text(st.word)
                    .font(.caption.weight(st == .needs ? .bold : .medium))
                    .foregroundStyle(tone.map { AnyShapeStyle($0) } ?? AnyShapeStyle(.tertiary))
                    .fixedSize()
            }
        }
        .padding(.leading, SidebarIndent.child + CGFloat(max(0, depth - 1)) * SidebarIndent.level)
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .listRowBackground(armedAt != nil ? Color.sbRed.opacity(0.12) : nil)
        .contextMenu {
            Button("Open") { store.openChat(thread.id) }
            if thread.parentID.isEmpty == false && !thread.isWorking && thread.doneBy.isEmpty && thread.consult.isEmpty {
                Button("Mark Done") { store.markDone(thread.id) }
            }
            if !(thread.archived && thread.consult == "ended") {
                Button(thread.archived ? "Restore from Archive" : "Archive") { store.setArchived(thread.id, !thread.archived) }
            }
            if thread.kind != "orchestrator" {
                Divider()
                Button("Delete Chat…", role: .destructive) { arm() }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(thread.label), \(st.word)")
    }

    private func anyUnsaved(_ agents: [ChatThread]) -> Bool { thread.unsaved || agents.contains(where: \.unsaved) }

    private func deleteWords(_ agents: [ChatThread]) -> String {
        let n = agents.count
        if anyUnsaved(agents) {
            return n == 0 ? "Delete, unsaved work too?" : n == 1 ? "Delete both, unsaved work too?" : "Delete all \(n + 1), unsaved work too?"
        }
        return n == 0 ? "Delete?" : n == 1 ? "Delete with 1 agent?" : "Delete with \(n) agents?"
    }

    private func deleteTapped(_ agents: [ChatThread]) {
        if let at = armedAt {
            let dt = Date().timeIntervalSince(at)
            if dt < 0.5 { return }  // a double click
            armedAt = nil
            if dt <= 3 { store.deleteChat(thread.id) }
            return
        }
        arm()
    }

    /// Arms the row's delete for 3 s: the trash button turns into the question.
    private func arm() {
        let at = Date()
        armedAt = at
        Task {
            try? await Task.sleep(for: .seconds(3))
            if armedAt == at { armedAt = nil }
        }
    }
}

struct PendingSpawnRow: View {
    @Environment(AppStore.self) private var store
    let spawn: PendingSpawn
    let depth: Int
    @State private var hover = false
    @State private var armedAt: Date? = nil

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { ctx in
            let ago = Steps.ago(spawn.created, now: Int64(ctx.date.timeIntervalSince1970 * 1000))
            HStack(alignment: .top, spacing: 7) {
                Image(systemName: "circle.dashed").foregroundStyle(.secondary).frame(width: 14)
                VStack(alignment: .leading, spacing: 1) {
                    HStack {
                        Text(spawn.role.isEmpty ? "agent" : spawn.role).foregroundStyle(.secondary).lineLimit(1)
                        Spacer()
                        if hover || armedAt != nil {
                            Button { tapped() } label: {
                                if armedAt != nil {
                                    Text("Drop?").font(.caption.weight(.semibold)).padding(.horizontal, 6)
                                        .background(.sbRed, in: .capsule).foregroundStyle(.white)
                                } else { Image(systemName: "xmark") }
                            }
                            .buttonStyle(.borderless)
                            .accessibilityLabel("Drop: don't start this agent")
                        } else {
                            Text(ago.isEmpty ? "waiting" : "waiting · \(ago)").font(.caption).foregroundStyle(.tertiary)
                        }
                    }
                    Text(firstLine).font(.caption).foregroundStyle(.tertiary).lineLimit(1)
                }
            }
        }
        .padding(.leading, SidebarIndent.child + CGFloat(max(0, depth - 1)) * SidebarIndent.level)
        .onHover { hover = $0 }
        .help("Waiting for a free slot for \(Steps.timeSpan(Int64(Date().timeIntervalSince1970 * 1000) - spawn.created))\n\(firstLine)\nThe coordinator starts it when an agent finishes, or drops it.")
    }

    private var firstLine: String {
        spawn.task.split(separator: "\n").first.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
    }

    private func tapped() {
        if let at = armedAt {
            if Date().timeIntervalSince(at) < 0.5 { return }
            armedAt = nil
            store.dropPending(spawn.id)
            return
        }
        let at = Date(); armedAt = at
        Task { try? await Task.sleep(for: .seconds(3)); if armedAt == at { armedAt = nil } }
    }
}

/// An agent's state as a glyph (client contract §4, "Glyphs").
struct StateGlyph: View {
    let state: AgentState
    @State private var pulse = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            switch state {
            case .working, .starting:
                ZStack {
                    Circle().fill(Color.sbAccent.opacity(0.3)).frame(width: 12, height: 12)
                        .scaleEffect(pulse ? 1.25 : 0.7).opacity(pulse ? 0.2 : 0.7)
                    Circle().fill(Color.sbAccent).frame(width: 7, height: 7)
                }
                .onAppear { if !reduceMotion { withAnimation(.easeInOut(duration: 0.9).repeatForever()) { pulse = true } } }
            case .needs:
                Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.white, .sbRed)
                    .symbolEffect(.pulse, options: .repeating)
            // One colour: this symbol has a single layer, so a second one is never drawn.
            case .queued: Image(systemName: "clock.fill").foregroundStyle(Color.sbOrange)
            case .idle: Circle().strokeBorder(.secondary, lineWidth: 1.2).frame(width: 8, height: 8)
            case .done: Image(systemName: "checkmark.circle.fill").foregroundStyle(.white, .sbGreen)
            case .stopped: RoundedRectangle(cornerRadius: 1.5).fill(.secondary).frame(width: 7, height: 7)
            case .error: Image(systemName: "xmark.circle.fill").foregroundStyle(.white, .sbRed)
            case .waiting: Image(systemName: "cable.connector.slash").foregroundStyle(.secondary)
            }
        }
        .font(.system(size: 12))
        .frame(width: 14, height: 14)
        .accessibilityLabel(state.word)
    }
}
