import SwiftUI

/// A project's work (client contract, "Work cards"): what needs the user, what is ready, what is
/// new, what runs, and the rest folded. The Work tab's list; slim, the column beside the chat,
/// where what waits is answered in place.
struct WorkList: View {
    @Environment(AppStore.self) private var store
    var slim = false
    /// The card shown beside the list.
    var chosen = ""
    var onOpen: (String) -> Void
    @State private var showEarlier = false
    @State private var settle = Settle()
    @FocusState private var focused: String?

    private var work: WorkModel { store.work }
    private var pid: String { store.currentProjectID ?? "" }

    private var needs: [InboxItem] {
        store.inbox.filter { $0.projectID == pid && !WorkLogic.machineNotice($0) }.sorted { $0.created > $1.created }
    }

    private func who(_ i: InboxItem) -> String {
        if i.threadID.isEmpty { return i.kind == "mcp_auth" ? "Connected tools" : "Automations" }
        if i.threadID == work.chat { return "Coordinator" }
        return store.threads[i.threadID].map(store.chatLabel) ?? "a chat"
    }

    /// Items no card has (the coordinator's own, a tool's sign-in) are rows of Needs you; agents
    /// waiting for a free slot are rows of Working.
    private func rows(_ key: String) -> [WorkCard] {
        var out = work.cards.filter { work.page.group(of: $0) == key }
        if key == "needs" {
            let onCards = Set(work.cards.flatMap { $0.asks.map(\.id) })
            out += needs.filter { !onCards.contains($0.id) }.map {
                WorkCard(["id": .string($0.id), "kind": "ask", "group": "needs", "title": .string(store.inboxTitle($0)), "outcome": .string(who($0)), "updated": .num64($0.created)])
            }
        }
        if key == "working" {
            let tree = DockRules.tree(work.chat, parents: store.threads.mapValues(\.parentID))
            out += store.pendingSpawns.filter { $0.projectID == pid && tree.contains($0.parentID) }.map {
                WorkCard(["id": .string($0.id), "kind": "pending", "group": "working", "title": .string($0.role.isEmpty ? "Agent" : $0.role),
                          "outcome": .string($0.task.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: "\n").first.map(String.init) ?? ""),
                          "updated": .num64($0.created)])
            }
        }
        return out
    }

    var body: some View {
        let groups = WorkLogic.groups.map { ($0.key, $0.title, rows($0.key)) }
        let none = groups.allSatisfy { $0.2.isEmpty }
        TimelineView(.periodic(from: .now, by: 30)) { t in
            if !work.error.isEmpty && !work.loaded {
                ContentUnavailableView {
                    Label("The work couldn't be read", systemImage: "exclamationmark.circle")
                } description: { Text(work.error) } actions: { Button("Try Again") { Task { await work.load() } } }
            } else if !work.loaded {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if none {
                ContentUnavailableView("No work yet", systemImage: "checklist",
                                       description: Text("When the coordinator starts agents, each piece of work shows here: its result, proof and pull requests."))
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(groups.filter { $0.0 != "earlier" && !$0.2.isEmpty }, id: \.0) { key, title, rows in
                            Text(title).font(.caption.weight(.medium)).foregroundStyle(.secondary)
                                .padding(.leading, 10).padding(.top, 12).padding(.bottom, 2)
                                .accessibilityAddTraits(.isHeader)
                            if slim && key == "needs" { inPlace } else { ForEach(rows) { row($0, now: t.date) } }
                        }
                        if let e = groups.last, !e.2.isEmpty { earlier(e.2, now: t.date) }
                        if slim { ResourcesLine() }
                    }
                    .padding(.horizontal, slim ? 8 : 12).padding(.bottom, 16)
                }
                .allowsHitTesting(!settle.holding)
                .onMoveCommand { d in step(d, groups.flatMap { $0.0 == "earlier" && !showEarlier ? [] : $0.2 }) }
            }
        }
    }

    /// What needs the user, as its question, answered in place.
    private var inPlace: some View {
        ForEach(needs) { i in
            WorkAsk(item: i, note: who(i),
                    onNote: work.cards.contains { $0.id == i.threadID } ? { onOpen(i.threadID) } : nil,
                    onOpen: { store.openNeeds(i.id) }, onAnswered: { settle.hold() })
                .padding(.bottom, 4)
        }
    }

    private func row(_ c: WorkCard, now: Date) -> some View {
        WorkRow(card: c, now: now, chosen: c.id == chosen) { c.kind == "ask" ? store.openNeeds(c.id) : onOpen(c.id) }
            .focused($focused, equals: c.id)
    }

    private func earlier(_ rows: [WorkCard], now: Date) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Button { withAnimation(.snappy(duration: 0.2)) { showEarlier.toggle() } } label: {
                HStack(spacing: 10) {
                    Image(systemName: "chevron.right").font(.system(size: 10, weight: .bold)).rotationEffect(.degrees(showEarlier ? 90 : 0)).frame(width: 18)
                    Text("Earlier")
                    Spacer()
                    Text("\(rows.count)").monospacedDigit()
                }
                .foregroundStyle(.secondary).padding(.horizontal, 10).padding(.vertical, 7).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Earlier, \(rows.count)").accessibilityValue(showEarlier ? "expanded" : "collapsed")
            if showEarlier { ForEach(rows) { row($0, now: now) } }
        }
        .padding(.top, 10)
    }

    private func step(_ d: MoveCommandDirection, _ rows: [WorkCard]) {
        guard d == .up || d == .down, let at = rows.firstIndex(where: { $0.id == focused }) else { return }
        let to = at + (d == .down ? 1 : -1)
        if rows.indices.contains(to) { focused = rows[to].id }
    }
}

/// What runs beside the agents, in a line under the column: "Docker runs in 2 chats".
private struct ResourcesLine: View {
    @Environment(AppStore.self) private var store
    var body: some View {
        let list = ResourceStore.supported(store.machines) ? store.res.chat(store.work.chat, tree: true, store: store).filter { $0["state"].string != "stopped" } : []
        let failed = list.filter { $0["state"].string == "failed" }, said = failed.isEmpty ? list : failed
        if !said.isEmpty {
            let kinds = Res.kinds(said).map(Res.kindName).joined(separator: " and ")
            let n = Set(said.map { $0["thread_id"].string }).count
            Divider().padding(.top, 10)
            Button { if store.chat?.threadID == store.work.chat { store.showResources = true } } label: {
                HStack(spacing: 10) {
                    Image(systemName: failed.isEmpty ? Res.kindIcon(Res.kinds(said).first ?? "") : "exclamationmark.triangle").frame(width: 18)
                    Text(kinds + (failed.isEmpty ? " runs in " : " couldn't start in ") + (n == 1 ? "1 chat" : "\(n) chats")).lineLimit(1)
                    Spacer(minLength: 0)
                }
                .foregroundStyle(failed.isEmpty ? Color.secondary : .sbOrange)
                .padding(.horizontal, 10).padding(.vertical, 8).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }
}
