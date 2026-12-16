import Foundation

/// Operator's state in the app (OPS-001..006; the desktop's operator.cpp): its settings and
/// conversations from `GET /operator`, then its own stream (`GET /operator/stream`, never the
/// chats'), kept open while the server has Operator and the app is connected, so the sidebar's
/// badge stays current. One conversation is open at a time: its stored events, and the live ones
/// on top. A new conversation is made on its first message, in the scope picked for it.
@MainActor @Observable
final class OperatorStore {
    private(set) var settings: JSON = .null
    private(set) var conversations: [String: JSON] = [:]
    /// the open conversation ("" a new one, made on its first message)
    private(set) var convID = ""
    /// the open (or new) conversation's scope: "" the server, else a project's id
    private(set) var scope = ""
    /// conversations opened from a chat ("Ask Operator about this chat"): their chat
    private(set) var about: [String: String] = [:]
    private(set) var events: [StreamEvent] = []
    private(set) var live: [StreamEvent] = []
    private(set) var historyLoading = false
    private(set) var creating = false
    private(set) var sending = 0
    private(set) var undone: Set<String> = []
    /// a message that didn't go: the composer takes it back
    var bounced: String? = nil

    @ObservationIgnored private var lastID: Int64 = 0
    @ObservationIgnored private var liveStream = false
    @ObservationIgnored private var fromStart = false
    @ObservationIgnored private var settingsStale = false
    @ObservationIgnored private var gen = 0
    @ObservationIgnored private var buffer: [StreamEvent] = []
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var failures = 0
    @ObservationIgnored weak var store: AppStore?

    var loaded: Bool { settings["enabled"].exists }
    var supported: Bool { store?.whoami["operator"].bool == true }
    var conv: JSON { conversations[convID] ?? .null }
    var running: Bool { conv["running"].bool }
    var waiting: Int { conversations.values.reduce(0) { $0 + max(0, $1["waiting"].int) } }
    var anyRunning: Bool { conversations.values.contains { $0["running"].bool } }

    /// newest first
    var list: [JSON] {
        conversations.values.sorted {
            let ua = $0["updated"].int64, ub = $1["updated"].int64
            return ua != ub ? ua > ub : $0["created"].int64 > $1["created"].int64
        }
    }

    /// What keeps it from answering ("" nothing).
    var blocker: String {
        guard loaded else { return "" }
        if !settings["enabled"].bool || settings["model_id"].string.isEmpty {
            return "Operator is off. Turn it on and pick its model in Settings → Operator."
        }
        if !settings["model_ok"].bool {
            return "Operator's model can't be used: it must be on and pass the tool-call test. Pick another in Settings → Operator."
        }
        return ""
    }

    var rows: [OpRow] { OperatorTranscript.build(events, live: live, running: running) }

    // MARK: The stream

    /// Open while the server has Operator and the app is connected; dropped otherwise.
    func sync() {
        guard let store else { return }
        if !supported { stopStream(); drop(); return }
        guard store.client != nil else { stopStream(); return }
        if task != nil { return }
        task = Task { [weak self] in await self?.run() }
    }

    func stopStream() { task?.cancel(); task = nil }

    private func run() async {
        while !Task.isCancelled {
            guard let c = store?.client, supported else { break }
            if lastID == 0 {
                // the snapshot first, then the stream from its newest event
                do {
                    let snap = try await c.get("/operator")
                    applySnapshot(snap)
                    lastID = max(lastID, snap["last_event"].int64)
                    fromStart = lastID == 0
                } catch {
                    failures += 1
                    try? await Task.sleep(for: .milliseconds(min(30000, 1500 << min(failures, 5))))
                    continue
                }
            }
            liveStream = false
            do {
                for try await f in c.stream(since: lastID, path: "/operator/stream") {
                    if Task.isCancelled { return }
                    if f.event == "ready" {
                        liveStream = true
                        failures = 0
                        if settingsStale { settingsStale = false; await loadSettings() }
                        continue
                    }
                    guard !f.data.isEmpty, let j = try? JSON(data: Data(f.data.utf8)) else { continue }
                    handle(StreamEvent(j))
                }
            } catch {}
            if Task.isCancelled { return }
            failures += 1
            try? await Task.sleep(for: .milliseconds(liveStream ? 1500 : min(30000, 1500 << min(failures, 5))))
        }
        task = nil
    }

    /// Operator gone (another server, or one without it): nothing of it stays.
    func drop() {
        gen += 1
        settings = .null; conversations = [:]; convID = ""; scope = ""; about = [:]
        events = []; live = []; buffer = []; historyLoading = false
        lastID = 0; failures = 0; undone = []; bounced = nil
    }

    private func applySnapshot(_ d: JSON) {
        settings = d["settings"]
        for c in d["conversations"].array { put(c) }
    }

    /// Never back to an older state: the stream's replay may bring a conversation's earlier states after its newest.
    private func put(_ c: JSON) {
        let id = c["id"].string
        guard !id.isEmpty else { return }
        if let held = conversations[id], c["updated"].int64 < held["updated"].int64 { return }
        conversations[id] = c
    }

