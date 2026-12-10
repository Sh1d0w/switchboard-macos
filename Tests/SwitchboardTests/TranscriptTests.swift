import Foundation
import Testing
@testable import Switchboard

/// Builds a stored turn the way the server stores it.
struct TurnBuilder {
    var thread = "th_h"
    var events: [StreamEvent] = []
    var base: Int64 = 1_700_000_000_000

    mutating func add(_ type: String, _ p: JSON = .object([:])) {
        let id = Int64(events.count + 1)
        events.append(StreamEvent(id: id, threadID: thread, type: type, payload: p, ts: base + id * 1000))
    }
    mutating func tool(_ id: String, _ kind: String, _ title: String) {
        add("tool_call", ["id": .string(id), "kind": .string(kind), "title": .string(title), "status": "completed"])
    }
    mutating func say(_ id: String, _ text: String) {
        add("assistant_text", ["message_id": .string(id), "text": .string(text)])
    }
}

private func rows(_ t: TurnBuilder, tidy: Bool = true) -> [Row] {
    var b = TranscriptBuilder(tidy: tidy, threadID: t.thread, mcpNames: [:], queued: [])
    return b.build(t.events, overlay: LiveOverlay(), working: false)
}

/// The desktop's `narratedTurn()` (switchboard_tests.cpp): a small model narrating every call.
private func narratedTurn() -> TurnBuilder {
    var t = TurnBuilder()
    t.add("agent_message", ["from": "th_lead", "to": "th_h", "kind": "task",
                            "text": "Add an `abs_` function to calc.py with a test. Don't change `neg`."])
    t.add("run_started")
    t.add("reasoning", ["message_id": "r1"])
    t.tool("c1", "read", "calc.py")
    t.tool("c2", "read", "test_calc.py")
    t.say("m1", "Repo is clear: `calc.py` with simple functions, `test_calc.py` with pytest tests. I'll extend both.")
    t.tool("c3", "edit", "calc.py")
    t.say("m2", "Now the test. I'll extend the existing `test_calc.py` following its conventions.")
    t.tool("c4", "edit", "test_calc.py")
    t.tool("c5", "execute", "pip install pytest")
    t.say("m3", "pytest installed. Running the tests now.")
    t.tool("c6", "execute", "pytest -q")
    t.say("m4", "All 6 tests pass including `test_abs`. Let me verify my diff touches only abs_ (nothing related to neg), then commit.")
    t.tool("c7", "execute", "git diff --stat")
    t.tool("c8", "execute", "git commit -am \"Add abs_\"")
    t.say("m5", "Tree is clean, tests pass. Reporting now.")
    t.add("agent_message", ["from": "th_h", "to": "th_lead", "kind": "report",
                            "text": "Added `abs_(x)` to `calc.py`, with `test_abs` in `test_calc.py`."])
    t.tool("c9", "other", "switchboard_report")
    t.say("m6", "Task complete — reported to the orchestrator.")
    t.add("status", ["status": "idle"])
    t.add("run_finished")
    return t
}

@Suite struct NarrationTests {
    @Test(arguments: [
        ("pytest installed. Running the tests now.", true),
        ("Now `calc.py`: **two** functions.\nThen the tests.", true),
        ("Costs 5 - 3 = 2, see #12 and 1.5x faster.", true),
        ("#tag and a|b are fine", true),
        ("Is it fine? Yes, going on.", true),
        ("Found:\n- a bug in a.go", false),
        ("Found:\n* a bug", false),
        ("Then:\n\t+ more", false),
        ("Steps:\n1. build\n2. test", false),
        ("1)\tbuild", false),
        ("## Status", false),
        ("#\nStatus", false),
        ("Run:\n```\nmake\n```", false),
        ("~~~\nmake\n~~~", false),
        ("> quoted", false),
        ("| a | b |", false),
        ("a | b\n---|---\n1 | 2", false),
        ("a | b\n:--- | ---:", false),
        ("a|b\nx |  :---", false),
        ("Shall I also update the docs?", false),
        ("   ", false),
    ])
    func contractTable(text: String, narration: Bool) {
        #expect(Steps.isNarration(text) == narration)
    }

