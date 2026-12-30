import Foundation
import Testing
@testable import Switchboard

/// Operator (OPS-001..006): its deep links, its text with no way out of the app, its transcript's
/// rows, and what its stream does to the conversations, the badge and the open transcript.
@MainActor
struct OperatorTests {
    static func ev(_ id: Int64, _ type: String, _ p: JSON, thread: String = "oc_1", ts: Int64 = 0) -> StreamEvent {
        StreamEvent(id: id, threadID: thread, type: type, payload: p, ts: ts)
    }

    @Test func deepLinks() {
        #expect(OperatorLinks.deepLink("switchboard:settings/operator")?.tab == "operator")
        #expect(OperatorLinks.deepLink("switchboard:settings/nope") == nil)
        let p = OperatorLinks.deepLink("switchboard:project/pj_abc/models")
        #expect(p?.kind == .project && p?.id == "pj_abc" && p?.section == "models")
        #expect(OperatorLinks.deepLink("switchboard:project/abc/models") == nil)
        #expect(OperatorLinks.deepLink("switchboard:project/pj_abc/secrets") == nil)
        #expect(OperatorLinks.deepLink("switchboard:machine/local")?.kind == .machine)
        #expect(OperatorLinks.deepLink("switchboard:chat/t123")?.id == "t123")
        #expect(OperatorLinks.deepLink("switchboard:chat/x123") == nil)
        #expect(OperatorLinks.deepLink("switchboard:chat/t1?text=hi") == nil)
        let d = OperatorLinks.deepLink("switchboard:draft/t9?text=Please%20retry+now")
        #expect(d?.kind == .draft && d?.text == "Please retry now")
        #expect(OperatorLinks.deepLink("switchboard:draft/t9?text=a&x=b") == nil)
        // a draft's text is what the user reads before sending: nothing that hides or reorders it
        #expect(OperatorLinks.deepLink("switchboard:draft/t9?text=ab%E2%80%AEc%00d%1B%0Ae%09f%E2%81%A6g%E2%80%8Fh")?.text == "abcd\ne\tfgh")
        for bad in ["switchboard:draft/t9", "switchboard:draft/t9?text=", "switchboard:draft/t9?text=+++", "switchboard:draft/t9?body=a",
                    "switchboard:draft/t9?text=%E2%80%AE%00", "switchboard:settings/models/x", "switchboard:settings/models?x=1", "switchboard:chat/t9%0A",
                    "switchboard:chat/t9\n", "switchboard:settings/%6Dodels", "switchboard:/settings/models", " switchboard:settings/models"] {
            #expect(OperatorLinks.deepLink(bad) == nil, "\(bad)")
        }
        #expect(OperatorLinks.deepLink("switchboard://settings/models") == nil)
        #expect(OperatorLinks.deepLink("https://example.com") == nil)
        #expect(OperatorLinks.deepLink("switchboard:machine/../x") == nil)
    }

    @Test func textStaysInTheApp() {
        let (md, links) = OperatorLinks.prepare("See [the models](switchboard:settings/models) and [docs](https://example.com/a), ![img](https://x/y.png) <https://z.org> switchboard:chat/t42.")
        #expect(md.contains("**the models**"))
        #expect(!md.contains("](https"))
        #expect(md.contains("docs (https:\u{2060}//example.com/a)"))
        #expect(md.contains("img"))
        #expect(!md.contains("y.png"))
        #expect(md.contains("https:\u{2060}//z.org"))
        #expect(links.map(\.href) == ["switchboard:settings/models", "switchboard:chat/t42"])
        // (each link once)
        #expect(OperatorLinks.prepare("[a](switchboard:machine/m1) [b](switchboard:machine/m1)").1.count == 1)
    }

