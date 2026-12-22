import AppKit
import Foundation
import Testing
@testable import Switchboard

@Suite struct WorkflowLogicTests {
    static let graph: JSON = ["blocks": [
        ["id": "start", "kind": "start", "title": "Start", "x": 40, "y": 160],
        ["id": "planner1", "kind": "agent", "title": "Planner", "x": 230, "y": 160, "outcomes": [["id": "planned", "label": "Plan ready"]]],
        ["id": "end", "kind": "end", "title": "End", "x": 420, "y": 160, "actions": ["report"]],
    ], "edges": [["id": "e1", "from": "start", "outcome": "start", "to": "planner1"]]]

    @Test func addRoutesFromTheSelected() {
        var g = WFGraph(Self.graph)
        let id = g.add("agent", preset: WFPreset.all[2], after: "planner1", model: "m1")
        #expect(id == "tester1")
        let b = try! #require(g.block(id))
        #expect(b["x"]?.double == 420 && b["y"]?.double == 280)          // (the place to its right is taken: one row down)
        #expect(b["model"]?.string == "m1" && b["workspace"]?.string == "read-only")
        #expect(b["outcomes"]?.array.map { $0["id"].string } == ["pass", "changes"])
        #expect(b["outcomes"]?[0]["guard"].string == "tests_passed")
        #expect(g.edges.last?["from"]?.string == "planner1" && g.edges.last?["outcome"]?.string == "planned" && g.edges.last?["to"]?.string == id)
        #expect(g.edges.last?["id"]?.string == "e2")
        // nothing selected: at the end of the row, unrouted
        let gate = g.add("gate", preset: nil, after: "", model: "")
        #expect(g.block(gate)?["x"]?.double == 610 && g.edges.count == 2)
        #expect(WFGraph.outcomes(g.block(gate)).map(\.id) == ["approve", "changes"])
        g.remove(id)
        #expect(g.block(id) == nil && !g.edges.contains { $0["to"]?.string == id })
        g.remove("start")                                                // never the start
        #expect(g.block("start") != nil)
        // fields this app doesn't edit go back untouched
        #expect(g.json["blocks"][2]["actions"].strings == ["report"])
    }

    @Test func loopCycle() {
        var g = WFGraph(Self.graph)
        g.cycleLoop("e1")
        #expect(g.edges[0]["back"]?.bool == true && g.edges[0]["max"]?.int == 3)
        for _ in 0..<7 { g.cycleLoop("e1") }
        #expect(g.edges[0]["max"]?.int == 10)
        g.cycleLoop("e1")
        #expect(g.edges[0]["back"] == nil && g.edges[0]["max"] == nil)
    }

    @Test func runReading() {
        let steps: [JSON] = [["id": "s1", "block_id": "planner1", "generation": 0, "pass": 1, "status": "done"],
                             ["id": "s2", "block_id": "planner1", "generation": 1, "pass": 2, "status": "running"],
                             ["id": "s3", "block_id": "tester", "generation": 0, "pass": 1, "status": "done", "stale_by": "s9"]]
        let latest = WorkflowLogic.latest(steps)
        #expect(latest["planner1"]?["id"].string == "s2")
        #expect(WorkflowLogic.state(latest["tester"]) == "outdated" && WorkflowLogic.state(nil) == "")
        let run: JSON = ["graph": ["blocks": [["id": "planner1", "kind": "agent", "title": "Planner"], ["id": "tester", "kind": "agent", "title": "Tester"],
                                              ["id": "start", "kind": "start"]]],
                         "steps": .array(steps + [["id": "s4", "block_id": "planner1", "status": "done"]])]
        let p = WorkflowLogic.progress(run)
        #expect(p.done == 1 && p.of == 2 && p.now == ["Planner"])
        #expect(WorkflowLogic.newestFirst([["id": "a", "created": 1], ["id": "b", "created": 5]]).map { $0["id"].string } == ["b", "a"])
    }