    func handle(_ e: StreamEvent) {
        if e.id > 0 {
            if e.id <= lastID { return }
            lastID = e.id
        }
        let p = e.payload
        switch e.type {
        case "op_conversation":
            put(p)
        case "op_conversation_deleted":
            let gone = p["id"].string
            if gone == "*" {
                if liveStream || e.ts <= 0 { conversations = [:] }
                else { conversations = conversations.filter { $0.value["created"].int64 > e.ts } }
            } else {
                conversations[gone] = nil
            }
            if !convID.isEmpty && conversations[convID] == nil && (gone == convID || gone == "*") {
                gen += 1
                convID = ""; events = []; live = []; buffer = []; historyLoading = false
            }
        case "op_settings":
            if !liveStream && fromStart { settingsStale = true; return }
            settings = p
        default:
            guard !e.threadID.isEmpty, e.threadID == convID, OperatorTranscript.rowTypes.contains(e.type) else { return }
            if historyLoading { buffer.append(e); return }
            take(e)
        }
    }

    /// A row event of the open conversation: stored ones go on the list (each once); live ones
    /// (deltas, steps under way) on top until the turn's stored events replace them.
    private func take(_ e: StreamEvent) {
        if e.id > 0 {
            if events.contains(where: { $0.id == e.id }) { return }
            events.append(e)
            switch e.type {
            case "assistant_text": live.removeAll { $0.type == "assistant_delta" && $0.payload["message_id"] == e.payload["message_id"] }
            case "reasoning": live.removeAll { $0.type == "reasoning_delta" && $0.payload["message_id"] == e.payload["message_id"] }
            case "tool_call": live.removeAll { $0.type == "tool_progress" && $0.payload["id"] == e.payload["id"] }
            case "run_finished":
                // (what a stopped turn had written so far stays; its steps under way end with it)
                let kept = live.filter { $0.type == "assistant_delta" }
                live = []
                events.insert(contentsOf: kept, at: events.count - 1)
            default: break
            }
        } else {
            live.append(e)
        }
    }

    /// Tests: a conversation open with no history to load.
    func openForTests(_ id: String, conversations list: [JSON] = []) {
        for c in list { put(c) }
        convID = id; events = []; live = []; historyLoading = false
    }

    // MARK: Settings

    func loadSettings() async {
        guard supported, let c = store?.client, let d = try? await c.get("/operator") else { return }
        settings = d["settings"]
    }

    func setSettings(_ fields: [String: JSON]) {
        Task {
            do { settings = try await store!.api().call("PUT", "/operator/settings", body: .object(fields)) }
            catch { store?.toast("Operator's settings weren't saved: \(error.localizedDescription)", error: true); await loadSettings() }
        }
    }

    // MARK: Conversations

    func open(_ id: String) {
        guard supported, !id.isEmpty else { return }
        gen += 1
        let g = gen
        convID = id
        scope = conversations[id]?["scope"].string ?? scope
        events = []; live = []; buffer = []
        historyLoading = true
        Task { await loadHistory(id, gen: g) }
    }

    /// The whole conversation, a page at a time from its newest; the live events that came meanwhile go after it.
    private func loadHistory(_ id: String, gen g: Int) async {
        guard let c = store?.client else { return }
        var all: [StreamEvent] = []
        var before: Int64 = 0
        do {
            while true {
                var q = ["last": "500"]
                if before > 0 { q["before"] = "\(before)" }
                let page = try await c.get("/operator/conversations/\(id)/events", query: q).array.map(StreamEvent.init)
                guard g == gen else { return }
                all = page + all
                guard page.count >= 500, all.count < 5000, let first = page.first?.id, before == 0 || first < before else { break }
                before = first
            }
        } catch {
            guard g == gen else { return }
            if (error as? AppError)?.status == 404 {
                conversations[id] = nil
                convID = ""; historyLoading = false; buffer = []
                return
            }
            store?.toast("Operator's conversation didn't load: \(error.localizedDescription)", error: true)
        }
        events = all.filter { OperatorTranscript.rowTypes.contains($0.type) }
        historyLoading = false
        let held = buffer
        buffer = []
        for e in held { take(e) }
    }

    func new(scope s: String) {
        guard supported else { return }
        gen += 1
        convID = ""; scope = s
        events = []; live = []; buffer = []; historyLoading = false
    }

