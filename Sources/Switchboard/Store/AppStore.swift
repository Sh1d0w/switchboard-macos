import AppKit
import Foundation
import Observation

enum Compat: String {
    case unknown, same, appOlder = "app-older", serverOlder = "server-older", appTooOld = "app-too-old", serverTooOld = "server-too-old"
    var blocked: Bool { self == .appTooOld || self == .serverTooOld }
}

enum AgentState: String {
    case needs, working, starting, queued, idle, done, stopped, error, waiting
    var word: String {
        switch self {
        case .needs: return "needs you"
        case .working: return "working"
        case .starting: return "starting"
        case .queued: return "queued"
        case .idle: return "idle"
        case .done: return "done"
        case .stopped: return "stopped"
        case .error: return "error"
        case .waiting: return "waiting for the model"
        }
    }
}

enum DockPanel: String, CaseIterable, Identifiable {
    case overview, artifacts, memory, skills, pulls
    var id: String { rawValue }
    var title: String {
        switch self {
        case .overview: return "Overview"
        case .artifacts: return "Artifacts"
        case .memory: return "Memory"
        case .skills: return "Skills"
        case .pulls: return "Pull Requests"
        }
    }
    var symbol: String {
        switch self {
        case .overview: return "rectangle.grid.1x2"
        case .artifacts: return "doc.richtext"
        case .memory: return "brain"
        case .skills: return "wand.and.stars"
        case .pulls: return "arrow.triangle.pull"
        }
    }
}

struct Toast: Identifiable, Equatable {
    let id = UUID()
    var text: String
    var isError = false
    var action: String? = nil
    var onAction: (() -> Void)? = nil
    static func == (a: Toast, b: Toast) -> Bool { a.id == b.id }
}

@MainActor @Observable
final class AppStore {
    static let shared = AppStore()

    // MARK: Connection
    var serverURL: String? = Prefs.serverURL
    var client: APIClient?
    var connected = false
    var connectionError = ""
    var compat: Compat = .unknown
    var compatMessage = ""
    var whoami: JSON = .null
    /// The Dashboard's feed (CHAT-021), when /whoami says `"feed": true`.
    let feed = FeedModel()
    /// What runs beside the chats (RES-002..): every machine's resources and shared items.
    let res = ResourceStore()
    /// Settings → Archived chats (LIFE-004..006): the list, what's picked, and its bulk deletes.
    let archive = ArchiveModel()
    /// Operator, the server's own assistant (OPS-001..006), when /whoami says `"operator": true`.
    let op = OperatorStore()
    /// What the agents did, per project (CHAT-022, CHAT-011), when /whoami says `"work": true`.
    let work = WorkModel()
    /// Device auth (SRV-016): the gate, this device's token, confirmations and approvals.
    let sec = SecurityModel()
    /// What the server takes in uploads (`GET /uploads/limits`), asked with /whoami and after a reconnect.
    var uploadLimits = UploadLimits.older
    var health: JSON = .null
    var everLoaded = false
    var meshQuestion: String? = nil

    // MARK: Data
    var projects: [Project] = []
    var threads: [String: ChatThread] = [:]
    var models: [LLMModel] = [] { didSet { if models != oldValue { nameModels() } } }
    var providers: [Provider] = [] { didSet { if providers != oldValue { nameModels() } } }
    /// Moves with each step's stats and each turn's end, in any chat (the gauge's panel reads the use again).
    var useMark = 0
    /// Every model's short name, and its account when another account has it too, by id.
    private(set) var modelNames: [String: ModelNames.Name] = [:]
    private func nameModels() { modelNames = ModelNames.names(models, providers) }
    var apiLevel: Int { whoami["api"].int }
    /// The server keeps a planner, tester and reviewer beside the advisor.
    var stagesSupported: Bool { apiLevel >= 3 }
    var agentEffortSupported: Bool { apiLevel >= 4 }
    var machines: [Machine] = []
    var inbox: [InboxItem] = []
    var gitConnections: [GitConnection] = []
    /// Answers on their way: inbox id → what was picked (the card's button spins, the rest are off).
    var answering: [String: String] = [:]
    var mcpServers: [McpServer] = []
    var pendingSpawns: [PendingSpawn] = []
    var pulls: [PullRequest] = []
    var artifacts: [ArtifactSummary] = []
    var automations: [Automation] = []
    var todos: [String: [TodoItem]] = [:]
    var activity: [String: (stage: String, subject: String)] = [:]
    var lastEventID: Int64 = 0
    var buildLog = ""
    var memorySearch: JSON = .null