    @Test func dollarPicker() {
        #expect(WorkflowLogic.dollarQuery("$") == "")
        #expect(WorkflowLogic.dollarQuery("$Feat") == "feat")
        #expect(WorkflowLogic.dollarQuery("$feature-dev x") == nil)
        #expect(WorkflowLogic.dollarQuery("say $x") == nil)
        let ws: [JSON] = [["slug": "bugfix", "name": "Bug fix"], ["slug": "feature-dev", "name": "Feature dev"], ["slug": "dev-docs", "name": "Docs"]]
        #expect(WorkflowLogic.matches(ws, "dev").map { $0["slug"].string } == ["dev-docs", "feature-dev"])
        #expect(WorkflowLogic.matches(ws, "bug").map { $0["slug"].string } == ["bugfix"])
        let t = try! #require(WorkflowLogic.typed("$feature-dev  Add the\npayment step "))
        #expect(t.slug == "feature-dev" && t.task == "Add the\npayment step")
        #expect(WorkflowLogic.typed("$feature-dev")?.task == "")
        #expect(WorkflowLogic.typed("hello $x") == nil)
        #expect(WorkflowLogic.typed("$Feature") == nil)
    }

    @Test func proposalLines() {
        #expect(WorkflowLogic.changeMark("added block Tester (agent)") == "+")
        #expect(WorkflowLogic.changeMark("new workflow \"x\": 3 blocks, 2 edges") == "+")
        #expect(WorkflowLogic.changeMark("removed block Docs") == "-")
        #expect(WorkflowLogic.changeMark("changed block Planner: model") == "~")
        #expect(WorkflowLogic.problemText(["block": "planner1", "message": "outcome planned isn't routed"], Self.graph) == "Planner: outcome planned isn't routed")
        #expect(WorkflowLogic.problemText(["edge": "e7", "message": "points nowhere"], Self.graph) == "e7: points nowhere")
        #expect(ScreensLogic.inboxForm(kind: "approval", action: "workflow_save") == .workflowSave)
    }
}

/// Against a fresh (locked) 1.14+ server (SB_WF_TEST_ADDR, its secret in SB_WF_TEST_SECRET): the
/// calls the Control Room and the editor make, read back as they read them.
@MainActor @Suite(.serialized) struct WorkflowLiveTests {
    nonisolated static let addr = ProcessInfo.processInfo.environment["SB_WF_TEST_ADDR"]

