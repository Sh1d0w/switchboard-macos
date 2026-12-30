import Foundation
import Testing
@testable import Switchboard

/// Settings → Archived chats: the desktop's settings and sidebar tests of it.
@Suite struct ArchiveTests {
    static let day = ArchiveLogic.day, now: Int64 = 1_798_000_000_000

    static func chat(_ id: String, _ project: String = "pj", _ title: String = "Chat", days: Int64 = 100, state: String = "clear", more: [String: JSON] = [:]) -> JSON {
        var o: [String: JSON] = ["id": .string(id), "project_id": .string(project), "title": .string(title), "role": "coder", "updated": .num64(now - days * day - 1000),
                                 "agents": 0, "artifacts": 0, "pulls": [], "holds": ["state": .string(state)]]
        o.merge(more) { $1 }
        return .object(o)
    }
    static let list: [ArchivedChat] = [
        chat("run1", "infra", "Nightly audit", days: 210, more: ["automation": "au1"]),
        chat("c2", "shop", "Compare payment providers", days: 180, more: ["artifacts": 2]),
        chat("c1", "shop", "Rebuild the product page", days: 150, more: ["agents": 4, "pulls": [["number": 142, "state": "merged"], ["number": 9, "state": "open"]]]),
        chat("held2", "infra", "Move orders to Postgres 17", days: 122, state: "holds", more: ["agents": 1, "holds": ["state": "holds", "unmerged": ["infra"]]]),
        chat("run2", "infra", "Nightly audit", days: 120, more: ["automation": "au1"]),
        chat("check1", "docs", "Rename the guides", days: 100, state: "checking"),
        chat("held1", "shop", "Loyalty points", days: 95, more: ["holds": ["state": "holds", "unsaved": true]]),
        chat("new", "shop", "Retry failed webhooks", days: 5),
    ].map(ArchivedChat.init)

    @Test func whatShowsAndSelectAll() {
        func shown(_ p: String = "", _ q: String = "", _ d: Int = 90) -> ArchiveLogic.Shown {
            ArchiveLogic.shown(Self.list, project: p, query: q, days: d, now: Self.now, supported: true)
        }
        let s = shown()
        #expect(s.clear.map(\.id) == ["run1", "c2", "c1", "run2"])  // Select all's: nothing that holds work or is being checked
        #expect(s.held.map(\.id) == ["held2", "held1"] && s.checking.map(\.id) == ["check1"])
        #expect(shown("infra").chats.map(\.id) == ["run1", "held2", "run2"])
        #expect(shown("", " WEBhooks ").chats.map(\.id) == ["new"])  // words look through every one, however new
        #expect(shown("", "", 0).chats.count == 8 && shown("shop").inScope.count == 4)
    }

    @Test func anAutomationsRunsAreOneRow() {
        let s = ArchiveLogic.shown(Self.list, project: "", query: "", days: 90, now: Self.now, supported: true)
        let rows = ArchiveLogic.folded(s.clear)
        #expect(rows.map(\.id) == ["automation:au1", "c2", "c1"] && rows[0].chats.count == 2)
        #expect(ArchiveLogic.ageRange(rows[0].chats, now: Self.now) == "4 to 7 months")
        #expect(ArchiveLogic.folded(Array(s.clear.prefix(1))).map(\.id) == ["run1"])  // one run is a chat like any other
    }

    @Test func words() {
        let by = Dictionary(uniqueKeysWithValues: Self.list.map { ($0.id, $0) })
        #expect(ArchiveLogic.warning(by["held2"]!) == "Commits not merged in infra" && ArchiveLogic.warning(by["held1"]!) == "Unsaved files")
        #expect(ArchiveLogic.warning(by["check1"]!) == "Checking its branch" && ArchiveLogic.warning(by["c1"]!).isEmpty)
        #expect(ArchiveLogic.about(by["c1"]!, project: "Shop") == "Shop · with 4 agents · merged in #142")
        #expect(ArchiveLogic.about(by["c2"]!, project: "Shop") == "Shop · made 2 artifacts, which go with it")
        #expect(ArchiveLogic.age(Self.now - 1000, now: Self.now) == "today" && ArchiveLogic.age(Self.now - Self.day, now: Self.now) == "1 day")
        let l = [by["c1"]!, by["c2"]!]
        #expect(ArchiveLogic.confirmTitle(l) == "Delete 2 chats for good?")
        #expect(ArchiveLogic.confirmText(l).hasPrefix("2 chats, with 4 agents and 2 artifacts: ") && !ArchiveLogic.confirmText(l).contains("lost"))
        #expect(ArchiveLogic.confirmText([by["held2"]!]).contains("Commits not merged in infra. What isn't saved or merged is lost."))
        #expect(ArchiveLogic.confirmText([by["held2"]!, by["check1"]!]).contains("1 of them is still being checked. If it holds work, it stays."))
    }

