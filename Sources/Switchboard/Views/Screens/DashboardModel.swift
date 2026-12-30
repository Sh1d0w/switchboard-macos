import Foundation
import Observation

/// What the Dashboard keeps itself: today's usage, the feed's scope and the piece of work open
/// over it. Its rows are the store's (WorkModel).
@MainActor @Observable final class DashboardModel {
    var scope = ""  // the feed's: "" every project, else a project id
    var now = Date()
    var usage: [JSON] = []
    var piece: PieceRef? = nil
    @ObservationIgnored private var todosInFlight: Set<String> = []

    @ObservationIgnored private var usageGen = 0
    @ObservationIgnored private var usageLanded = 0
    /// The newest chat change seen (a real change re-reads today's usage).
    @ObservationIgnored var chatsAt: Int64 = 0

    var todayCost: Double { usage.reduce(0) { $0 + $1["cost"].double } }
    /// Every token, the cache included (as the server counts them).
    var todayTokens: Int { usage.reduce(0) { $0 + ScreensLogic.usageTokens($1) } }

    /// GET /usage?days=1: every newer answer lands, an older one that comes after it doesn't.
    func readUsage(_ store: AppStore) async {
        guard let c = store.client else { return }
        usageGen += 1
        let mine = usageGen
        guard let j = try? await c.get("/usage", query: ["days": "1"]), mine > usageLanded else { return }
        usageLanded = mine
        usage = j.array
    }

    /// The newest change among the chats (created or updated).
    static func newestChange(_ threads: some Collection<ChatThread>) -> Int64 {
        threads.reduce(0) { max($0, $1.updated, $1.created) }
    }

    /// GET /threads/{id} for the chats at work, needing you or queued whose steps aren't known
    /// yet (idle and done chats show their status, not a step).
    func loadTodos(_ store: AppStore) {
        guard let c = store.client else { return }
        for t in store.threads.values where !t.archived && store.todos[t.id] == nil && !todosInFlight.contains(t.id) {
            let st = ScreensLogic.boardState(store.stateOf(t))
            guard st == .working || st == .needs || st == .queued else { continue }
            todosInFlight.insert(t.id)
            let id = t.id
            Task {
                defer { todosInFlight.remove(id) }
                if let j = try? await c.get("/threads/\(id)"), store.todos[id] == nil {
                    store.todos[id] = j["todos"].array.enumerated().map { TodoItem($1, index: $0) }
                }
            }
        }
    }
}
