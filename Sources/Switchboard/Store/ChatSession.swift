import AppKit
import Foundation
import Observation
import UniformTypeIdentifiers

/// A file waiting to go with the next message (client contract §4, "Composer attachments").
struct PendingFile: Identifiable, Equatable {
    let id = UUID()
    var name: String
    var path: URL?
    var size: Int
    var mime: String
    var data: Data?
    var progress: Double = 0
    var sha: String = ""
    var error: String = ""
    var preview: JSON = .null
    /// A large file's line while it goes (chunked: "Uploading… 34% · 412 MB of 1.2 GB · …"); "" a small one's.
    var note = ""
    /// What the server said of it once there (Operator can't open it, or only in part).
    var remark = ""
    var uploading: Bool { sha.isEmpty && error.isEmpty }
    var isPicture: Bool { ["image/png", "image/jpeg", "image/gif", "image/webp", "image/bmp"].contains(mime) }
    static func == (a: PendingFile, b: PendingFile) -> Bool {
        a.id == b.id && a.progress == b.progress && a.sha == b.sha && a.error == b.error && a.note == b.note
    }
}

@MainActor @Observable
final class ChatSession {
    unowned let store: AppStore
    let threadID: String

    var events: [StreamEvent] = []
    var overlay = LiveOverlay()
    var rows: [Row] = []
    var stats: ChatStats? = nil
    var start: StartPhase? = nil
    var startOffset: Int64 = 0
    var placement: JSON = .null
    var timers: [JSON] = []
    var historyLoading = false
    var historyOlder = false
    var olderLoading = false
    var olderError = ""
    var loadError = ""
    var openWork: Set<String> = []
    /// Counts the user's sends: the transcript goes to the end on each.
    var sends = 0
    var askDrafts: [String: JSON] = [:]
    var askSent: [String: Date] = [:]
    var doneBanner: JSON? = nil
    var previews: [String: JSON] = [:]  // attachment_preview by sha
    /// Shell commands running now (CHAT-019), by call id: from `tool_progress` with `since`, or the record.
    var commands: [String: (title: String, since: Int64)] = [:]
    private var commandsEnded: Set<String> = []
    private var commandGen = 0

    // Composer: kept per chat in the store, so a chat's draft and files survive switching away.
    let composer: ComposerState
    var draft: String { get { composer.draft } set { composer.draft = newValue } }
    var files: [PendingFile] { get { composer.files } set { composer.files = newValue } }
    var grantPush: Bool { get { composer.grantPush } set { composer.grantPush = newValue } }
    var grantPR: Bool { get { composer.grantPR } set { composer.grantPR = newValue } }
    var sendQueued: Bool { get { composer.sendQueued } set { composer.sendQueued = newValue } }
    var sending = false
    private var closed = false
    /// Bumped by every fresh read of the history: an older read's answer is dropped.
    private var generation = 0

    private var buffered: [StreamEvent] = []
    private var loading = false
    private var rebuildScheduled = false
    private var lastRebuild = Date.distantPast
    private var tickTimer: Timer?
    private var oldestID: Int64 = 0
    private var reachedStart = false
    private var timersLoading = false
    private var timersAgain = false
    /// When this chat was first seen starting without a start record; asked once, 1.5 s later.
    private var startingSince: Date?
    private var startAsked = false

    init(store: AppStore, threadID: String) {
        self.store = store
        self.threadID = threadID
        if let c = store.composers[threadID] { composer = c } else {
            composer = ComposerState(); store.composers[threadID] = composer
        }
    }

    var thread: ChatThread? { store.threads[threadID] }
    var tidy: Bool { !store.showDetails }
    var working: Bool { thread?.isWorking ?? false }
    var isMain: Bool { thread.map { store.mainChat(of: $0.projectID)?.id == $0.id } ?? false }

    func close() {
        closed = true
        // opening another chat cancels a send waiting for its uploads
        sendQueued = false
        tickTimer?.invalidate()
        if !events.isEmpty { store.chatCache.put(threadID, events, tidy: tidy) }
    }

