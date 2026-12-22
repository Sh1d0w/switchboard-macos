import SwiftUI

struct SidebarView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        let tree = store.sidebar()
        List(selection: Binding(get: { store.showDashboard || store.showOperator || store.showControlRoom ? nil : store.openThreadID }, set: { id in
            if let id {
                if id.hasPrefix("p:") { store.openProject(String(id.dropFirst(2))) } else if store.threads[id] != nil { store.openChat(id) }
            }
        })) {
            ForEach(tree) { sp in
                ProjectSection(sp: sp)
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom) { footer }
        .overlay {
            if tree.isEmpty && store.everLoaded {
                ContentUnavailableView {
                    Label("No projects", systemImage: "folder")
                } actions: {
                    Button("New Project…") { store.showNewProject = true }
                }
            }
        }
    }

    private var footer: some View {
        VStack(spacing: 6) {
            if serverUpdateOffered {
                Button { store.settingsPane = "server"; openSettings() } label: {
                    Label("Server update available", systemImage: "arrow.down.circle").frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.borderless)
            }
            HStack(spacing: 8) {
                Button { store.showNewProject = true } label: {
                    Label("New Project", systemImage: "plus").font(.callout.weight(.medium))
                }
                .buttonStyle(.bordered).buttonBorderShape(.capsule).controlSize(.small)
                .help("New project (⌘N)")
                Spacer()
                if !store.inbox.isEmpty {
                    Button { store.showInbox = true } label: {
                        StatusCapsule(text: store.inbox.count == 1 ? "1 needs you" : "\(store.inbox.count) need you",
                                      color: .sbRed, symbol: "bell.fill", filled: true)
                    }
                    .buttonStyle(.plain)
                    .help("Open Needs You (⌘I)")
                }
                Image(systemName: store.connected ? "dot.radiowaves.left.and.right" : "bolt.horizontal.circle")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(store.connected ? Color.sbGreen : Color.sbRed)
                    .symbolEffect(.pulse, options: .nonRepeating, value: store.connected)
                    .help(store.connected ? "Connected to \(store.serverURL ?? "")" : store.connectionError)
                    .accessibilityLabel(store.connected ? "Connected" : "Disconnected: \(store.connectionError)")
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
    }

    private var serverUpdateOffered: Bool { ServerUpdate.offer(store) == .update }
}

struct ProjectSection: View {
    @Environment(AppStore.self) private var store
    let sp: SidebarProject
    @State private var showArchived = false
    @State private var archiveQuery = ""
    @State private var confirmDeleteArchived = false

    var body: some View {
        let expanded = Binding(
            get: { !store.collapsed.contains(sp.id) || store.currentProjectID == sp.id },
            set: { open in
                if open { store.collapsed.remove(sp.id) } else { store.collapsed.insert(sp.id) }
                Prefs.collapsed = Array(store.collapsed)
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
            if !sp.archived.isEmpty {
                ArchivedRow(count: sp.archived.count, open: $showArchived) { confirmDeleteArchived = true }
                    .sheet(isPresented: $confirmDeleteArchived) {
                        DeleteArchivedSheet(projectID: sp.id, count: sp.archived.count)
                    }
                if showArchived {
                    TextField("Search archived", text: $archiveQuery)
                        .textFieldStyle(.roundedBorder)
                        .controlSize(.small)
                        .padding(.leading, SidebarIndent.child)
                    ForEach(archivedMatches) { t in
                        ChatRow(thread: t, depth: 1, muted: true).tag(t.id)
                    }
                }
            }
        }
    }

    private var archivedMatches: [ChatThread] {
        let q = archiveQuery.lowercased()
        return Array(sp.archived.filter { q.isEmpty || $0.title.lowercased().contains(q) || $0.role.lowercased().contains(q) }.prefix(50))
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
    @State private var hover = false

    var body: some View {
        let current = store.currentProjectID == sp.id
        let unread = sp.main?.unread ?? false
        HStack(spacing: 8) {
            Monogram(name: sp.project.name, size: 22)
            Text(sp.project.name)
                .fontWeight(current || unread ? .semibold : .regular)
                .lineLimit(1)
            Spacer(minLength: 4)
            if sp.needs > 0 {
                CountBadge(count: sp.needs, color: .sbRed).help("\(sp.needs) need you")
            } else if sp.working > 0 {
                CountBadge(count: sp.working, color: .sbAccent).help("\(sp.working) working")
            } else if let m = sp.main {
                StateGlyph(state: store.stateOf(m))
            }
            // (the open project can't fold: its chat is showing)
            if !sp.rows.isEmpty || !sp.archived.isEmpty, !current {
                SidebarChevron(expanded: $expanded)
                    .opacity(hover || !expanded ? 1 : 0)
            }
        }
        .padding(.vertical, 2)
        .onHover { hover = $0 }
        .contentShape(Rectangle())
        .onTapGesture { store.openProject(sp.id) }
        .contextMenu {
            Button("Open") { store.openProject(sp.id) }
            Button("Project Settings…") { store.projectSettingsFor = sp.project }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(sp.project.name)\(sp.needs > 0 ? ", \(sp.needs) need you" : "")\(sp.working > 0 ? ", \(sp.working) working" : "")")
        .accessibilityAction(named: expanded ? "Collapse" : "Expand") { expanded.toggle() }
    }
}

/// "Archived · N" under a project's chats: opens the archived ones, with a search and a
/// delete for them all.
struct ArchivedRow: View {
    let count: Int
    @Binding var open: Bool
    let onDelete: () -> Void
    @State private var hover = false

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: "archivebox").foregroundStyle(.secondary).frame(width: 14)
            Text("Archived · \(count)").foregroundStyle(.secondary)
            Spacer(minLength: 4)
            if hover {
                Button(action: onDelete) { Image(systemName: "trash") }
                    .buttonStyle(.borderless)
                    .help("Delete archived chats…")
                    .accessibilityLabel("Delete archived chats")
            }
            SidebarChevron(expanded: $open)
        }
        .padding(.leading, SidebarIndent.child)
        .contentShape(Rectangle())
        .onTapGesture { withAnimation(.snappy(duration: 0.2)) { open.toggle() } }
        .onHover { hover = $0 }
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
            case .queued: Image(systemName: "clock.fill").foregroundStyle(.white, .sbOrange)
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

struct DeleteArchivedSheet: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let projectID: String
    let count: Int
    @State private var days = 90
    @State private var armed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Delete archived chats").font(.headline)
            Picker("", selection: $days) {
                Text("All archived chats (\(count))").tag(0)
                Text("Archived more than 7 days ago").tag(7)
                Text("Archived more than 30 days ago").tag(30)
                Text("Archived more than 90 days ago").tag(90)
            }
            .pickerStyle(.radioGroup)
            .labelsHidden()
            Text("Their agents, branches, transcripts, workspaces and their own attachments go. Pushed branches, pull requests and memory stay. Working chats are left alone.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(armed ? "Delete for Good?" : "Delete", role: .destructive) {
                    if armed { store.deleteArchived(projectID: projectID, olderThanDays: days); dismiss() } else { armed = true }
                }
                .buttonStyle(.borderedProminent).tint(.sbRed)
            }
        }
        .padding(24).frame(width: 440)
    }
}
