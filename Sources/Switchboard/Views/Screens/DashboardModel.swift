import Foundation
import Observation

struct DashPull: Identifiable, Hashable {
    var projectID: String
    var pr: PullRequest
    var id: String { projectID + "/" + pr.id }
}

/// What the Dashboard fetches itself (on open, on a scope change and on the reload button):
/// today's usage, every scoped project's pull requests and each machine's live reading. The
/// todo steps of active chats are fanned out into `store.todos` (kept live by todo_update).
@MainActor @Observable final class DashboardModel {
    var scope = ""  // "" every project, else a project id
    var now = Date()
    var usage: [JSON] = []
    var pulls: [DashPull] = []
    var pullsKnown = false        // the first read came back
    var pullsFailed: [String] = []  // projects whose pull requests couldn't be read (their ids)
    var machUsage: [String: JSON] = [:]
    @ObservationIgnored private var gen = 0
    @ObservationIgnored private var todosInFlight: Set<String> = []

    @ObservationIgnored private var usageGen = 0
    @ObservationIgnored private var usageLanded = 0
    /// The newest chat change seen (a real change re-reads today's usage).
    @ObservationIgnored var chatsAt: Int64 = 0

    var todayCost: Double { usage.reduce(0) { $0 + $1["cost"].double } }
    /// Every token, the cache included (as the server counts them).
    var todayTokens: Int { usage.reduce(0) { $0 + ScreensLogic.usageTokens($1) } }
    var todayOut: Int { usage.reduce(0) { $0 + $1["output"].int } }
    var todayCached: Int { usage.reduce(0) { $0 + $1["cached"].int } }
    var todayIn: Int { todayTokens - todayOut - todayCached }
    var todayRequests: Int { usage.reduce(0) { $0 + $1["requests"].int } }
    func scopedCost(_ scope: String) -> Double { usage.filter { scope.isEmpty || $0["project_id"].string == scope }.reduce(0) { $0 + $1["cost"].double } }
    func scopedTokens(_ scope: String) -> Int { usage.filter { scope.isEmpty || $0["project_id"].string == scope }.reduce(0) { $0 + ScreensLogic.usageTokens($1) } }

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

    func refresh(_ store: AppStore) async {
        gen += 1
        let mine = gen
        now = Date()
        guard let c = store.client else { return }
        loadTodos(store)
        await withTaskGroup(of: Void.self) { group in
            group.addTask { @MainActor in await self.readUsage(store) }
            group.addTask { @MainActor in await store.loadAutomations() }
            group.addTask { @MainActor in await self.loadPulls(store, c, mine) }
            group.addTask { @MainActor in await self.loadMachines(store, c, mine) }
        }
    }

    private func loadPulls(_ store: AppStore, _ c: APIClient, _ mine: Int) async {
        let ps = scope.isEmpty ? store.projects : store.projects.filter { $0.id == scope }
        var acc: [DashPull] = [], failed: [String] = []
        await withTaskGroup(of: (String, [DashPull]?).self) { group in
            for p in ps {
                group.addTask { @MainActor in
                    guard let j = try? await c.get("/projects/\(p.id)/pulls") else { return (p.id, nil) }
                    return (p.id, j.array.map { DashPull(projectID: p.id, pr: PullRequest($0)) })
                }
            }
            for await (pid, part) in group { if let part { acc += part } else { failed.append(pid) } }
        }
        if mine == gen { pulls = acc; pullsFailed = failed; pullsKnown = true }  // (a newer refresh counts its own replies)
    }

    private func loadMachines(_ store: AppStore, _ c: APIClient, _ mine: Int) async {
        await store.loadMachines()
        var mu: [String: JSON] = [:]
        await withTaskGroup(of: (String, JSON?).self) { group in
            for m in store.machines where m.online {
                let id = m.id
                group.addTask { @MainActor in
                    let enc = id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? id
                    return (id, try? await c.get("/machines/\(enc)/usage"))  // (503 while it can't be read)
                }
            }
            for await (id, j) in group { if let j { mu[id] = j } }
        }
        if mine == gen { machUsage = mu }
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
