import Foundation
import Testing
@testable import Switchboard

@Suite struct TimetableTests {
    @Test func presetsRoundTrip() {
        // the concept table: each preset makes this cron and reads back as that preset
        let table: [(String, Timetable.Preset)] = [
            ("30 */4 * * *", .hourly), ("30 * * * *", .hourly), ("5 3 * * *", .daily), ("0 9 * * 1-5", .weekdays),
            ("15 18 * * 0,3,5", .weekly), ("0 6 31 * *", .monthly), ("0 9 1-7 * 1", .cron),
        ]
        for (cron, preset) in table {
            let s = Timetable.parse(cron)
            #expect(s.preset == preset, "\(cron)")
            #expect(Timetable.compose(s) == cron, "\(cron)")
        }
    }

    @Test func parseDetails() {
        let h = Timetable.parse("30 */4 * * *")
        #expect(h.every == 4 && h.minute == 30)
        #expect(Timetable.parse("0 */5 * * *").preset == .cron)  // not a preset step
        let w = Timetable.parse("15 18 * * 5,0,7,3")
        #expect(w.days == [0, 3, 5] && w.hour == 18 && w.minute == 15)
        #expect(Timetable.parse("0 9 * 1 *").preset == .cron)
        #expect(Timetable.parse("x 9 * * *").preset == .cron)
        #expect(Timetable.parse("0 9 * *").preset == .cron)
        #expect(Timetable.parse("", onceAt: 1_800_000_000_000, tz: "UTC").preset == .once)
    }

    @Test func composeSwitchingPresetsCarriesTimeOver() {
        var s = Timetable.parse("15 18 * * 0,3,5")
        s.preset = .daily
        #expect(Timetable.compose(s) == "15 18 * * *")
        s.preset = .weekly; s.days = []
        #expect(Timetable.compose(s) == "15 18 * * 1")
        s.preset = .once
        #expect(Timetable.compose(s) == "")
        s.preset = .cron; s.cron = "  0  9 * * 1 "
        #expect(Timetable.compose(s) == "0 9 * * 1")
    }

    @Test func describeInWords() {
        #expect(Timetable.describe("30 */4 * * *") == "Every 4 hours at :30")
        #expect(Timetable.describe("5 * * * *") == "Every hour at :05")
        #expect(Timetable.describe("0 9 * * 0,6").hasPrefix("Weekends at "))
        #expect(Timetable.describe("0 9 * * 1,2,3,4,5").hasPrefix("Weekdays at "))
        #expect(Timetable.describe("0 9 * * 0,3").hasPrefix("Every Wed and Sun at "))
        #expect(Timetable.describe("0 9 * * 1").hasPrefix("Every Monday at "))
        #expect(Timetable.describe("0 6 31 * *").hasPrefix("Monthly on day 31 at "))
        #expect(Timetable.describe("0 9 1-7 * 1") == "Custom: 0 9 1-7 * 1")
        #expect(Timetable.describe("") == "No timetable")
        #expect(Timetable.describe("", onceAt: 1_800_000_000_000, tz: "UTC").hasPrefix("Once, "))
    }

    @Test func nextAndAgo() {
        let now: Int64 = 1_800_000_000_000
        #expect(Timetable.nextText(0, now: now) == "")
        #expect(Timetable.nextText(now + 30_000, now: now) == "next in under a minute")
        #expect(Timetable.nextText(now + 10 * 60_000, now: now) == "next in 10 min")
        #expect(Timetable.nextText(now + 5 * 3_600_000, now: now) == "next in 5 h")
        #expect(Timetable.nextText(now + 2 * 86_400_000, now: now).hasPrefix("next "))
        #expect(Timetable.ago(now - 5_000, now: now) == "just now")
        #expect(Timetable.ago(now - 3 * 3_600_000, now: now) == "3h")
        #expect(Timetable.duration(90 * 60_000) == "1 h 30 min")
        #expect(Timetable.duration(120 * 60_000) == "2 h")
        #expect(Timetable.duration(42_000) == "42 s")
    }

    @Test func runs() {
        #expect(Timetable.runText(["status": "done", "started": 1000, "ended": 61000]) == "Finished · 1 min")
        #expect(Timetable.runText(["status": "needs_you", "answered": true]) == "Needed you · answered")
        #expect(Timetable.runText(["status": "error", "error": "boom"]) == "Failed: boom")
        #expect(Timetable.runText(["status": "skipped", "repeats": 3]) == "Skipped ×3: the previous run was still going")
        #expect(Timetable.runText(["status": "start_failed", "error": "no model", "attempts": 2]) == "Couldn't start: no model (tried 2×)")
        #expect(Timetable.lastRun(.null, now: 0) == nil)
        #expect(Timetable.lastRun(["status": "start_failed"], now: 0)?.text == "couldn't start, retrying")
    }

    @Test func zones() {
        #expect(Timetable.zones.contains("Europe/Sofia"))
        #expect(Timetable.findZones("new york").contains("America/New_York"))
    }
}

@Suite struct AutomationDraftTests {
    let json: JSON = [
        "id": "sc_1", "project_id": "pj_1", "name": "Nightly", "task": "do it", "cron": "0 9 * * 1-5", "once_at": 0,
        "tz": "Europe/Sofia", "repos": ["b", "a"], "model": "", "mode": "helper", "notify": "attention", "after": "archive",
        "allow_push": false, "allow_pr": false, "allow_mcp_ask": false, "enabled": true, "rev": 3,
    ]

