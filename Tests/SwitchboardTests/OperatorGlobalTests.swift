import AppKit
import Foundation
import Network
import SwiftUI
import Testing
@testable import Switchboard

/// Operator's routes on 127.0.0.1, as a server with one Operator over every project has them: what
/// was asked is recorded, `answer` may take a request first.
final class FakeOperatorServer: @unchecked Sendable {
    struct Req { var method: String; var path: String; var body: Data; var confirm: String
        var json: JSON { (try? JSON(data: body)) ?? .null } }
    private let listener: NWListener
    private let queue = DispatchQueue(label: "fake-operator")
    private let lock = NSLock()
    private var _reqs: [Req] = []
    private var made = 0
    private var _answer: (Req) -> (Int, JSON)? = { _ in nil }
    var answer: (Req) -> (Int, JSON)? {
        get { lock.lock(); defer { lock.unlock() }; return _answer }
        set { lock.lock(); _answer = newValue; lock.unlock() }
    }
    var reqs: [Req] { lock.lock(); defer { lock.unlock() }; return _reqs }
    func asked(_ method: String, _ path: String) -> [Req] { reqs.filter { $0.method == method && $0.path.split(separator: "?")[0] == path } }

    init() throws {
        listener = try NWListener(using: .tcp, on: .any)
        listener.newConnectionHandler = { [weak self] c in guard let self else { return }; c.start(queue: self.queue); self.read(c, Data()) }
        let ready = DispatchSemaphore(value: 0)
        listener.stateUpdateHandler = { if case .ready = $0 { ready.signal() } }
        listener.start(queue: queue)
        _ = ready.wait(timeout: .now() + 5)
    }
    var base: URL { URL(string: "http://127.0.0.1:\(listener.port!.rawValue)")! }
    func stop() { listener.cancel() }

    static func sha(_ name: String) -> String {
        let h = name.utf8.reduce(UInt64(7)) { $0 &* 131 &+ UInt64($1) }
        return String(repeating: String(format: "%016lx", h), count: 4)
    }

    private func read(_ c: NWConnection, _ have: Data) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { [weak self] d, _, done, err in
            guard let self else { return }
            var buf = have
            if let d { buf.append(d) }
            if let end = buf.range(of: Data("\r\n\r\n".utf8)) {
                let head = String(decoding: buf[..<end.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
                func header(_ n: String) -> String {
                    head.first { $0.lowercased().hasPrefix(n + ":") }.map { $0.dropFirst(n.count + 1).trimmingCharacters(in: .whitespaces) } ?? ""
                }
                let need = Int(header("content-length")) ?? 0
                let body = Data(buf[end.upperBound...])
                if body.count >= need {
                    let l = head[0].split(separator: " ").map(String.init)
                    self.reply(c, Req(method: l[0], path: l[1].replacingOccurrences(of: "/api/v1", with: ""), body: body, confirm: header("x-switchboard-confirm")))
                    return
                }
            }
            if !done && err == nil { self.read(c, buf) }
        }
    }

    private func reply(_ c: NWConnection, _ r: Req) {
        lock.lock(); _reqs.append(r); let own = _answer; lock.unlock()
        let (status, j) = own(r) ?? usual(r)
        let body = j.data()
        var out = Data("HTTP/1.1 \(status) X\r\nContent-Type: application/json\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n".utf8)
        out.append(body)
        c.send(content: out, completion: .contentProcessed { _ in c.cancel() })
    }

    private func usual(_ r: Req) -> (Int, JSON) {
        let path = String(r.path.split(separator: "?")[0])
        if r.method == "POST" && path == "/operator/conversations" {
            lock.lock(); made += 1; let n = made; lock.unlock()
            return (200, ["id": .string("op_new\(n)"), "scope": "", "scope_name": "Server", "title": "", "updated": .num(1000 + n), "created": .num(1000 + n)])
        }
        if r.method == "POST" && path.hasSuffix("/attachments") {
            let name = URLComponents(string: r.path)?.queryItems?.first { $0.name == "name" }?.value ?? "?"
            var f: [String: JSON] = ["sha": .string(Self.sha(name)), "name": .string(name), "size": .num(r.body.count),
                                     "mime": name.hasSuffix(".png") ? "image/png" : "text/plain"]
            if name.hasSuffix(".zip") { f["note"] = "Operator can't open this file. It can pass it on to an agent." }
            return (201, .object(f))
        }
        if r.method == "GET" && path.hasSuffix("/events") { return (200, []) }
        return (200, ["ok": true])
    }
}

/// One Operator over every project (OPS-002, 005, 008..010): against a server of its own on this Mac.
@MainActor @Suite(.serialized) struct OperatorGlobalTests {
    /// A store on `server`, with the keys /whoami has.
    static func store(_ server: FakeOperatorServer?, _ keys: [String] = ["operator", "operator_global", "operator_files"]) -> AppStore {
        _ = NSApplication.shared
        let s = AppStore()  // (its own: tests running alongside change AppStore.shared)
        if let server { s.client = APIClient(base: server.base) }
        s.whoami = .object(Dictionary(uniqueKeysWithValues: keys.map { ($0, JSON.bool(true)) }))
        s.projects = [Project(["id": "pj_1", "name": "Portal"]), Project(["id": "pj_2", "name": "Docs"])]
        s.threads = [
            "tmain": ChatThread(["id": "tmain", "project_id": "pj_1", "kind": "orchestrator", "title": "Portal", "created": 1]),
            "tfix": ChatThread(["id": "tfix", "project_id": "pj_1", "kind": "chat", "title": "Fix  login", "created": 2]),
        ]
        s.currentProjectID = "pj_1"
        s.op.store = s
        s.op.handle(StreamEvent(id: 0, threadID: "", type: "op_settings", payload: settings, ts: 0))
        return s
    }
    static let settings: JSON = ["enabled": true, "model_id": "pv/qwen", "model_ok": true, "model_local": false]

