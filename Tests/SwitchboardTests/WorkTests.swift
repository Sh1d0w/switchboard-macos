import Foundation
import Testing
@testable import Switchboard

private func card(_ id: String, _ group: String, updated: Int64 = 0, _ more: [String: JSON] = [:]) -> WorkCard {
    var o: [String: JSON] = ["id": .string(id), "kind": "agent", "group": .string(group), "title": .string(id), "updated": .num64(updated)]
    o.merge(more) { $1 }
    return WorkCard(.object(o))
}

private func ask(_ id: String, kind: String = "question") -> JSON { ["id": .string(id), "kind": .string(kind), "body": "Which one?"] }

@MainActor @Suite struct WorkLogicTests {
    @Test func projectsNeedingTheUserComeFirst() {
        let list = [WorkProject(id: "quiet", updated: 9), WorkProject(id: "busy", counts: ["working": 1], updated: 5),
                    WorkProject(id: "asks", counts: ["needs": 1], updated: 1), WorkProject(id: "a", updated: 9)]
        #expect(WorkLogic.sort(list).map(\.id) == ["asks", "busy", "a", "quiet"])
        // one project read alone takes its place; gone from the answer, it goes
        let next = WorkLogic.replace(WorkProject(id: "quiet", counts: ["needs": 1], updated: 10), id: "quiet", in: list)
        #expect(next.map(\.id) == ["quiet", "asks", "busy", "a"])
        #expect(WorkLogic.replace(nil, id: "busy", in: list).map(\.id) == ["asks", "a", "quiet"])
    }

    @Test func anAnswerLeavesItsRow() {
        let two = card("x", "needs", ["asks": [ask("i1"), ask("i2")], "asks_total": 3])
        let one = WorkLogic.drop({ $0 == "i1" }, rows: [two], counts: ["needs": 1, "working": 0])
        #expect(one.rows[0].asks.map(\.id) == ["i2"] && one.rows[0].asksTotal == 2)
        #expect(one.rows[0].group == "needs" && one.counts["needs"] == 1)  // (more wait than are shown)
        let last = card("y", "needs", ["asks": [ask("i3")]])
        let done = WorkLogic.drop({ $0 == "i3" }, rows: [last], counts: ["needs": 1, "working": 2])
        #expect(done.rows[0].group == "working" && done.counts == ["needs": 0, "working": 3])
        let failed = card("z", "needs", ["asks": [ask("i4")], "error": "It broke"])
        #expect(WorkLogic.drop({ _ in true }, rows: [failed], counts: [:]).rows[0].group == "needs")
    }

    @Test func rowWords() {
        let working = card("w", "working", ["steps": ["done": 2, "total": 5, "now": "Run the tests"]])
        #expect(WorkLogic.line(working) == "Run the tests" && WorkLogic.fact(working, now: 0) == "2 of 5")
        #expect(WorkLogic.line(card("s", "earlier", ["status": "stopped"])) == "Stopped")
        let pr: JSON = ["state": "open", "ready": true, "repo": "acme/shop", "number": 1]
        let ready = card("r", "ready", ["pulls": [pr, pr, ["state": "merged"]]])
        #expect(WorkLogic.ready(ready).count == 2 && WorkLogic.fact(ready, now: 0) == "2 requests")
        let asks = card("a", "needs", ["asks": [ask("i")], "outcome": "Half done"])
        #expect(WorkLogic.note(asks, plain: true) { _ in "Which one?" } == "Which one?")
        #expect(WorkLogic.note(asks, plain: false) { _ in "Which one?" } == "Half done")
        #expect(WorkLogic.first([card("e", "earlier"), card("n", "new"), card("w", "working")])?.id == "n")
    }

