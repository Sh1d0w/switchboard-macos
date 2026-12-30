import Foundation
import Observation

/// A comment box being written on a file's lines (one per file).
struct ReviewComposer: Hashable {
    var repo: String
    var path: String
    var commit: String
    var anchor: DiffAnchor
    var text: String = ""
    var push = false
    var pr = false

    var input: JSON {
        ["repo": .string(repo), "path": .string(path), "side": .string(anchor.side),
         "line_start": .num(anchor.lineStart), "line_end": .num(anchor.lineEnd), "commit": .string(commit),
         "snippet": .string(DiffParse.cutSnippet(anchor.snippet)), "body": .string(text)]
    }
}

/// The dock's state that outlives a panel: each chat's changes and review, read one request at a
/// time per chat (client contract, "The chat dock": "When it's read").
@MainActor @Observable
final class DockStore {
    static let shared = DockStore()

    struct Changes {
        var repos: [JSON] = []
        var error = ""
        var readAt: Date? = nil
        var known = false
        var loading = false
        var generation = 0
        var sentAt: Date? = nil
        var again = false
    }

    private(set) var changes: [String: Changes] = [:]
    private var order: [String] = []
    var comments: [String: [JSON]] = [:]
    /// Per chat, the newest review read asked for: an older answer landing later is dropped.
    @ObservationIgnored private var reviewSeq: [String: Int] = [:]
    var composers: [String: ReviewComposer] = [:]  // "thread|repo|path"
    /// The diff shown holds something Esc clears first (a comment box, the line cursor, a selection):
    /// Esc goes there, not to the panel's Close.
    var diffHoldsEsc = false
    /// Each Esc the Changes sheet took while the diff held it: the diff takes one step back.
    var diffEsc = 0
    /// Comment boxes whose Cancel was pressed once with text in them ("Discard?").
    var armedDiscard: Set<String> = []
    var overall: [String: String] = [:]
    /// Per chat: a permission ticked in one chat's review never goes with another's.
    var reviewPush: [String: Bool] = [:]
    var reviewPR: [String: Bool] = [:]
    /// The line a comment's link leads to, until the diff that has it takes it.
    var reveal: DiffReveal? = nil
    /// What is typed under a request's Comments ("project/repo#12").
    var pullDrafts: [String: String] = [:]
    /// The repository whose request (or branch) the Pull requests view opens at: a comment's link.
    var openRepo = ""

    /// A comment's file:line in the chat: the repository's request (or the branch) on that line.
    func openLine(_ store: AppStore, _ c: JSON) {
        guard store.chat?.thread?.isCoordinator == false, !c["repo"].string.isEmpty else { return }
        reveal = DiffReveal(path: c["path"].string, side: c["side"].string == "old" ? "old" : "new", line: c["line_end"].int)
        openRepo = c["repo"].string
        store.dock = .pulls
    }

    // MARK: Events

    /// Stored events at or below this id are history (read when a chat opened), not news.
    @ObservationIgnored var floor: Int64 = 0
    @ObservationIgnored private var recent: [Int64] = []
    /// While a memory file or a skill is being edited, the panel holds ("Save or cancel the edit first.").
    var editHolds: DockPanel? = nil
    static let types: Set<String> = ["memory_write", "skill_saved", "skill_deleted", "review_changed", "review_reply", "user_message"]

    /// Passes a stream event the panels care about on as `.dockEvent`, once per stored id
    /// (transient ones, id 0, always). Called by the app's event handler (AppStore.handle) and,
    /// for the open chat, by the inspector.
    func event(_ e: StreamEvent) {
        guard Self.types.contains(e.type) else { return }
        if e.id > 0 {
            if e.id <= floor || recent.contains(e.id) { return }
            recent.append(e.id)
            if recent.count > 200 { recent.removeFirst(recent.count - 200) }
        }
        NotificationCenter.default.post(name: .dockEvent, object: DockEventBox(e))
    }

    // MARK: Changes

    func state(_ tid: String) -> Changes { changes[tid] ?? Changes() }

