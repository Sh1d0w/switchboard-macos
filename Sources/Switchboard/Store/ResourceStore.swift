import Foundation
import Observation

/// The app's one store of what runs beside the chats (switchboard-core: client-contract.md, "Chat
/// resources"): every machine's resources and shared items, read whole by `GET /resources` once the
/// server shows it has them (a machine with `capability`), again after a reconnect, and kept by the
/// events (`resource`, `resource_gone`, `resource_shared`). The chat, the coordinator, Project
/// settings and the machine's view each filter it; their own GETs are merged in, never over a newer
/// event or over what a GET asked later put in. One sequence orders them: an event takes the next
/// number when it comes, a GET when it's asked; each id remembers the number that last set it.
@MainActor @Observable
final class ResourceStore {
    private(set) var resources: [String: JSON] = [:]
    /// Shared items, keyed "<machine_id>/<id>" (an item's id is the same on every machine).
    private(set) var shared: [String: JSON] = [:]
    /// The server's clock less this one's (ms), from the last resource's `now`.
    private(set) var offset: Int64 = 0
    /// When this app saw each resource start getting ready, and when it then ran (local ms): the
    /// first-use card's clock.
    private(set) var prepSince: [String: Int64] = [:]
    private(set) var readyAt: [String: Int64] = [:]
    private(set) var loaded = false
    @ObservationIgnored private var eventAt: [String: Int] = [:]
    @ObservationIgnored private var seq = 0

    static func sharedKey(_ s: JSON) -> String { s["machine_id"].string + "/" + s["id"].string }
    static func nowMs() -> Int64 { Int64(Date().timeIntervalSince1970 * 1000) }
    var serverNow: Int64 { Self.nowMs() + offset }

    /// The server has chat resources: a machine carries `capability`.
    static func supported(_ machines: [Machine]) -> Bool {
        machines.contains { !$0.raw["capability"].object.isEmpty }
    }
    /// A kind's capability is offered somewhere (`capability.browser` on a machine).
    static func kindSupported(_ machines: [Machine], _ kind: String) -> Bool {
        machines.contains { $0.raw["capability"][kind].exists }
    }

    // ---- reading ----
    /// A chat's (a tree: with its agents'), its own first, then its agents' (by title, then id),
    /// each in kind order.
    func chat(_ threadID: String, tree: Bool, store: AppStore) -> [JSON] {
        let under = tree ? Set(store.descendants(of: threadID).map(\.id)) : []
        let rows = resources.values.filter { let t = $0["thread_id"].string; return t == threadID || under.contains(t) }
        return rows.sorted { a, b in
            let ta = a["thread_id"].string, tb = b["thread_id"].string
            if ta != tb {
                if ta == threadID || tb == threadID { return ta == threadID }
                let na = (store.threads[ta]?.title ?? "").lowercased(), nb = (store.threads[tb]?.title ?? "").lowercased()
                return na != nb ? na < nb : ta < tb
            }
            let ka = a["kind"].string, kb = b["kind"].string
            return Res.kindRank(ka) != Res.kindRank(kb) ? Res.kindRank(ka) < Res.kindRank(kb) : ka < kb
        }
    }
    func project(_ id: String) -> [JSON] { resources.values.filter { $0["project_id"].string == id } }
    func machine(_ id: String) -> [JSON] { resources.values.filter { $0["machine_id"].string == id } }
    func sharedOn(_ machineID: String) -> [JSON] {
        shared.values.filter { $0["machine_id"].string == machineID }.sorted { $0["id"].string < $1["id"].string }
    }

    // ---- GETs ----
    /// Takes the sequence's next number for a GET about to be asked.
    func ask() -> Int { seq += 1; return seq }

    func load(_ store: AppStore) async {
        guard let c = store.client, Self.supported(store.machines) else { return }
        loaded = true
        let asked = ask()
        guard let d = try? await c.get("/resources") else { return } // (a server without the route: nothing to show)
        apply(d["resources"].array, inScope: { _ in true }, asked: asked)
        var next: [String: JSON] = [:]
        for s in d["shared"].array where !s["id"].string.isEmpty { next[Self.sharedKey(s)] = s }
        // changed since it was asked: the event's word
        for (k, at) in eventAt where k.hasPrefix("shared:") && at > asked {
            let sid = String(k.dropFirst(7))
            if let s = shared[sid] { next[sid] = s } else { next[sid] = nil }
        }
        for sid in Set(next.keys).union(shared.keys) where (eventAt["shared:" + sid] ?? 0) < asked { eventAt["shared:" + sid] = asked }
        if next != shared { shared = next }
    }