    @Test func machineNoticesAreNotNeedsYou() {
        let docker = InboxItem(["id": "1", "kind": "resource", "body": .string(#"{"machine_id":"m1","cause":"docker"}"#)])
        let token = InboxItem(["id": "2", "kind": "resource", "body": .string(#"{"machine_id":"m1","cause":"token"}"#)])
        let auth = InboxItem(["id": "3", "kind": "mcp_auth", "body": .string(#"{"server_id":"s1"}"#)])
        let again = InboxItem(["id": "4", "kind": "mcp_auth", "body": .string(#"{"server_id":"s1"}"#)])
        let q = InboxItem(["id": "5", "kind": "question", "thread_id": "t"])
        #expect(WorkLogic.machineNotice(docker) && !WorkLogic.machineNotice(token))
        #expect(WorkLogic.serverItems([docker, token, auth, again, q]).map(\.id) == ["2", "3"])
        #expect(WorkLogic.needsItems([docker, token, auth, again, q]).map(\.id) == ["2", "3", "5"])
    }

    @Test func newsSinceTheMark() {
        let news: [JSON] = (1...14).reversed().map { ["id": .num($0), "text": "x"] }
        let c = card("c", "new", ["news": .array(news)])
        let some = WorkDetail.news(c, since: 11), none = WorkDetail.news(c, since: 14), all = WorkDetail.news(c, since: 0)
        #expect(some.fresh && some.list.map { $0["id"].int } == [14, 13, 12])
        #expect(!none.fresh && none.list.count == 5)
        #expect(all.fresh && all.list.count == 10)
    }

    @Test func picksAnswerInPlace() {
        func item(_ a: JSON, kind: String = "question") -> InboxItem { var i = InboxItem(["id": "i", "kind": .string(kind)]); i.ask = a; return i }
        #expect(WorkAsk.picks(item(["kind": "confirm"])).map { $0["label"].string } == ["Yes", "No"])
        #expect(WorkAsk.picks(item(["kind": "choice", "options": [["label": "a"], ["label": "b"]]])).count == 2)
        #expect(WorkAsk.picks(item(["kind": "choice", "options": [["label": "a"], ["label": "b"], ["label": "c"], ["label": "d"]]])).isEmpty)
        #expect(WorkAsk.picks(item(["kind": "choice", "network": ["host": "x.dev"], "options": [["label": "Allow"]]])).isEmpty)
        #expect(WorkAsk.picks(item(["kind": "confirm"], kind: "approval")).isEmpty)
    }
}

@MainActor @Suite struct WorkPageTests {
    @Test func openingMarksSeenShowingDoesNot() {
        let p = WorkPageState()
        let a = card("a", "new", ["through": 9, "seen": 4, "seen_at": 100]), b = card("b", "working", ["through": 3, "seen": 3])
        p.settle([a, b])
        #expect(p.openID == "a" && !p.picked)           // (shown beside the list by itself)
        #expect(p.leave([a, b]).isEmpty)
        #expect(p.open("a", [a, b]).map(\.id) == ["a"])
        #expect(p.picked && p.since == 4 && p.sinceAt == 100)
        // read again after the mark: it stays in its group and keeps its "new since"
        let read = card("a", "earlier", ["through": 9, "seen": 9])
        p.settle([read, b])
        #expect(p.openID == "a" && p.since == 4 && p.group(of: read) == "new")
        // news that came while it was on screen is marked on the way out
        let more = card("a", "new", ["through": 12, "seen": 9])
        #expect(p.open("b", [more, b]).map(\.id) == ["a"])
        #expect(p.group(of: read) == "earlier")
        #expect(p.open("gone", [b]).isEmpty && p.openID == "b")
    }

    @Test func leavingThePageKeepsItsCard() {
        let p = WorkPageState()
        let a = card("a", "new", ["through": 2, "seen": 2])
        _ = p.open("a", [a])
        #expect(p.hide([a]).isEmpty)
        #expect(p.kept == "a")
    }
}

@MainActor @Suite struct SidebarLineTests {
    @Test func whatIsWrongWhileItLasts() {
        let list: [JSON] = [
            ["id": "local", "online": true, "running": 4, "capacity": 4],
            ["id": "m1", "name": "nas", "online": false],
            ["id": "m2", "name": "studio", "online": true, "disk": ["low": true, "free": 2_000_000_000]],
            ["id": "m3", "name": "lab", "online": true, "capacity": 0, "running": 9],
            ["id": "m4", "name": "macbook", "online": false, "outdated": ["build": "1.25.0", "self_update": true]],
            ["id": "m5", "name": "mini", "online": false, "outdated": ["build": "1.25.0", "self_update": true, "reason": "no answer"]],
            ["id": "m6", "name": "pro", "online": false, "outdated": ["build": "1.25.0", "self_update": false]],
        ]
        let ms = list.map(Machine.init)
        #expect(SidebarLine.machines(ms, loads: ["m3": 1], now: 0).map(\.text) == [
            "The server is full", "nas is offline", "studio is low on disk", "macbook is updating itself", "mini is waiting for its update", "pro is outdated"])
        #expect(SidebarLine.machines(ms, loads: ["m3": 2], now: 0).map(\.text).contains("lab is overloaded"))
        #expect(SidebarLine.tooMuch(["cpu": ["percent": 91]]) && SidebarLine.tooMuch(["memory": ["used": 15, "total": 16]]))
        #expect(!SidebarLine.tooMuch(["cpu": ["percent": 89], "memory": ["used": 1, "total": 0]]))
    }
}

/// The desktop's workAllKeepsItsOrder and workAllOnAnOlderServer.
@MainActor @Suite struct WorkAllTests {
    @Test func theOrderHoldsHoweverItIsRead() {
        let sorted = [WorkProject(id: "asks", counts: ["needs": 1], updated: 10), WorkProject(id: "works-new", counts: ["working": 1], updated: 30),
                      WorkProject(id: "works-a", counts: ["working": 1], updated: 20), WorkProject(id: "works-b", counts: ["working": 1], updated: 20),
                      WorkProject(id: "result", counts: ["new": 1], updated: 90), WorkProject(id: "merge", counts: ["ready": 1], updated: 80), WorkProject(id: "quiet", updated: 70)]
        let want = sorted.map(\.id)
        for shift in sorted.indices {
            #expect(WorkLogic.sort(Array(sorted[shift...] + sorted[..<shift])).map(\.id) == want)
        }
        for id in ["works-b", "quiet", "asks", "works-a"] {
            #expect(WorkLogic.replace(sorted.first { $0.id == id }, id: id, in: sorted).map(\.id) == want)
        }
    }

    @Test func anOlderServersCardsComeFromWhatTheAppHolds() {
        let s = AppStore()
        s.projects = [Project(["id": "p1", "name": "One"]), Project(["id": "p2", "name": "Two"]), Project(["id": "p3", "name": "Quiet"])]
        func chat(_ id: String, _ p: String, _ parent: String, _ kind: String, _ status: String, _ at: Int64 = 100) {
            s.threads[id] = ChatThread(["id": .string(id), "project_id": .string(p), "parent_id": .string(parent), "kind": .string(kind), "title": .string(id), "status": .string(status), "updated": .num64(at)])
        }
        chat("main", "p1", "", "orchestrator", "idle")
        chat("h1", "p1", "main", "sub", "idle")
        chat("h2", "p1", "main", "sub", "running")
        chat("h9", "p1", "h2", "sub", "running")  // (h2's own agent: its row says so)
        chat("done", "p1", "main", "sub", "idle")
        chat("solo", "p2", "", "chat", "running")
        s.inbox = [InboxItem(["id": "q", "kind": "question", "thread_id": "h1", "body": "Which one?"]),
                   InboxItem(["id": "ib_s", "kind": "mcp_auth", "project_id": "p1", "body": .string(#"{"server_id":"ms"}"#)])]
        s.automations = [Automation(["id": "au", "project_id": "p2", "name": "Nightly", "enabled": true, "failing": true, "last": ["ended": 5, "error": "It broke"]])]
        let pr: JSON = ["repo": "web", "number": 41, "title": "Faster", "state": "open", "checks": "passing"]
        var draft = pr.object, red = pr.object
        draft["number"] = 42; draft["draft"] = true
        red["number"] = 43; red["checks"] = "failing"
        func rows(_ id: String) -> [String] {
            WorkModel.compose(s, pulls: ["p2": [pr, .object(draft), .object(red)]]).first { $0.id == id }!.rows.map { "\($0.kind) \($0.group) \($0.id)" }
        }
        #expect(rows("p1") == ["agent needs h1", "agent working h2"])
        #expect(rows("p2") == ["automation needs au", "chat working solo", "pull ready web#41"])
        #expect(rows("p3").isEmpty)
        s.inbox.removeFirst()
        #expect(rows("p1") == ["agent working h2"])
        // equal times: by id, in whatever order the chats are held
        s.automations = []
        for n in (1...8).reversed() { chat("s\(n)", "p2", "", "chat", "running", 900) }
        #expect(rows("p2") == ["chat working s1", "chat working s2", "chat working s3"])
    }
}

/// `[title](artifact:…)` in a question or a message (NOTIF-003).
@Suite struct ArtifactLinkTests {
    let list = [ArtifactSummary(["id": "ar_0123456789", "title": "Mistral  provider plan"])]

    @Test func theTitleStandsForTheLink() {
        let q = "I've prepared [the plan](artifact:ar_0123456789), see [notes](ARTIFACT://ar_00000000ff/) and [x](https://a.b)"
        #expect(ArtifactLinks.named(q, list) == "I've prepared Mistral provider plan, see notes and [x](https://a.b)")
        let a = ArtifactLinks.linked(q, list)
        #expect(String(a.characters) == ArtifactLinks.named(q, list))
        #expect(a.runs.compactMap(\.link).map(\.absoluteString) == ["artifact:ar_0123456789", "artifact:ar_00000000ff"])
        for s in ["", "plain", "[x](artifact:ar_1)", "[a\nb](artifact:ar_0123456789)"] { #expect(ArtifactLinks.named(s, list) == s) }
        #expect(ArtifactLinks.named("[](artifact:ar_00000000ff)", list) == "ar_00000000ff")
    }
}

/// The desktop's projectOpensOnItsTab, without its window.
@MainActor @Suite(.serialized) struct ProjectTabTests {
    @Test func aProjectOpensOnTheTabLastPicked() {
        let s = AppStore()
        let a = "tab-test-a", b = "tab-test-b"
        let last = Prefs.lastProject
        defer { Prefs.lastProject = last; for p in [a, b] { Prefs.d.removeObject(forKey: "project/\(p)/tab") } }
        s.whoami = ["work": true]
        s.projects = [Project(["id": .string(a), "name": "A"]), Project(["id": .string(b), "name": "B"])]
        s.openProject(a)
        #expect(s.tab == .work && s.showsWork)       // the first time
        s.pickTab(.chat)
        s.openProject(b)
        #expect(s.tab == .work)
        s.openProject(a)
        #expect(s.tab == .chat && s.showsChat)       // as it was picked
        s.showDashboard = true
        #expect(!s.showsWork && !s.showsChat)
        s.pickTab(.work)
        #expect(s.showsWork && !s.showDashboard)
        s.whoami = [:]                               // an older server has no tabs
        #expect(!s.showsWork && s.showsChat)
    }
}