    static func conv(_ id: String, updated: Int = 10, title: String = "Server health", waiting: Int = 0, readOnly: Bool = false) -> JSON {
        ["id": .string(id), "scope": .string(readOnly ? "pj_1" : ""), "scope_name": .string(readOnly ? "Portal" : "Server"), "title": .string(title),
         "updated": .num(updated), "created": .num(updated), "waiting": .num(waiting), "read_only": .bool(readOnly)]
    }

    static func until(_ s: Double = 5, _ done: () -> Bool) async {
        let end = Date().addingTimeInterval(s)
        while Date() < end && !done() { try? await Task.sleep(for: .milliseconds(20)) }
    }

    static func file(_ name: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("sb-op-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let u = dir.appendingPathComponent(name)
        try Data("hello".utf8).write(to: u)
        return u
    }

    // MARK: Conversations

    @Test func newConversationSendsWhereItWasOpenedFrom() async throws {
        let srv = try FakeOperatorServer(); defer { srv.stop() }
        let s = Self.store(srv), op = s.op
        op.start()
        #expect(op.global && op.convID.isEmpty && op.scope.isEmpty)
        op.send("What is running?")
        await Self.until { !srv.asked("POST", "/operator/conversations/op_new1/messages").isEmpty }
        #expect(srv.asked("POST", "/operator/conversations").map(\.json) == [["scope": "pj_1"]])
        #expect(srv.asked("POST", "/operator/conversations/op_new1/messages").map(\.json) == [["text": "What is running?"]])
        #expect(op.convID == "op_new1")
        // a project that is gone would be refused: no hint
        s.projects = []
        op.new(scope: "pj_1")
        #expect(op.scope.isEmpty)
        await Self.until { !op.creating }
        op.send("And now?")
        await Self.until { srv.asked("POST", "/operator/conversations").count == 2 }
        #expect(srv.asked("POST", "/operator/conversations").last?.json == ["scope": ""])
    }

    @Test func anOlderServerKeepsItsScopes() async throws {
        let srv = try FakeOperatorServer(); defer { srv.stop() }
        let s = Self.store(srv, ["operator"]), op = s.op
        op.start()
        #expect(!op.global && !op.takesFiles && op.scope == "pj_1")
        op.applySnapshot(["settings": Self.settings, "conversations": [Self.conv("op_w", waiting: 1)]])
        #expect(op.waitsElsewhere == nil && op.waiting == 1)
        op.new(scope: "")
        op.send("Hello")
        await Self.until { !srv.asked("POST", "/operator/conversations").isEmpty }
        #expect(srv.asked("POST", "/operator/conversations")[0].json == ["scope": ""])
        // about a chat: a conversation of its own, in its project
        op.askAbout("tfix")
        await Self.until { s.showOperator }
        #expect(srv.asked("POST", "/operator/conversations").last?.json == ["scope": "pj_1", "chat": "tfix"])
        #expect(op.draft.isEmpty)
        #expect(OperatorConversations.about(["scope": "pj_1", "scope_name": "Portal"], global: false) == "Portal")
    }

    @Test func askingAboutAChatNamesItInTheBox() async throws {
        let srv = try FakeOperatorServer(); defer { srv.stop() }
        let s = Self.store(srv), op = s.op
        op.applySnapshot(["settings": Self.settings, "conversations": [Self.conv("op_old", updated: 50, readOnly: true), Self.conv("op_a", updated: 20), Self.conv("op_b", updated: 10)]])
        op.draft = "Look here \n"
        op.askAbout("tfix")
        #expect(op.convID == "op_a" && s.showOperator)
        #expect(op.draft == "Look here\n\nAbout “Fix login” in Portal: ")
        let was = op.focusAsked
        op.askAbout("tfix")  // (not twice)
        #expect(op.draft == "Look here\n\nAbout “Fix login” in Portal: " && op.focusAsked == was + 1)
        op.draft = ""
        op.askAbout("tmain")
        #expect(op.draft == "About Portal's coordinator: ")
        // from a conversation that is only read: the one that isn't
        op.open("op_old")
        #expect(op.readOnly && !op.canSend)
        op.askAbout("tfix")
        #expect(op.convID == "op_a")
        try await Task.sleep(for: .milliseconds(200))
        #expect(!srv.reqs.contains { $0.method == "POST" })  // (never sent, nothing made)
    }

    @Test func opensOnWhatWaits() throws {
        let s = Self.store(nil), op = s.op
        op.applySnapshot(["settings": Self.settings, "conversations": [Self.conv("op_a", updated: 20), Self.conv("op_w", updated: 10, waiting: 2)]])
        #expect(op.waitsElsewhere?["id"].string == "op_w")
        op.start()
        #expect(op.convID == "op_w" && op.waitsElsewhere == nil)
        op.new(scope: "")
        op.start()  // (the first time only)
        #expect(op.convID.isEmpty)
        #expect(OperatorConversations.about(["scope": "", "origin_name": "Portal"], global: true) == "From Portal")
        #expect(OperatorConversations.about(["scope": "pj_1", "scope_name": "Portal", "read_only": true], global: true) == "Portal · only to read")
        #expect(OperatorConversations.about(["scope": "", "following": [["chat": "t1"], ["chat": "t2"]]], global: true) == "Following 2 chats")
    }

    @Test func following() async throws {
        let srv = try FakeOperatorServer(); defer { srv.stop() }
        let s = Self.store(srv), op = s.op
        var c = Self.conv("op_a").object
        c["following"] = [["chat": "tfix", "state": "asks"], ["chat": "tmain", "state": "working"]]
        op.openForTests("op_a", conversations: [.object(c)])
        #expect(OperatorTranscript.followingLine(op.conv) == "Following 2 chats")
        c["following"] = [["chat": "tfix", "state": "asks"]]; c["following_paused"] = true; c["updated"] = 11
        let less = JSON.object(c)
        srv.answer = { $0.method == "DELETE" ? (200, less) : nil }
        op.unfollow("tmain")
        await Self.until { op.following.count == 1 }
        #expect(srv.asked("DELETE", "/operator/conversations/op_a/following/tmain").count == 1)
        #expect(OperatorTranscript.followingLine(op.conv) == "Following 1 chat · paused: their news waits for your next message")
        #expect(OperatorTranscript.followedState("asks") == .needs && OperatorTranscript.followedState("new") == nil)
        #expect(OperatorTranscript.followingLine(.null).isEmpty)
    }

    // MARK: Cards

    final class Confirms: Confirmer, @unchecked Sendable {
        var holds: [ConfirmHold] = []
        var give: String? = nil
        func confirm(_ hold: ConfirmHold, via client: APIClient) async throws -> ConfirmCredential {
            holds.append(hold)
            guard let give else { throw ConfirmRefused.cancelled }
            return give
        }
        func finished(_ hold: ConfirmHold, credential: ConfirmCredential, ok: Bool, via client: APIClient) async {}
    }

    @Test func aGuardedCardAsksForTheSecondDevice() async throws {
        let srv = try FakeOperatorServer(); defer { srv.stop() }
        let s = Self.store(srv), op = s.op
        let asks = Confirms()
        s.client?.confirmer = asks
        let card: JSON = ["id": "opp_1", "conversation_id": "op_a", "state": "waiting", "confirm": true, "title": "Change Portal · machines"]
        op.openForTests("op_a", conversations: [Self.conv("op_a")])
        op.handle(StreamEvent(id: 1, threadID: "op_a", type: "op_proposal", payload: card, ts: 0))
        srv.answer = { r in
            guard r.path.hasSuffix("/answer") else { return nil }
            if r.confirm.isEmpty { return (409, ["error": "confirm_required"]) }
            var o = card.object; o["state"] = "applied"; return (200, .object(o))
        }
        // given up: the card waits on, nothing said
        await op.answer("opp_1", "approve", title: "Change Portal · machines")
        #expect(asks.holds.map(\.purpose) == ["Operator: Change Portal · machines"])
        #expect(asks.holds.first?.path.hasSuffix("/operator/proposals/opp_1/answer") == true)
        #expect(s.toasts.isEmpty && op.rows.last?.meta["state"].string == "waiting")
        #expect(srv.asked("GET", "/operator/proposals").isEmpty)
        asks.give = "sbc_ok"
        await op.answer("opp_1", "approve", title: "Change Portal · machines")
        #expect(srv.reqs.last?.confirm == "sbc_ok" && srv.reqs.last?.json == ["answer": "approve"])
        #expect(op.rows.last?.meta["state"].string == "applied" && s.toasts.isEmpty)
    }

    @Test func howAChangeShows() {
        let form = OperatorTranscript.changeForm
        #expect(form("start_chat", ["field": "text", "before": "", "after": "a\nb", "text": true]) == .text)
        #expect(form("start_chat", ["field": "push", "before": "", "after": "yes"]) == .line)
        #expect(form("send_message", ["field": "text", "after": "Hi"]) == .text)            // (an older server marks no text)
        #expect(form("send_message", ["field": "files", "before": "", "after": "shot.png, logs.zip"]) == .line)
        #expect(form("edit_memory", ["field": "old", "after": "- a", "text": true]) == .text)
        #expect(form("edit_automation", ["field": "cron", "before": "", "after": "0 9 * * *"]) == .diff)
        #expect(form("mark_done", ["field": "state", "before": "idle", "after": "done"]) == .diff)
        #expect(form("set_project_stage", ["field": "model", "before": "", "after": "x"]) == .diff)
        for k in ["set_project_stage", "start_chat", "answer_question", "mark_done", "create_automation", "edit_automation", "run_automation", "edit_memory"] {
            #expect(OperatorTranscript.kindName(k).contains(" a") || OperatorTranscript.kindName(k).hasPrefix("A "), "\(k)")
        }
        #expect(OperatorTranscript.kindName("mark_done") == "Marking a chat done")
    }

    // MARK: The transcript

    @Test func endsNewsAndFiles() {
        let ev = OperatorTests.ev
        #expect(OperatorTranscript.endLine("done", note: "x").isEmpty && OperatorTranscript.endLine("", note: "").isEmpty)
        #expect(OperatorTranscript.endLine("cap", note: "This turn reached its limit of 10 minutes.") == "This turn reached its limit of 10 minutes.")
        #expect(OperatorTranscript.endLine("cap", note: "") == "Stopped at a limit")
        #expect(OperatorTranscript.endLine("restart", note: "") == "Stopped: the server restarted")
        #expect(OperatorTranscript.endLine("error", note: "") == "Stopped by an error")
        #expect(OperatorTranscript.endLine("stopped", note: "2 waiting messages were dropped.") == "Stopped · 2 waiting messages were dropped.")
        let sha = String(repeating: "a", count: 64), doc = String(repeating: "b", count: 64)
        let r = OperatorTranscript.build([
            ev(1, "user_message", ["text": "", "attachments": [
                ["sha": "abc", "name": "x.png"],
                ["sha": .string(sha), "name": "x.png", "mime": "image/png", "size": 5, "url": "https://evil.example/x", "path": "/etc/passwd"],
                ["sha": .string(doc), "name": "a.pdf", "mime": "application/pdf", "size": 9, "preview": ["state": "pending"]]]], "oc_1", 0),
            ev(2, "attachment_preview", ["sha": .string(doc), "preview": ["state": "ready", "pages": 3]], "oc_1", 0),
            ev(3, "tool_call", ["id": "c1", "title": "Read a file · a.zip", "status": "failed", "output": "you can't open \"a.zip\": it is an archive"], "oc_1", 0),
            ev(4, "tool_call", ["id": "c2", "title": "Read a file · a.pdf", "status": "completed", "output": "the text"], "oc_1", 0),
            ev(5, "op_news", ["chat": "tfix", "title": "Fix login", "project_name": "Portal", "news": "finished", "held": true], "oc_1", 0),
            ev(6, "op_news", ["chat": "tfix", "title": "Fix login", "news": "asks"], "oc_1", 0),
        ])
        #expect(r.map(\.kind) == [.user, .steps, .news, .news])
        #expect(r[0].files == [["sha": .string(sha), "name": "x.png", "mime": "image/png", "size": 5],
                               ["sha": .string(doc), "name": "a.pdf", "mime": "application/pdf", "size": 9, "preview": ["state": "ready", "pages": 3]]])
        #expect(r[1].steps.map(\.output) == ["you can't open \"a.zip\": it is an archive", ""])
        #expect(r[2].text == "Fix login (Portal) finished · Operator looks at it with your next message")
        #expect(r[3].text == "Fix login asks you something")
    }