    // MARK: Selection and UI
    var currentProjectID: String? = Prefs.lastProject
    var openThreadID: String? = nil
    var chat: ChatSession? = nil
    var showDashboard = true { didSet { if showDashboard { showOperator = false } else { needsYou = false } } }  // the desktop opens on the Dashboard
    /// The Dashboard's second mode: everything that waits for the user, in full (⌘I).
    var needsYou = false
    /// The item Needs you shows and marks for a moment (a click on its row elsewhere).
    var needsMark = ""
    /// Needs you, whatever page shows.
    var showInbox: Bool {
        get { showDashboard && needsYou }
        set { if newValue { openNeeds() } else { needsYou = false } }
    }
    func openNeeds(_ id: String = "") {
        showDashboard = true
        needsYou = true
        needsMark = id
    }
    /// The open project's tab (Work or Chat), on a server with Work cards.
    private(set) var tab = ProjectTab.chat
    /// The user picked it since the project opened (one without work yet stays where they are).
    @ObservationIgnored private var tabPicked = false
    /// The Work tab shows.
    var showsWork: Bool { work.supported && tab == .work && !showDashboard && !showOperator }
    /// The open chat shows (not a page in its place).
    var showsChat: Bool { !showDashboard && !showOperator && !showsWork }

    /// A request opened by itself over the page that shows (the Pull requests view has its own).
    var pullOpen: PullRef? = nil

    /// Leaves the Dashboard for the project under it, on the tab it was on.
    func leaveDashboard() { showDashboard = false }

    /// Makes another project the open one while the page that shows stays (an artifact or a
    /// request opens among its own project's).
    func selectProjectBehind(_ id: String) {
        guard !id.isEmpty, id != currentProjectID, project(id) != nil else { return }
        let dash = showDashboard, needs = needsYou
        openProject(id, auto: true)
        if dash { showDashboard = true; needsYou = needs }
    }

    func pickTab(_ t: ProjectTab) {
        tabPicked = true
        if let pid = currentProjectID { Prefs.setTab(t, project: pid) }
        tab = t
        showDashboard = false; showOperator = false
    }

    /// A project opens on the tab last picked there: Work the first time.
    private func keptTab() -> ProjectTab {
        tabPicked = false
        return Prefs.tab(project: currentProjectID ?? "") ?? .work
    }

    /// The cards were read: a project without any starts in its chat, until the user picks.
    func workRead() {
        guard tab == .work, !tabPicked, let pid = currentProjectID else { return }
        if work.loaded ? work.cards.isEmpty : (!work.error.isEmpty && Prefs.tab(project: pid) == nil) { tab = .chat }
    }
    /// Operator's page in place of the chat (⇧⌘O)
    /// Advice cards shown whole ("chat:event"), kept while the app runs: reopening a chat or a
    /// page of older history joining rebuilds the rows, and the card stays as it was.
    var openAdvice: Set<String> = []
    var showOperator = false { didSet { if showOperator { showDashboard = false } } }
    var showAutomations = false
    var showArtifactsBrowser = false
    var showNewProject = false
    var projectSettingsFor: Project? = nil
    /// The dock's view showing over the window (not .overview).
    var dock: DockPanel? = nil
    /// The Overview column beside an orchestrator chat.
    var showOverview = true
    /// The section the project settings open at (the Tools list's "Choose in project settings").
    var projectSettingsSection: ProjectDraft.Section? = nil
    var showHelp = false
    var showModelPicker = false
    /// ⌘E's switcher or ⌘P's actions (one at a time).
    var palette: PaletteKind? = nil
    /// The open chat's Resources list (its header chip, or the ••• menu's row).
    var showResources = false
    var openArtifactID: String? = nil
    /// The open artifact's kind, known as it opens (a video's sheet is sized for it from the start).
    var openArtifactKind = ""
    var toasts: [Toast] = []
    var settingsPane: String = "models"
    /// The projects whose agents show in the sidebar.
    var expanded: Set<String> = Set(Prefs.expanded)
    /// GET /backup, for the sidebar's line while backups need attention.
    var backup: JSON = .null
    /// How many readings in a row a machine's processor or memory was over 90% used.
    var machineLoads: [String: Int] = [:]
    var mainError: [String: String] = [:]  // project id → "can't start its agent yet"
    var showDetails: Bool = Prefs.showDetails {
        didSet { Prefs.showDetails = showDetails; chat?.reload(full: true) }
    }