    func loadChat(_ store: AppStore, _ threadID: String, tree: Bool) async {
        guard let c = store.client, !threadID.isEmpty, Self.supported(store.machines) else { return }
        let asked = ask()
        guard let d = try? await c.get("/threads/\(threadID)/resources" + (tree ? "?tree=1" : "")) else { return }
        let under = tree ? Set(store.descendants(of: threadID).map(\.id)) : []
        apply(d["resources"].array, inScope: { let t = $0["thread_id"].string; return t == threadID || under.contains(t) }, asked: asked)
    }

    enum Scope { case project(String), machine(String) }
    /// A project's or a machine's own GET (`asked` from `ask()` before it was sent): its list and
    /// its shared items (added or updated, never dropped from here).
    func merge(_ d: JSON, scope: Scope, asked: Int) {
        switch scope {
        case .project(let id): apply(d["resources"].array, inScope: { $0["project_id"].string == id }, asked: asked)
        case .machine(let id): apply(d["resources"].array, inScope: { $0["machine_id"].string == id }, asked: asked)
        }
        for s in d["shared"].array where !s["id"].string.isEmpty {
            let sid = Self.sharedKey(s)
            if (eventAt["shared:" + sid] ?? 0) > asked { continue }
            eventAt["shared:" + sid] = asked
            if shared[sid] != s { shared[sid] = s }
        }
    }

    /// A list a GET answered for a scope: what it holds replaces the store's, what the store has in
    /// that scope and it doesn't is gone; an id an event (or a later GET) set since keeps its word.
    func apply(_ list: [JSON], inScope: (JSON) -> Bool, asked: Int) {
        var seen = Set<String>()
        for r in list {
            let id = r["id"].string
            if id.isEmpty { continue }
            seen.insert(id)
            if (eventAt[id] ?? 0) > asked { continue }
            eventAt[id] = asked
            if resources[id] != r { put(r) }
        }
        for (id, r) in resources where !seen.contains(id) && inScope(r) && (eventAt[id] ?? 0) <= asked {
            eventAt[id] = asked
            drop(id)
        }
    }

    // ---- events ----
    func event(_ type: String, _ p: JSON) {
        switch type {
        case "resource":
            guard !p["id"].string.isEmpty else { return }
            put(p)
            seq += 1; eventAt[p["id"].string] = seq
        case "resource_gone":
            let id = p["id"].string
            guard !id.isEmpty else { return }
            drop(id)
            seq += 1; eventAt[id] = seq
        case "resource_shared":
            guard !p["id"].string.isEmpty else { return }
            let sid = Self.sharedKey(p)
            if p["state"].string == "removed" { shared[sid] = nil } else { shared[sid] = p }
            seq += 1; eventAt["shared:" + sid] = seq
        default: break
        }
    }

    private func put(_ r: JSON) {
        let id = r["id"].string
        let now = r["now"].int64
        if now > 0 { offset = now - Self.nowMs() }
        let at = Self.nowMs()
        switch r["state"].string {
        case "preparing", "starting":
            if prepSince[id] == nil { prepSince[id] = at }
            readyAt[id] = nil
        case "running" where prepSince[id] != nil:
            if readyAt[id] == nil { readyAt[id] = at } // (the card shows the finished steps a moment longer)
        default: // (a new start starts its clock again)
            prepSince[id] = nil; readyAt[id] = nil
        }
        resources[id] = r
    }

    private func drop(_ id: String) {
        resources[id] = nil; prepSince[id] = nil; readyAt[id] = nil
    }

    /// Forgets everything (another server).
    func reset() {
        resources = [:]; shared = [:]; prepSince = [:]; readyAt = [:]; eventAt = [:]; loaded = false
    }

    // tests
    func setForTests(_ list: [JSON]) { for r in list { put(r) } }
}
