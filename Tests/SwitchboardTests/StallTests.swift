import Foundation
import Testing
@testable import Switchboard

/// A chat waits for its model (CHAT-018), a running command shows its time (CHAT-019), and Send
/// now waits for a command (CHAT-014).
@MainActor @Suite(.serialized) struct StallTests {
    private func thread(_ id: String, status: String, wait: Bool = false) -> JSON {
        var o: [String: JSON] = ["id": .string(id), "project_id": "pj_s", "parent_id": "t_lead", "kind": "sub",
                                 "status": .string(status), "updated": 1]
        if wait { o["model_wait"] = ["since": 5, "error": "connection refused"] }
        return .object(o)
    }

    @Test func aWaitingChatIsNotFailed() {
        let w = ChatThread(thread("t1", status: "error", wait: true))
        #expect(w.waitsForModel)
        let store = AppStore.shared
        store.threads["t1"] = w
        #expect(store.stateOf(w) == .waiting)
        #expect(AgentState.waiting.word == "waiting for the model")
        #expect(StatusPill.word(.waiting) == "Waiting")
        // a plain error is an error; archived or done, a wait is over
        #expect(store.stateOf(ChatThread(thread("t2", status: "error"))) == .error)
        var archived = w; archived.archived = true
        #expect(!archived.waitsForModel)
        var done = w; done.doneBy = "user"
        #expect(!done.waitsForModel)
        store.threads["t1"] = nil
    }

    @Test func statusEventsStartAndEndTheWait() {
        let store = AppStore.shared
        store.threads["t3"] = ChatThread(thread("t3", status: "running"))
        func status(_ p: JSON) { store.handle(StreamEvent(threadID: "t3", type: "status", payload: p, ts: 10)) }
        status(["status": "error", "model_wait": ["since": 5, "error": "refused"]])
        #expect(store.threads["t3"]?.waitsForModel == true)
        // a thread event doesn't carry it: the wait stays as the record said
        store.handle(StreamEvent(threadID: "t3", type: "thread", payload: thread("t3", status: "error"), ts: 11))
        #expect(store.threads["t3"]?.waitsForModel == true)
        // any other status ends it
        status(["status": "idle"])
        #expect(store.threads["t3"]?.modelWait.exists == false)
        store.threads["t3"] = nil
    }

    @Test func theTranscriptSaysItWaitsQuietly() {
        var t = TurnBuilder()
        t.add("error", ["kind": "model_unreachable", "provider": "pv", "message": "The model couldn't be reached (refused). This chat waits for it."])
        t.add("error", ["message": "Something else broke"])
        t.add("interrupt_deferred", ["events": [7], "command": ["id": "c1", "title": "bin/test\n --all", "since": 1]])
        var b = TranscriptBuilder(tidy: true, threadID: t.thread, mcpNames: [:], queued: [])
        let rows = b.build(t.events, overlay: LiveOverlay(), working: false)
        #expect(rows.count == 3)
        #expect(rows[0].kind == .system && rows[0].icon == "unplug")
        #expect(rows[1].kind == .error)
        #expect(rows[2].kind == .system && rows[2].icon == "deferred")
        #expect(rows[2].title == "Your message reaches the agent when its command ends: bin/test --all")
        #expect(rows[2].payload["events"].array.map(\.int64) == [7])
    }

    @Test func runTimes() {
        #expect(ChatSession.runTime(-5) == "0s")
        #expect(ChatSession.runTime(59_999) == "59s")
        #expect(ChatSession.runTime(130_000) == "2m 10s")
        #expect(ChatSession.runTime(3_725_000) == "1h 2m")
    }

    @Test func theRunningCommand() {
        let store = AppStore.shared
        let chat = ChatSession(store: store, threadID: "t4")
        // pending: it may wait for the user's permission, not running yet
        chat.commandEvent("tool_progress", ["id": "c1", "kind": "execute", "status": "pending", "title": "bin/test", "since": 1000])
        #expect(chat.command == nil)
        chat.commandEvent("tool_progress", ["id": "c1", "kind": "execute", "status": "in_progress", "title": "bin/test", "since": 1000])
        chat.commandEvent("tool_progress", ["id": "c2", "kind": "execute", "status": "in_progress", "title": "npm run build", "since": 2000])
        // the one running longest
        #expect(chat.command?.id == "c1")
        #expect(chat.command?.stage == "Running")
        // its since stays as first said, its title as last said
        chat.commandEvent("tool_progress", ["id": "c1", "kind": "execute", "status": "in_progress", "title": "bin/test --all", "since": 9000])
        #expect(chat.command?.since == 1000)
        let line = chat.commandLine(now: Date(timeIntervalSince1970: (1000 + 130_000 - Double(store.clockOffset ?? 0)) / 1000))
        #expect(line.hasSuffix("· 2m 10s"))
        chat.commandEvent("tool_call", ["id": "c1", "status": "completed"])
        #expect(chat.command?.id == "c2")
        // a turn's end ends them all
        chat.commandEvent("run_finished", .object([:]))
        #expect(chat.command == nil)
        chat.close()
    }

    @Test func aMachineCopyingTheRepositories() {
        let copy = StartPhase(["phase": "workspace", "done": 7, "total": 21, "bytes": 96_468_992, "machine": "M3", "remote": true])
        #expect(copy.copying)
        #expect(StartWords.pill(copy) == "Copying repositories 7/21")
        #expect(StartWords.line("workspace", copy) == "Copying the repositories to M3")
        #expect(StartCard.shows(copy, now: 0))
        let plain = StartPhase(["phase": "workspace"])
        #expect(!plain.copying)
        #expect(StartWords.pill(plain) == "Preparing workspace")
        #expect(!StartCard.shows(plain, now: 0))
    }

    @Test func whereTheImageWasBuilt() {
        #expect(ProjectEditor.builtOn(["build_machine": "local", "build_seconds": 125]) == "Built on the server · 2 min")
        #expect(ProjectEditor.builtOn(["build_machine": "m_1", "build_machine_name": "GMKtec M3", "build_seconds": 40]) == "Built on GMKtec M3 · 40 s")
        #expect(ProjectEditor.builtOn(["build_machine": "m_1", "build_machine_name": "GMKtec M3"]) == "Built on GMKtec M3")
        #expect(ProjectEditor.builtOn(.object([:])) == nil)   // an older server
        #expect(ProjectEditor.duration(3_900) == "1 h 5 min")
        #expect(ProjectEditor.buildingWords(["build_machine": "local"]) == "Building on the server…")
        #expect(ProjectEditor.buildingWords(["build_machine": "m_1", "build_machine_name": "M3"]) == "Building on M3…")
        #expect(ProjectEditor.buildingWords(.object([:])) == "Building…")
    }

    @Test func aClearedBranchIsSent() {
        #expect(Repo(name: "a", url: "u").json["branch"].exists)
        #expect(Repo(name: "a", url: "u", branch: "develop").json["branch"].string == "develop")
    }
}
