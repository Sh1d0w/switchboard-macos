import SwiftUI

/// A project's Work tab: its work in a list, and the piece that is open beside it; in a narrow
/// window they take turns.
struct WorkPage: View {
    @Environment(AppStore.self) private var store
    @State private var width: CGFloat = 0

    private var work: WorkModel { store.work }
    private var split: Bool { width >= 800 }

    var body: some View {
        let page = work.page, card = page.card(work.cards)
        let detailed = card != nil && (split || page.picked)
        HStack(spacing: 0) {
            if split || !detailed {
                WorkList(chosen: detailed ? page.openID : "") { id in work.markSeen(page.open(id, work.cards)) }
                    .frame(width: split && !work.cards.isEmpty ? 372 : nil)
                    .frame(maxWidth: split && !work.cards.isEmpty ? nil : .infinity)
            }
            if split && detailed { Divider() }
            if detailed, let card {
                WorkDetail(card: card, since: page.since, sinceAt: page.sinceAt, backTitle: split ? nil : "Back to the list",
                           onBack: { work.markSeen(page.leave(work.cards)) }, project: store.currentProjectID ?? "")
            }
        }
        .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { w in DispatchQueue.main.async { if width != w { width = w } } }
        .navigationTitle(store.currentProject?.name ?? "Switchboard").navigationSubtitle("")
        .onAppear {
            work.readAfter = 150
            Task {
                await work.load()
                if work.cards.contains(where: { $0.id == page.kept }) { work.markSeen(page.open(page.kept, work.cards)) }
                page.kept = ""
                page.settle(work.cards)
            }
        }
        .onChange(of: work.cards) { _, c in page.settle(c) }
        .onDisappear {
            if work.readAfter == 150 { work.readAfter = -1 }
            work.markSeen(page.hide(work.cards))
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Mark All Seen", systemImage: "checkmark.circle") { work.markAllSeen() }
                    .disabled(!work.cards.contains(where: \.isNew)).help("Mark all seen")
            }
        }
    }
}

/// The project's work beside its chat, slim (in the Overview's place on a server with Work cards).
struct SlimWork: View {
    @Environment(AppStore.self) private var store
    var body: some View {
        WorkList(slim: true) { id in
            store.work.page.kept = id
            store.pickTab(.work)
        }
        .onAppear { store.work.readAfter = 1500; Task { await store.work.load() } }
        .onDisappear { if store.work.readAfter == 1500 { store.work.readAfter = -1 } }
    }
}

/// Work or Chat, in the window's toolbar; a dot says something in Work is new.
struct ProjectTabs: View {
    @Environment(AppStore.self) private var store
    var body: some View {
        let new = (store.work.counts["new"] ?? 0) > 0
        Picker("Project page", selection: Binding(get: { store.showsWork ? ProjectTab.work : .chat }, set: { store.pickTab($0) })) {
            Text(new ? "Work •" : "Work").tag(ProjectTab.work)
            Text("Chat").tag(ProjectTab.chat)
        }
        .pickerStyle(.segmented).labelsHidden().fixedSize()
        .help(new ? "Work has something new" : "What the agents did, or the coordinator's chat")
    }
}
