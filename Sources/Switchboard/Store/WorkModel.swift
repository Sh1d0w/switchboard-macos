import Foundation
import Observation

/// A piece of work (GET /projects/{id}/work): an agent the coordinator started, or a plain chat,
/// with everything under it. Also one row of a project's on the Dashboard (GET /work).
struct WorkCard: Identifiable, Equatable, Sendable {
    var raw: JSON
    var id: String
    var kind: String
    var group: String
    var title: String
    var asks: [InboxItem]
    var asksTotal: Int
    var updated: Int64

    init(_ j: JSON) {
        raw = j
        id = j["id"].string; kind = j["kind"].string; group = j["group"].string
        title = j["title"].string; updated = j["updated"].int64
        asks = j["asks"].array.map(InboxItem.init)
        asksTotal = max(j["asks_total"].int, asks.count)
    }

    /// The Dashboard's rows are told apart by kind and id (a pull request's id is "repo#12").
    var key: String { kind + ":" + id }
    var isNew: Bool { raw["new"].bool }
    var newKind: String { raw["new_kind"].string }
    var status: String { raw["status"].string }
    var outcome: String { raw["outcome"].string }
    var error: String { raw["error"].string }
    var steps: JSON { raw["steps"] }
    var pulls: [JSON] { raw["pulls"].array }
    var proof: [JSON] { raw["proof"].array }
    var artifacts: [JSON] { raw["artifacts"].array }
    var checkedBy: [JSON] { raw["checked_by"].array }
    var news: [JSON] { raw["news"].array }
    var report: String { raw["report"].string }
    var seen: Int64 { raw["seen"].int64 }
    var seenAt: Int64 { raw["seen_at"].int64 }
    var through: Int64 { raw["through"].int64 }
}

/// A project on the Dashboard: its top rows, those that need the user first.
struct WorkProject: Identifiable, Equatable, Sendable {
    var id: String
    var chat: String
    var counts: [String: Int]
    var rows: [WorkCard]
    var more: Int
    var updated: Int64
    var error: String

    init(id: String, chat: String = "", counts: [String: Int] = [:], rows: [WorkCard] = [], more: Int = 0, updated: Int64 = 0, error: String = "") {
        self.id = id; self.chat = chat; self.counts = counts; self.rows = rows; self.more = more; self.updated = updated; self.error = error
    }

    init(_ j: JSON) {
        self.init(id: j["project_id"].string, chat: j["chat"].string, counts: j["counts"].object.mapValues(\.int),
                  rows: j["rows"].array.map(WorkCard.init), more: j["more"].int, updated: j["updated"].int64, error: j["error"].string)
    }

    func has(_ group: String) -> Bool { (counts[group] ?? 0) > 0 }
}

/// The rules shared by the lists (the desktop's workall.cpp and WorkList.qml), apart from the views.
enum WorkLogic {
    static let groups: [(key: String, title: String)] = [("needs", "Needs you"), ("ready", "Ready to merge"), ("new", "New results"),
                                                         ("working", "Working"), ("earlier", "Earlier")]
    static let maxRows = 3, maxAsks = 2  // (as the server cuts them)

    /// As the server sorts: needing the user, being worked on, the latest activity.
    static func sort(_ list: [WorkProject]) -> [WorkProject] {
        list.sorted { a, b in
            for g in ["needs", "working"] where a.has(g) != b.has(g) { return a.has(g) }
            return a.updated != b.updated ? a.updated > b.updated : a.id < b.id
        }
    }

    static func sort(rows: [WorkCard]) -> [WorkCard] {
        rows.sorted { a, b in
            for g in ["needs", "working"] where (a.group == g) != (b.group == g) { return a.group == g }
            if a.updated != b.updated { return a.updated > b.updated }
            return a.kind != b.kind ? a.kind < b.kind : a.id < b.id
        }
    }

    /// One project's fresh answer among the ones held (a changed project is read alone).
    static func replace(_ project: WorkProject?, id: String, in list: [WorkProject]) -> [WorkProject] {
        sort(list.filter { $0.id != id } + [project].compactMap { $0 })
    }

