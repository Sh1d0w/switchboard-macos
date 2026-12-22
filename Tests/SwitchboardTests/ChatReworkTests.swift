import Foundation
import Testing
@testable import Switchboard

@MainActor @Suite struct ChatReworkTests {
    @Test func agentRowMeta() {
        // working: steps and the current one, else what it's doing
        #expect(AgentCard.meta(busy: true, finished: false, needs: false, status: "", todos: [(true, nil), (false, "Write tests"), (false, nil)],
                               activity: ("Running", "go test"), model: "Opus") == "1/3 · Write tests")
        #expect(AgentCard.meta(busy: true, finished: false, needs: false, status: "", todos: [], activity: ("Running", "go test"), model: "Opus") == "Running go test")
        // finished: done or reported, by which model
        #expect(AgentCard.meta(busy: false, finished: true, needs: false, status: "reported", todos: [], activity: nil, model: "Opus") == "reported · Opus")
        #expect(AgentCard.meta(busy: false, finished: true, needs: false, status: "done", todos: [], activity: nil, model: "") == "done")
        // needs you: the badge says it
        #expect(AgentCard.meta(busy: false, finished: false, needs: true, status: "", todos: [], activity: nil, model: "Opus") == "")
        #expect(AgentCard.meta(busy: false, finished: false, needs: false, status: "", todos: [], activity: nil, model: "Opus") == "Opus")
    }

    @Test func gitRowsJoin() {
        func r(_ id: String, _ k: Row.Kind) -> Row { Row(id: id, kind: k) }
        let rows = [r("a", .assistant), r("b", .git), r("c", .git), r("d", .git), r("e", .user), r("f", .git)]
        let j = GitJoin.of(rows)
        #expect(j["b"]!.prev == false && j["b"]!.next == true)
        #expect(j["c"]!.prev && j["c"]!.next)
        #expect(j["d"]!.prev && !j["d"]!.next)
        #expect(j["f"] == nil && j["a"] == nil)
    }
}

@Suite struct PlanSummaryTests {
    func t(_ c: String, _ s: String) -> TodoItem { TodoItem(id: c, content: c, status: s) }

    @Test func ribbonWords() {
        let p = PlanSummary(team: false, items: [t("a", "completed"), t("b", "in_progress"), t("c", "pending"), t("d", "cancelled")])
        #expect(p.stepText == "b")
        #expect(p.statusText == "Step 2 of 3 · 1 dropped")
        let q = PlanSummary(team: false, items: [t("a", "completed"), t("b", "pending"), t("c", "pending")])
        #expect(q.stepText == "b" && q.statusText == "Step 2 of 3 · 1 done")
        let done = PlanSummary(team: false, items: [t("a", "completed"), t("b", "completed")])
        #expect(done.stepText == "All done" && done.statusText == "All 2 done" && done.allDone)
        let dropped = PlanSummary(team: false, items: [t("a", "cancelled")])
        #expect(dropped.stepText == "Every step dropped" && dropped.statusText == "1 dropped")
        let team = PlanSummary(team: true, items: [t("x", "completed"), t("y", "in_progress")])
        #expect(team.statusText == "1 of 2 agents done")
    }
}
