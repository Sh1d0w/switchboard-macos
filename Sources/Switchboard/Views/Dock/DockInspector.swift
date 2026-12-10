import SwiftUI

/// The chat dock's panels beside the chat (desktop: the dock's views over the window; here an
/// inspector, adapted to macOS). `store.dock` picks the panel.
struct DockInspector: View {
    @Environment(AppStore.self) private var store
    @State private var seenEvents = 0

    private var tid: String { store.chat?.threadID ?? "" }
    private var pid: String { store.currentProjectID ?? "" }

    var body: some View {
        let panel = store.dock ?? .overview
        VStack(spacing: 0) {
            Picker("Panel", selection: Binding(get: { store.dock ?? .overview }, set: { store.dock = $0 })) {
                ForEach(DockPanel.allCases) { p in
                    Image(systemName: p.symbol)
                        .help("\(p.title) (\(Self.shortcut(p)))")
                        .accessibilityLabel(p.title)
                        .tag(p)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(.horizontal, 12).padding(.top, 10).padding(.bottom, 2)
            Text(panel.title).font(.caption).foregroundStyle(.secondary).padding(.bottom, 2)

            Group {
                switch panel {
                case .overview: DockOverview().id(tid)
                case .changes: DockChanges(tid: tid).id(tid)
                case .artifacts: DockArtifacts().id(tid)
                case .memory: DockMemory().id(pid)
                case .skills: DockSkills().id(pid)
                case .pulls: DockPulls().id(tid)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: .top)
            .clipped()
        }
        .frame(minHeight: 0, maxHeight: .infinity)
        // A turn ended: the branch was published, so its changes may have moved.
        .onChange(of: store.chat?.thread?.isWorking ?? false) { was, now in
            if was && !now, !tid.isEmpty, !isLean { DockStore.shared.fetchChanges(store, tid) }
        }
        .task(id: tid) {
            seenEvents = store.chat?.events.count ?? 0
            DockStore.shared.floor = max(DockStore.shared.floor, store.lastEventID)
            guard !tid.isEmpty, !isLean else { return }
            try? await Task.sleep(for: .milliseconds(250))
            if Task.isCancelled { return }
            let archived = store.chat?.thread.map { store.isArchived($0) } ?? false
            if !archived || panel == .changes { DockStore.shared.ensureChanges(store, tid) }
            await DockStore.shared.loadReview(store, tid)
        }
        // Until the app's event handler posts .dockEvent, the open chat's own events stand in.
        .onChange(of: store.chat?.events.count ?? 0) { _, _ in
            guard let chat = store.chat else { return }
            let n = chat.events.count
            let from = min(seenEvents, n)
            seenEvents = n
            for e in chat.events[from..<n] { DockStore.shared.event(e) }
        }
        // An edit (a memory file, a skill) holds its panel: the picker, the keys and closing wait.
        .onChange(of: store.dock) { old, new in
            if let held = DockStore.shared.editHolds, new != held, old == held {
                store.dock = held
                store.toast("Save or cancel the edit first.")
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .dockEvent)) { n in
            guard let e = (n.object as? DockEventBox)?.event else { return }
            if ["review_changed", "review_reply"].contains(e.type) || (e.type == "user_message" && e.payload["review"].exists),
               e.threadID == tid {
                Task { await DockStore.shared.loadReview(store, tid) }
            }
        }
    }

    /// The coordinator: an orchestrator chat with no parent. It changes no code itself.
    private var isLean: Bool { store.chat?.thread?.isCoordinator ?? false }

    static func shortcut(_ p: DockPanel) -> String {
        switch p {
        case .overview: return "⇧⌘O"
        case .changes: return "⇧⌘D"
        case .artifacts: return "⇧⌘A"
        case .memory: return "⇧⌘M"
        case .skills: return "⇧⌘K"
        case .pulls: return "⇧⌘P"
        }
    }
}

/// A panel's header: its title, a detail line and trailing controls.
struct DockHeader<Trailing: View>: View {
    let title: String
    var detail: String = ""
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                if !detail.isEmpty { Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(2) }
            }
            Spacer(minLength: 4)
            trailing()
        }
        .padding(.horizontal, 14).padding(.vertical, 8)
    }
}

extension DockHeader where Trailing == EmptyView {
    init(title: String, detail: String = "") {
        self.init(title: title, detail: detail) { EmptyView() }
    }
}

/// An icon-only button with its label for VoiceOver and a tooltip.
struct DockIconButton: View {
    let label: String
    let symbol: String
    var action: () -> Void
    var body: some View {
        Button(action: action) { Image(systemName: symbol) }
            .buttonStyle(.borderless)
            .help(label)
            .accessibilityLabel(label)
    }
}

/// An empty state: an icon, a title and a line.
struct DockEmpty: View {
    let symbol: String
    let title: String
    var detail: String = ""
    var body: some View {
        ContentUnavailableView {
            Label(title, systemImage: symbol)
        } description: {
            if !detail.isEmpty { Text(detail) }
        }
    }
}

/// Two-step destructive confirm: the first click arms ("Delete?" in red), a second within 3 s
/// acts; a second click within 500 ms is ignored.
struct DockArmedButton: View {
    let title: String
    var armedTitle: String = "Delete?"
    var symbol: String? = nil
    let action: () -> Void
    @State private var armedAt: Date? = nil

    var body: some View {
        Button(role: .destructive) {
            if let at = armedAt {
                if Date().timeIntervalSince(at) < 0.5 { return }
                armedAt = nil
                action()
            } else {
                let at = Date(); armedAt = at
                Task { try? await Task.sleep(for: .seconds(3)); if armedAt == at { armedAt = nil } }
            }
        } label: {
            if let symbol { Label(armedAt != nil ? armedTitle : title, systemImage: symbol) } else { Text(armedAt != nil ? armedTitle : title) }
        }
        .foregroundStyle(armedAt != nil ? Color.sbRed : Color.primary)
        .tint(armedAt != nil ? .sbRed : .sbAccent)
    }
}