    /// Takes off rows what was answered; a row that waited for nothing else goes on working (its
    /// next read says where it stands). Counts follow.
    static func drop(_ gone: (String) -> Bool, rows: [WorkCard], counts: [String: Int]) -> (rows: [WorkCard], counts: [String: Int]) {
        var out = rows, counts = counts
        for i in out.indices {
            let left = out[i].asks.filter { !gone($0.id) }
            let n = out[i].asks.count - left.count
            guard n > 0 else { continue }
            out[i].asks = left
            out[i].asksTotal = max(left.count, out[i].asksTotal - n)
            if out[i].asksTotal == 0, out[i].group == "needs", out[i].error.isEmpty {
                out[i].group = "working"
                if !counts.isEmpty {
                    counts["needs"] = max(0, (counts["needs"] ?? 0) - 1)
                    counts["working"] = (counts["working"] ?? 0) + 1
                }
            }
        }
        return (out, counts)
    }

    /// The first card there is, in the list's order (what shows beside the list by itself).
    static func first(_ cards: [WorkCard]) -> WorkCard? {
        for g in groups { if let c = cards.first(where: { $0.group == g.key }) { return c } }
        return nil
    }

    // MARK: Words

    /// A row's line under its title: the step it's on, else what came of it.
    static func line(_ c: WorkCard) -> String {
        if c.group == "working", !c.steps["now"].string.isEmpty { return c.steps["now"].string }
        if !c.outcome.isEmpty { return c.outcome }
        return c.group == "earlier" && c.status == "stopped" ? "Stopped" : ""
    }

    /// `plain`: the row alone (its question isn't under it), so it says what's asked.
    static func note(_ c: WorkCard, plain: Bool, askTitle: (InboxItem) -> String) -> String {
        if c.kind == "alert" { return "" }
        if plain, let a = c.asks.first { return askTitle(a) }
        if !c.error.isEmpty { return c.error }
        let l = line(c)
        if !l.isEmpty { return l }
        return c.kind == "automation" ? "Its last run failed" : c.kind == "pull" ? c.id.replacingOccurrences(of: "#", with: " #") : ""
    }

    /// The requests of a ready row that can be merged.
    static func ready(_ c: WorkCard) -> [JSON] {
        c.group == "ready" ? c.pulls.filter { $0["ready"].boolOrNil != false && $0["state"].string == "open" } : []
    }

    /// The one fact at a row's end: how far it is, how many requests wait, else its age.
    static func fact(_ c: WorkCard, now: Int64) -> String {
        if c.group == "working", c.steps["total"].int > 0 { return "\(c.steps["done"].int) of \(c.steps["total"].int)" }
        let n = ready(c).count
        if n > 1 { return "\(n) requests" }
        guard c.updated > 0 else { return "" }
        let a = Steps.ago(c.updated, now: now)
        return a.isEmpty ? "now" : a
    }

    static func newWord(_ kind: String) -> String {
        ["question": "New question", "approval": "New approval", "report": "New result", "checks_failing": "Checks failing", "check": "New check",
         "pull_ready": "Ready", "pull_merged": "Merged", "stopped": "Stopped", "proof": "New proof"][kind] ?? "New"
    }

    static func stageName(_ s: String) -> String { ["planner": "Planner", "tester": "Tester", "reviewer": "Reviewer"][s] ?? s }

    static func stageWord(_ state: String) -> String {
        ["passed": "passed", "failed": "failed", "running": "running", "blocked": "blocked", "missing": "not run yet", "waiting": "waiting",
         "stale": "needs another run", "unread": "passed, not read yet", "reported": "reported", "not_needed": "not needed", "skipped": "skipped"][state] ?? state
    }

    /// "Quiet since 09:40", "Nothing since yesterday", "Nothing since Tuesday".
    static func since(_ ms: Int64, now: Date, calendar: Calendar = .current) -> String {
        guard ms > 0 else { return "Nothing yet" }
        let d = Date(timeIntervalSince1970: Double(ms) / 1000)
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: d), to: calendar.startOfDay(for: now)).day ?? 0
        if days <= 0 { return "Quiet since " + d.formatted(date: .omitted, time: .shortened) }
        if days == 1 { return "Nothing since yesterday" }
        return "Nothing since " + (days < 7 ? d.formatted(.dateTime.weekday(.wide)) : d.formatted(.dateTime.day().month(.wide)))
    }

    /// A past moment: its time today, else its day too.
    static func moment(_ ms: Int64, now: Date, calendar: Calendar = .current) -> String {
        let d = Date(timeIntervalSince1970: Double(ms) / 1000)
        let t = d.formatted(date: .omitted, time: .shortened)
        return calendar.isDate(d, inSameDayAs: now) ? t : d.formatted(.dateTime.day().month(.abbreviated)) + " " + t
    }

    // MARK: Needs you

    /// A machine's Docker, Android or browser notice shows with its machine, not in Needs you or
    /// the counts. A refused token rotation is the Owner's to settle, so it does.
    static func machineNotice(_ i: InboxItem) -> Bool { i.kind == "resource" && i.body["cause"].string != "token" }

    /// What waits on the server itself, not in a project: a tool's sign-in (one a tool, however
    /// many projects use it) and a refused token rotation.
    static func serverItems(_ inbox: [InboxItem]) -> [InboxItem] {
        var seen: Set<String> = []
        return inbox.filter { i in
            if i.kind != "mcp_auth" { return i.kind == "resource" && !machineNotice(i) }
            let id = i.body["server_id"].string
            return seen.insert(id.isEmpty ? i.id : id).inserted
        }
    }

    /// Everything Needs you lists: the projects' items and the server's.
    static func needsItems(_ inbox: [InboxItem]) -> [InboxItem] {
        let server = Set(serverItems(inbox).map(\.id))
        return inbox.filter { ($0.kind != "mcp_auth" && $0.kind != "resource") || server.contains($0.id) }
    }
}