    @Test func rows() {
        let evs = [
            Self.ev(1, "user_message", ["text": "Run a health check"]),
            Self.ev(2, "run_started", [:]),
            Self.ev(3, "tool_call", ["id": "c1", "title": "Read the machines", "status": "completed", "kind": "file"]),
            Self.ev(4, "assistant_text", ["message_id": "m1", "text": "All good."]),
            Self.ev(5, "op_health", ["areas": [["area": "machines", "level": "warn", "text": "1 offline"]], "took_ms": 1200]),
            Self.ev(6, "op_proposal", ["id": "op_1", "state": "waiting", "title": "Rename"]),
            Self.ev(7, "op_proposal", ["id": "op_1", "state": "applied", "title": "Rename"]),
            Self.ev(8, "run_finished", ["reason": "cap"]),
            Self.ev(9, "file_changed", ["path": "/etc/passwd"]),
        ]
        let r = OperatorTranscript.build(evs)
        #expect(r.map(\.kind) == [.user, .steps, .assistant, .health, .proposal, .note])
        #expect(r[1].steps.first?.title == "Read the machines")
        #expect(r[4].meta["state"].string == "applied")
        #expect(r[5].text == "Stopped at a limit")
        // deltas stream into one row; the stored text replaces it
        let live = [Self.ev(0, "assistant_delta", ["message_id": "m2", "text": "Hel"]), Self.ev(0, "assistant_delta", ["message_id": "m2", "text": "lo"]),
                    Self.ev(0, "tool_progress", ["id": "c2", "title": "Reading"])]
        let r2 = OperatorTranscript.build([], live: live, running: true)
        #expect(r2.first?.text == "Hello" && r2.first?.streaming == true)
        #expect(r2.last?.steps.first?.status == "running")
        // a step under way when the turn is over: ended with it
        #expect(OperatorTranscript.build([], live: live, running: false).last?.steps.first?.status == "completed")
    }

    @Test func words() {
        #expect(OperatorTranscript.kindName("set_model_label") == "A model's display name")
        #expect(OperatorTranscript.kindName("set_new_thing") == "New thing")
        #expect(OperatorTranscript.stateWord("stale") == "Not applied: something changed since")
        #expect(OperatorTranscript.areaName("backups") == "Backups")
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let cal = Calendar.current
        let tomorrow9 = cal.date(bySettingHour: 9, minute: 0, second: 0, of: cal.date(byAdding: .day, value: 1, to: now)!)!
        #expect(OperatorTranscript.due(Int64(tomorrow9.timeIntervalSince1970 * 1000), now: now) == "tomorrow 09:00")
        #expect(OperatorChangeCard.value(.number(4096)) == "4096")
        #expect(OperatorChangeCard.value(["a", "b"]) == "a, b")
        #expect(OperatorChangeCard.value(.null) == "")
    }

    /// A step's reasoning stored after its text sits above it, where its thinking showed, not under the answer.
    @Test func reasoningStoredAfterText() {
        let evs = [Self.ev(1, "user_message", ["text": "Hi"]),
                   Self.ev(2, "assistant_text", ["message_id": "m1", "text": "Here it is."]),
                   Self.ev(3, "reasoning", ["message_id": "m1", "text": "Thinking about it"])]
        let r = OperatorTranscript.build(evs)
        #expect(r.map(\.kind) == [.user, .reasoning, .assistant])
        #expect(r.filter { $0.kind == .reasoning }.count == 1)
    }