    @Test func discardOnlyForThoseThatMayHoldWork() {
        let r = ArchiveLogic.requests(Self.list.filter { ["c1", "held1", "check1", "c2", "held2"].contains($0.id) })
        #expect(r.count == 4 && r.contains(.init(project: "shop", ids: ["c2", "c1"], discard: false)) && r.contains(.init(project: "shop", ids: ["held1"], discard: true)))
        #expect(r.contains(.init(project: "docs", ids: ["check1"], discard: false)))  // (kept by the server if it holds work)
    }

    /// The desktop's archivedChatsOnAnOlderServer.
    @Test func anOlderServersList() {
        func t(_ id: String, _ more: [String: JSON] = [:]) -> ChatThread {
            ChatThread(.object(["id": .string(id), "project_id": "pj", "parent_id": "main", "kind": "sub", "archived": true, "disk": "freed", "updated": .num64(Self.now - 100 * Self.day)].merging(more) { $1 }))
        }
        let own = ArchiveLogic.own([
            t("main", ["parent_id": "", "kind": "orchestrator"]), t("a"), t("a1", ["parent_id": "a"]), t("a2", ["parent_id": "a1"]),
            t("kept", ["disk": "kept"]), t("live", ["archived": false]), t("old", ["updated": 1]),
        ])
        #expect(own.map(\.id) == ["old", "a", "kept"] && own[1].agents == 2)  // the oldest first, a chat with its agents
        let s = ArchiveLogic.shown(own, project: "", query: "", days: 90, now: Self.now, supported: false)
        #expect(s.clear.map(\.id) == ["old", "a"] && s.held.map(\.id) == ["kept"])
        #expect(s.clear.allSatisfy { $0.holds.mayHold })  // it can't vouch for them: said before they go
    }

    // MARK: Toasts (the desktop's deleteArchivedSaysWhatItKept)