    /// Reads the chat's changes unless a read is on its way (then once more after it).
    func fetchChanges(_ store: AppStore, _ tid: String) {
        guard let c = store.client, !tid.isEmpty else { return }
        var s = state(tid)
        if s.loading, let at = s.sentAt, Date().timeIntervalSince(at) < 65 { s.again = true; changes[tid] = s; return }
        s.generation += 1
        let gen = s.generation
        s.loading = true; s.sentAt = Date(); s.again = false
        changes[tid] = s
        touch(tid)
        Task {
            var next = self.state(tid)
            do {
                let j = try await c.call("GET", "/threads/\(tid)/changes", timeout: 65)
                guard self.state(tid).generation == gen else { return }
                next = self.state(tid)
                next.repos = j.array; next.error = ""; next.readAt = Date(); next.known = true
            } catch {
                guard self.state(tid).generation == gen else { return }
                next = self.state(tid)
                next.error = error.localizedDescription; next.known = true
            }
            next.loading = false
            let again = next.again
            next.again = false
            self.changes[tid] = next
            if again { self.fetchChanges(store, tid) }
        }
    }

    /// Reads again when nothing is known, the last read failed, or the answer is older than `age`.
    func ensureChanges(_ store: AppStore, _ tid: String, age: TimeInterval = 15) {
        let s = state(tid)
        if s.loading { return }
        if !s.known || !s.error.isEmpty || (s.readAt.map { Date().timeIntervalSince($0) > age } ?? true) {
            fetchChanges(store, tid)
        }
    }

    private func touch(_ tid: String) {
        order.removeAll { $0 == tid }; order.append(tid)
        while order.count > 24 {
            let old = order.removeFirst()
            if old == AppStore.shared.openThreadID { order.append(old); break }
            changes[old] = nil; comments[old] = nil
        }
    }

    // MARK: Review

    func loadReview(_ store: AppStore, _ tid: String) async {
        guard let c = store.client, !tid.isEmpty else { return }
        let seq = (reviewSeq[tid] ?? 0) + 1
        reviewSeq[tid] = seq
        if let j = try? await c.get("/threads/\(tid)/review"), reviewSeq[tid] == seq {
            comments[tid] = j["comments"].array
        }
    }

    func drafts(_ tid: String) -> [JSON] { (comments[tid] ?? []).filter { $0["state"].string == "draft" } }

    /// Calls a review route; toasts the server's error; reloads the comments either way.
    @discardableResult
    func reviewCall(_ store: AppStore, _ tid: String, _ method: String, _ path: String, body: JSON? = nil) async -> JSON? {
        guard let c = store.client else { return nil }
        defer { Task { await self.loadReview(store, tid) } }
        do {
            return try await c.call(method, "/threads/\(tid)/review" + path, body: body)
        } catch {
            store.toast(error.localizedDescription, error: true)
            return nil
        }
    }

    func composerKey(_ tid: String, _ repo: String, _ path: String) -> String { "\(tid)|\(repo)|\(path)" }

    /// What the user wrote and hasn't added: open boxes with text, as "file:line".
    func unfinished(_ tid: String) -> [String] {
        composers.filter { $0.key.hasPrefix(tid + "|") && !$0.value.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .map { "\(($0.value.path as NSString).lastPathComponent):\($0.value.anchor.lineEnd)" }
            .sorted()
    }

    func addDraft(_ store: AppStore, _ tid: String, _ key: String) async {
        guard let box = composers[key] else { return }
        if await reviewCall(store, tid, "POST", "/comments", body: box.input) != nil { composers[key] = nil }
    }

    func sendNow(_ store: AppStore, _ tid: String, _ key: String) async {
        guard let box = composers[key] else { return }
        let body: JSON = ["body": "", "grant": ["push": .bool(box.push), "pr": .bool(box.pr)], "drafts": false, "comments": [box.input]]
        if await reviewCall(store, tid, "POST", "", body: body) != nil {
            composers[key] = nil
            store.toast("Comment sent to the agent")
        }
    }

    func sendReview(_ store: AppStore, _ tid: String) async {
        let n = drafts(tid).count
        let body: JSON = ["body": .string(overall[tid] ?? ""), "grant": ["push": .bool(reviewPush[tid] ?? false), "pr": .bool(reviewPR[tid] ?? false)],
                          "drafts": true, "comments": []]
        if await reviewCall(store, tid, "POST", "", body: body) != nil {
            overall[tid] = nil; reviewPush[tid] = nil; reviewPR[tid] = nil
            store.toast(n == 1 ? "Review sent: 1 comment" : "Review sent: \(n) comments")
        }
    }

    func discardDrafts(_ store: AppStore, _ tid: String) async {
        if await reviewCall(store, tid, "DELETE", "/comments") != nil { overall[tid] = nil }
    }
}
