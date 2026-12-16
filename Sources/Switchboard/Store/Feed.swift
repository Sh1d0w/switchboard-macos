import Foundation
import Observation

/// One item of the Dashboard's feed (CHAT-021): what an agent or automation posted for the user.
struct FeedItem: Identifiable, Hashable, Sendable {
    var id: String
    var projectID: String
    var threadID: String
    var source: String
    var from: String
    var kind: String
    var severity: String
    var title: String
    var body: String
    var labels: [String]
    var due: Int64
    var artifact: String
    var url: String
    var read: Bool
    var pinned: Bool
    var dismissed: Bool
    var updated: Int64

    init(_ j: JSON) {
        id = j["id"].string; projectID = j["project_id"].string; threadID = j["thread_id"].string
        source = j["source"].string; from = j["from"].string; kind = j["kind"].string; severity = j["severity"].string
        title = j["title"].string; body = j["body"].string; labels = j["labels"].strings
        due = j["due"].int64; artifact = j["artifact"].string; url = j["url"].string
        read = j["read"].bool; pinned = j["pinned"].bool; dismissed = j["dismissed"].bool
        updated = j["updated"].int64
    }

    var fromOperator: Bool { from == "operator" }
}

/// The Dashboard's feed: one page for the scope (`""`, every project), its counts, and the
/// changes the stream's `feed` events bring. Asked only of a server whose /whoami says
/// `"feed": true`.
@MainActor @Observable
final class FeedModel {
    var items: [FeedItem] = []
    var next = ""
    var unread = 0
    var openAlerts = 0
    var loaded = false
    var error = ""
    var unreadOnly = false
    /// The scope the page was read for.
    private(set) var scope: String? = nil
    private var reading = 0

    struct Group: Identifiable {
        enum Kind { case looks, pinned, day }
        let kind: Kind
        let day: Date
        let items: [FeedItem]
        var id: String { kind == .day ? "d\(day.timeIntervalSince1970)" : "\(kind)" }
    }

    /// Needs a look (every unread alert), Pinned, then a day each, newest first; unread before
    /// read within a day.
    static func groups(_ items: [FeedItem], unreadOnly: Bool, calendar: Calendar = .current) -> [Group] {
        let all = items.filter { !unreadOnly || !$0.read }
        let byTime: (FeedItem, FeedItem) -> Bool = { $0.updated > $1.updated }
        let looks = all.filter { !$0.read && $0.kind == "alert" }.sorted(by: byTime)
        let lookIDs = Set(looks.map(\.id))
        let pinned = all.filter { !lookIDs.contains($0.id) && $0.pinned }.sorted(by: byTime)
        let pinIDs = Set(pinned.map(\.id))
        let rest = all.filter { !lookIDs.contains($0.id) && !pinIDs.contains($0.id) }
        var out: [Group] = []
        if !looks.isEmpty { out.append(Group(kind: .looks, day: .distantPast, items: looks)) }
        if !pinned.isEmpty { out.append(Group(kind: .pinned, day: .distantPast, items: pinned)) }
        let days = Dictionary(grouping: rest) { calendar.startOfDay(for: Date(timeIntervalSince1970: Double($0.updated) / 1000)) }
        for d in days.keys.sorted(by: >) {
            let its = days[d]!.sorted { a, b in a.read != b.read ? !a.read : a.updated > b.updated }
            out.append(Group(kind: .day, day: d, items: its))
        }
        return out
    }

    /// The scope's new items: the server's count when this page is the scope's, else the page's.
    func newCount(for scope: String) -> Int {
        self.scope == scope ? unread : items.filter { !$0.read }.count
    }

    func load(_ store: AppStore, scope: String) async {
        guard store.whoami["feed"].bool, let c = store.client else { return }
        reading += 1
        let mine = reading
        if self.scope != scope { items = []; next = ""; loaded = false }
        self.scope = scope
        do {
            let r = try await c.get("/feed", query: ["project": scope, "limit": "50"])
            guard mine == reading else { return }
            items = r["items"].array.map(FeedItem.init)
            next = r["next"].string
            unread = r["unread"].int; openAlerts = r["open_alerts"].int
            error = ""; loaded = true
        } catch {
            guard mine == reading else { return }
            self.error = error.localizedDescription; loaded = true
        }
    }