    static func j(_ s: String) -> JSON { try! JSON(data: Data(s.utf8)) }
    static let after = j(#"{"deleted":1,"skipped":[{"id":"a","code":"unmerged"},{"id":"b","code":"changed"}]}"#)
    static let ended = j(#"{"deleted":1,"skipped":[]}"#)
    static let three = j(#"{"deleted":["a","b","d"],"skipped":[{"id":"c","code":"unsaved"}]}"#)

    static func answer(_ d: inout BulkDeletes, _ project: String, _ r: JSON) -> String {
        var told = BulkDeletes.Told()
        d.answered(project, ids: ["a", "b"], r, &told)
        return told.toast
    }

    @Test(arguments: [
        (#"{"deleted":["a","b"],"skipped":[]}"#, "Deleting 2 archived chats"),
        (#"{"deleted":["a","b","a1"],"skipped":[]}"#, "Deleting 2 archived chats, with 1 agent"),
        (#"{"deleted":["a"],"skipped":[{"id":"b","reason":"it holds unsaved work","code":"unsaved"}]}"#, "Deleting 1 archived chat · 1 kept: it holds unsaved work"),
        (#"{"deleted":[],"skipped":[{"id":"a","code":"unsaved"},{"id":"b","code":"unsaved"},{"id":"c","code":"unknown"},{"id":"d","code":"working"}]}"#,
         "No archived chats to delete · 4 kept: 2 with unsaved work, 1 whose work couldn't be checked, 1 in use"),
        (#"{"deleted":[],"skipped":[{"id":"a"},{"id":"b"}]}"#, "No archived chats to delete · 2 kept: 2 in use"),
    ]) func saysWhatItKept(body: String, words: String) {
        var d = BulkDeletes()
        d.ask("pj")
        #expect(Self.answer(&d, "pj", Self.j(body)) == words)
        if !body.contains(#""deleted":[]"#) { #expect(d.event("pj", Self.ended) == nil) }
        // ... and another device's delete afterwards counts only its own
        #expect(d.event("pj", Self.after) == "2 archived chats weren't deleted: 1 with work that isn't merged, 1 that changed meanwhile, or failed")
    }

    @Test func theEventBeforeItsAnswerAndAfterIt() {
        for first in [true, false] {
            var d = BulkDeletes()
            d.ask("pj")
            if first { #expect(d.event("pj", Self.after) == nil) }
            let said = Self.answer(&d, "pj", Self.three)
            if first {
                #expect(said == "Deleting 1 archived chat · 3 kept: 1 with unsaved work, 1 with work that isn't merged, 1 that changed meanwhile, or failed")
            } else {
                #expect(d.event("pj", Self.after) == "3 archived chats weren't deleted: 1 with unsaved work, 1 with work that isn't merged, 1 that changed meanwhile, or failed")
            }
            #expect(d.event("pj", Self.after)?.hasPrefix("2 archived") == true)  // nothing of the earlier one's comes with it
        }
    }

    @Test func twoAtOnce() {
        var d = BulkDeletes()
        d.ask("pj"); d.ask("pj2")
        #expect(d.event("pj", Self.after) == nil)
        #expect(Self.answer(&d, "pj", Self.three).contains(" 3 kept: ") && Self.answer(&d, "pj2", Self.three).contains(" 1 kept: "))
        #expect(d.event("pj2", Self.ended) == nil)
        // one project twice before the first ended: each event counts what both kept, a chat once
        d.ask("pj"); d.ask("pj")
        _ = Self.answer(&d, "pj", Self.three); _ = Self.answer(&d, "pj", Self.three)
        for _ in 0..<2 { #expect(d.event("pj", Self.after)?.hasPrefix("3 archived") == true) }
        #expect(d.event("pj", Self.after)?.hasPrefix("2 archived") == true)
        // both events before either answer
        d.ask("pj"); d.ask("pj")
        #expect(d.event("pj", Self.after) == nil && d.event("pj", Self.after) == nil)
        _ = Self.answer(&d, "pj", Self.three); _ = Self.answer(&d, "pj", Self.three)
        #expect(d.event("pj", Self.after)?.hasPrefix("2 archived") == true)
        // not one the first kept and the second deleted
        d.ask("pj")
        _ = Self.answer(&d, "pj", Self.three)
        d.gone("c")
        #expect(d.event("pj", Self.after)?.hasPrefix("2 archived") == true)
    }

    // MARK: The model

    @MainActor static func event(_ type: String, _ p: JSON, project: String = "") -> StreamEvent {
        StreamEvent(["type": .string(type), "project_id": .string(project), "payload": p])
    }

    @MainActor @Test func holdsToldWhileTheListIsOnItsWayStay() async {
        let store = AppStore(), m = store.archive
        let clear: JSON = ["checking": 0, "items": [["id": "check1", "holds": ["state": "clear"]]]]
        m.picked = ["check1", "gone"]
        var reads = 0
        await m.read(supported: true, own: []) { method, path, _ in
            #expect(method == "GET" && path == "/archived")
            reads += 1
            if reads == 1 { store.handle(Self.event("archived_holds", clear)) }
            return ["chats": [Self.chat("check1", state: "checking"), Self.chat("x")], "now": .num64(Self.now)]
        }
        #expect(m.chats.map(\.holds.state) == ["clear", "clear"] && m.now == Self.now && m.picked == ["check1"])
        store.handle(Self.event("archived_holds", ["items": [["id": "x", "holds": ["state": "holds", "unsaved": true]]]]))
        #expect(m.chats[1].holds.unsaved)
        await m.read(supported: true, own: []) { _, _, _ in throw AppError.message("down") }
        #expect(m.readErr == "down" && m.chats.count == 2)  // what was read stays
    }

    @MainActor @Test func deletesByProjectAndTellsOnce() async {
        let store = AppStore(), m = store.archive
        var sent: [(String, JSON)] = [], said: [String] = []
        let list = Self.list.filter { ["c1", "c2", "held1", "check1"].contains($0.id) }
        m.picked = Set(list.map(\.id))
        await m.delete(list, ask: { method, path, body in
            #expect(method == "POST")
            sent.append((path, body ?? .null))
            // (the first project's event beats the answer; the docs chat turned out to hold work)
            if path.contains("docs") { store.handle(Self.event("archive_deleted", ["deleted": 0, "skipped": [["id": "check1", "code": "unmerged"]]], project: "docs")) }
            return ["deleted": body?["ids"] ?? [], "skipped": []]
        }, say: { t, _ in said.append(t) })
        #expect(sent.count == 3 && sent.filter { $0.1["discard_work"].bool }.map { $0.1["ids"].strings } == [["held1"]])
        #expect(said == ["Deleting 3 archived chats · 1 kept: 1 with work that isn't merged"] && store.toasts.isEmpty && m.picked.isEmpty)
        // a refusal says so, and nothing else
        said = []
        await m.delete([list[0]], ask: { _, _, _ in throw AppError.message("no") }, say: { t, _ in said.append(t) })
        #expect(said == ["no"])
        store.handle(Self.event("archive_deleted", ["deleted": 1, "skipped": [["id": "z", "reason": "it changed", "code": "changed"]]], project: "shop"))
        #expect(store.toasts.map(\.text) == ["An archived chat wasn't deleted: it changed"])  // (what the event adds to the answer)
    }
}

/// Settings → Machines, Export and Connections: their words.
@Suite struct SettingsWordsTests {
    /// The desktop's machinesOutdated.
    @Test func outdatedMachines() {
        func m(_ o: JSON) -> Machine { Machine(["id": "m", "name": "mac", "online": false, "state": "active", "outdated": o]) }
        let down = "the server couldn't download release 1.26.0 for arm64: no answer for 1m0s"
        let own: JSON = ["build": "1.25.0", "arch": "arm64", "self_update": true]
        let waits: JSON = ["build": "1.25.0", "arch": "arm64", "self_update": true, "reason": .string(down)]
        let hand: JSON = ["build": "1.24.0", "arch": "arm64", "self_update": false]
        let why: JSON = ["build": "1.25.0", "arch": "arm64", "self_update": false, "reason": "a development build"]
        #expect(MachinesPane.outdatedText(own) == "runs 1.25.0: updating itself to the server's")
        #expect(MachinesPane.outdatedText(waits) == "runs 1.25.0, waiting for its update: " + down)
        #expect(MachinesPane.outdatedText(why) == "runs 1.25.0 on arm64: update it by hand (a development build)")
        #expect(MachinesPane.outdatedText(hand) == "runs 1.24.0 on arm64: update it by hand")
        #expect([own, waits, why, hand].map { MachinesPane.stateTag(m($0))?.0 } == ["updating itself", "outdated", "outdated", "outdated"])
        #expect(MachinesPane.stateTag(Machine(["online": true, "state": "draining", "removing": true]))?.0 == "removing when idle")
        #expect(MachinesPane.stateTag(Machine(["online": true, "state": "active"])) == nil)
    }

    @Test func machineFacts() {
        let m = Machine(["id": "m", "name": "nas", "capacity": 2, "running": 1, "info": ["hostname": "nas-01", "cpus": 4, "memory_mb": 8192, "tailscale_version": "1.90.1"]])
        #expect(MachinesPane.detail(m) == "nas-01 · 4 CPUs · 8 GB · Tailscale 1.90.1" && MachinesPane.loadText(m) == "1 of 2")
        #expect(!MachinesPane.detail(Machine(["name": "nas", "info": ["hostname": "nas"]])).contains("nas"))
        #expect(MachinesPane.dockerLine(["version": "29.1.0", "source": "ce", "live_restore": true]) == "Docker 29.1.0 · Docker CE · live-restore on")
        #expect(MachinesPane.dockerLine(["version": "28.2", "source": "distro", "package": "docker.io", "rootless": true]) == "Docker 28.2 · the distribution's (docker.io) · rootless")
        #expect(MachinesPane.dockerLine(.null).isEmpty)
        let n = MachinesPane.dockerNotices(["notices": [["text": "live-restore is off", "command": "sudo swbctl docker-config update"], "plain", ["text": ""]]])
        #expect(n == [.init(text: "live-restore is off", command: "sudo swbctl docker-config update"), .init(text: "plain")])
    }

    @Test func exportAndPermissions() {
        #expect(ExportPane.holds(training: true).contains("training/train.jsonl") && ExportPane.holds(training: false).hasSuffix("and usage) and a manifest."))
        #expect(ExportPane.masked(training: true).contains("redacted further") && !ExportPane.masked(training: false).contains("training"))
        func workflows(_ a: String) -> String? { AddGitHubSheet.permissions(a).first { $0.0 == "Workflows · read & write" }?.1 }
        #expect(workflows("app")?.hasPrefix("push changes to GitHub Actions workflows") == true && workflows("pat")?.hasPrefix("optional: ") == true)
        #expect(SettingsView.all.contains { $0.id == "archived" })
    }
}