    @Test func lengthLimit() {
        #expect(Steps.isNarration(String(repeating: "a", count: 280)))
        #expect(!Steps.isNarration(String(repeating: "a", count: 281)))
        #expect(Steps.isNarration("  " + String(repeating: "a", count: 280) + "\n"))
        // UTF-16 units, not characters: 141 emoji are 282 units
        #expect(!Steps.isNarration(String(repeating: "😀", count: 141)))
    }

    @Test func mayMakeRow() {
        #expect(Steps.mayMakeRow(title: "switchboard_ask_user", kind: "other"))
        #expect(Steps.mayMakeRow(title: "switchboard_spawn_agent", kind: "other"))
        #expect(Steps.mayMakeRow(title: "switchboard_advise", kind: "other"))
        #expect(!Steps.mayMakeRow(title: "switchboard_wait_for_messages", kind: "other"))
        #expect(!Steps.mayMakeRow(title: "switchboard_spawn_agent", kind: "execute"))
        #expect(!Steps.mayMakeRow(title: "todowrite", kind: "other"))
    }

    @Test func narratedTurnFoldsIntoOneWorkRow() {
        let r = rows(narratedTurn())
        let kinds = r.map(\.kind)
        #expect(kinds == [.agentMessage, .work, .assistant, .agentMessage], "\(kinds)")
        guard r.count == 4, let w = r[1].work else { return }
        #expect(w.steps == 8)
        #expect(w.notes.count == 4)
        #expect(w.notes.first?.hasPrefix("Repo is clear") == true)
        #expect(w.caption == "All 6 tests pass including test_abs. Let me verify my diff touches only abs_ (nothing related to neg), then commit.")
        #expect(r[2].text == "Tree is clean, tests pass. Reporting now.")
        #expect(r[3].saidAfter == "Task complete — reported to the orchestrator.")
    }

    @Test func debugViewKeepsEveryText() {
        let r = rows(narratedTurn(), tidy: false)
        #expect(r.filter { $0.kind == .assistant }.count == 6)
    }

    @Test func lastLineUnfoldsWhenNothingFollows() {
        // "Done: merged, 6 tests pass." then a todowrite and the turn's end: a message
        var t = TurnBuilder()
        t.add("user_message", ["text": "go"])
        t.add("run_started")
        t.tool("c1", "read", "a.go")
        t.say("m1", "Done: merged, 6 tests pass.")
        t.tool("c2", "other", "todowrite")
        t.add("run_finished")
        // it unfolds: the run before it, the message, then the steps after it (rule 5)
        let r = rows(t)
        #expect(r.map(\.kind) == [.user, .work, .assistant, .work], "\(r.map(\.kind))")
        #expect(r.first { $0.kind == .assistant }?.text == "Done: merged, 6 tests pass.")
    }

    @Test func earlierLineStaysFoldedWhenAMessageFollows() {
        // narration A → tool → narration B (last text) → run_finished: A stays a line, B a message
        var t = TurnBuilder()
        t.add("user_message", ["text": "go"])
        t.add("run_started")
        t.say("m1", "Reading the code first.")
        t.tool("c1", "read", "a.go")
        t.say("m2", "All good.")
        t.add("run_finished")
        let r = rows(t)
        #expect(r.map(\.kind) == [.user, .work, .assistant], "\(r.map(\.kind))")
        #expect(r.first(where: { $0.kind == .work })?.work?.notes == ["Reading the code first."])
    }

    @Test func questionIsNeverFolded() {
        var t = TurnBuilder()
        t.add("user_message", ["text": "go"])
        t.add("run_started")
        t.say("m1", "Shall I also update the docs?")
        t.tool("c1", "read", "a.go")
        t.add("run_finished")
        #expect(rows(t).contains { $0.kind == .assistant && $0.text == "Shall I also update the docs?" })
    }
}

@Suite struct FormatTests {
    @Test func tokens() {
        #expect(Steps.tokens(999) == "999")
        #expect(Steps.tokens(54_200) == "54.2k")
        #expect(Steps.tokens(99_949) == "99.9k")
        #expect(Steps.tokens(99_950) == "100k")
        #expect(Steps.tokens(150_000) == "150k")
        #expect(Steps.tokens(999_499) == "999k")
        #expect(Steps.tokens(999_500) == "1.0M")
        #expect(Steps.tokens(1_200_000) == "1.2M")
        #expect(Steps.tokens(9_949_999) == "9.9M")
        #expect(Steps.tokens(9_950_000) == "10M")
        #expect(Steps.tokens(12_000_000) == "12M")
    }

