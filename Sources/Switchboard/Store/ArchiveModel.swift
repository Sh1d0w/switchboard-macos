import Foundation
import Observation

/// An archived chat with the agents that go along with it, and what deleting it would lose
/// (GET /archived, LIFE-006).
struct ArchivedChat: Identifiable, Hashable, Sendable {
    struct Holds: Hashable, Sendable {
        /// "clear", "holds", "checking" or "unknown" (`reason` says why)
        var state = "unknown", unsaved = false, unmerged: [String] = [], reason = ""
        init(state: String = "unknown", unsaved: Bool = false, unmerged: [String] = [], reason: String = "") {
            self.state = state; self.unsaved = unsaved; self.unmerged = unmerged; self.reason = reason
        }
        init(_ j: JSON) {
            state = j["state"].string.isEmpty ? "unknown" : j["state"].string
            unsaved = j["unsaved"].bool; unmerged = j["unmerged"].strings; reason = j["reason"].string
        }
        /// Deleting it may lose work (one still being checked goes only if it turns out clear).
        var mayHold: Bool { state != "clear" && state != "checking" }
    }
    var id: String, projectID: String, title: String, role: String
    /// Archived or last active, whichever is later (ms).
    var updated: Int64
    var agents = 0, artifacts = 0
    var merged: [Int] = []
    var consult = "", automation = ""
    var holds: Holds

    init(_ j: JSON) {
        id = j["id"].string; projectID = j["project_id"].string; title = j["title"].string; role = j["role"].string
        updated = j["updated"].int64; agents = j["agents"].int; artifacts = j["artifacts"].int
        merged = j["pulls"].array.filter { $0["state"].string == "merged" }.map { $0["number"].int }
        consult = j["consult"].string; automation = j["automation"].string; holds = Holds(j["holds"])
    }

    init(_ t: ChatThread, agents n: Int) {
        id = t.id; projectID = t.projectID; title = t.title; role = t.role; updated = t.updated; agents = n
        consult = t.consult; automation = t.automation
        holds = t.unsaved ? Holds(state: "holds", unsaved: true) : Holds(reason: "Update the server to see what it holds")
    }

    var name: String { !title.isEmpty ? title : !role.isEmpty ? role : "Untitled chat" }
    /// An ended consult can't be brought back.
    var fixed: Bool { consult == "ended" }
}

/// What of the archive shows, and its words (as the desktop's ArchivedPane).
enum ArchiveLogic {
    static let day: Int64 = 86_400_000

    /// An older server's archived chats: the ones this app knows, which it can't vouch for.
    static func own(_ threads: [ChatThread]) -> [ArchivedChat] {
        let all = Dictionary(threads.map { ($0.id, $0) }, uniquingKeysWith: { $1 })
        let kids = Dictionary(grouping: threads.filter { !$0.parentID.isEmpty }, by: \.parentID)
        func under(_ id: String, _ seen: Set<String> = []) -> Int {
            seen.contains(id) ? 0 : (kids[id] ?? []).reduce(0) { $0 + 1 + under($1.id, seen.union([id])) }
        }
        return threads.filter { t in
            guard t.archived, t.kind != "orchestrator" else { return false }
            if let p = all[t.parentID], p.archived, p.kind != "orchestrator" { return false }  // (it goes with its parent)
            return true
        }
        .map { ArchivedChat($0, agents: under($0.id)) }
        .sorted { $0.updated != $1.updated ? $0.updated < $1.updated : $0.id < $1.id }
    }

    struct Shown {
        var inScope: [ArchivedChat] = []
        var chats: [ArchivedChat] = []
        /// Select all's: nothing to lose; on an older server, which can't say, all but those with
        /// files only they have.
        var clear: [ArchivedChat] = []
        var checking: [ArchivedChat] = []
        var held: [ArchivedChat] = []
    }

    /// `days`: only those archived at least so long ago; words look through every one, however new.
    static func shown(_ chats: [ArchivedChat], project: String, query: String, days: Int, now: Int64, supported: Bool) -> Shown {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        var s = Shown()
        s.inScope = chats.filter { project.isEmpty || $0.projectID == project }
        s.chats = s.inScope.filter { c in
            q.isEmpty ? days == 0 || c.updated <= now - Int64(days) * day : "\(c.title) \(c.role)".lowercased().contains(q)
        }
        for c in s.chats {
            if c.holds.state == "clear" || (!supported && c.holds.state == "unknown") { s.clear.append(c) }
            else if c.holds.state == "checking" { s.checking.append(c) }
            else { s.held.append(c) }
        }
        return s
    }

    enum Row: Identifiable, Equatable {
        case chat(ArchivedChat)
        /// One automation's runs, two or more.
        case runs(String, [ArchivedChat])
        var id: String { switch self { case .chat(let c): c.id; case .runs(let a, _): "automation:" + a } }
        var chats: [ArchivedChat] { switch self { case .chat(let c): [c]; case .runs(_, let l): l } }
    }