    func send(_ text: String) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, supported else { return }
        if !convID.isEmpty { return post(convID, t) }
        if creating { bounced = t; store?.toast("Not sent: the conversation is still being made", error: true); return }
        creating = true
        let g = gen, s = scope
        Task {
            do {
                let c = try await store!.api().call("POST", "/operator/conversations", body: ["scope": .string(s)])
                let id = c["id"].string
                put(c)
                if g == gen && convID.isEmpty {
                    gen += 1
                    convID = id
                    scope = c["scope"].string
                }
                creating = false
                post(id, t)
            } catch {
                creating = false
                bounced = t
                store?.toast("Not sent: \(error.localizedDescription)", error: true)
            }
        }
    }

    private func post(_ id: String, _ t: String) {
        sending += 1
        Task {
            do { _ = try await store!.api().call("POST", "/operator/conversations/\(id)/messages", body: ["text": .string(t)]) }
            catch { bounced = t; store?.toast("Not sent: \(error.localizedDescription)", error: true) }
            sending -= 1
        }
    }

    func stop() {
        guard !convID.isEmpty else { return }
        let id = convID
        Task {
            do { _ = try await store!.api().call("POST", "/operator/conversations/\(id)/stop") }
            catch { store?.toast("Operator wasn't stopped: \(error.localizedDescription)", error: true) }
        }
    }

    func delete(_ id: String) {
        Task {
            do {
                _ = try await store!.api().call("DELETE", "/operator/conversations/\(id)")
                conversations[id] = nil
                if id == convID { new(scope: scope) }
            } catch { store?.toast("The conversation wasn't deleted: \(error.localizedDescription)", error: true) }
        }
    }

    func clearAll() {
        Task {
            do {
                _ = try await store!.api().call("DELETE", "/operator/conversations")
                conversations = [:]
                if !convID.isEmpty { new(scope: scope) }
            } catch { store?.toast("The conversations weren't deleted: \(error.localizedDescription)", error: true) }
        }
    }

    /// "Ask Operator about this chat": a new conversation in the chat's project, about it.
    func askAbout(_ threadID: String) {
        guard supported, let t = store?.threads[threadID] else { return }
        Task {
            do {
                let c = try await store!.api().call("POST", "/operator/conversations", body: ["scope": .string(t.projectID), "chat": .string(threadID)])
                put(c)
                about[c["id"].string] = threadID
                open(c["id"].string)
                store?.showOperator = true
            } catch { store?.toast("Operator couldn't start a conversation: \(error.localizedDescription)", error: true) }
        }
    }

    // MARK: Proposals and posts

    func answer(_ id: String, _ a: String) async {
        guard ["approve", "deny"].contains(a) else { return }
        do {
            let p = try await store!.api().call("POST", "/operator/proposals/\(id)/answer", body: ["answer": .string(a)])
            apply(p)
        } catch {
            if (error as? AppError)?.status == 409 {
                store?.toast(error.localizedDescription, error: true)
                if let list = try? await store?.client?.get("/operator/proposals") { for p in list.array { apply(p) } }
            } else {
                store?.toast("Not answered: \(error.localizedDescription)", error: true)
            }
        }
    }

    /// A proposal as the server answered it: its card changes in place.
    private func apply(_ p: JSON) {
        guard !convID.isEmpty, p["conversation_id"].string == convID else { return }
        live.append(StreamEvent(threadID: convID, type: "op_proposal", payload: p))
    }

    func undo(_ itemID: String) {
        guard !itemID.isEmpty, !undone.contains(itemID) else { return }
        Task {
            do {
                _ = try await store!.api().call("PATCH", "/feed/\(itemID)", body: ["dismissed": true])
                undone.insert(itemID)
                if let st = store { if let sc = st.feed.scope { await st.feed.load(st, scope: sc) } }
            } catch { store?.toast("Not undone: \(error.localizedDescription)", error: true) }
        }
    }

    // MARK: Links

    func open(_ d: OperatorLinks.DeepLink) {
        guard let store else { return }
        func has(_ ok: Bool, _ gone: String) -> Bool { if !ok { store.toast(gone, error: true) }; return ok }
        switch d.kind {
        case .settings:
            if d.tab == "operator" && !supported { store.toast("This server has no Operator", error: true); return }
            store.settingsPane = d.tab == "web-search" ? "websearch" : d.tab
            SettingsOpener.open()
        case .project:
            guard let p = store.project(d.id), has(true, "") else { store.toast("That project is gone", error: true); return }
            store.projectSettingsSection = ProjectDraft.Section(rawValue: d.section)
            store.projectSettingsFor = p
        case .machine:
            guard has(store.machines.contains { $0.id == d.id }, "That machine is gone") else { return }
            store.openMachine(d.id)
        case .automation:
            guard has(store.automations.contains { $0.id == d.id }, "That automation is gone") else { return }
            OnbAutomationsFocus.shared.selectID = d.id
            store.showAutomations = true
        case .chat, .draft:
            guard has(store.threads[d.id] != nil, "That chat is gone") else { return }
            if d.kind == .draft && !d.text.isEmpty {
                // (in the chat's composer before it opens; what the user had typed stays, the draft after it)
                let c = store.composers[d.id] ?? ComposerState()
                store.composers[d.id] = c
                let had = c.draft.trimmingCharacters(in: .whitespacesAndNewlines)
                c.draft = had.isEmpty ? d.text : c.draft + "\n\n" + d.text
            }
            store.showOperator = false
            store.showDashboard = false
            store.openChat(d.id)
        }
    }
}