    // MARK: Settings

    @Test func settingsChoices() {
        #expect(OperatorTranscript.contextSizes(["context": 0, "context_model": 262144]) == [0, 32000, 64000, 100000, 200000])
        #expect(OperatorTranscript.contextSizes(["context": 48000]) == [0, 32000, 48000, 64000, 100000, 200000, 500000, 1000000])
        let now = OperatorTranscript.yours(["send_message", "start_chat", "edit_automation", "edit_memory"])
        #expect(!now.contains("Starting agents") && !now.contains("Turning automations on or editing them") && now.contains("Agents' requests for a permission"))
        #expect(OperatorTranscript.yours(["send_message"]).contains("Starting agents"))
        #expect(OperatorTranscript.yours([]).contains("Messaging or starting agents (it writes drafts)"))
        let s = Self.store(nil)
        s.providers = [Provider(["id": "pv", "name": "Local", "kind": "openai", "base_url": "http://user@10.0.0.2:8000/v1"]), Provider(["id": "ps", "name": "Max", "kind": "claude-subscription"])]
        s.models = [LLMModel(["id": "pv/embed", "provider_id": "pv", "name": "embed", "tested": 1, "caps": [:]]),
                    LLMModel(["id": "pv/qwen", "provider_id": "pv", "name": "qwen", "tested": 1, "caps": ["tools": true]]),
                    LLMModel(["id": "ps/opus", "provider_id": "ps", "name": "opus", "tested": 1, "caps": ["tools": true]])]
        #expect(s.op.usableModels.map(\.id) == ["pv/qwen"])
        #expect(s.op.provider("pv/qwen") == "Local · 10.0.0.2")
    }