    @Test func k() {
        #expect(Steps.k(999) == "999")
        #expect(Steps.k(1_500) == "2k")
        #expect(Steps.k(999_499) == "999k")
        #expect(Steps.k(999_500) == "1.0M")
        #expect(Steps.k(9_950_000) == "10M")
    }

    @Test func docBoxNormalises() {
        let b = DocComments.norm(CGRect(x: 0.125, y: 0, width: 0.875, height: 1))
        #expect(b?.0 == 13 && b?.2 == 87)
        #expect(DocComments.norm(CGRect(x: 0.5, y: 0.5, width: 0.001, height: 0.3)) == nil)
        #expect(DocComments.norm(nil) == nil)
        let over = DocComments.norm(CGRect(x: 0.9, y: 0.9, width: 0.5, height: 0.5))
        #expect(over.map { $0.0 + $0.2 } == 100)
    }

    @Test func docMessage() {
        let m = DocComments.message(name: "Q3 [draft].pdf", unit: "page", page: 2, box: nil, path: "/w/Q3.pdf", comment: " Fix this \n")
        #expect(m == "Feedback on Q3 draft.pdf, page 2 (`sbdoc text '/w/Q3.pdf' --pages 2`):\n\nFix this")
    }
}

@Suite struct HighlightTests {
    @Test func nonASCIINumbersDontHang() {
        let src = "x = ½ + ² - ٣ ① 三 0x1F 3.5"
        let out = String(Highlighter.highlight(src, language: "python").characters)
        #expect(out == src)
    }
}

@Suite struct StreamingRowTests {
    /// A reply as it streams, then as stored: the same row id, so the view carries on in place.
    @Test func finishedMessageKeepsTheStreamingRowsID() {
        var t = TurnBuilder()
        t.add("user_message", ["text": "hi"])
        t.add("run_started")
        var o = LiveOverlay()
        o.texts["m1"] = (text: "Hello th", order: 1)
        var b = TranscriptBuilder(tidy: true, threadID: t.thread, mcpNames: [:], queued: [])
        let live = b.build(t.events, overlay: o, working: true)
        let streaming = live.last { $0.kind == .assistant }
        #expect(streaming?.streaming == true)
        #expect(streaming?.id == "s:m1")

        t.say("m1", "Hello there.")
        var b2 = TranscriptBuilder(tidy: true, threadID: t.thread, mcpNames: [:], queued: [])
        let done = b2.build(t.events, overlay: LiveOverlay(), working: false)
        let final = done.last { $0.kind == .assistant }
        #expect(final?.streaming == false)
        #expect(final?.id == "s:m1")
        #expect(final?.text == "Hello there.")
    }

    /// Two stored messages that share a message id still get distinct row ids.
    @Test func repeatedMessageIDsStayDistinct() {
        var t = TurnBuilder()
        t.add("user_message", ["text": "hi"])
        t.say("m1", "First part, said once and long enough to stand as its own message for the user.")
        t.add("user_message", ["text": "and?"])
        t.say("m1", "Second part, also long enough to stand as its own message for the user to read.")
        let ids = rows(t).filter { $0.kind == .assistant }.map(\.id)
        #expect(ids.count == 2)
        #expect(Set(ids).count == 2)
    }

    @Test func typerCatchesUpAndEnds() async {
        await MainActor.run {
            let typer = Typer(live: true)
            let start = Date()
            var shown = typer.text("Hello world, this is a reply.", streaming: true, at: start)
            #expect(shown.isEmpty)
            shown = typer.text("Hello world, this is a reply.", streaming: true, at: start.addingTimeInterval(0.05))
            #expect(!shown.isEmpty && shown.count < 29)
            var at = start
            for _ in 0..<40 { at = at.addingTimeInterval(0.05); shown = typer.text("Hello world, this is a reply.", streaming: false, at: at) }
            #expect(shown == "Hello world, this is a reply.")
        }
    }
}