/// The project page's two tabs.
enum ProjectTab: String { case work, chat }

/// What the agents did: the open coordinator's cards (the Work tab and the column beside the
/// chat) and every project's rows (the Dashboard). Kept by the `work` events, one read at a time.
@MainActor @Observable final class WorkModel {
    @ObservationIgnored weak var store: AppStore?

    // MARK: One coordinator's work
    private(set) var chat = ""
    private(set) var cards: [WorkCard] = []
    private(set) var counts: [String: Int] = [:]
    private(set) var loaded = false
    private(set) var error = ""

    // MARK: Every project's
    private(set) var projects: [WorkProject] = []
    private(set) var allLoaded = false
    private(set) var allError = ""

    /// How often a project's work moved (an open piece reads its own project again).
    private(set) var moves: [String: Int] = [:]
    func moveCount(_ project: String) -> Int { (moves[project] ?? 0) + (moves[""] ?? 0) }

    /// How long after an event it's read, in ms: -1 while nothing shows it.
    @ObservationIgnored var readAfter = -1
    @ObservationIgnored private(set) var allReadAfter = -1

    /// The Work tab's open card, kept while another page shows.
    let page = WorkPageState()

    @ObservationIgnored private var gen = 0
    @ObservationIgnored private var loading = false
    @ObservationIgnored private var again = false
    @ObservationIgnored private var soon: Task<Void, Never>?
    @ObservationIgnored private var allLoading = false
    @ObservationIgnored private var allWhole = false
    @ObservationIgnored private var allStale: Set<String> = []
    @ObservationIgnored private var allSoon: Task<Void, Never>?
    @ObservationIgnored private var allDue = Date.distantPast
    @ObservationIgnored private var retry = 5000
    @ObservationIgnored private var pullsOf: [String: [JSON]] = [:]  // (a server without GET /work)

    var supported: Bool { store?.whoami["work"].bool ?? false }
    var allSupported: Bool { store?.whoami["work_all"].bool ?? false }

    func reset() {
        gen += 1
        soon?.cancel(); soon = nil; allSoon?.cancel(); allSoon = nil
        chat = ""; cards = []; counts = [:]; loaded = false; error = ""; loading = false; again = false
        projects = []; allLoaded = false; allError = ""; allLoading = false; allWhole = false; allStale = []; retry = 5000
        moves = [:]; pullsOf = [:]
        page.reset()
    }

    // MARK: Events

    /// Something in a project's work changed ("" when it isn't known where).
    func moved(_ project: String, store: AppStore) {
        moves[project, default: 0] += 1
        if project.isEmpty || project == store.currentProjectID { readSoon() }
        guard allReadAfter >= 0 else { return }
        if project.isEmpty { allWhole = true } else { allStale.insert(project) }
        readAllSoon()
    }

    /// What the rows are also made of: the inbox and approvals, and (an older server's rows are
    /// put together here) the chats, the automations, the requests and the feed.
    func streamEvent(_ e: StreamEvent, store: AppStore) {
        switch e.type {
        case "inbox_resolved": moved("", store: store)
        case "auth_confirmation", "mcp_auth", "resource_notice":
            if allReadAfter >= 0 { allWhole = true; readAllSoon() }
        case "pulls" where !allSupported: 
            if allReadAfter >= 0 { allStale.insert(e.projectID); readAllSoon() }
        default:
            if !allSupported { readAllSoon() }
        }
    }