    // MARK: Files

    @Test func filesMakeTheirConversationAndGoWithIt() async throws {
        let srv = try FakeOperatorServer(); defer { srv.stop() }
        let s = Self.store(srv), op = s.op
        let convs = "/operator/conversations"
        Prefs.d.removeObject(forKey: OperatorStore.draftKey)
        op.applySnapshot(["settings": Self.settings, "conversations": [Self.conv("op_old")]])
        op.draft = "Pass these on"
        op.box.attach(urls: [try Self.file("notes.txt"), try Self.file("logs.zip")])
        func there(_ n: Int) -> Bool { op.box.state.files.count == n && !op.box.anyUploading && !op.box.anyFailed }
        await Self.until { there(2) }
        #expect(there(2) && op.convID == "op_new1" && op.draftID == "op_new1")
        #expect(srv.asked("POST", convs).count == 1 && srv.asked("POST", convs + "/op_new1/attachments").count == 2)
        #expect(op.list.map { $0["id"].string } == ["op_old"])  // (not listed)
        #expect(op.draft == "Pass these on")
        #expect(op.fileNotes == ["What Operator reads of these files goes to its model's provider. Images go as they are.",
                                 "logs.zip: Operator can't open this file. It can pass it on to an agent."])
        #expect(Prefs.d.string(forKey: OperatorStore.draftKey) == "op_new1")
        // one removed goes from the server; the last one takes the conversation
        op.box.remove(op.box.state.files[0])
        await Self.until { !srv.asked("DELETE", convs + "/op_new1/attachments/" + FakeOperatorServer.sha("notes.txt")).isEmpty }
        #expect(srv.asked("DELETE", convs + "/op_new1").isEmpty)
        op.box.remove(op.box.state.files[0])
        await Self.until { !srv.asked("DELETE", convs + "/op_new1").isEmpty }
        #expect(srv.asked("DELETE", convs + "/op_new1").count == 1)
        #expect(op.convID.isEmpty && op.draftID.isEmpty && op.draft == "Pass these on" && op.conversations["op_new1"] == nil)
        #expect(Prefs.d.string(forKey: OperatorStore.draftKey) == nil)
        // left without sending: gone too
        op.box.attach(urls: [try Self.file("notes.txt")])
        await Self.until { there(1) }
        op.open("op_old")
        await Self.until { !srv.asked("DELETE", convs + "/op_new2").isEmpty }
        #expect(op.convID == "op_old" && op.box.state.files.isEmpty)
        // left while it is still being made
        op.new(scope: "")
        op.box.attach(urls: [try Self.file("notes.txt")])
        op.open("op_old")
        await Self.until { !srv.asked("DELETE", convs + "/op_new3").isEmpty }
        #expect(srv.asked("DELETE", convs + "/op_new3").count == 1 && op.convID == "op_old" && op.draftID.isEmpty)
    }

    @Test func aSendWaitsForItsFiles() async throws {
        let srv = try FakeOperatorServer(); defer { srv.stop() }
        let s = Self.store(srv), op = s.op
        let msgs = "/operator/conversations/op_new1/messages"
        srv.answer = { $0.path.hasSuffix("/messages") ? (429, ["error": "The daily cap is reached"]) : nil }
        op.draft = "Read these"
        op.box.attach(urls: [try Self.file("notes.txt"), try Self.file("shot.png")])
        op.submit()
        #expect(op.box.state.sendQueued)
        await Self.until { !s.toasts.isEmpty }
        // refused: text and files come back, and the conversation is still one made for files
        #expect(srv.asked("POST", msgs).count == 1 && s.toasts.last?.text == "Not sent: The daily cap is reached")
        #expect(op.draft == "Read these" && op.box.state.files.count == 2 && op.draftID == "op_new1" && !op.box.state.sendQueued)
        // files alone: sent by their id and name
        srv.answer = { _ in nil }
        op.draft = ""
        #expect(op.canSend)
        op.submit()
        await Self.until { srv.asked("POST", msgs).count == 2 && op.sending == 0 }
        #expect(srv.asked("POST", msgs).last?.json == ["text": "", "attachments": [
            ["sha": .string(FakeOperatorServer.sha("notes.txt")), "name": "notes.txt"], ["sha": .string(FakeOperatorServer.sha("shot.png")), "name": "shot.png"]]])
        #expect(op.box.state.files.isEmpty && op.draftID.isEmpty && op.list.count == 1)
        // each conversation keeps its own waiting files; every one deleted elsewhere takes them
        op.box.attach(urls: [try Self.file("notes.txt")])
        await Self.until { !op.box.anyUploading }
        op.new(scope: "")
        #expect(op.box.state.files.isEmpty)
        op.open("op_new1")
        #expect(op.box.state.files.count == 1)
        op.handle(StreamEvent(id: 9, threadID: "", type: "op_conversation_deleted", payload: ["id": "*"], ts: 0))
        #expect(op.convID.isEmpty && op.box.state.files.isEmpty)
        #expect(srv.asked("DELETE", "/operator/conversations/op_new1").isEmpty)
    }

    @Test func filesThatCantGo() async throws {
        let srv = try FakeOperatorServer(); defer { srv.stop() }
        let s = Self.store(srv), op = s.op
        srv.answer = { $0.path == "/operator/conversations" ? (500, ["error": "disk full"]) : nil }
        op.draft = "x"
        op.box.attach(urls: [try Self.file("notes.txt")])
        await Self.until { op.box.anyFailed }
        #expect(op.box.state.files.first?.error == "disk full" && !op.canSend && op.convID.isEmpty)
        op.submit()
        #expect(op.draft == "x" && s.toasts.last?.text == "Remove the files that couldn't be attached first")
        op.box.remove(op.box.state.files[0])
        #expect(op.canSend)
        s.uploadLimits = UploadLimits(maxFiles: 1)
        op.box.attach(urls: [FileManager.default.temporaryDirectory, try Self.file("b.txt")])
        #expect(op.box.state.files.map(\.error) == ["Folders can't be attached"])
        #expect(s.toasts.last?.text == "Up to 1 files a message")
    }

    /// One an earlier run made for files and never sent to goes at the next start; one sent to since stays.
    @Test func anUnsentConversationGoesAtTheNextStart() async throws {
        for title in ["", "notes.txt"] {
            let srv = try FakeOperatorServer(); defer { srv.stop() }
            let s = Self.store(srv), op = s.op
            Prefs.d.set("op_left", forKey: OperatorStore.draftKey)
            op.applySnapshot(["settings": Self.settings, "conversations": [Self.conv("op_left", title: title)]])
            #expect(Prefs.d.string(forKey: OperatorStore.draftKey) == nil)
            #expect((op.conversations["op_left"] == nil) == title.isEmpty)
            await Self.until(title.isEmpty ? 5 : 0.2) { !srv.asked("DELETE", "/operator/conversations/op_left").isEmpty }
            #expect(srv.asked("DELETE", "/operator/conversations/op_left").count == (title.isEmpty ? 1 : 0))
        }
    }

    /// A large file goes in chunks to the conversation.
    @Test func chunksGoToTheConversation() async throws {
        let fake = FakeUploads()
        fake.size = 300 * 1024
        let up = ChunkedUpload(threadID: "op_a", url: try ChunkedUploadTests.file(300 * 1024), name: "big.bin", size: 300 * 1024,
                               limits: UploadLimits(maxFile: 4 << 30, maxMessage: 8 << 30, chunk: 256 * 1024, chunked: true),
                               holder: "/operator/conversations/op_a") { fake }
        guard case .done = await up.run() else { Issue.record("not done"); return }
        #expect(fake.calls.first?.path == "/operator/conversations/op_a/uploads")
    }
}