    /// The desktop's sequence (5d11bae5): the stored reasoning of a step comes while its text
    /// still streams. One thought row above the text, its text not doubled, and the same rows
    /// history gives.
    @Test func lateReasoningWhileTextStreams() {
        let stored = [
            Self.ev(1, "user_message", ["text": "Is anything stuck?"]),
            Self.ev(2, "run_started", [:]),
            Self.ev(3, "reasoning", ["message_id": "om_1", "text": "I should look."]),
            Self.ev(4, "assistant_text", ["message_id": "om_1", "text": "Let me look at the chats."]),
            Self.ev(5, "tool_call", ["id": "c1", "kind": "operator", "title": "List chats", "status": "completed"]),
            Self.ev(6, "reasoning", ["message_id": "om_2", "text": "Nothing is."]),
            Self.ev(7, "assistant_text", ["message_id": "om_2", "text": "Nothing is stuck."]),
            Self.ev(8, "run_finished", ["reason": "done"]),
        ]
        let live = [Self.ev(0, "reasoning_delta", ["message_id": "om_2", "text": "Nothing"]),
                    Self.ev(0, "assistant_delta", ["message_id": "om_2", "text": "Nothing is stuck"])]
        let mid = OperatorTranscript.build(Array(stored.prefix(6)), live: live, running: true)
        #expect(mid.filter { $0.kind == .reasoning && $0.id == "rom_2" }.count == 1)
        #expect(mid.first { $0.id == "rom_2" }?.text == "Nothing is.")
        #expect(mid.last?.kind == .assistant)
        #expect(mid.last?.text == "Nothing is stuck")
        let done = OperatorTranscript.build(stored, live: live, running: false)
        let history = OperatorTranscript.build(stored)
        #expect(done.map(\.kind) == history.map(\.kind))
        #expect(done.last { $0.kind == .assistant }?.text == "Nothing is stuck.")
    }

    @Test func stream() {
        let op = OperatorStore()
        op.openForTests("oc_1", conversations: [["id": "oc_1", "updated": 10, "waiting": 0], ["id": "oc_2", "updated": 5, "waiting": 1]])
        #expect(op.waiting == 1)
        // a conversation never goes back to an older state
        op.handle(Self.ev(1, "op_conversation", ["id": "oc_1", "updated": 20, "waiting": 2, "running": true], thread: ""))
        op.handle(Self.ev(2, "op_conversation", ["id": "oc_1", "updated": 15, "waiting": 0], thread: ""))
        #expect(op.waiting == 3 && op.running)
        #expect(op.list.first?["id"].string == "oc_1")
        // the open conversation's rows; another's and a chat's rows aren't taken
        op.handle(Self.ev(3, "user_message", ["text": "hi"]))
        op.handle(Self.ev(4, "user_message", ["text": "other"], thread: "oc_2"))
        op.handle(Self.ev(5, "pull_request", ["url": "https://x"]))
        op.handle(Self.ev(3, "user_message", ["text": "hi again"]))  // (seen already)
        #expect(op.rows.map(\.text) == ["hi"])
        op.handle(Self.ev(0, "assistant_delta", ["message_id": "m1", "text": "Wor"]))
        #expect(op.rows.last?.text == "Wor")
        op.handle(Self.ev(6, "assistant_text", ["message_id": "m1", "text": "Working."]))
        #expect(op.rows.map(\.text) == ["hi", "Working."])
        // a stopped turn keeps what it had written
        op.handle(Self.ev(0, "assistant_delta", ["message_id": "m2", "text": "Half"]))
        op.handle(Self.ev(0, "tool_progress", ["id": "c9", "title": "Reading"]))
        op.handle(Self.ev(60, "run_finished", ["reason": "stopped"]))
        #expect(op.rows.map(\.text) == ["hi", "Working.", "Half", "Stopped"])
        #expect(!op.rows.contains { $0.kind == .steps })
        // one deleted; then all of them: the open one goes, a new one in its place
        op.handle(Self.ev(70, "op_conversation_deleted", ["id": "oc_2"], thread: ""))
        #expect(op.conversations["oc_2"] == nil && op.convID == "oc_1")
        op.handle(Self.ev(80, "op_conversation_deleted", ["id": "*"], thread: "", ts: 0))
        #expect(op.conversations.isEmpty && op.convID.isEmpty && op.rows.isEmpty)
        // settings from the live stream
        op.handle(Self.ev(90, "op_settings", ["enabled": true, "model_id": "m", "model_ok": false], thread: ""))
        #expect(op.blocker.hasPrefix("Operator's model can't be used"))
        op.handle(Self.ev(91, "op_settings", ["enabled": false, "model_id": "m", "model_ok": true], thread: ""))
        #expect(op.blocker.hasPrefix("Operator is off."))
        op.handle(Self.ev(92, "op_settings", ["enabled": true, "model_id": "m", "model_ok": true], thread: ""))
        #expect(op.blocker.isEmpty)
    }
}