    // MARK: - Loading

    func open() {
        let cached = store.chatCache.tidy[threadID] == tidy ? store.chatCache.events[threadID] : nil
        if let c = cached, !c.isEmpty {
            events = c
            oldestID = c.first?.id ?? 0
            historyOlder = true
            rebuild()
        } else {
            historyLoading = true
        }
        startTicker()
        Task { await loadRecord() }
        Task { await loadHistory(since: cached?.last?.id) }
        Task { await loadTimers() }
        Task { await loadHelperTodos() }
    }

    func reload(full: Bool) {
        generation += 1
        events = []; rows = []; overlay = LiveOverlay(); historyLoading = true
        Task { await loadHistory(since: nil) }
    }

    func catchUp() {
        Task {
            await loadRecord()
            if let last = events.last?.id { await loadHistory(since: last) }
        }
    }

    private func startTicker() {
        tickTimer?.invalidate()
        tickTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                if self.working { self.tickWork() }
                // a start that began while the stream was away
                if self.thread?.status == "starting", self.start == nil {
                    let since = self.startingSince ?? Date()
                    self.startingSince = since
                    if !self.startAsked, Date().timeIntervalSince(since) >= 1.5 {
                        self.startAsked = true
                        await self.loadRecord()
                    }
                } else {
                    self.startingSince = nil; self.startAsked = false
                }
                // answers that didn't go through come back after 6 s
                for (id, at) in self.askSent where Date().timeIntervalSince(at) > 6 { self.askSent[id] = nil }
            }
        }
    }

    func loadRecord() async {
        guard let c = store.client else { return }
        let cgen = commandGen
        do {
            let j = try await c.get("/threads/\(threadID)")
            var t = ChatThread(j["thread"])
            if let local = store.threads[threadID] { t.unread = false; if local.updated > t.updated { t.status = local.status } }
            store.threads[threadID] = t
            store.todos[threadID] = j["todos"].array.enumerated().map { TodoItem($1, index: $0) }
            if j["stats"].exists { stats = ChatStats(j["stats"]) }
            placement = j["placement"]
            seedCommand(j["command"], status: t.status, gen: cgen)
            if j["start"].exists {
                let sp = StartPhase(j["start"])
                if start == nil || sp.now >= (start?.now ?? 0) { setStart(sp) }
            } else if t.status != "starting" {
                start = nil
            }
            rebuild()
        } catch {
            if (error as? AppError)?.status == 404, !closed, store.openThreadID == threadID {
                store.threads[threadID] = nil
                store.openMainChat()
            }
        }
    }

    // MARK: - The running command (CHAT-019)

    /// The command shown: of those running, the one running longest, with its stage and subject.
    var command: (id: String, stage: String, subject: String, since: Int64)? {
        guard let (id, c) = commands.min(by: { $0.value.since != $1.value.since ? $0.value.since < $1.value.since : $0.key < $1.key }) else { return nil }
        return (id, Steps.stage(kind: "execute", title: c.title, input: .null, mcpNames: [:]),
                Steps.subject(kind: "execute", title: c.title, input: .null), c.since)
    }

    /// "2m 10s" from the command's start to now, on the server's clock (a since ahead of it is now).
    func commandTime(now: Date = Date()) -> String {
        guard let c = command else { return "" }
        let n = Int64(now.timeIntervalSince1970 * 1000) + (store.clockOffset ?? 0)
        return Self.runTime(n - c.since)
    }

    /// "Running bin/test · 2m 10s".
    func commandLine(now: Date = Date()) -> String {
        guard let c = command else { return "" }
        return c.subject.isEmpty ? "\(c.stage) · \(commandTime(now: now))" : "\(c.stage) \(c.subject) · \(commandTime(now: now))"
    }

    nonisolated static func runTime(_ ms: Int64) -> String {
        let sec = max(0, ms / 1000)
        if sec < 60 { return "\(sec)s" }
        if sec < 3600 { return "\(sec / 60)m \(sec % 60)s" }
        return "\(sec / 3600)h \(sec / 60 % 60)m"
    }

    /// A running shell call's progress with since sets one (a pending one may still wait for the
    /// user's permission: not yet; its since stays as first said, its title as last said); its call
    /// or finished progress ends it; a status but running/starting, a turn's start and end end all.
    func commandEvent(_ type: String, _ p: JSON) {
        let id = p["id"].string
        if type == "tool_progress", p["kind"].string == "execute", p["status"].string == "in_progress", !id.isEmpty, p["since"].int64 > 0 {
            var c = commands[id] ?? (title: "", since: p["since"].int64)
            if !p["title"].string.trimmingCharacters(in: .whitespaces).isEmpty { c.title = p["title"].string }
            commandsEnded.remove(id)
            commands[id] = c
        } else if type == "tool_call" || type == "tool_progress" {
            let st = p["status"].string
            if !id.isEmpty, type == "tool_call" || st == "completed" || st == "failed" {
                commandsEnded.insert(id)  // (also one not known here: its record may be on its way)
                commands[id] = nil
            }
        } else if type == "run_finished" || type == "run_started"
                    || (type == "status" && !["running", "starting"].contains(p["status"].string)) {
            commandGen += 1; commands = [:]; commandsEnded = []
        }
    }

    /// The record's command: taken unless the turn ended or began meanwhile, or its call ended;
    /// one known already keeps what the stream said of it.
    private func seedCommand(_ c: JSON, status: String, gen: Int) {
        let id = c["id"].string
        guard gen == commandGen, !id.isEmpty, c["since"].int64 > 0, !commandsEnded.contains(id), commands[id] == nil,
              status == "running" || status == "starting" else { return }
        commands[id] = (c["title"].string, c["since"].int64)
    }

    private func setStart(_ sp: StartPhase) {
        start = sp
        if sp.now > 0 { startOffset = sp.now - Int64(Date().timeIntervalSince1970 * 1000) }
    }

    func loadHistory(since: Int64?) async {
        guard let c = store.client else { return }
        let gen = generation
        loading = true
        defer {
            if gen == generation { finishLoading() }
        }
        do {
            var q: [String: String] = [:]
            if tidy { q["lean"] = "1" }
            if let since {
                q["since"] = "\(since)"
                let page = try await c.get("/threads/\(threadID)/events", query: q)
                guard gen == generation else { return }
                merge(page.array.map(StreamEvent.init))
            } else {
                q["last"] = "500"
                let page = try await c.get("/threads/\(threadID)/events", query: q)
                guard gen == generation else { return }
                let evs = page.array.map(StreamEvent.init)
                events = []
                merge(evs)
                historyOlder = evs.count >= 500
                // a server from before last= answers with the first 5000 (more than asked): read on
                if evs.count > 500 {
                    var more = evs
                    while more.count >= 5000, let last = more.last?.id {
                        q["last"] = nil; q["since"] = "\(last)"
                        more = try await c.get("/threads/\(threadID)/events", query: q).array.map(StreamEvent.init)
                        guard gen == generation else { return }
                        merge(more)
                    }
                    historyOlder = false
                }
                rebuild(force: true)
                // a coordinator's chat is read back, page by page, to the user's last message;
                // any chat whose first page fills little reads one more
                if thread?.isCoordinator ?? false {
                    while historyOlder, gen == generation, !events.contains(where: { $0.type == "user_message" }) {
                        let n = events.count
                        await loadOlder()
                        if events.count == n { break }
                    }
                } else if historyOlder, rows.count < 8 {
                    await loadOlder()
                }
            }
            guard gen == generation else { return }
            // after loading, nothing streams any more
            overlay.texts = [:]
            if !working { overlay.clear() }
            loadError = ""
        } catch {
            if gen == generation { loadError = error.localizedDescription }
        }
        if gen == generation { rebuild(force: true) }
    }

    private func finishLoading() {
            loading = false
            historyLoading = false
            let b = buffered; buffered = []
            for e in b { receive(e) }
    }

    func loadOlder() async {
        guard historyOlder, !olderLoading, let c = store.client, let oldest = events.first?.id else { return }
        if events.contains(where: { $0.type == "context_cleared" }) { historyOlder = false; return }
        olderLoading = true
        defer { olderLoading = false }
        let gen = generation
        var q: [String: String] = ["last": "500", "before": "\(oldest)"]
        if tidy { q["lean"] = "1" }
        do {
            let page = try await c.get("/threads/\(threadID)/events", query: q)
            guard gen == generation else { return }
            let evs = page.array.map(StreamEvent.init)
            olderError = ""
            historyOlder = evs.count >= 500
            merge(evs)
            rebuild(force: true)
        } catch {
            if gen == generation, !(error is CancellationError) { olderError = error.localizedDescription }
        }
    }

    private func merge(_ evs: [StreamEvent]) {
        guard !evs.isEmpty else { return }
        var byID = Dictionary(events.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for e in evs where e.id > 0 { byID[e.id] = ChatCache.lean(e, tidy: tidy) }
        events = byID.values.sorted { $0.id < $1.id }
        for e in evs where e.type == "attachment_preview" { previews[e.payload["sha"].string] = e.payload["preview"] }
    }

    func loadTimers() async {
        guard let c = store.client else { return }
        if timersLoading { timersAgain = true; return }
        timersLoading = true
        defer { timersLoading = false }
        repeat {
            timersAgain = false
            if let j = try? await c.get("/threads/\(threadID)/timers") {
                timers = j["timers"].exists ? j["timers"].array : j.array
            }
        } while timersAgain
    }

    func loadHelperTodos() async {
        guard let c = store.client else { return }
        for child in store.children(of: threadID) where !child.archived && store.todos[child.id] == nil {
            if let j = try? await c.get("/threads/\(child.id)") {
                store.todos[child.id] = j["todos"].array.enumerated().map { TodoItem($1, index: $0) }
            }
        }
    }

    // MARK: - Live events

    func receive(_ e: StreamEvent) {
        if loading && e.id > 0 { buffered.append(e); return }
        let p = e.payload
        let s = { (k: String) in p[k].string }
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        if ["tool_progress", "tool_call", "run_started", "run_finished", "status"].contains(e.type) { commandEvent(e.type, p) }

        switch e.type {
        case "assistant_delta":
            let mid = s("message_id")
            var cur = overlay.texts[mid] ?? (text: "", order: overlay.order)
            if overlay.texts[mid] == nil { overlay.order += 1 }
            cur.text += s("text")
            overlay.texts[mid] = cur
            overlay.thinking = false
            scheduleRebuild(ms: 33)
            return
        case "reasoning_delta":
            if !overlay.thinking { overlay.thinkingSince = now }
            overlay.thinking = true
            overlay.reasoning[s("message_id"), default: ""] += s("text")
            scheduleRebuild(ms: 120)
            return
        case "tool_progress":
            let id = s("id")
            if overlay.tools[id] == nil { overlay.order += 1 }
            overlay.tools[id] = (p, overlay.tools[id]?.order ?? overlay.order, overlay.tools[id]?.at ?? now)
            overlay.thinking = false
            scheduleRebuild(ms: 120)
            return
        case "chat_stats":
            stats = ChatStats(p); return
        case "start_phase":
            if s("phase").isEmpty { start = nil } else { setStart(StartPhase(p)) }
            return
        case "interjected":
            let ids = p["events"].array.map { $0.int64 }
            if !ids.isEmpty { for i in ids { overlay.reached.insert(i) } ; store.threads[threadID]?.queued.removeAll { ids.contains($0) } }
            else { overlay.reachedOlder += p["kinds"].strings.filter { $0 == "user" }.count }
            rebuild(); return
        case "review_changed":
            NotificationCenter.default.post(name: .reviewChanged, object: threadID)
            return
        default: break
        }

        guard e.id > 0 else { return }
        if let last = events.last?.id, e.id <= last { return }
        events.append(ChatCache.lean(e, tidy: tidy))
        overlay.arrivals["\(e.id)"] = Date()

        switch e.type {
        case "assistant_text":
            overlay.texts[s("message_id")] = nil
        case "tool_call":
            overlay.tools[s("id")] = nil
        case "reasoning":
            overlay.thinking = false; overlay.reasoning[s("message_id")] = nil
        case "run_started":
            overlay.clear()
            if p["queued"].exists { store.threads[threadID]?.queued = p["queued"].array.map { $0.int64 } }
            else if !p["mail_ids"].array.isEmpty { store.threads[threadID]?.queued = [] }
        case "run_finished":
            overlay.clear()
            NotificationCenter.default.post(name: .turnEnded, object: threadID)
        case "status":
            if !["running", "starting"].contains(s("status")) { overlay.clear(); start = nil }
            if p["queued"].exists { store.threads[threadID]?.queued = p["queued"].array.map { $0.int64 } }
        case "user_message":
            if p["queued"].bool { store.threads[threadID]?.queued.append(e.id) }
            if p["review"].exists || p["reply_to"].exists { NotificationCenter.default.post(name: .reviewChanged, object: threadID) }
        case "review_reply":
            NotificationCenter.default.post(name: .reviewChanged, object: threadID)
        case "timer":
            Task { await loadTimers() }
        case "attachment_preview":
            previews[s("sha")] = p["preview"]
        case "context_cleared":
            if let i = events.lastIndex(where: { $0.type == "context_cleared" }) { events = Array(events[i...]) }
        case "subagent_started":
            Task { await loadHelperTodos() }
        default: break
        }
        scheduleRebuild(ms: 16)
    }

    /// Project-level events that matter to the open chat's panels.
    func projectEvent(_ e: StreamEvent) {}

    private func scheduleRebuild(ms: Int) {
        guard !rebuildScheduled else { return }
        rebuildScheduled = true
        Task {
            try? await Task.sleep(for: .milliseconds(ms))
            rebuildScheduled = false
            rebuild()
        }
    }

    /// Once a second while working: the live work row's time moves on (the rest stays as built).
    private func tickWork() {
        guard let i = rows.lastIndex(where: { $0.work?.ticking == true }) else { return }
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        if let w = rows[i].work, w.end < now { rows[i].work?.end = now }
    }

    func rebuild(force: Bool = false) {
        var b = TranscriptBuilder(tidy: tidy, threadID: threadID, mcpNames: store.mcpNames, queued: Set(thread?.queued ?? []))
        let new = b.build(events, overlay: overlay, working: working)
        if new != rows { rows = new }
        lastRebuild = Date()
    }

    // MARK: - Plan

    /// The chat's own todos, or its agents standing in as the plan (the "team plan").
    var plan: (items: [TodoItem], team: Bool) {
        let own = store.todos[threadID] ?? []
        if !own.isEmpty { return (own, false) }
        var cards: [Row] = []
        for r in rows.reversed() {
            if r.kind == .user { break }
            if r.kind == .agentCard { cards.insert(r, at: 0) }
        }
        let items = cards.map { r -> TodoItem in
            let child = r.linkThread
            let status: String
            if r.status == "reported" || r.status == "done" { status = "completed" } else if let t = store.threads[child] {
                switch store.stateOf(t) {
                case .error, .stopped: status = "cancelled"
                case .idle: status = "pending"
                default: status = "in_progress"
                }
            } else { status = "pending" }
            return TodoItem(id: child, content: store.threads[child]?.title.isEmpty == false ? store.threads[child]!.title : r.title, status: status)
        }
        return (items, true)
    }

    // MARK: - Sending

    static let grantPattern1 = try! NSRegularExpression(pattern: #"\b(push|publish|pull request|merge request)\b"#, options: [.caseInsensitive])
    static let grantPattern2 = try! NSRegularExpression(pattern: #"\b(PR|MR)s?\b"#)

    var showGrants: Bool {
        if grantPush || grantPR { return true }
        let r = NSRange(location: 0, length: (draft as NSString).length)
        return Self.grantPattern1.firstMatch(in: draft, range: r) != nil || Self.grantPattern2.firstMatch(in: draft, range: r) != nil
    }

    var anyFailed: Bool { files.contains { !$0.error.isEmpty } }
    var anyUploading: Bool { files.contains { $0.uploading } }

    func send(now: Bool = false, text override: String? = nil, mentions: [JSON] = []) {
        if anyFailed { store.toast("Remove the files that couldn't be attached first", error: true); return }
        let text = override ?? draft
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && files.isEmpty { sendQueued = false; return }
        if closed { return }
        if anyUploading {
            // the send waits for the uploads, keeping what it was asked to do
            sendQueued = true; composer.queuedNow = now; composer.queuedMentions = mentions
            return
        }
        sendQueued = false
        let sent = files
        let refs: [JSON] = files.map { ["sha": .string($0.sha), "name": .string($0.name), "mime": .string($0.mime), "size": .num($0.size)] }
        var body: [String: JSON] = [
            "text": .string(text), "grant": ["push": .bool(grantPush || grantPR), "pr": .bool(grantPR)],
            "attachments": .array(refs), "client_id": .string(UUID().uuidString),
        ]
        if now { body["now"] = true; body["defer"] = true }
        if !mentions.isEmpty { body["mentions"] = .array(mentions) }
        if override == nil { draft = "" }
        files = []; grantPush = false; grantPR = false
        sending = true
        sends += 1
        Task {
            defer { sending = false }
            do {
                try await store.client?.call("POST", "/threads/\(threadID)/messages", body: .object(body))
            } catch {
                store.toast("Not sent: " + error.localizedDescription, error: true)
                if draft.isEmpty { draft = text }
                if files.isEmpty { files = sent }
            }
        }
    }

    /// Send now: the step stops for the waiting messages, unless a shell command runs (CHAT-014):
    /// then the messages go with its result (`defer`), and Interrupt anyway (`anyway`) ends it too.
    func sendNow(anyway: Bool = false) {
        Task {
            do {
                let j = try await store.client?.call("POST", "/threads/\(threadID)/interrupt", body: anyway ? nil : ["defer": true])
                // (deferred: the interrupt_deferred line says so; neither: the agent took them meanwhile)
                if j?["interrupted"].bool != true && j?["deferred"].bool != true { await loadRecord() }
            } catch { store.toast("Couldn't interrupt the agent: " + error.localizedDescription, error: true) }
        }
    }

    func stop(tree: Bool) {
        Task {
            do { try await store.client?.call("POST", "/threads/\(threadID)/stop" + (tree ? "?tree=1" : "")) } catch {
                store.toast(error.localizedDescription, error: true)
            }
        }
    }

    // MARK: - Attachments

    func attach(urls: [URL]) {
        for u in urls { attach(url: u) }
    }

    func attach(url: URL) {
        let limits = store.uploadLimits
        if files.count >= limits.maxFiles { store.toast("Up to \(limits.maxFiles) files a message", error: true); return }
        if files.contains(where: { $0.path == url }) { return }
        var isDir: ObjCBool = false
        FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir)
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        var f = PendingFile(name: url.lastPathComponent, path: url, size: size,
                            mime: UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "application/octet-stream")
        f.error = isDir.boolValue ? "Folders can't be attached" : Self.refusal(size: Int64(size), others: files, limits: limits)
        files.append(f)
        guard f.error.isEmpty else { return }
        if Int64(size) > UploadLimits.small { uploadChunked(f.id, url: url, size: Int64(size), limits: limits) }
        else if let data = try? Data(contentsOf: url) { upload(f.id, data) }
        else if let i = files.firstIndex(where: { $0.id == f.id }) { files[i].error = "Can't read this file." }
    }

    func attach(data: Data, name: String, mime: String) {
        let limits = store.uploadLimits
        if files.count >= limits.maxFiles { store.toast("Up to \(limits.maxFiles) files a message", error: true); return }
        var f = PendingFile(name: name, path: nil, size: data.count, mime: mime, data: data)
        // (pasted bytes go in one request)
        f.error = Self.refusal(size: Int64(data.count), others: files, limits: limits.chunked ? UploadLimits(maxMessage: limits.maxMessage, chunked: true) : limits)
        files.append(f)
        if f.error.isEmpty { upload(f.id, data) }
    }

    /// Why a file of this size can't be added, or "".
    static func refusal(size: Int64, others: [PendingFile], limits: UploadLimits) -> String {
        let total = others.filter { $0.error.isEmpty }.reduce(size) { $0 + Int64($1.size) }
        if size > limits.maxFile && !limits.chunked {
            return "This server takes files up to \(UploadText.limit(limits.maxFile)). Update the server to send larger ones."
        }
        if size > limits.maxFile { return "Too large (max \(UploadText.limit(limits.maxFile)))" }
        if total > limits.maxMessage { return "Too much for one message (max \(UploadText.limit(limits.maxMessage)) in all)" }
        if size == 0 { return "The file is empty" }
        return ""
    }

    /// A large file, in chunks, in its turn.
    private func uploadChunked(_ id: UUID, url: URL, size: Int64, limits: UploadLimits) {
        guard let name = files.first(where: { $0.id == id })?.name else { return }
        let store = self.store, composer = self.composer, thread = threadID
        let up = ChunkedUpload(threadID: thread, url: url, name: name, size: size, limits: limits) { [weak store] in store?.client }
        composer.uploads[id] = up
        func show() {
            guard let i = composer.files.firstIndex(where: { $0.id == id }) else { return }
            composer.files[i].note = up.note
            composer.files[i].progress = size > 0 ? Double(min(max(up.sent, up.offset), size)) / Double(size) : 0
        }
        up.onChange = show
        show()
        Task {
            let outcome = await UploadLine.shared.run(up)
            composer.uploads[id] = nil
            if let i = composer.files.firstIndex(where: { $0.id == id }) {
                switch outcome {
                case .done(let j):
                    composer.files[i].sha = j["sha"].string; composer.files[i].mime = j["mime"].string
                    composer.files[i].name = j["name"].string; composer.files[i].size = j["size"].int
                    composer.files[i].preview = j["preview"]; composer.files[i].note = ""; composer.files[i].progress = 1
                case .failed(let e): composer.files[i].error = e; composer.files[i].note = ""
                case .cancelled: break
                }
            } else if case .done(let j) = outcome {
                // removed while it finished: delete it now
                try? await store.client?.call("DELETE", "/threads/\(thread)/attachments/\(j["sha"].string)")
            }
            if closed { if let live = store.chat, live.threadID == thread { live.sendIfQueued() } } else { sendIfQueued() }
        }
    }

    private func upload(_ id: UUID, _ data: Data) {
        guard let c = store.client, let name = files.first(where: { $0.id == id })?.name else { return }
        Task {
            do {
                let j = try await c.upload("POST", "/threads/\(threadID)/attachments", data: data, query: ["name": name]) { p in
                    Task { @MainActor in
                        if let i = self.files.firstIndex(where: { $0.id == id }) { self.files[i].progress = p }
                    }
                }
                if let i = files.firstIndex(where: { $0.id == id }) {
                    files[i].sha = j["sha"].string; files[i].mime = j["mime"].string; files[i].name = j["name"].string
                    files[i].size = j["size"].int; files[i].preview = j["preview"]
                } else {
                    // removed while it went: delete it now
                    try? await c.call("DELETE", "/threads/\(threadID)/attachments/\(j["sha"].string)")
                }
            } catch {
                if let i = files.firstIndex(where: { $0.id == id }) {
                    let msg = error.localizedDescription
                    files[i].error = msg.contains("in time") ? "The upload timed out." : msg
                }
            }
            // left and came back: the chat's current session sends what waited
            if closed { if let live = store.chat, live.threadID == threadID { live.sendIfQueued() } } else { sendIfQueued() }
        }
    }

    func sendIfQueued() {
        guard sendQueued, !closed, !anyUploading else { return }
        if anyFailed { sendQueued = false; return }
        send(now: composer.queuedNow && working, mentions: composer.queuedMentions)
    }

    func remove(_ f: PendingFile) {
        composer.uploads.removeValue(forKey: f.id)?.cancel()
        files.removeAll { $0.id == f.id }
        sendIfQueued()
        if !f.sha.isEmpty { Task { try? await store.client?.call("DELETE", "/threads/\(threadID)/attachments/\(f.sha)") } }
    }

    func pasteFromClipboard() -> Bool {
        let pb = NSPasteboard.general
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty {
            attach(urls: urls); return true
        }
        // a picture alone on the clipboard (not one that comes with text)
        if pb.string(forType: .string) == nil, let img = NSImage(pasteboard: pb), let tiff = img.tiffRepresentation,
           let rep = NSBitmapImageRep(data: tiff), let png = rep.representation(using: .png, properties: [:]) {
            let f = DateFormatter(); f.dateFormat = "HH.mm.ss"
            attach(data: png, name: "Pasted image \(f.string(from: Date())).png", mime: "image/png")
            return true
        }
        return false
    }

    // MARK: - Answers

    func answer(_ inboxID: String, _ text: String, always: Bool = false) {
        askSent[inboxID] = Date()
        var body: [String: JSON] = ["text": .string(text)]
        if always { body["always"] = true }
        Task { await store.answerInbox(inboxID, body: .object(body)) }
    }

    func markDone(discard: Bool = false) {
        Task {
            do {
                try await store.client?.call("POST", "/threads/\(threadID)/done" + (discard ? "?discard=1" : ""))
                doneBanner = nil
            } catch let e as AppError where e.status == 409 {
                doneBanner = e.body.exists ? e.body : ["error": .string(e.localizedDescription)]
            } catch {
                store.toast(error.localizedDescription, error: true)
            }
        }
    }

    func setModel(_ id: String, effort: String? = nil) {
        var body: [String: JSON] = ["model_id": .string(id)]
        if let effort { body["effort"] = .string(effort) }
        Task {
            do {
                let t = ChatThread(try await store.api().call("PATCH", "/threads/\(threadID)", body: .object(body)))
                if !t.id.isEmpty { store.threads[t.id] = t }
            } catch { store.toast(error.localizedDescription, error: true) }
        }
    }

    func setEffort(_ level: String) {
        Task {
            do {
                let t = ChatThread(try await store.api().call("PATCH", "/threads/\(threadID)", body: ["effort": .string(level)]))
                if !t.id.isEmpty { store.threads[t.id] = t }
            } catch { store.toast(error.localizedDescription, error: true) }
        }
    }

    // MARK: - Times

    var serverNow: Int64 { Int64(Date().timeIntervalSince1970 * 1000) + startOffset }
}

extension Notification.Name {
    static let reviewChanged = Notification.Name("sb.reviewChanged")
    static let turnEnded = Notification.Name("sb.turnEnded")
}

/// One chat's composer: its draft, files and grants, and a send waiting for uploads.
@Observable @MainActor
final class ComposerState {
    var draft = ""
    var files: [PendingFile] = []
    /// The large files still going, by file.
    @ObservationIgnored var uploads: [UUID: ChunkedUpload] = [:]
    var grantPush = false
    var grantPR = false
    var sendQueued = false
    var queuedNow = false
    var queuedMentions: [JSON] = []
}