    func loadMore(_ store: AppStore) async {
        guard !next.isEmpty, let scope, let c = store.client else { return }
        let mine = reading
        if let r = try? await c.get("/feed", query: ["project": scope, "limit": "50", "before": next]), mine == reading {
            let have = Set(items.map(\.id))
            items += r["items"].array.map(FeedItem.init).filter { !have.contains($0.id) }
            next = r["next"].string
        }
    }

    func patch(_ store: AppStore, _ id: String, _ body: [String: JSON]) {
        guard let c = store.client else { return }
        Task {
            do {
                let r = try await c.call("PATCH", "/feed/\(id)", body: .object(body))
                apply(FeedItem(r))
            } catch {
                store.toast("Couldn't change the item: \(error.localizedDescription)", error: true)
            }
        }
    }

    func dismiss(_ store: AppStore, _ item: FeedItem) {
        patch(store, item.id, ["dismissed": true])
        store.toast("Dismissed “\(item.title)”", action: "Undo") { [weak self] in
            self?.patch(store, item.id, ["dismissed": false])
        }
    }

    func readAll(_ store: AppStore) {
        guard let c = store.client, let scope else { return }
        Task {
            do {
                _ = try await c.call("POST", "/feed/read-all", body: scope.isEmpty ? .object([:]) : ["project": .string(scope)])
                await load(store, scope: scope)
            } catch {
                store.toast("Couldn't mark them read: \(error.localizedDescription)", error: true)
            }
        }
    }

    /// An item as the server now has it: replaced in place, added when it's the page's scope,
    /// gone when dismissed. The counts follow.
    func apply(_ it: FeedItem) {
        guard let scope, scope.isEmpty || it.projectID == scope else { return }
        let old = items.firstIndex { $0.id == it.id }
        let wasUnread = old.map { !items[$0].read && !items[$0].dismissed } ?? false
        let wasAlert = old.map { !items[$0].read && items[$0].kind == "alert" } ?? false
        if it.dismissed {
            if let old { items.remove(at: old) }
        } else if let old {
            items[old] = it
        } else {
            items.insert(it, at: 0)
        }
        let nowUnread = !it.read && !it.dismissed
        unread = max(0, unread + (nowUnread ? 1 : 0) - (wasUnread ? 1 : 0))
        let nowAlert = nowUnread && it.kind == "alert"
        openAlerts = max(0, openAlerts + (nowAlert ? 1 : 0) - (wasAlert ? 1 : 0))
    }

    /// The stream's `feed` event: an item (patched in place), or read_all (the first page again).
    func event(_ p: JSON, store: AppStore) {
        if p["read_all"].bool {
            if let scope { Task { await load(store, scope: scope) } }
        } else if p["item"].exists {
            apply(FeedItem(p["item"]))
        }
    }

    /// For tests: a page for this scope, as if read.
    func setScopeForTests(_ s: String) { scope = s }

    /// A reminder's due time: "Due today · 17:00", "Due today · 09:00 · late", "2 h late".
    static func due(_ ms: Int64, now: Date, calendar: Calendar = .current) -> (text: String, late: Bool) {
        guard ms > 0 else { return ("", false) }
        let d = Date(timeIntervalSince1970: Double(ms) / 1000)
        let at = d.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits))
        let day = calendar.isDate(d, inSameDayAs: now) ? "today"
            : calendar.isDate(d, inSameDayAs: now.addingTimeInterval(86_400)) ? "tomorrow"
            : d.formatted(.dateTime.day().month(.abbreviated))
        let late = now.timeIntervalSince(d)
        if late > 0 {
            return late < 3600 ? ("Due \(day) · \(at) · late", true) : ("\(Int(late / 3600)) h late", true)
        }
        return ("Due \(day) · \(at)", false)
    }
}
