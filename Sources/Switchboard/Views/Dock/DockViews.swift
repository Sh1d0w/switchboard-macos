import SwiftUI

/// A dock view over the window (client contract, "The dock's views"), opened from its pill or
/// its key: a header (icon, title, close) over the view. `store.dock` picks it.
struct DockSheet: View {
    @Environment(AppStore.self) private var store
    let panel: DockPanel
    let size: CGSize

    private var tid: String { store.chat?.threadID ?? "" }
    private var pid: String { store.currentProjectID ?? "" }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: panel.symbol).foregroundStyle(.secondary)
                Text(panel.title).font(.headline)
                Spacer()
                Button { close() } label: { Image(systemName: "xmark") }
                    .buttonStyle(.borderless)
                    // Esc closes the top thing only: an artifact shown here takes it first
                    .keyboardShortcut(store.openArtifactID == nil && !DockStore.shared.diffHoldsEsc ? .cancelAction : nil)
                    .help("Close (\(DockSheet.shortcut(panel)) or Esc)")
                    .accessibilityLabel("Close")
            }
            .padding(.horizontal, 16).padding(.vertical, 10)
            Divider()
            Group {
                if store.openArtifactID != nil {
                    ArtifactPanel()  // an artifact opened from a link or the list takes the view's place
                } else {
                switch panel {
                case .overview, .changes: DockChanges(tid: tid).id(tid)
                case .artifacts: DockArtifacts().id(tid)
                case .memory: DockMemory().id(pid)
                case .skills: DockSkills().id(pid)
                case .pulls: DockPulls().id(tid)
                }
                }
            }
            .frame(maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: .top)
            .environment(\.dockTitled, true)
        }
        .frame(width: size.width, height: size.height)
        .onAppear { if panel == .changes, !tid.isEmpty { DockStore.shared.ensureChanges(store, tid) } }
    }

    private func close() {
        if store.openArtifactID != nil {
            if ArtifactViewerModel.shared.holds { store.toast("Save or cancel the edit (or send the comment) first."); return }
            ArtifactViewerModel.shared.close(); return
        }
        if DockStore.shared.editHolds == panel { store.toast("Save or cancel the edit first."); return }
        store.dock = nil
    }

    /// The view's size: at most its width (1600 Changes and Artifacts, 960 Pull requests, 900
    /// Memory, 1000 Skills) and the window's height less 80.
    static func size(_ p: DockPanel, window: CGSize) -> CGSize {
        let w: CGFloat = [.changes: 1600, .artifacts: 1600, .pulls: 960, .memory: 900, .skills: 1000][p] ?? 1000
        return CGSize(width: max(480, min(w, window.width - 80)), height: max(360, window.height - 80))
    }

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

/// What the dock keeps up while a chat is open, whichever view shows: its changes and review,
/// read when it opens and after each turn, and the stream's events the views care about.
struct DockFeed: ViewModifier {
    @Environment(AppStore.self) private var store
    let chat: ChatSession
    @State private var seenEvents = 0

    private var tid: String { chat.threadID }
    private var isLean: Bool { chat.thread?.isCoordinator ?? false }

    func body(content: Content) -> some View {
        content
            // A turn ended: the branch was published, so its changes may have moved.
            .onChange(of: chat.thread?.isWorking ?? false) { was, now in
                if was && !now, !tid.isEmpty, !isLean { DockStore.shared.fetchChanges(store, tid) }
            }
            .task(id: tid) {
                seenEvents = chat.events.count
                DockStore.shared.floor = max(DockStore.shared.floor, store.lastEventID)
                guard !tid.isEmpty, !isLean else { return }
                try? await Task.sleep(for: .milliseconds(250))
                if Task.isCancelled { return }
                let archived = chat.thread.map { store.isArchived($0) } ?? false
                if !archived || store.dock == .changes { DockStore.shared.ensureChanges(store, tid) }
                await DockStore.shared.loadReview(store, tid)
            }
            // Until the app's event handler posts .dockEvent, the open chat's own events stand in.
            .onChange(of: chat.events.count) { _, _ in
                let n = chat.events.count
                let from = min(seenEvents, n)
                seenEvents = n
                for e in chat.events[from..<n] { DockStore.shared.event(e) }
            }
            .onReceive(NotificationCenter.default.publisher(for: .dockEvent)) { n in
                guard let e = (n.object as? DockEventBox)?.event else { return }
                if ["review_changed", "review_reply"].contains(e.type) || (e.type == "user_message" && e.payload["review"].exists),
                   e.threadID == tid {
                    Task { await DockStore.shared.loadReview(store, tid) }
                }
            }
            // switching to the coordinator closes Changes
            .onChange(of: tid) { _, _ in if isLean && store.dock == .changes { store.dock = nil } }
    }
}

/// A panel's header: its title, a detail line and trailing controls.
struct DockHeader<Trailing: View>: View {
    let title: String
    var detail: String = ""
    @ViewBuilder var trailing: () -> Trailing
    /// In a dock view over the window, whose bar already names it.
    @Environment(\.dockTitled) private var titled

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                if !titled { Text(title).font(.headline) }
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

extension EnvironmentValues {
    @Entry var dockTitled = false
}