    /// An answer the server took: off every row now, not when they're next read.
    func settle(_ inboxID: String) {
        (cards, counts) = WorkLogic.drop({ $0 == inboxID }, rows: cards, counts: counts)
        for i in projects.indices {
            (projects[i].rows, projects[i].counts) = WorkLogic.drop({ $0 == inboxID }, rows: projects[i].rows, counts: projects[i].counts)
        }
    }

    // MARK: One coordinator

    /// The coordinator whose cards show: the open one; while one of its agents' chats is open,
    /// the last one open in the project (its cards stay for the way back).
    private func coordinator() -> String {
        guard let s = store, let pid = s.currentProjectID else { return "" }
        if let t = s.threads[s.openThreadID ?? ""], t.projectID == pid, t.isCoordinator, t.parentID.isEmpty { return t.id }
        if let t = s.threads[chat], t.projectID == pid { return chat }
        return s.mainChat(of: pid)?.id ?? ""
    }

    func readSoon() {
        guard readAfter >= 0, soon == nil else { return }
        soon = Task { [weak self, readAfter] in
            try? await Task.sleep(for: .milliseconds(readAfter))
            guard !Task.isCancelled else { return }
            self?.soon = nil
            await self?.load()
        }
    }

    func load() async {
        soon?.cancel(); soon = nil
        guard let s = store, let c = s.client else { return }
        let want = coordinator()
        if want != chat {
            chat = want; cards = []; counts = [:]; loaded = false; error = ""
        }
        guard supported, !chat.isEmpty, let pid = s.currentProjectID else { return }
        if loading { again = true; return }
        loading = true
        let of = chat, mine = gen, sentAt = s.changes
        do {
            let j = try await c.get("/projects/\(pid)/work", query: ["chat": of])
            guard mine == gen else { return }
            if of == chat {
                let d = WorkLogic.drop({ s.settledSince($0, sentAt) }, rows: j["cards"].array.map(WorkCard.init), counts: j["counts"].object.mapValues(\.int))
                if d.rows != cards { cards = d.rows }
                counts = d.counts; loaded = true; error = ""
            }
        } catch {
            guard mine == gen else { return }
            if of == chat { self.error = error.localizedDescription }  // (what was read before stays on screen)
        }
        loading = false
        s.workRead()
        if again || of != chat { again = false; await load() }
    }

    /// Marks cards seen up to what the client had (`through`): news after it stays new.
    func markSeen(_ list: [WorkCard]) {
        guard !list.isEmpty, !chat.isEmpty, let s = store, let pid = s.currentProjectID else { return }
        let of = chat
        Task {
            do { try await Self.postSeen(s, project: pid, chat: of, cards: list) } catch { s.toast(error.localizedDescription, error: true) }
            await load()
        }
    }

    static func postSeen(_ s: AppStore, project: String, chat: String, cards: [WorkCard]) async throws {
        let list: [JSON] = cards.map { ["id": .string($0.id), "through": .num64($0.through)] }
        try await s.api().call("POST", "/projects/\(project)/work/seen", body: ["chat": .string(chat), "cards": .array(list)])
    }

    func markAllSeen() { markSeen(cards.filter(\.isNew)) }

    // MARK: Every project

    /// The Dashboard shows (read this long after an event), or doesn't (-1).
    func showAll(after ms: Int) {
        let shown = allReadAfter < 0 && ms >= 0
        allReadAfter = ms
        if shown { allWhole = true; Task { await readAll() } } else if ms < 0 { allSoon?.cancel(); allSoon = nil }
    }

    func loadAll() async { allWhole = true; await readAll() }

    private func readAllSoon() {
        guard allReadAfter >= 0 else { return }
        scheduleAll(allReadAfter)
    }

