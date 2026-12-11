import Foundation
import Testing
@testable import Switchboard

@Suite struct ScreensTests {
    @Test func numbers() {
        #expect(ScreensLogic.fmtTokens(0) == "0")
        #expect(ScreensLogic.fmtTokens(999) == "999")
        #expect(ScreensLogic.fmtTokens(1_499) == "1K")
        #expect(ScreensLogic.fmtTokens(310_400) == "310K")
        #expect(ScreensLogic.fmtTokens(2_710_000) == "2.71M")
        #expect(ScreensLogic.fmtCost(6.4219) == "$6.42")
        #expect(ScreensLogic.fmtCost(0) == "$0.00")
    }

    @Test func greetingAndHeadline() {
        #expect(ScreensLogic.greeting(hour: 3) == "Working late")
        #expect(ScreensLogic.greeting(hour: 9) == "Good morning")
        #expect(ScreensLogic.greeting(hour: 12) == "Good afternoon")
        #expect(ScreensLogic.greeting(hour: 20) == "Good evening")
        #expect(ScreensLogic.headline(greeting: "Good morning", needs: 2, working: 1) == "Good morning. 2 waiting on you, 1 at work.")
        #expect(ScreensLogic.headline(greeting: "Hi", needs: 0, working: 3) == "Hi. 3 at work, nothing waiting on you.")
        #expect(ScreensLogic.headline(greeting: "Hi", needs: 0, working: 0) == "Hi. All quiet.")
    }

    private func thread(_ id: String, status: String, updated: Int64, created: Int64 = 0) -> ChatThread {
        ChatThread(["id": .string(id), "status": .string(status), "updated": .number(Double(updated)), "created": .number(Double(created))])
    }