    @Test(.enabled(if: addr != nil)) func controlRoom() async throws {
        _ = NSApplication.shared
        let secret = ProcessInfo.processInfo.environment["SB_WF_TEST_SECRET"]!
        let c = try await BackupVaultLiveTests().claimed(Self.addr!, secret)
        let who = try await c.get("/whoami")
        #expect(who["workflows"].bool == true)
        let p = try await c.call("POST", "/projects", body: ["name": "wf-test"])
        let pid = p["id"].string
        // the Feature dev starter, as "New from Feature dev" makes it
        let w = try await c.call("POST", "/workflows", body: ["project_id": .string(pid), "preset": "feature-dev"])
        let wid = w["id"].string
        #expect(!wid.isEmpty && w["rev"].int == 1)
        let g = WFGraph(w["graph"])
        print("feature-dev:", w["slug"].string, g.blocks.map { $0["id"]?.string ?? "" }, "problems:", w["problems"].array.map { WorkflowLogic.problemText($0, w["graph"]) })
        #expect(g.blocks.contains { $0["kind"]?.string == "gate" } && g.edges.contains { $0["back"]?.bool == true })
        // what the editor does: add a block after the planner, check it, save at the rev it read
        var e = g
        let planner = g.blocks.first { $0["kind"]?.string == "agent" }?["id"]?.string ?? ""
        let nid = e.add("agent", preset: WFPreset.all[4], after: planner, model: "")
        let v = try await c.call("POST", "/workflows/validate", body: ["graph": e.json])
        let msgs = v["problems"].array.map { WorkflowLogic.problemText($0, e.json) }
        print("after add:", msgs)
        #expect(v["problems"].array.contains { $0["block"].string == nid })      // no model, its outcome unrouted
        // round trip: fields this app doesn't edit survive a save
        let saved = try await c.call("PUT", "/workflows/\(wid)", body: ["name": "Feature dev (mac)", "description": "", "graph": e.json, "rev": 1])
        #expect(saved["rev"].int == 2 && saved["name"].string == "Feature dev (mac)")
        #expect(WFGraph(saved["graph"]).block(nid) != nil)
        #expect(!saved["problems"].array.isEmpty)                               // a draft
        // a save at an old rev is refused (the editor's "saved elsewhere")
        do {
            _ = try await c.call("PUT", "/workflows/\(wid)", body: ["name": "x", "description": "", "graph": e.json, "rev": 1])
            Issue.record("a stale save went through")
        } catch AppError.http(let code, _, _) { #expect(code == 409) }
        // a draft can't run
        await #expect(throws: (any Error).self) { _ = try await c.call("POST", "/workflows/\(wid)/runs", body: ["task": "x"]) }
        // back to the starter with a model on every agent block (a subscription's: no network needed)
        let h = BackupVaultLiveTests()
        let prov = try await h.confirmed(c, secret, "POST", "/providers",
                                         ["name": "Claude", "kind": "claude-subscription", "base_url": "", "api_key": "sk-ant-oat01-test"], "Add a model provider")
        let model = try await c.get("/models").array.map(LLMModel.init).first { $0.providerID == prov["provider"]["id"].string && $0.caps.tools != false }?.id ?? ""
        #expect(!model.isEmpty)
        var back = g
        for b in g.blocks where b["kind"]?.string == "agent" { back.set(b["id"]?.string ?? "", "model", .string(model)) }
        let s3 = try await c.call("PUT", "/workflows/\(wid)", body: ["name": "Feature dev", "description": "", "graph": back.json, "rev": 2])
        print("rev 3 problems:", s3["problems"].array.map { $0["message"].string })
        let store = AppStore.shared
        store.client = c
        store.wf.store = store
        store.whoami = who
        await store.wf.reload()
        #expect(store.wf.workflows.contains { $0["id"].string == wid })
        #expect(store.wf.cr["counts"].exists)
        let found = WorkflowLogic.matches(store.wf.workflows, "feat").map { $0["id"].string }
        #expect(found.contains(wid))
        // a run when the starter is runnable (a model on every agent block); this server has none
        #expect(s3["problems"].array.isEmpty)
        // (a run needs the project's default model: without one the server says so, shown as the toast)
        await #expect(throws: (any Error).self) { _ = try await c.call("POST", "/workflows/\(wid)/runs", body: ["task": "x"]) }
        _ = try await h.confirmed(c, secret, "PATCH", "/projects/\(pid)", ["default_model": .string(model)], "Change this project")
        #expect(store.wf.runnable().contains { $0["id"].string == wid })
        await store.wf.startRun(wid, task: "Add a hello endpoint")
        #expect(!store.wf.runID.isEmpty && store.showControlRoom)
        await store.wf.loadRun()
        let run = store.wf.run
        print("run:", run["status"].string, run["steps"].array.map { $0["block_id"].string + ":" + $0["status"].string }, "progress:", WorkflowLogic.progress(run))
        #expect(run["task"].string == "Add a hello endpoint" && !run["steps"].array.isEmpty)
        #expect(store.wf.runs.contains { $0["id"].string == store.wf.runID })
        await store.wf.cancelRun()
        try await Task.sleep(for: .seconds(1))
        await store.wf.loadRun()
        print("after stop:", store.wf.run["status"].string)
        #expect(store.wf.run["status"].string == "cancelled")
        _ = try await c.call("DELETE", "/workflows/\(wid)")
        // (and the machine's storage, as Settings → Machines words it)
        if let st = try? await c.call("GET", "/machines/local/storage", timeout: 180) {
            print("storage:", st["totals"]["tidy"].exists, ScreensLogic.freeText(st["totals"]), "low:", ScreensLogic.lowDisk(free: st["disk"]["free"].int64, total: st["disk"]["total"].int64),
                  "chats:", st["chats"].array.map { $0["state"].string })
            #expect(st["totals"]["tidy"].exists)
        } else { print("storage: not readable here") }
    }
}