    @Test func readsAndCompares() {
        let d = AutomationDraft(json)
        #expect(d.repos == ["a", "b"])
        var e = d
        #expect(!e.differs(from: d))
        e.enabled = false
        #expect(!e.differs(from: d))  // the switch isn't part of a save
        e.name = "Other"
        #expect(e.differs(from: d))
    }

    @Test func createIsOn() {
        let b = AutomationDraft.template(projectID: "pj_1").createBody
        #expect(b["enabled"] == true)
        #expect(b["cron"] == "0 9 * * 1-5")
        #expect(b["project_id"] == "pj_1")
    }

    @Test func patchOnlyWhatChanged() {
        let base = AutomationDraft(json)
        var d = base
        d.name = "Renamed"
        let p = d.patchBody(base: base, rev: 3, now: 0)
        #expect(p["if_rev"] == 3)
        #expect(p["name"] == "Renamed")
        #expect(!p["task"].exists && !p["cron"].exists && !p["project_id"].exists)
    }

    @Test func timetableTravelsTogether() {
        let base = AutomationDraft(json)
        var d = base
        d.tz = "UTC"
        let p = d.patchBody(base: base, rev: 3, now: 0)
        #expect(p["tz"] == "UTC" && p["cron"] == "0 9 * * 1-5" && p["once_at"] == 0)
    }

    @Test func spentOneOffRunsAgain() {
        var base = AutomationDraft(json)
        base.onceAt = 1000; base.cron = ""
        var d = base
        d.onceAt = 5000
        let p = d.patchBody(base: base, rev: 1, now: 2000)
        #expect(p["enabled"] == true && p["cron"] == "" && p["once_at"] == 5000)
    }

    @Test func permissionsLinked() {
        var d = AutomationDraft()
        d.setPR(true)
        #expect(d.allowPush && d.allowPR)
        d.setPush(false)
        #expect(!d.allowPush && !d.allowPR)
    }

    @Test func repos() {
        var d = AutomationDraft()
        let all = ["a", "b", "c"]
        let r1 = d.toggleRepo("b", all: all)
        #expect(r1 && d.repos == ["a", "c"])
        let r2 = d.toggleRepo("a", all: all)
        let r3 = d.toggleRepo("c", all: all)  // at least one
        #expect(r2 && !r3)
        #expect(d.repos == ["c"])
        d.toggleRepo("a", all: all); d.toggleRepo("b", all: all)
        #expect(d.repos == [])  // all of them
    }

    @Test func duplicateAndProblems() {
        let d = AutomationDraft(json).duplicate
        #expect(d.name == "Nightly copy" && !d.enabled)
        var e = AutomationDraft()
        #expect(e.problem == "Give it a name")
        e.name = "x"
        #expect(e.problem == "Write its instructions")
    }
}

@Suite struct ProjectFormTests {
    @Test func vars() {
        let v = ProjectForm.parseVars("# comment\nA=1\n\n B = x=y \n")
        #expect(v.bad == "" && v.map["A"] == "1" && v.map["B"] == " x=y")
        #expect(ProjectForm.parseVars("A=1\nnope").bad == "nope")
        #expect(ProjectForm.parseVars("=x").bad == "=x")
        #expect(ProjectForm.varsText(["B": "2", "A": "1"]) == "A=1\nB=2")
    }

    @Test func helpers() {
        #expect(ProjectForm.labels(" GPU, ,big ") == ["gpu", "big"])
        #expect(ProjectForm.hosts("a.com, *.b.io  c.org") == ["a.com", "*.b.io", "c.org"])
        #expect(ProjectForm.normURL("HTTPS://Host.com/Org/Repo.git/") == "https://host.com/org/repo")
        #expect(ProjectForm.normURL("/srv/Repos/Thing.git") == "/srv/Repos/Thing")
        #expect(ProjectForm.repoName("git@host:org/thing.git") == "thing")
        #expect(ProjectForm.uniqueName("x", taken: ["x", "x-2"]) == "x-3")
    }

    @Test func bodyAndSections() throws {
        var d = ProjectDraft()
        d.name = " Demo "
        d.repos = [Repo(name: "", url: "https://example.org/a/b.git", branch: "main"), Repo()]
        d.envText = "A=1"
        d.network = "restricted"
        d.allowPresets = ["@npm"]
        d.allowHosts = "foo.com, bar.io"
        d.labelsText = "GPU"
        let b = try d.body()
        #expect(b["name"] == "Demo")
        #expect(b["repos"].array.count == 1)
        #expect(b["repos"][0]["name"] == "b" && b["repos"][0]["branch"] == "main")
        #expect(b["env"]["A"] == "1")
        #expect(b["allow"] == ["@npm", "foo.com", "bar.io"])
        #expect(b["machine_labels"] == ["gpu"])

        var e = d
        e.envText = "broken"
        #expect(throws: (any Error).self) { try e.body() }
        #expect(e.changedSections(from: d) == [.environment])
        e = d
        e.permission = "ask"; e.advisor = "off"
        #expect(e.changedSections(from: d) == [.permissions, .models])
    }

    @Test func fromProject() {
        let p = Project([
            "id": "pj", "name": "Demo", "env": ["B": "2", "A": "1"], "allow": ["@npm", "foo.com"],
            "machine_labels": ["gpu"], "network": "restricted",
        ])
        let d = ProjectDraft(p)
        #expect(d.envText == "A=1\nB=2")
        #expect(d.allowPresets == ["@npm"] && d.allowHosts == "foo.com")
        #expect(d.labelsText == "gpu" && d.permission == "auto")
    }
}