    /// (a retry can be further off: the sooner of the two)
    private func scheduleAll(_ ms: Int) {
        let due = Date().addingTimeInterval(Double(ms) / 1000)
        if allSoon != nil, allDue <= due { return }
        allSoon?.cancel()
        allDue = due
        allSoon = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(ms))
            guard !Task.isCancelled else { return }
            self?.allSoon = nil
            await self?.readAll()
        }
    }

    /// One read at a time: two answers landing out of order would bring back what was answered.
    private func readAll() async {
        allSoon?.cancel(); allSoon = nil
        guard let s = store, let c = s.client, s.connected, s.whoami.exists else { return }  // (connecting reads it)
        guard allSupported else {
            let all = allWhole, stale = allStale
            allWhole = false; allStale = []
            composeAll()
            await loadPulls(stale, all: all)
            return
        }
        if allLoading { return }
        let whole = allWhole || allStale.count != 1 || !allLoaded
        let project = whole ? "" : allStale.first!
        allWhole = false; allStale = []
        allLoading = true
        let mine = gen, sentAt = s.changes
        do {
            let j = try await c.get("/work", query: whole ? [:] : ["project": project])
            guard mine == gen else { return }
            retry = 5000
            let list = j["projects"].array.map(WorkProject.init).map { p -> WorkProject in
                var p = p
                (p.rows, p.counts) = WorkLogic.drop({ s.settledSince($0, sentAt) }, rows: p.rows, counts: p.counts)
                return p
            }
            projects = whole ? WorkLogic.sort(list) : WorkLogic.replace(list.first { $0.id == project }, id: project, in: projects)
            allLoaded = true; allError = ""
            s.serverClock(j["now"].int64)
        } catch {
            guard mine == gen else { return }
            allError = error.localizedDescription  // (what was read before stays on screen)
            allWhole = true                        // (which project changed is lost)
            if allReadAfter >= 0 { scheduleAll(retry); retry = min(retry * 2, 60000) }
            allLoading = false
            return
        }
        allLoading = false
        if allWhole || !allStale.isEmpty { await readAll() }
    }

    // MARK: A server without GET /work

    private func loadPulls(_ moved: Set<String>, all: Bool) async {
        guard let s = store, let c = s.client else { return }
        let mine = gen
        let want = s.projects.map(\.id).filter { all || moved.contains($0) || pullsOf[$0] == nil }
        guard !want.isEmpty else { return }
        for id in want where pullsOf[id] == nil { pullsOf[id] = [] }
        await withTaskGroup(of: (String, [JSON]?).self) { g in
            for id in want { g.addTask { @MainActor in (id, try? await c.get("/projects/\(id)/pulls").array) } }
            for await (id, list) in g { if mine == gen, let list { pullsOf[id] = list } }
        }
        if mine == gen { composeAll() }
    }

    private func composeAll() {
        guard let s = store, allReadAfter >= 0, !allSupported, s.everLoaded else { return }
        let next = Self.compose(s, pulls: pullsOf)
        if next != projects { projects = next }
        allLoaded = true; allError = ""
    }

    /// The same shape from what the app holds: the chats, the inbox, the requests, the automations
    /// and the feed's urgent alerts.
    static func compose(_ s: AppStore, pulls: [String: [JSON]]) -> [WorkProject] {
        // the coordinator's agent a chat is under, else its top chat
        func piece(_ id: String) -> String {
            var id = id
            for _ in 0..<64 {
                guard let t = s.threads[id], let up = s.threads[t.parentID] else { return id }
                if up.kind == "orchestrator" && up.parentID.isEmpty { return id }
                id = up.id
            }
            return id
        }
        var asks: [String: [InboxItem]] = [:], busy: Set<String> = [], updated: [String: Int64] = [:], pieces: [String: [ChatThread]] = [:]
        for i in s.inbox where i.kind != "mcp_auth" && i.kind != "resource" && !i.threadID.isEmpty { asks[piece(i.threadID), default: []].append(i) }
        for t in s.threads.values {
            let p = piece(t.id)
            if p == t.id { pieces[t.projectID, default: []].append(t) }
            if [.working, .starting, .queued].contains(s.stateOf(t)) { busy.insert(p) }
            updated[p] = max(updated[p] ?? 0, t.updated)
        }
        func row(_ kind: String, _ id: String, _ group: String, _ title: String, _ at: Int64, asks: [InboxItem] = [], _ more: [String: JSON] = [:]) -> WorkCard {
            var o: [String: JSON] = ["kind": .string(kind), "id": .string(id), "group": .string(group), "title": .string(title), "updated": .num64(at),
                                     "new": false, "asks_total": .num(asks.count)]
            o.merge(more) { $1 }
            var c = WorkCard(.object(o))
            c.asks = Array(asks.prefix(WorkLogic.maxAsks)); c.asksTotal = asks.count
            return c
        }
        var out: [WorkProject] = []
        for p in s.projects {
            let main = s.mainChat(of: p.id)
            var latest = main?.updated ?? 0
            var rows: [WorkCard] = []
            for t in pieces[p.id] ?? [] {
                let mine = asks[t.id] ?? []
                latest = max(latest, updated[t.id] ?? 0)
                let coordinator = t.parentID.isEmpty && t.kind == "orchestrator"
                let failed = t.status == "error" && !t.waitsForModel && !t.archived
                if mine.isEmpty && (coordinator || (!failed && !busy.contains(t.id))) { continue }
                var more: [String: JSON] = ["role": .string(t.role), "status": .string(t.status)]
                if failed { more["error"] = "Stopped with an error" }
                let todos = s.todos[t.id] ?? []
                if !todos.isEmpty {
                    more["steps"] = ["done": .num(todos.filter(\.isDone).count), "total": .num(todos.count),
                                     "now": .string(todos.first { $0.status == "in_progress" }?.content ?? "")]
                }
                rows.append(row(coordinator ? "coordinator" : t.parentID.isEmpty ? "chat" : "agent", t.id, !mine.isEmpty || failed ? "needs" : "working",
                                t.title.isEmpty ? t.role : t.title, updated[t.id] ?? t.updated, asks: mine, more))
            }
            for pr in pulls[p.id] ?? [] {
                guard pr["state"].string == "open", !pr["draft"].bool, !pr["conflict"].bool, !pr["changes_requested"].bool,
                      ["passing", "none"].contains(pr["checks"].string) else { continue }
                rows.append(row("pull", "\(pr["repo"].string)#\(pr["number"].int)", "ready", pr["title"].string, pr["updated"].int64, ["pulls": [pr]]))
            }
            for a in s.automations where a.projectID == p.id && a.enabled && a.raw["failing"].bool {
                let last = a.raw["last"]
                rows.append(row("automation", a.id, "needs", a.name, max(last["ended"].int64, last["started"].int64), ["error": last["error"]]))
            }
            for f in s.feed.items where f.projectID == p.id && f.kind == "alert" && f.severity == "urgent" && !f.read {
                rows.append(row("alert", f.id, "needs", f.title, f.updated))
            }
            rows = WorkLogic.sort(rows: rows)
            var counts = ["needs": 0, "ready": 0, "new": 0, "working": 0]
            for r in rows { counts[r.group, default: 0] += 1; latest = max(latest, r.updated) }
            out.append(WorkProject(id: p.id, chat: main?.id ?? "", counts: counts, rows: Array(rows.prefix(WorkLogic.maxRows)),
                                   more: max(0, rows.count - WorkLogic.maxRows), updated: latest))
        }
        return WorkLogic.sort(out)
    }
}