    /// The runs of one automation fold into one row, where the first of them stands.
    static func folded(_ chats: [ArchivedChat]) -> [Row] {
        let runs = Dictionary(grouping: chats.filter { !$0.automation.isEmpty }, by: \.automation)
        return chats.compactMap { c in
            guard let l = runs[c.automation], l.count > 1 else { return .chat(c) }
            return l[0].id == c.id ? .runs(c.automation, l) : nil
        }
    }

    // MARK: Words

    /// Days up to 60 (0: today), then months × 100.
    private static func span(_ ms: Int64, _ now: Int64) -> Int {
        let d = Double(max(0, now - ms)) / Double(day)
        return d < 1 ? 0 : d < 60 ? Int(d.rounded()) : Int((d / 30.4).rounded()) * 100
    }
    static func age(_ ms: Int64, now: Int64) -> String {
        let m = span(ms, now)
        return m == 0 ? "today" : m == 1 ? "1 day" : m < 100 ? "\(m) days" : "\(m / 100) months"
    }
    /// The oldest first, as the list is.
    static func ageRange(_ list: [ArchivedChat], now: Int64) -> String {
        guard let old = list.first, let new = list.last else { return "" }
        let a = span(new.updated, now), b = span(old.updated, now)
        if a == b { return age(old.updated, now: now) }
        return a >= 100 ? "\(a / 100) to \(b / 100) months" : "\(age(new.updated, now: now)) to \(age(old.updated, now: now))"
    }

    /// What deleting it loses ("" when nothing).
    static func warning(_ c: ArchivedChat) -> String {
        let h = c.holds
        if h.state == "checking" { return "Checking its branch" }
        var bits: [String] = []
        if h.unsaved { bits.append("Unsaved files") }
        if !h.unmerged.isEmpty { bits.append((bits.isEmpty ? "Commits" : "commits") + " not merged in " + h.unmerged.joined(separator: ", ")) }
        if bits.isEmpty, h.state != "clear" { bits.append(h.reason.isEmpty ? "Can't tell what it holds" : h.reason) }
        return bits.joined(separator: ", ")
    }

    static func about(_ c: ArchivedChat, project: String) -> String {
        var bits = [project]
        if c.agents > 0 { bits.append("with " + agents(c.agents)) }
        if !c.merged.isEmpty { bits.append(c.merged.count == 1 ? "merged in #\(c.merged[0])" : "merged in \(c.merged.count) requests") }
        if c.artifacts > 0 { bits.append(c.artifacts == 1 ? "made 1 artifact, which goes with it" : "made \(c.artifacts) artifacts, which go with it") }
        return bits.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    static func agents(_ n: Int) -> String { n == 1 ? "1 agent" : "\(n) agents" }
    static func count(_ n: Int) -> String { n == 1 ? "1 chat" : "\(n) chats" }

    /// "3 chats selected, with 4 agents"
    static func picked(_ list: [ArchivedChat], _ after: String = " selected") -> String {
        let n = list.reduce(0) { $0 + $1.agents }
        return count(list.count) + after + (n > 0 ? ", with \(agents(n))" : "")
    }

    static func confirmTitle(_ list: [ArchivedChat]) -> String {
        list.count == 1 ? "Delete this chat for good?" : "Delete \(list.count) chats for good?"
    }

    /// Everything that goes, whose work is lost, and which ones stay if they turn out to hold some.
    static func confirmText(_ list: [ArchivedChat]) -> String {
        guard let first = list.first else { return "" }
        let one = list.count == 1
        let what = one ? "“\(first.name)”" + (first.agents > 0 ? ", with \(agents(first.agents))" : "") : picked(list, "")
        let arts = list.reduce(0) { $0 + $1.artifacts }
        var out = [what + (arts == 0 ? "" : arts == 1 ? " and 1 artifact" : " and \(arts) artifacts")
            + ": transcripts, branches and files go too. Merged work, pull requests and project memory stay."]
        let held = list.filter(\.holds.mayHold), checking = list.filter { $0.holds.state == "checking" }.count
        if !held.isEmpty {
            out.append(one ? "\(warning(first)). What isn't saved or merged is lost."
                       : "\(held.count) of them may hold work that's nowhere else. It's lost.")
        }
        if checking > 0 {
            out.append(one ? "Its branch is still being checked. If it holds work, the chat stays."
                       : checking == 1 ? "1 of them is still being checked. If it holds work, it stays."
                       : "\(checking) of them are still being checked. Those that hold work stay.")
        }
        return out.joined(separator: "\n\n")
    }

    struct Request: Equatable { var project: String, ids: [String], discard: Bool }
    /// One request a project, and one more for its chats that may hold work: only those are sent
    /// with `discard_work`.
    static func requests(_ list: [ArchivedChat]) -> [Request] {
        var out: [Request] = []
        for c in list {
            if let i = out.firstIndex(where: { $0.project == c.projectID && $0.discard == c.holds.mayHold }) { out[i].ids.append(c.id) }
            else { out.append(Request(project: c.projectID, ids: [c.id], discard: c.holds.mayHold)) }
        }
        return out
    }

    /// Why a bulk delete left chats: the one's own reason, or how many for each `code` (a server
    /// without codes only ever kept what's in use).
    static func whyKept(_ skipped: [JSON]) -> String {
        if skipped.count == 1, !skipped[0]["reason"].string.isEmpty { return skipped[0]["reason"].string }
        var n = (unsaved: 0, unmerged: 0, unknown: 0, failed: 0, use: 0)
        for s in skipped {
            switch s["code"].string {
            case "unsaved": n.unsaved += 1
            case "unmerged": n.unmerged += 1
            case "unknown": n.unknown += 1
            case "changed", "gone", "failed": n.failed += 1
            default: n.use += 1
            }
        }
        return [(n.unsaved, "with unsaved work"), (n.unmerged, "with work that isn't merged"), (n.unknown, "whose work couldn't be checked"),
                (n.failed, "that changed meanwhile, or failed"), (n.use, "in use")]
            .filter { $0.0 > 0 }.map { "\($0.0) \($0.1)" }.joined(separator: ", ")
    }
}

/// A project's bulk deletes, from the click to the `archive_deleted` event: the event tells what
/// the answers kept too, whichever comes first.
struct BulkDeletes {
    private struct One {
        var asked = 0, running = 0  // not answered yet; answered, their event to come
        var kept: [JSON] = []
        var ended: [JSON] = []      // the events that beat their answers
    }
    private var by: [String: One] = [:]