/// In the palette's suite, so the two never have a window open at once (one key window a time).
extension PaletteKeyTests {
    /// "Ask Operator about this chat" leaves the keyboard in the message box, the caret after the
    /// chat's name: also from ⌘P's sheet, which gives the keyboard back as it goes.
    struct OperatorHost: View {
        @Environment(AppStore.self) private var store
        var body: some View {
            @Bindable var s = store
            Group { if s.showOperator { OperatorView() } else { TextField("Other", text: .constant("chat")) } }
                .frame(width: 800, height: 600)
                .sheet(item: $s.palette) { k in PaletteView(kind: k) }
        }
    }

    @Test func theMessageBoxHasTheKeyboard() async throws {
        let s = OperatorGlobalTests.store(nil), op = s.op
        op.openForTests("op_a", conversations: [OperatorGlobalTests.conv("op_a")])
        op.draft = "Look"
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
        w.contentView = NSHostingView(rootView: OperatorHost().environment(s))
        w.makeKeyAndOrderFront(nil)
        defer { Self.close(w) }
        // from ⌘P as it is used: its row by name, then Return
        s.chat = ChatSession(store: s, threadID: "tfix")
        s.palette = .actions
        await OperatorGlobalTests.until { w.attachedSheet != nil }
        let palette = try #require(w.attachedSheet)
        await OperatorGlobalTests.until { palette.firstResponder is NSTextView }  // (later than its sheet on a busy Mac)
        try #require(palette.firstResponder as? NSTextView).insertText("Ask Operator", replacementRange: NSRange(location: NSNotFound, length: 0))
        try await Task.sleep(for: .milliseconds(300))
        #expect(PaletteLogic.actionRows(s, query: "Ask Operator").rows.first?.id == "operator")
        Self.press(palette, "\r", 36)
        let want = "Look\n\nAbout “Fix login” in Portal: "
        func editor() -> NSTextView? { w.firstResponder as? NSTextView }
        await OperatorGlobalTests.until { w.attachedSheet == nil && editor()?.string == want && editor()?.selectedRange() == NSRange(location: (want as NSString).length, length: 0) }
        try await Task.sleep(for: .milliseconds(700))
        let e = try #require(editor(), "the message box has the keyboard")
        #expect(e.string == want && e.selectedRange() == NSRange(location: (want as NSString).length, length: 0))
        e.insertText("why?", replacementRange: NSRange(location: NSNotFound, length: 0))
        await OperatorGlobalTests.until { op.draft == want + "why?" }
        #expect(op.draft == want + "why?")
        // asked again while the page shows
        op.draft = ""
        w.makeFirstResponder(nil)
        op.askAbout("tmain")
        await OperatorGlobalTests.until { editor()?.string == "About Portal's coordinator: " }
        #expect(editor()?.string == "About Portal's coordinator: ")
        // ⌘P over the page right after has the keys: the page doesn't take the keyboard from it
        s.palette = .actions
        await OperatorGlobalTests.until { w.attachedSheet != nil }
        let sheet = try #require(w.attachedSheet)
        try await Task.sleep(for: .milliseconds(700))
        Self.press(sheet, "\u{1B}", 53)
        await OperatorGlobalTests.until { w.attachedSheet == nil }
        #expect(s.palette == nil && w.attachedSheet == nil)
    }

