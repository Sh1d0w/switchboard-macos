import Foundation

/// Operator's state in the app (OPS-001..010; the desktop's operator.cpp): its settings and
/// conversations from `GET /operator`, then its own stream (`GET /operator/stream`, never the
/// chats'), kept open while the server has Operator and the app is connected, so the sidebar's
/// badge stays current. One conversation is open at a time: its stored events, and the live ones
/// on top. A new conversation is made on its first message or file: over every project
/// (`operator_global`, the project it was opened from sent as a hint), else in the scope picked for it.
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
    /// The message box's text: here, so leaving the page keeps it and a chat can be named in it.
    var draft = ""
    /// Bumped to put the keyboard in the message box, after its text.
    private(set) var focusAsked = 0

    /// The files waiting in each conversation's box ("" the new one's).
    @ObservationIgnored private var boxes: [String: OperatorFiles] = [:]
    /// The conversation made for files alone, no message sent to it yet: not listed, deleted when
    /// its files are removed or the page leaves it. Kept on this Mac, for the next start.
    private(set) var draftID = ""
    @ObservationIgnored private var draftWanted = false  // files wait for it to be made
    @ObservationIgnored private var started = false      // the page has shown on this server
    static let draftKey = "operator/draft"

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
    /// Conversations are over every project: no scope to pick, following, effort and context size.
    var global: Bool { supported && store?.whoami["operator_global"].bool == true }
    /// Its messages take files.
    var takesFiles: Bool { supported && store?.whoami["operator_files"].bool == true }
    /// From when a conversation had one project: only read (its cards can be answered).
    var readOnly: Bool { conv["read_only"].bool }
    var following: [JSON] { conv["following"].array }
    /// The newest other conversation with changes to answer.
    var waitsElsewhere: JSON? { !global ? nil : list.first { $0["waiting"].int > 0 && $0["id"].string != convID } }
    var conv: JSON { conversations[convID] ?? .null }
    var running: Bool { conv["running"].bool }
    var waiting: Int { conversations.values.reduce(0) { $0 + max(0, $1["waiting"].int) } }
    var anyRunning: Bool { conversations.values.contains { $0["running"].bool } }

    /// newest first (one made for files alone isn't listed)
    var list: [JSON] {
        conversations.values.filter { draftID.isEmpty || $0["id"].string != draftID }.sorted {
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

    private func api() throws -> APIClient {
        guard let store else { throw AppError.message("Not connected to a server") }
        return try store.api()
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
        lastID = 0; failures = 0; undone = []; draft = ""; started = false
        // (the draft's record stays: deleted when that server is back)
        draftID = ""; draftWanted = false
        boxes.values.forEach { $0.drop() }
        boxes = boxes.filter { $0.key.isEmpty }
    }

    func applySnapshot(_ d: JSON) {
        settings = d["settings"]
        for c in d["conversations"].array { put(c) }
        // one an earlier run made for files and never sent to
        if let id = Prefs.d.string(forKey: Self.draftKey), id != draftID, let c = conversations[id] {
            Prefs.d.removeObject(forKey: Self.draftKey)
            if c["title"].string.isEmpty { forget(id) }
        }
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
            let gone = p["id"].string, before = Set(conversations.keys)
            if gone == "*" {
                if liveStream || e.ts <= 0 { conversations = [:] }
                else { conversations = conversations.filter { $0.value["created"].int64 > e.ts } }
            } else {
                conversations[gone] = nil
            }
            for id in before.subtracting(conversations.keys).union([gone]) { dropBox(id) }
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

    // MARK: The message box's files

    /// The open conversation's.
    var box: OperatorFiles { box(convID) }

    private func box(_ id: String) -> OperatorFiles {
        if let b = boxes[id] { b.store = store; return b }
        let b = OperatorFiles(convID: id, store: store)
        b.needsHolder = { [weak self] in self?.startDraft() }
        b.settled = { [weak self, weak b] in if let self, let b { self.sendIfQueued(b) } }
        b.emptied = { [weak self] in self?.discardDraft() }
        boxes[id] = b
        return b
    }

    private func dropBox(_ id: String) {
        // (the new one's box stays, empty: the page follows it)
        if id.isEmpty { boxes[""]?.drop(); return }
        boxes.removeValue(forKey: id)?.drop()
        if id == draftID { setDraft("") }
    }

    private func setDraft(_ id: String) {
        draftID = id
        if id.isEmpty { Prefs.d.removeObject(forKey: Self.draftKey) } else { Prefs.d.set(id, forKey: Self.draftKey) }
    }

    /// The new one's first file: it needs a conversation to go to.
    private func startDraft() {
        guard takesFiles, convID.isEmpty else { return }
        draftWanted = true
        if creating { return }  // (a message, or an earlier file, is making one)
        let c = create()
        Task {
            do {
                let id = try await c.value
                if draftWanted && convID.isEmpty { setDraft(id); takeConversation(id) } else { forget(id) }
            } catch { notMade(error) }
            created()
        }
    }

    private func create() -> Task<String, Error> {
        creating = true
        // (the project it is opened from: where the conversation belongs on an older server, on a
        // newer one only a hint; one that is gone would be refused)
        let from = global ? (store?.project(store?.currentProjectID)?.id ?? "") : scope
        return Task {
            let c = try await api().call("POST", "/operator/conversations", body: ["scope": .string(from)])
            put(c)
            return c["id"].string
        }
    }

    private func created() {
        creating = false
        if draftWanted && convID.isEmpty { startDraft() }  // (files of another new one waited for this)
    }

    private func notMade(_ error: Error) {
        if draftWanted { boxes[""]?.adoptFailed(error.localizedDescription) }
        draftWanted = false
    }

    /// The new conversation on the page is this one now, its waiting files too.
    private func takeConversation(_ id: String) {
        gen += 1
        draftWanted = false
        convID = id
        scope = conversations[id]?["scope"].string ?? scope
        if let b = boxes.removeValue(forKey: "") { boxes[id] = b; b.adopt(id) }
    }

    /// Its last file was removed: one made for files alone goes.
    private func discardDraft() {
        if draftWanted || (!draftID.isEmpty && draftID == convID) { new(scope: scope) }
    }

    /// The page goes to another conversation ("" a new one): one made for files alone goes, and a
    /// send that waited for its uploads isn't sent.
    private func leave(to id: String) {
        if convID.isEmpty { dropBox("") } else { boxes[convID]?.state.sendQueued = false }
        draftWanted = false
        guard !draftID.isEmpty, draftID != id else { return }
        let old = draftID
        dropBox(old)
        forget(old)
    }

    private func forget(_ id: String) {
        conversations[id] = nil
        Task { _ = try? await api().call("DELETE", "/operator/conversations/\(id)") }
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
            do { settings = try await api().call("PUT", "/operator/settings", body: .object(fields)) }
            catch { store?.toast("Operator's settings weren't saved: \(error.localizedDescription)", error: true); await loadSettings() }
        }
    }

    // MARK: Conversations

    /// The page shows: the first time what waits for an answer, else a new conversation (an older
    /// server's: about the open project).
    func start() {
        guard supported, convID.isEmpty else { started = true; return }
        if global {
            if started { return }
            started = true
            if let w = waitsElsewhere, !w["read_only"].bool { open(w["id"].string) }
        } else if rows.isEmpty && !creating && box.state.files.isEmpty {
            new(scope: store?.currentProjectID ?? "")
        }
    }

    func open(_ id: String) {
        guard supported, !id.isEmpty else { return }
        leave(to: id)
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
        leave(to: "")
        gen += 1
        convID = ""; scope = global ? "" : s
        events = []; live = []; buffer = []; historyLoading = false
    }

    /// Whether the message box may send now.
    var canSend: Bool {
        guard blocker.isEmpty, !readOnly, !box.anyFailed else { return false }
        if !box.state.files.isEmpty { return !box.state.sendQueued }
        return !creating && !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// The message box: its text and files, once the files are there.
    func submit() {
        let b = box
        if b.anyFailed { b.state.sendQueued = false; store?.toast("Remove the files that couldn't be attached first", error: true); return }
        let t = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard supported, blocker.isEmpty, !readOnly, !t.isEmpty || !b.state.files.isEmpty else { b.state.sendQueued = false; return }
        if b.anyUploading { b.state.sendQueued = true; return }
        b.state.sendQueued = false
        draft = ""
        send(t, files: b.take())
    }

    private func sendIfQueued(_ b: OperatorFiles) {
        guard b.state.sendQueued, b === boxes[convID], !b.anyUploading else { return }
        if b.anyFailed { b.state.sendQueued = false; return }
        submit()
    }

    func send(_ text: String, files: [PendingFile] = []) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty || !files.isEmpty, supported else { return }
        if !convID.isEmpty { return post(convID, t, files) }
        if creating { return notSent(t, files, to: "", "the conversation is still being made") }
        let g = gen, c = create()
        Task {
            do {
                let id = try await c.value
                if g == gen && convID.isEmpty { takeConversation(id) }
                post(id, t, files)
            } catch {
                notMade(error)
                notSent(t, files, to: "", error.localizedDescription)
            }
            created()
        }
    }

    private func post(_ id: String, _ t: String, _ files: [PendingFile]) {
        sending += 1
        let wasDraft = id == draftID
        if wasDraft { setDraft("") }
        var body: [String: JSON] = ["text": .string(t)]
        if !files.isEmpty { body["attachments"] = .array(files.map { ["sha": .string($0.sha), "name": .string($0.name)] }) }
        Task {
            do { _ = try await api().call("POST", "/operator/conversations/\(id)/messages", body: .object(body)) }
            catch {
                // (refused: still nothing sent to it; no answer: it may have arrived)
                if wasDraft, (error as? AppError)?.status ?? 0 > 0, id == convID, draftID.isEmpty, conv["title"].string.isEmpty { setDraft(id) }
                notSent(t, files, to: id, error.localizedDescription)
            }
            sending -= 1
        }
    }

    /// It didn't go: the text comes back (unless something new was written meanwhile), and its files.
    private func notSent(_ t: String, _ files: [PendingFile], to id: String, _ why: String) {
        store?.toast("Not sent: \(why)", error: true)
        if draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { draft = t }
        if !files.isEmpty && (id.isEmpty || conversations[id] != nil) { box(id).giveBack(files) }
    }

    /// Stops following a chat (it works on).
    func unfollow(_ chat: String) {
        guard !convID.isEmpty, !chat.isEmpty else { return }
        let id = convID
        Task {
            do { put(try await api().call("DELETE", "/operator/conversations/\(id)/following/\(chat)")) }
            catch { store?.toast("Operator still follows it: \(error.localizedDescription)", error: true) }
        }
    }

    func askFocus() { focusAsked += 1 }

    func stop() {
        guard !convID.isEmpty else { return }
        let id = convID
        Task {
            do { _ = try await api().call("POST", "/operator/conversations/\(id)/stop") }
            catch { store?.toast("Operator wasn't stopped: \(error.localizedDescription)", error: true) }
        }
    }

    func delete(_ id: String) {
        Task {
            do {
                _ = try await api().call("DELETE", "/operator/conversations/\(id)")
                conversations[id] = nil
                dropBox(id)
                if id == convID { new(scope: scope) }
            } catch { store?.toast("The conversation wasn't deleted: \(error.localizedDescription)", error: true) }
        }
    }

    func clearAll() {
        Task {
            do {
                _ = try await api().call("DELETE", "/operator/conversations")
                for id in conversations.keys { dropBox(id) }
                conversations = [:]
                if !convID.isEmpty { new(scope: scope) }
            } catch { store?.toast("The conversations weren't deleted: \(error.localizedDescription)", error: true) }
        }
    }

    /// "Ask Operator about this chat": its one conversation with the chat named in the message box,
    /// after what is there (never sent from here); on an older server a new conversation in the
    /// chat's project, about it.
    func askAbout(_ threadID: String) {
        guard supported, let t = store?.threads[threadID] else { return }
        if global {
            if convID.isEmpty || readOnly {
                if let c = list.first(where: { !$0["read_only"].bool }), box.state.files.isEmpty { open(c["id"].string) }
                else if readOnly { new(scope: "") }
            }
            started = true
            let named = Self.naming(title: t.title, project: store?.project(t.projectID)?.name ?? "",
                                    coordinator: store?.mainChat(of: t.projectID)?.id == threadID)
            draft = Self.appended(draft, named)
            store?.showOperator = true
            askFocus()
            return
        }
        Task {
            do {
                let c = try await api().call("POST", "/operator/conversations", body: ["scope": .string(t.projectID), "chat": .string(threadID)])
                put(c)
                about[c["id"].string] = threadID
                open(c["id"].string)
                store?.showOperator = true
                askFocus()
            } catch { store?.toast("Operator couldn't start a conversation: \(error.localizedDescription)", error: true) }
        }
    }

    /// How a chat is named to Operator: "About “Fix login” in Portal: ".
    static func naming(title: String, project: String, coordinator: Bool) -> String {
        let t = title.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return coordinator || t.isEmpty ? "About \(project)'s coordinator: " : "About “\(t)” in \(project): "
    }

    /// After what is being written; not twice.
    static func appended(_ draft: String, _ text: String) -> String {
        var was = Substring(draft)
        while let c = was.last, c.isWhitespace { was.removeLast() }
        if was.hasSuffix(text.trimmingCharacters(in: .whitespaces)) { return draft }
        return was.isEmpty ? text : was + "\n\n" + text
    }

    // MARK: Proposals and posts

    /// One that Settings would confirm asks for the second device (or the bootstrap secret) first.
    func answer(_ id: String, _ a: String, title: String = "") async {
        guard ["approve", "deny"].contains(a) else { return }
        do {
            let p = try await api().confirmed("POST", "/operator/proposals/\(id)/answer", body: ["answer": .string(a)],
                                                     purpose: "Operator: \(title)")
            apply(p)
        } catch let e as ConfirmRefused where e.reason == ConfirmRefused.cancelled.reason {
            // (the confirmation given up: the card waits on)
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
                _ = try await api().call("PATCH", "/feed/\(itemID)", body: ["dismissed": true])
                undone.insert(itemID)
                if let st = store { if let sc = st.feed.scope { await st.feed.load(st, scope: sc) } }
            } catch { store?.toast("Not undone: \(error.localizedDescription)", error: true) }
        }
    }

    // MARK: Links

    /// The chat a card gave work to, one it follows, or one it has news of.
    func openChat(_ id: String) {
        guard let store else { return }
        guard store.threads[id] != nil else { store.toast("That chat is gone", error: true); return }
        store.showOperator = false
        store.showDashboard = false
        store.openChat(id)
    }

    /// The models that can run it: they passed the tool-call test, and aren't a plan's (a Claude
    /// subscription's or a ChatGPT plan's run only inside an agent's container).
    var usableModels: [LLMModel] {
        guard let store else { return [] }
        return store.models.filter { m in
            m.tested > 0 && m.caps.tools == true && store.providers.first { $0.id == m.providerID }?.agentsOnly != true
        }
    }

    /// What a model's provider is, and where ("Anthropic · api.anthropic.com").
    func provider(_ modelID: String) -> String {
        guard let store, let m = store.models.first(where: { $0.id == modelID }),
              let p = store.providers.first(where: { $0.id == m.providerID }) else { return "" }
        let hosts = ["anthropic": "api.anthropic.com", "openai": "api.openai.com",
                     "google": "generativelanguage.googleapis.com", "openrouter": "openrouter.ai"]
        let host = URL(string: p.baseURL)?.host ?? hosts[p.kind] ?? ""
        let name = p.name.isEmpty ? p.kind : p.name
        return host.isEmpty ? name : "\(name) · \(host)"
    }

    /// Under the message box while files wait: where they go, and what Operator can't open.
    var fileNotes: [String] {
        let files = box.state.files
        guard !files.isEmpty else { return [] }
        var out: [String] = []
        if loaded && settings["model_local"].boolOrNil == false {
            let p = provider(settings["model_id"].string)
            out.append("What Operator reads of these files goes to \(p.isEmpty ? "its model's provider" : p). Images go as they are.")
        }
        return out + files.filter { !$0.remark.isEmpty && $0.error.isEmpty }.map { "\($0.name): \(OperatorTranscript.clean($0.remark))" }
    }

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