    /// One toast for all the projects of a delete.
    struct Told {
        var deleted = 0, agents = 0, skipped: [JSON] = []
        var failed = false
        /// Something to say: not when all that came back were errors, which said so themselves.
        var anything: Bool { !failed || deleted > 0 || !skipped.isEmpty }
        var toast: String {
            let chats = deleted - agents
            var s = chats == 0 ? "No archived chats to delete" : chats == 1 ? "Deleting 1 archived chat" : "Deleting \(chats) archived chats"
            if agents > 0 { s += ", with " + ArchiveLogic.agents(agents) }
            if !skipped.isEmpty { s += " · \(skipped.count) kept: " + ArchiveLogic.whyKept(skipped) }
            return s
        }
    }

    /// Two lists of kept chats as one, a chat in both by what the later one says.
    private static func once(_ kept: [JSON], _ later: [JSON]) -> [JSON] {
        let ids = Set(later.map { $0["id"].string })
        return kept.filter { !ids.contains($0["id"].string) } + later
    }

    private mutating func forget(_ project: String) {
        if let o = by[project], o.asked == 0, o.running == 0 { by[project] = nil }
    }

    /// Before its request goes out: an event may come before the answer.
    mutating func ask(_ project: String) { by[project, default: One()].asked += 1 }

    mutating func failed(_ project: String, _ told: inout Told) {
        by[project]?.asked -= 1
        forget(project)
        told.failed = true
    }

    mutating func answered(_ project: String, ids: [String], _ r: JSON, _ told: inout Told) {
        var o = by[project] ?? One()
        o.asked = max(0, o.asked - 1)
        let ended = o.ended.isEmpty ? JSON.null : o.ended.removeFirst()
        let planned = r["deleted"].strings, count = r["deleted"].array.isEmpty ? r["deleted"].int : planned.count
        let skipped = r["skipped"].array + ended["skipped"].array
        o.kept = Self.once(o.kept, skipped)
        if !ended.exists && count > 0 { o.running += 1 }
        by[project] = o
        forget(project)
        let gone = ended["deleted"].intOrNil ?? count
        let agents = planned.filter { !ids.contains($0) }.count  // (the answer lists a chat's agents too)
        told.deleted += gone
        told.agents += min(agents, max(0, gone - 1))
        told.skipped += skipped
    }

    /// `archive_deleted`: what to say, or nil (nothing was kept, or its answer will say it).
    mutating func event(_ project: String, _ p: JSON) -> String? {
        var left = p["skipped"].array
        if var o = by[project] {
            if o.running == 0 { o.ended.append(p.exists ? p : [:]); by[project] = o; return nil }
            o.running -= 1
            o.kept = Self.once(o.kept, left)
            if !left.isEmpty { left = o.kept }  // (its toast takes the answer's place)
            by[project] = o
            forget(project)
        }
        if left.isEmpty { return nil }
        return left.count == 1 ? "An archived chat wasn't deleted: " + ArchiveLogic.whyKept(left)
            : "\(left.count) archived chats weren't deleted: " + ArchiveLogic.whyKept(left)
    }