    @Test func boardCounts() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        let now = Date(timeIntervalSince1970: 1_800_000_000)  // 2027-01-15 08:00 UTC
        let start = ScreensLogic.dayStart(now, calendar: cal)
        #expect(start == 1_799_971_200_000)
        let live = [
            (thread("a", status: "running", updated: 0), AgentState.working),
            (thread("b", status: "starting", updated: 0), AgentState.starting),
            (thread("c", status: "idle", updated: 0), AgentState.needs),
            (thread("d", status: "idle", updated: 0), AgentState.queued),
            (thread("e", status: "idle", updated: 0), AgentState.idle),
        ]
        let every = live.map(\.0) + [
            thread("f", status: "done", updated: start + 10),
            thread("g", status: "done", updated: start - 10),  // yesterday
            thread("h", status: "done", updated: start + 99),
        ]
        let b = ScreensLogic.board(live: live, every: every, dayStart: start)
        #expect(b == ScreensLogic.Board(working: 2, needs: 1, queued: 1, idle: 1, doneToday: 2))
        #expect(ScreensLogic.finishedToday(every, dayStart: start).map(\.id) == ["h", "f"])
    }

    @Test func inboxWording() {
        func title(_ kind: String, _ body: String) -> String {
            ScreensLogic.inboxTitle(kind: kind, bodyText: body, body: (try? JSON(data: Data(body.utf8))) ?? .null)
        }
        #expect(title("question", "Which library?\nMore detail") == "Which library?")
        #expect(title("approval", #"{"action":"push_branch","chat_branch":"sb/x"}"#) == "Approval · push sb/x")
        #expect(title("approval", #"{"action":"push_branch"}"#) == "Approval · push")
        #expect(title("approval", #"{"action":"open_pull_request"}"#) == "Approval · pull request")
        #expect(title("approval", #"{"action":"skill_delete"}"#) == "Approval · deleting a skill")
        #expect(title("approval", #"{"action":"tool"}"#) == "Approval · a command")
        #expect(title("approval", "{}") == "Approval")
        #expect(title("mcp_auth", #"{"server_name":"Linear"}"#) == "Linear needs you to sign in again")
        #expect(title("mcp_auth", "{}") == "A connected tool needs you to sign in again")
        #expect(title("automation", #"{"action":"automations_paused"}"#) == "Automations paused after a restore")
        #expect(title("automation", #"{"action":"automation_failed","name":"Nightly"}"#) == "Automation couldn't start: Nightly")
        #expect(ScreensLogic.inboxLook(kind: "question").action == "Answer")
        #expect(ScreensLogic.inboxLook(kind: "mcp_auth").action == "Sign in")
        #expect(ScreensLogic.inboxLook(kind: "automation").action == "Open")
        #expect(ScreensLogic.inboxLook(kind: "approval").action == "Review")
    }

    @Test func inboxForms() {
        #expect(ScreensLogic.inboxForm(kind: "question", action: "") == .question)
        #expect(ScreensLogic.inboxForm(kind: "approval", action: "push_branch") == .git)
        #expect(ScreensLogic.inboxForm(kind: "approval", action: "tool") == .git)
        #expect(ScreensLogic.inboxForm(kind: "approval", action: "mcp_call") == .mcp)
        #expect(ScreensLogic.inboxForm(kind: "approval", action: "skill_import") == .skill)
        #expect(ScreensLogic.inboxForm(kind: "approval", action: "automation_save") == .automationSave)
        #expect(ScreensLogic.inboxForm(kind: "automation", action: "automation_save") == .automationSave)
        #expect(ScreensLogic.inboxForm(kind: "approval", action: "bootstrap_save") == .bootstrap)
        #expect(ScreensLogic.inboxForm(kind: "automation", action: "automation_failed") == .automationNotice)
        #expect(ScreensLogic.inboxForm(kind: "mcp_auth", action: "") == .signIn)
        #expect(ScreensLogic.kindWord(kind: "approval", action: "automation_save") == "Automation")
        // an agent's proposal names the automation (AUTO-008), in the inbox, the dashboard and the dock
        let create: JSON = ["action": "automation_save", "op": "create", "name": "Nightly check"]
        let edit: JSON = ["action": "automation_save", "op": "edit", "name": "Weeknight check"]
        #expect(ScreensLogic.inboxTitle(kind: "approval", bodyText: "", body: create) == "Approve automation: Nightly check")
        #expect(ScreensLogic.inboxTitle(kind: "approval", bodyText: "", body: edit) == "Approve changes to the automation: Weeknight check")
        #expect(ScreensLogic.kindWord(kind: "mcp_auth", action: "") == "Sign-in")
        #expect(ScreensLogic.kindWord(kind: "approval", action: "tool") == "Approval")
        #expect(ScreensLogic.kindWord(kind: "question", action: "") == "Question")
    }

    @Test func pulls() {
        let list = [("closed", 9), ("open", 3), ("merged", 7), ("open", 5), ("weird", 99)]
        let sorted = ScreensLogic.sortPulls(list, state: { $0.0 }, number: { $0.1 })
        #expect(sorted.map(\.1) == [5, 3, 7, 9, 99])
        #expect(ScreensLogic.prLook(state: "open", draft: true).text == "Draft")
        #expect(ScreensLogic.prLook(state: "open", draft: false).text == "Open")
        #expect(ScreensLogic.prLook(state: "merged", draft: true).text == "Merged")
        #expect(ScreensLogic.checksShort("pending") == "running")
        #expect(ScreensLogic.checksShort("other") == "")
    }

    @Test func machineReading() {
        let gib: Int64 = 1024 * 1024 * 1024
        let j = try! JSON(data: Data("""
        {"cpu":{"percent":34},"memory":{"used":4,"total":8},
         "disks":[{"roles":["system"],"free":\(100 * gib),"total":\(200 * gib)},
                  {"roles":["docker"],"free":\(4 * gib),"total":\(100 * gib)}]}
        """.utf8))
        let r = ScreensLogic.reading(j)
        #expect(abs(r.cpu - 0.34) < 0.0001)
        #expect(r.mem == 0.5)
        #expect(r.hasDisk && r.diskLow)
        #expect(abs(r.disk - 0.96) < 0.0001)
        #expect(ScreensLogic.reading(.null).hasDisk == false)
    }
}