/// The Work tab's open card: one the user opened is marked seen, one that only shows because the
/// page did isn't. Its "new since" stays as it was when it opened.
@MainActor @Observable final class WorkPageState {
    private(set) var openID = ""
    /// Opened by the user, not just shown beside the list.
    private(set) var picked = false
    private(set) var since: Int64 = 0
    private(set) var sinceAt: Int64 = 0
    /// The group it was in when opened: it stays there until another opens.
    private(set) var heldGroup = ""
    /// What was open when the page was left: open again on the way back.
    @ObservationIgnored var kept = ""

    func reset() { openID = ""; picked = false; since = 0; sinceAt = 0; heldGroup = ""; kept = "" }

    func card(_ cards: [WorkCard]) -> WorkCard? { cards.first { $0.id == openID } }

    private func show(_ c: WorkCard) {
        since = c.seen; sinceAt = c.seenAt; openID = c.id; heldGroup = c.group
    }

    /// Opens a card; answers those to mark seen (the one left, for what came while it was on
    /// screen, and this one).
    func open(_ id: String, _ cards: [WorkCard]) -> [WorkCard] {
        guard let c = cards.first(where: { $0.id == id }) else { return [] }
        var seen: [WorkCard] = []
        if id != openID || !picked { seen = leave(cards) }
        show(c)
        picked = true
        if c.through > c.seen { seen.append(c) }
        return seen
    }

    func leave(_ cards: [WorkCard]) -> [WorkCard] {
        defer { picked = false }
        guard picked, let c = card(cards), c.through > c.seen else { return [] }
        return [c]
    }

    /// The page went away: what was open is kept for the way back.
    func hide(_ cards: [WorkCard]) -> [WorkCard] {
        kept = picked ? openID : ""
        let seen = leave(cards)
        openID = ""; heldGroup = ""
        return seen
    }

    /// Something shows beside the list: the first card, until the user picks.
    func settle(_ cards: [WorkCard]) {
        if card(cards) != nil { return }
        picked = false
        if let f = WorkLogic.first(cards) { show(f) } else { openID = ""; heldGroup = "" }
    }

    func group(of c: WorkCard) -> String { c.group == "earlier" && c.id == openID && !heldGroup.isEmpty ? heldGroup : c.group }
}