    /// One kept, then taken by the next delete.
    mutating func gone(_ id: String) {
        for k in by.keys { by[k]!.kept.removeAll { $0["id"].string == id } }
    }
}

/// Settings → Archived chats: the list, what's picked in it, and its bulk deletes, which go on
/// (and tell how they ended) after the page is closed.
@MainActor @Observable final class ArchiveModel {
    /// The page's project ("": every one). Set it with `AppStore.openArchived` to open the page for one.
    var project = ""
    private(set) var chats: [ArchivedChat] = []
    /// It was read, or couldn't be.
    private(set) var loaded = false
    /// A list came at least once.
    private(set) var got = false
    var readErr = ""
    var picked: Set<String> = []
    /// The server's clock when the list came (ms).
    private(set) var now = Int64(Date().timeIntervalSince1970 * 1000)
    @ObservationIgnored private var reading = false
    @ObservationIgnored private var stale = false  // it changed while it was being read
    @ObservationIgnored private var news: [String: ArchivedChat.Holds] = [:]  // told while the list was being read: its answer can be older
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var deletes = BulkDeletes()

    typealias Ask = (_ method: String, _ path: String, _ body: JSON?) async throws -> JSON

    /// Another server's.
    func reset() {
        generation += 1
        chats = []; loaded = false; got = false; readErr = ""; picked = []; project = ""
        reading = false; stale = false; news = [:]; deletes = BulkDeletes()
    }

    func event(_ e: StreamEvent, store: AppStore) {
        switch e.type {
        case "archived_holds":
            var by: [String: ArchivedChat.Holds] = [:]
            for i in e.payload["items"].array { by[i["id"].string] = ArchivedChat.Holds(i["holds"]) }
            if reading { news.merge(by) { $1 } }
            tell(by)
        case "archive_deleted":
            if let say = deletes.event(e.projectID, e.payload) { store.toast(say) }
        case "thread_deleted":
            deletes.gone(e.payload["id"].string)
        default: break
        }
    }

    private func tell(_ by: [String: ArchivedChat.Holds]) {
        guard !by.isEmpty else { return }
        chats = chats.map { c in var x = c; if let h = by[c.id] { x.holds = h }; return x }
    }

    /// `own`: an older server's (no GET /archived): the app's own chats.
    func read(supported: Bool, own: [ChatThread], ask: Ask) async {
        if !supported {
            chats = ArchiveLogic.own(own); now = Int64(Date().timeIntervalSince1970 * 1000)
            loaded = true; got = true
            prune()
            return
        }
        if reading { stale = true; return }
        reading = true
        let mine = generation
        repeat {
            stale = false; news = [:]
            do {
                let r = try await ask("GET", "/archived", nil)
                guard mine == generation else { return }
                readErr = ""; got = true
                chats = r["chats"].array.map(ArchivedChat.init)
                now = r["now"].int64 > 0 ? r["now"].int64 : Int64(Date().timeIntervalSince1970 * 1000)
                tell(news)
            } catch {
                guard mine == generation else { return }
                if !(error is CancellationError) { readErr = error.localizedDescription }
            }
            loaded = true
            prune()
        } while stale
        reading = false
    }

    private func prune() { picked.formIntersection(chats.map(\.id)) }

    func pick(_ ids: [String], _ on: Bool) { if on { picked.formUnion(ids) } else { picked.subtract(ids) } }

    /// Deletes them for good, whatever `holds` says they lose: the user confirmed it. `say`: a toast (and whether it's an error).
    func delete(_ list: [ArchivedChat], ask: Ask, say: (String, Bool) -> Void) async {
        let reqs = ArchiveLogic.requests(list), mine = generation
        guard !reqs.isEmpty else { return }
        pick(list.map(\.id), false)
        for r in reqs { deletes.ask(r.project) }  // (all before the first is sent)
        var told = BulkDeletes.Told()
        for r in reqs {
            var body: [String: JSON] = ["ids": .array(r.ids.map { .string($0) })]
            if r.discard { body["discard_work"] = true }
            do {
                let j = try await ask("POST", "/projects/\(r.project)/archive/delete", .object(body))
                guard mine == generation else { return }
                deletes.answered(r.project, ids: r.ids, j, &told)
            } catch {
                guard mine == generation else { return }
                deletes.failed(r.project, &told)
                if (error as? ConfirmRefused)?.reason != ConfirmRefused.cancelled.reason { say(error.localizedDescription, true) }
            }
        }
        if told.anything { say(told.toast, false) }
    }
}

@MainActor extension AppStore {
    /// Settings → Archived chats, for one project ("": every one).
    func openArchived(_ projectID: String = "") {
        archive.project = projectID
        settingsPane = "archived"
        SettingsOpener.open()
    }
}