    let notifier = Notifier()
    private var streamTask: Task<Void, Never>?
    private var retryTask: Task<Void, Never>?
    private var routeWatch: Timer?
    private var whoamiTimer: Timer?
    @ObservationIgnored private var observing = false
    @ObservationIgnored private var coalesceAgain: [String: Bool] = [:]
    @ObservationIgnored private var inboxLoading = false
    /// Inbox ids → the change count when the server took their answer: a list asked for before
    /// that still has them, and mustn't bring them back.
    @ObservationIgnored private var settled: [String: Int] = [:]
    @ObservationIgnored private(set) var changes = 0
    @ObservationIgnored private var inboxAgain = false
    @ObservationIgnored private var machinesLoading = false
    @ObservationIgnored private var machinesAgain = false
    /// Chats whose record is read for whether they wait for their model, once for a burst (CHAT-018).
    @ObservationIgnored private var modelWaitAsk: Set<String> = []
    @ObservationIgnored var modelWaitSeq: [String: Int] = [:]
    @ObservationIgnored private var modelWaitTask: Task<Void, Never>?
    /// The server's clock against this Mac's (ms): the largest `ts - now` a live event showed, a
    /// lower bound of the offset (each came after it was stamped). Nil until one came.
    var clockOffset: Int64? = nil
    var serverNow: Int64 { Int64(Date().timeIntervalSince1970 * 1000) + (clockOffset ?? 0) }
    private var readyCount = 0
    var chatCache = ChatCache()
    @ObservationIgnored var composers: [String: ComposerState] = [:]

    /// The app has one (`shared`); a test makes its own, so tests running alongside don't share its state.
    init() { work.store = self }

    // MARK: - Start and connect