    static func press(_ w: NSWindow, _ chars: String, _ code: UInt16) {
        for t in [NSEvent.EventType.keyDown, .keyUp] {
            w.sendEvent(NSEvent.keyEvent(with: t, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber,
                                         context: nil, characters: chars, charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code)!)
        }
    }

    /// Its views go with it: one left in a hidden window keeps the keyboard from the next test's.
    static func close(_ w: NSWindow) {
        w.isReleasedWhenClosed = false
        w.contentView = nil
        w.close()
    }
}

/// SB_SHOTS=<folder>: Operator's pieces rendered to PNGs there, to look at.
@MainActor @Suite(.serialized) struct OperatorShots {
    @Test(.enabled(if: RenderShots.dir != nil)) func pieces() async throws {
        let s = OperatorGlobalTests.store(nil), op = s.op
        s.providers = [Provider(["id": "pv", "name": "Anthropic", "kind": "anthropic"])]
        s.models = [LLMModel(["id": "pv/qwen", "provider_id": "pv", "name": "claude-opus", "tested": 1, "caps": ["tools": true, "label": "Claude Opus"]])]
        op.handle(StreamEvent(id: 0, threadID: "", type: "op_settings", payload: [
            "enabled": true, "model_id": "pv/qwen", "model_ok": true, "model_local": false, "efforts": ["low", "medium", "high"], "effort": "high",
            "context": 0, "context_default": 100000, "context_model": 262144, "daily_cap": 2000000, "used_today": 183402,
            "proposable": ["set_project_stage", "send_message", "start_chat", "answer_question", "mark_done", "create_automation", "edit_automation", "run_automation", "edit_memory"]], ts: 0))
        var c = OperatorGlobalTests.conv("op_a", title: "Get both launches moving").object
        c["following"] = [["chat": "tfix", "title": "Booking flow", "project_name": "Harbor Lights", "state": "working"], ["chat": "tmain", "title": "Price import", "project_name": "Tide Tables", "state": "asks"]]
        c["following_paused"] = true
        op.openForTests("op_a", conversations: [.object(c), OperatorGlobalTests.conv("op_w", title: "Machines", waiting: 1), OperatorGlobalTests.conv("op_old", readOnly: true)])
        let evs: [(String, JSON)] = [
            ("user_message", ["text": "Pass these on", "attachments": [["sha": .string(String(repeating: "a", count: 64)), "name": "logs.zip", "mime": "application/zip", "size": 52000]]]),
            ("tool_call", ["id": "c1", "title": "Read a file · logs.zip", "status": "failed", "output": "you can't open \"logs.zip\": it is an archive"]),
            ("assistant_text", ["message_id": "m1", "text": "I'll start a chat for it."]),
            ("op_proposal", ["id": "p1", "conversation_id": "op_a", "kind": "start_chat", "title": "Start a chat · Fix the tide import (Harbor Lights)", "target": ["id": "pj_7a2a88628a"],
                             "changes": [["label": "Chat", "before": "", "after": "Fix the tide import"], ["label": "First message", "before": "", "after": "Find why the import stops.\n\nThen fix it, with a test.", "text": true],
                                         ["field": "files", "label": "Files", "before": "", "after": "logs.zip"], ["label": "May push its branch", "before": "", "after": "yes"]],
                             "effects": ["It runs on the project's default model"], "warning": "Lets the agent push its branch to Harbor Lights' repositories", "note": "You asked for a separate chat.", "state": "waiting", "confirm": true]),
            ("op_proposal", ["id": "p2", "conversation_id": "op_a", "kind": "edit_memory", "title": "Edit MEMORY.md (Harbor Lights)", "target": ["id": "pj_7a2a88628a"],
                             "changes": [["field": "file", "label": "File", "before": "", "after": "MEMORY.md"], ["field": "old", "label": "Removed", "before": "", "after": "- The API is at :8080", "text": true],
                                         ["field": "new", "label": "Added", "before": "", "after": "- The API is at :9090", "text": true]], "state": "applied", "chat": "tfix"]),
            ("op_news", ["chat": "tfix", "title": "Booking flow", "project_name": "Harbor Lights", "news": "finished", "held": true]),
            ("run_finished", ["reason": "cap", "note": "This turn reached its limit of 10 minutes."]),
        ]
        for (i, e) in evs.enumerated() { op.handle(StreamEvent(id: Int64(i + 1), threadID: "op_a", type: e.0, payload: e.1, ts: 0)) }
        op.box.state.files = [{ var f = PendingFile(name: "report.docx", path: nil, size: 90_000, mime: "application/x"); f.sha = "x"; f.remark = "Operator can read only the first 2 MB of it."; return f }()]
        try await shot("operator-page", OperatorView(), s, 1300)
        try await shot("operator-following", OperatorFollowingList {}, s, 200)
        try await shot("operator-settings", OperatorPane(), s, 1250)
        op.openForTests("op_old")
        try await shot("operator-read-only", OperatorView(), s, 400)
    }

    private func shot<V: View>(_ name: String, _ v: V, _ s: AppStore, _ height: CGFloat) async throws {
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 820, height: height), styleMask: [.titled], backing: .buffered, defer: false)
        let host = NSHostingView(rootView: v.environment(s).frame(width: 820, height: height))
        w.contentView = host
        w.orderFront(nil)
        try await Task.sleep(for: .milliseconds(900))
        let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        try rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: RenderShots.dir!).appendingPathComponent(name + ".png"))
        PaletteKeyTests.close(w)
    }
}