    func start() {
        guard let s = ProcessInfo.processInfo.environment["SB_ADDR"] ?? serverURL, let url = URL(string: s) else { return }
        if serverURL == nil { serverURL = s }
        let c = APIClient(base: url)
        client = c
        sec.store = self
        sec.attach(c)
        connect()
        Task { await notifier.setup() }
        guard !observing else { return }
        observing = true
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                if self.compat.blocked { await self.checkWhoami() }
                self.notifier.windowFocused(self)
            }
        }
    }

    func connect(confirmed: Bool = Prefs.meshConfirmed) {
        retryTask?.cancel()
        retryTask = Task { await self.connectOnce(confirmed: confirmed) }
    }

    private func connectOnce(confirmed: Bool) async {
        guard let c = client else { return }
        do {
            try await c.prepare(confirmedName: confirmed)
        } catch let e as APIClient.NeedsMeshConfirmation {
            meshQuestion = e.errorDescription
            setDisconnected(e.errorDescription ?? "")
            return
        } catch {
            setDisconnected(error.localizedDescription)
            scheduleRetry()
            return
        }
        startRouteWatch()
        await checkWhoami()
        if compat.blocked { return }
        if sec.gate != nil { return }  // nothing is asked until the app is paired
        await loadAll()
        if connected { startStream() } else { scheduleRetry() }
    }

    func confirmMesh() {
        Prefs.meshConfirmed = true
        meshQuestion = nil
        connect(confirmed: true)
    }

    private func scheduleRetry() {
        retryTask?.cancel()
        retryTask = Task {
            try? await Task.sleep(for: .milliseconds(1500))
            if Task.isCancelled { return }
            await self.connectOnce(confirmed: Prefs.meshConfirmed)
        }
    }

    func setConnected() {
        if !connected { connected = true; connectionError = "" }
    }

    func setDisconnected(_ why: String) {
        connected = false
        connectionError = why.isEmpty ? "Can't reach Switchboard at \(serverURL ?? ""). Is the server running?" : why
    }

    /// While plain http goes over a mesh, its route is checked every second; on failure every
    /// open request is aborted and kept-alive connections are dropped.
    private func startRouteWatch() {
        routeWatch?.invalidate()
        guard let c = client, c.needsRouteWatch else { return }
        routeWatch = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, let c = self.client else { return }
                do { try c.routeCheck() } catch {
                    if self.connected || self.streamTask != nil {
                        c.abortAll()
                        self.streamTask?.cancel(); self.streamTask = nil
                        self.setDisconnected(error.localizedDescription)
                        self.routeWatch?.invalidate()
                        self.scheduleRetry()
                    }
                }
            }
        }
    }

    // MARK: - Versions

    func checkWhoami() async {
        guard let c = client else { return }
        do {
            let w = try await c.get("/whoami")
            whoami = w
            setConnected()
            let wasGated = sec.gate != nil
            sec.apply(w)
            if sec.gate != nil && !wasGated { securityGated() }
            op.store = self
            op.sync()
            let before = compat
            compat = Self.compare(api: w["api"].intOrNil, apiMin: w["api_min"].intOrNil)
            compatMessage = ""
            if compat.blocked {
                startWhoamiPoll()
            } else {
                whoamiTimer?.invalidate(); whoamiTimer = nil
                if before.blocked { await loadAll(); startStream() }
            }
            if let h = try? await c.get("/health") { health = h }
            if !compat.blocked { await loadUploadLimits() }
        } catch {
            if let e = error as? AppError, e.status == 426 { compatMessage = e.localizedDescription; compat = .appTooOld; startWhoamiPoll() }
            setDisconnected(error.localizedDescription)
        }
    }

    /// No API level marks chunked uploads: the probe does (a 404 is an older server).
    func loadUploadLimits() async {
        guard let c = client, let (status, j) = try? await c.send("GET", "/uploads/limits", query: [:], body: nil, timeout: 30, progress: nil),
              status != 0 else { return }  // (not reached: what was known stays)
        let l = UploadLimits.from(status: status, json: j)
        if l != uploadLimits { uploadLimits = l }
    }

    nonisolated static func compare(api: Int?, apiMin: Int?) -> Compat {
        guard let api, api > 0 else { return .unknown }
        let lo = apiMin ?? api
        let c = APIClient.clientApi
        if c < lo { return .appTooOld }
        if api < APIClient.clientApiMin { return .serverTooOld }
        if c < api { return .appOlder }
        if api < c { return .serverOlder }
        return .same
    }

    private func startWhoamiPoll() {
        guard whoamiTimer == nil else { return }
        whoamiTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.checkWhoami() }
        }
    }

    // MARK: - Device auth

    /// The gate came up: the stream closes and nothing more is asked until the app pairs.
    func securityGated() {
        streamTask?.cancel(); streamTask = nil
        op.stopStream()
    }

    /// The app claimed or paired: everything is read afresh and the stream opens.
    func paired() async {
        await checkWhoami()
        guard sec.gate == nil, !compat.blocked else { return }
        await loadAll()
        if connected { startStream() }
        await sec.loadApprovals()
    }

    // MARK: - Loading

    func loadAll() async {
        guard let c = client else { return }
        async let p: Void = loadProjects()
        async let m: Void = loadModels()
        async let pr: Void = loadProviders()
        async let ma: Void = loadMachines()
        async let ib: Void = loadInbox()
        async let co: Void = loadConnections()
        async let mc: Void = loadMcpServers()
        async let au: Void = loadAutomations()
        _ = await (p, m, pr, ma, ib, co, mc, au)
        // chat resources, once machines show the server has them (and after every reconnect)
        await res.load(self)
        if let id = openThreadID { Task { await loadChatResources(id) } }
        // the chat list, from the newest stored event on
        do {
            if lastEventID == 0 {
                let last = try await c.get("/last_event")
                let threadList = try await c.get("/threads")
                mergeThreads(threadList.array.map(ChatThread.init), snapshot: true)
                lastEventID = max(lastEventID, last["id"].int64)
            } else {
                let threadList = try await c.get("/threads")
                mergeThreads(threadList.array.map(ChatThread.init), snapshot: true)
            }
            setConnected()
            everLoaded = true
        } catch {
            setDisconnected(error.localizedDescription)
            return
        }
        ensureProjectOpen()
    }

    func loadProjects() async {
        await coalesced("projects") {
            guard let c = client else { return }
            do {
                let list = try await c.get("/projects")
                projects = list.array.map(Project.init)
                setConnected()
            } catch { noteError(error) }
        }
    }

    /// One load of a kind at a time; a call while one runs makes it run once more after.
    private func coalesced(_ key: String, _ body: () async -> Void) async {
        if coalesceAgain[key] != nil { coalesceAgain[key] = true; return }
        repeat {
            coalesceAgain[key] = false
            await body()
        } while coalesceAgain[key] == true
        coalesceAgain[key] = nil
    }

    /// `fresh`: the server asks its providers again (a page of settings opened).
    func loadModels(fresh: Bool = false) async {
        guard let c = client else { return }
        if let j = try? await c.get("/models", query: fresh ? ["fresh": "1"] : [:]) { models = j.array.map(LLMModel.init) }
    }

    func loadProviders() async {
        guard let c = client else { return }
        if let j = try? await c.get("/providers") { providers = j.array.map(Provider.init) }
    }

    func loadMachines() async {
        guard let c = client else { return }
        if machinesLoading { machinesAgain = true; return }
        machinesLoading = true
        defer { machinesLoading = false }
        repeat {
            machinesAgain = false
            if let j = try? await c.get("/machines") { machines = j.array.map(Machine.init) }
        } while machinesAgain
    }

    func loadInbox() async {
        guard let c = client else { return }
        if inboxLoading { inboxAgain = true; return }
        inboxLoading = true
        defer { inboxLoading = false }
        repeat {
            inboxAgain = false
            let sentAt = changes
            if let j = try? await c.get("/inbox") {
                inbox = j.array.map(InboxItem.init).filter { !settledSince($0.id, sentAt) }
                notifier.inboxChanged(self)
            }
        } while inboxAgain
    }

    func settledSince(_ inboxID: String, _ sentAt: Int) -> Bool { (settled[inboxID] ?? 0) > sentAt }

    /// The server took an item's answer (or says it's gone): it leaves everywhere at once.
    func settle(_ inboxID: String) {
        guard !inboxID.isEmpty else { return }
        changes += 1
        settled[inboxID] = changes
        inbox.removeAll { $0.id == inboxID }
        work.settle(inboxID)
        notifier.inboxChanged(self)
    }

    func loadConnections() async {
        guard let c = client else { return }
        if let j = try? await c.get("/connections") { gitConnections = j.array.map(GitConnection.init) }
    }

    func loadMcpServers() async {
        guard let c = client else { return }
        if let j = try? await c.get("/mcp/servers") {
            let arr = j["servers"].exists ? j["servers"].array : j.array
            mcpServers = arr.map(McpServer.init)
        }
    }

    func loadPendingSpawns() async {
        guard let c = client else { return }
        do {
            let j = try await c.get("/pending-spawns")
            let arr = j["pending"].exists ? j["pending"].array : j.array
            pendingSpawns = arr.map(PendingSpawn.init)
        } catch {
            if (error as? AppError)?.status == 404 { pendingSpawns = [] }
        }
    }

    func loadPulls() async {
        guard let c = client, let pid = currentProjectID else { return }
        if let j = try? await c.get("/projects/\(pid)/pulls"), currentProjectID == pid {
            pulls = j.array.map(PullRequest.init)
        }
    }

    func loadArtifacts() async {
        await coalesced("artifacts") {
            guard let c = client, let pid = currentProjectID else { return }
            if let j = try? await c.get("/projects/\(pid)/artifacts", query: ["limit": "1000"]), currentProjectID == pid {
                artifacts = j.array.map(ArtifactSummary.init)
            }
        }
    }

    func loadAutomations() async {
        guard let c = client else { return }
        if let j = try? await c.get("/automations") {
            let arr = j["automations"].exists ? j["automations"].array : j.array
            automations = arr.map(Automation.init)
        }
    }

    var mcpNames: [String: String] {
        Dictionary(mcpServers.map { ($0.slug, $0.name) }, uniquingKeysWith: { a, _ in a })
    }

    // MARK: - Chats

    func mergeThreads(_ list: [ChatThread], snapshot: Bool) {
        var next: [String: ChatThread] = [:]
        for var t in list {
            if let local = threads[t.id] {
                t.unread = local.unread
                if local.updated > t.updated {
                    t.status = local.status; t.updated = local.updated; t.pending = local.pending; t.modelWait = local.modelWait
                }
            }
            next[t.id] = t
        }
        if snapshot {
            // a chat created while the list was on its way stays
            for (id, t) in threads where next[id] == nil && t.created > (list.map(\.created).max() ?? 0) { next[id] = t }
        }
        threads = next
        if let open = openThreadID, threads[open] == nil, !threads.isEmpty { openMainChat() }
    }

    /// A chat that went to status error (or whose wait may have ended): its record says whether it
    /// waits for its model. Read once for a burst; an answer older than the last ask is dropped.
    func askModelWait(_ id: String) {
        modelWaitAsk.insert(id)
        guard modelWaitTask == nil else { return }
        modelWaitTask = Task {
            try? await Task.sleep(for: .milliseconds(300))
            modelWaitTask = nil
            let ids = modelWaitAsk; modelWaitAsk = []
            for id in ids where threads[id]?.status == "error" {
                let seq = (modelWaitSeq[id] ?? 0) + 1
                modelWaitSeq[id] = seq
                Task {
                    guard let c = client, let j = try? await c.get("/threads/\(id)") else { return }
                    guard modelWaitSeq[id] == seq, var t = threads[id], t.status == "error" else { return }
                    modelWaitSeq[id] = nil
                    let waited = t.waitsForModel
                    let w = j["thread"]["model_wait"]
                    t.modelWait = w.object.isEmpty ? .null : w
                    guard t.modelWait != threads[id]?.modelWait else { return }
                    threads[id] = t
                    if waited && !t.waitsForModel { notifier.modelWaitEnded(id, store: self) }
                }
            }
        }
    }

    /// The stream's or a stored answer's server time, against this Mac's clock.
    func serverClock(_ ms: Int64) {
        guard ms > 0 else { return }
        let off = ms - Int64(Date().timeIntervalSince1970 * 1000)
        if let o = clockOffset, off <= o { return }
        clockOffset = off
    }

    func mainChat(of projectID: String) -> ChatThread? {
        threads.values.filter { $0.projectID == projectID && $0.parentID.isEmpty && $0.kind == "orchestrator" }
            .min { $0.created < $1.created }
    }

    func children(of id: String) -> [ChatThread] {
        threads.values.filter { $0.parentID == id }.sorted { $0.created < $1.created }
    }

    func descendants(of id: String) -> [ChatThread] {
        var out: [ChatThread] = []
        for c in children(of: id) { out.append(c); out += descendants(of: c.id) }
        return out
    }

    func project(_ id: String?) -> Project? { projects.first { $0.id == id } }
    var currentProject: Project? { project(currentProjectID) }

    func stateOf(_ t: ChatThread) -> AgentState {
        if inbox.contains(where: { $0.threadID == t.id }) { return .needs }
        if t.status == "starting" { return .starting }
        if t.status == "running" { return .working }
        if t.pending > 0 && (t.status == "idle" || t.status == "stopped" || t.status.isEmpty) { return .queued }
        if t.waitsForModel { return .waiting }
        return AgentState(rawValue: t.status) ?? .idle
    }

    func isArchived(_ t: ChatThread) -> Bool {
        var cur: ChatThread? = t
        while let c = cur {
            if c.archived { return true }
            cur = c.parentID.isEmpty ? nil : threads[c.parentID]
        }
        return false
    }

    func chatLabel(_ t: ChatThread) -> String {
        if mainChat(of: t.projectID)?.id == t.id { return project(t.projectID)?.name ?? t.label }
        return t.label
    }

    func modelLabel(_ id: String) -> String {
        modelNames[id]?.text ?? id.split(separator: "/").last.map(String.init) ?? id
    }

    func providerName(_ id: String) -> String { providers.first { $0.id == id }?.name ?? id }

    // MARK: - Opening

    func ensureProjectOpen() {
        if let pid = currentProjectID, project(pid) != nil {
            if openThreadID == nil { openProject(pid, auto: true) }
            return
        }
        if let newest = projects.max(by: { $0.created < $1.created }) { openProject(newest.id, auto: true) }
    }

    /// `auto`: the app opened it by itself (at launch, after a delete): what shows stays.
    func openProject(_ id: String, auto: Bool = false) {
        let changed = currentProjectID != id
        currentProjectID = id
        Prefs.lastProject = id
        if !auto { showDashboard = false; showOperator = false }
        if changed { pulls = []; artifacts = []; buildLog = "" }
        Task { await loadPulls(); await loadArtifacts() }
        if changed || !auto { tab = keptTab() }
        openMainChat(auto: auto, project: true)
    }

    /// `project`: the project was opened, not its chat: its tab shows.
    func openMainChat(auto: Bool = false, project: Bool = false) {
        guard let pid = currentProjectID, let c = client else { return }
        if let main = mainChat(of: pid) { openChat(main.id, auto: auto, project: project) }
        Task {
            do {
                let t = ChatThread(try await c.call("POST", "/projects/\(pid)/main"))
                mainError[pid] = nil
                if threads[t.id] == nil { threads[t.id] = t }
                if currentProjectID == pid, openThreadID == nil || threads[openThreadID!]?.projectID != pid { openChat(t.id, auto: auto, project: project) }
            } catch {
                mainError[pid] = error.localizedDescription
            }
        }
    }

    func openChat(_ id: String, auto: Bool = false, project: Bool = false) {
        guard let t = threads[id] else { return }
        if currentProjectID != t.projectID {
            currentProjectID = t.projectID; Prefs.lastProject = t.projectID
            pulls = []; artifacts = []
            Task { await loadPulls(); await loadArtifacts() }
        }
        if !auto { showDashboard = false; showOperator = false }
        if !project && !auto { tab = .chat }  // (a chat asked for by itself)
        threads[id]?.unread = false
        if openThreadID == id, chat != nil { return }
        openThreadID = id
        chat?.close()
        chat = ChatSession(store: self, threadID: id)
        chat?.open()
        notifier.chatOpened(id, store: self)
        Task { await loadChatResources(id) }
        if work.readAfter >= 0 { Task { await work.load() } }
    }

    /// Settings → Machines with that machine's view open (a resource notice's Open).
    var openMachineID: String? = nil
    func openMachine(_ id: String) {
        openMachineID = id
        settingsPane = "machines"
        SettingsOpener.open()
    }

    /// Whether a running resource of this kind can be watched here (its viewer).
    func canWatch(_ kind: String) -> Bool { kind == "browser" || kind == "android" }
    func watchScreen(threadID: String, kind: String) {
        guard canWatch(kind) else { return }
        ScreenViewerWindows.show(threadID: threadID, kind: kind, store: self)
    }

    /// A chat's resources (a coordinator's: its tree's), asked when it opens.
    func loadChatResources(_ id: String) async {
        guard let t = threads[id] else { return }
        await res.loadChat(self, id, tree: t.isCoordinator)
    }

    func noteError(_ error: Error) {
        if error is CancellationError { return }
        setDisconnected(error.localizedDescription)
    }

    // MARK: - The event stream

    func startStream() {
        streamTask?.cancel()
        guard let c = client, !compat.blocked else { return }
        streamTask = Task {
            while !Task.isCancelled {
                do {
                    // Rule 9: every reconnect checks the address again.
                    try await c.prepare(confirmedName: Prefs.meshConfirmed)
                    for try await f in c.stream(since: lastEventID) {
                        if f.event == "ready" {
                            readyCount += 1
                            setConnected()
                            await onReady(first: readyCount == 1)
                            continue
                        }
                        guard !f.data.isEmpty, let j = try? JSON(data: Data(f.data.utf8)) else { continue }
                        handle(StreamEvent(j))
                    }
                } catch {
                    if error is CancellationError || Task.isCancelled { return }
                    if let e = error as? APIClient.NeedsMeshConfirmation {
                        meshQuestion = e.errorDescription
                        setDisconnected(e.errorDescription ?? "")
                        return
                    }
                    if let e = error as? AppError, e.status == 426 {
                        let msg = e.localizedDescription
                        await checkWhoami()
                        compatMessage = msg
                        if compat.blocked { return }
                        // The levels fit, yet the stream was refused: wait for /whoami's answer to change.
                        setDisconnected(msg)
                        let seen = whoami
                        while !Task.isCancelled {
                            try? await Task.sleep(for: .seconds(30))
                            if let w = try? await c.get("/whoami"), w != seen { compatMessage = ""; break }
                        }
                        continue
                    }
                    setDisconnected(error.localizedDescription)
                }
                try? await Task.sleep(for: .milliseconds(1500))
            }
        }
    }

    private func onReady(first: Bool) async {
        await loadPendingSpawns()
        await sec.loadApprovals()
        work.moved("", store: self)
        Task { await loadBackup() }
        if !first {
            await loadInbox()
            await loadProjects()
            // Not stored events: the replay doesn't bring these back.
            async let m = loadMachines()
            async let mc = loadMcpServers()
            async let gc = loadConnections()
            async let pv = loadProviders()
            async let md = loadModels()
            async let pr = loadPulls()
            _ = await (m, mc, gc, pv, md, pr)
            if let c = client, let list = try? await c.get("/threads") {
                mergeThreads(list.array.map(ChatThread.init), snapshot: true)
            }
            chat?.catchUp()
        }
    }

    func loadBackup() async {
        guard !sec.state.checks || sec.isOwner, let c = client else { return }
        if let j = try? await c.get("/backup") { backup = j }
    }

    func readLoads() async {
        guard !sec.state.checks || sec.isOwner, let c = client else { return }
        await loadMachines()
        for m in machines where m.online {
            guard let u = try? await c.get("/machines/\(m.id)/usage") else { continue }
            machineLoads[m.id] = SidebarLine.tooMuch(u) ? (machineLoads[m.id] ?? 0) + 1 : 0
        }
    }

    // MARK: - Toasts

    func toast(_ text: String, error: Bool = false, action: String? = nil, onAction: (() -> Void)? = nil) {
        let t = Toast(text: text, isError: error, action: action, onAction: onAction)
        toasts.append(t)
        Task {
            try? await Task.sleep(for: .seconds(error ? 6 : 4))
            toasts.removeAll { $0.id == t.id }
        }
    }

    // MARK: - Server choice

    func chooseServer(_ url: String, meshConfirmed: Bool = false) {
        Prefs.serverURL = url
        Prefs.meshConfirmed = meshConfirmed
        serverURL = url
        stopConnection()
        resetForNewServer()
        start()
    }

    func changeServer() {
        Prefs.serverURL = nil
        Prefs.meshConfirmed = false
        stopConnection()
        client = nil
        serverURL = nil
        resetForNewServer()
    }

    private func stopConnection() {
        streamTask?.cancel(); streamTask = nil
        retryTask?.cancel(); retryTask = nil
        routeWatch?.invalidate(); routeWatch = nil
        whoamiTimer?.invalidate(); whoamiTimer = nil
        client?.abortAll()
    }

    private func resetForNewServer() {
        notifier.reset()
        projects = []; threads = [:]; models = []; providers = []; machines = []; inbox = []
        settled = [:]; answering = [:]; work.reset()
        gitConnections = []; mcpServers = []; pendingSpawns = []; pulls = []; artifacts = []
        lastEventID = 0; readyCount = 0; chat?.close(); chat = nil; openThreadID = nil; currentProjectID = nil
        connected = false; connectionError = ""; compat = .unknown; whoami = .null; everLoaded = false
        chatCache = ChatCache()
        composers = [:]
        res.reset()
        archive.reset()
        op.stopStream(); op.drop()
        sec.reset()
    }
}

/// Preferences kept on this Mac (client contract §4, "Preferences kept on the device").
enum Prefs {
    static let d = UserDefaults.standard
    static var recentColors: [String] {
        get { d.stringArray(forKey: "ui/colorPicker/recent") ?? [] }
        set { d.set(newValue, forKey: "ui/colorPicker/recent") }
    }
    static var serverURL: String? {
        get { d.string(forKey: "server") }
        set { d.set(newValue, forKey: "server") }
    }
    static var meshConfirmed: Bool {
        get { d.bool(forKey: "server/meshConfirmed") }
        set { d.set(newValue, forKey: "server/meshConfirmed") }
    }
    static var lastProject: String? {
        get { d.string(forKey: "ui/lastProject") }
        set { d.set(newValue, forKey: "ui/lastProject") }
    }
    static var showDetails: Bool {
        get { d.bool(forKey: "chat/showDetails") }
        set { d.set(newValue, forKey: "chat/showDetails") }
    }
    static var expanded: [String] {
        get { d.stringArray(forKey: "sidebar/open") ?? [] }
        set { d.set(newValue, forKey: "sidebar/open"); d.removeObject(forKey: "sidebar/collapsed") }  // (what it replaced)
    }
    static func tab(project: String) -> ProjectTab? { d.string(forKey: "project/\(project)/tab").flatMap(ProjectTab.init) }
    static func setTab(_ t: ProjectTab, project: String) { d.set(t.rawValue, forKey: "project/\(project)/tab") }
    static var notifyMode: String {
        get { d.string(forKey: "notifications/mode") ?? "both" }
        set { d.set(newValue, forKey: "notifications/mode") }
    }
    static var notifyNeedsYou: Bool {
        get { d.object(forKey: "notifications/needsYou") as? Bool ?? true }
        set { d.set(newValue, forKey: "notifications/needsYou") }
    }
    static var notifyFinished: Bool {
        get { d.bool(forKey: "notifications/finished") }
        set { d.set(newValue, forKey: "notifications/finished") }
    }
}
