import Foundation

// The server's objects, read tolerantly from JSON (switchboard-core: internal/store/store.go).
// In prose the app says "chat"; the API says "thread".

struct Repo: Hashable, Sendable {
    var name: String
    var url: String
    var branch: String
    var conn: String
    init(_ j: JSON) {
        name = j["name"].string; url = j["url"].string; branch = j["branch"].string; conn = j["conn"].string
    }
    init(name: String = "", url: String = "", branch: String = "", conn: String = "") {
        self.name = name; self.url = url; self.branch = branch; self.conn = conn
    }
    var json: JSON {
        var o: [String: JSON] = ["name": .string(name), "url": .string(url)]
        o["branch"] = .string(branch)   // empty clears it (the default branch)
        if !conn.isEmpty { o["conn"] = .string(conn) }
        return .object(o)
    }
}

struct Project: Identifiable, Hashable, Sendable {
    var id: String
    var name: String
    var repos: [Repo]
    var bootstrap: String
    var startHook: String
    var env: [String: String]
    var defaultModel: String
    var network: String
    var permission: String
    var machineLabels: [String]
    var fallbackModel: String
    var advisor: String
    var defaultEffort: String
    var defaultAgentModel: String
    var allow: [String]
    var image: String
    var buildStatus: String
    var buildLog: String
    var created: Int64
    var raw: JSON

    init(_ j: JSON) {
        raw = j
        id = j["id"].string; name = j["name"].string
        repos = j["repos"].array.map(Repo.init)
        bootstrap = j["bootstrap"].string; startHook = j["start_hook"].string
        env = j["env"].object.mapValues { $0.string }
        defaultModel = j["default_model"].string; network = j["network"].string
        permission = j["permission"].string; machineLabels = j["machine_labels"].strings
        fallbackModel = j["fallback_model"].string; advisor = j["advisor"].string
        defaultEffort = j["default_effort"].string; defaultAgentModel = j["default_agent_model"].string
        allow = j["allow"].strings; image = j["image"].string; buildStatus = j["build_status"].string
        buildLog = j["build_log"].string; created = j["created"].int64
    }
}

struct ChatThread: Identifiable, Hashable, Sendable {
    var id: String
    var projectID: String
    var parentID: String
    var kind: String  // orchestrator | sub | chat
    var role: String
    var title: String
    var modelID: String
    var status: String
    var branch: String
    var created: Int64
    var updated: Int64
    var archived: Bool
    var machineID: String
    var doneBy: String
    var disk: String
    var pending: Int
    var queued: [Int64]
    var automation: String
    var effort: String
    var consult: String
    /// Waiting for its model (CHAT-018): `{since, error}` while its status is `error`; on the
    /// record and on newer servers' `status` events, never on `thread` events.
    var modelWait: JSON
    /// What runs beside it (RES-002): `[{kind, state}]`, the kinds not stopped; empty when none
    /// (absent on the record: a `thread` event without it clears it).
    var resources: [JSON]

    // Local only.
    var unread = false

    init(_ j: JSON) {
        id = j["id"].string; projectID = j["project_id"].string; parentID = j["parent_id"].string
        kind = j["kind"].string; role = j["role"].string; title = j["title"].string
        modelID = j["model_id"].string; status = j["status"].string; branch = j["branch"].string
        created = j["created"].int64; updated = j["updated"].int64; archived = j["archived"].bool
        machineID = j["machine_id"].string; doneBy = j["done_by"].string; disk = j["disk"].string
        pending = j["pending"].int; queued = j["queued"].array.map { $0.int64 }
        automation = j["automation"].string; effort = j["effort"].string; consult = j["consult"].string
        modelWait = j["model_wait"].object.isEmpty ? .null : j["model_wait"]
        resources = j["resources"].array
    }

    var isWorking: Bool { status == "running" || status == "starting" }
    var isCoordinator: Bool { kind == "orchestrator" && parentID.isEmpty }
    /// Its turn failed on its model and it carries on by itself when the model answers: not failed.
    var waitsForModel: Bool { status == "error" && modelWait.exists && !archived && doneBy.isEmpty }
    var label: String { title.isEmpty ? (role.isEmpty ? "Chat" : role) : title }
    /// May hold unsaved work: deleting it loses that.
    var unsaved: Bool { disk == "kept" || (!machineID.isEmpty && disk != "freed") }
}

struct Caps: Hashable, Sendable {
    var tools: Bool?
    var vision: Bool?
    var reasoning: Bool?
    var context: Int
    var contextUser: Int
    var note: String
    var priceIn: Double
    var priceOut: Double
    var priceCached: Double
    var label: String
    /// The user's own name for the model (MODEL-010): first wherever a model is named.
    var labelUser: String
    var priced: Bool
    var efforts: [String]?
    var defaultEffort: String
    init(_ j: JSON) {
        tools = j["tools"].boolOrNil; vision = j["vision"].boolOrNil; reasoning = j["reasoning"].boolOrNil
        context = j["context"].int; contextUser = j["context_user"].int; note = j["note"].string
        priceIn = j["price_in"].double; priceOut = j["price_out"].double; priceCached = j["price_cached"].double
        label = j["label"].string; labelUser = j["label_user"].string.trimmingCharacters(in: .whitespaces)
        priced = j["priced"].bool
        efforts = j["efforts"].exists ? j["efforts"].strings : nil
        defaultEffort = j["default_effort"].string
    }
    var effectiveContext: Int { contextUser > 0 ? contextUser : context }
}

struct LLMModel: Identifiable, Hashable, Sendable {
    var id: String
    var providerID: String
    var name: String
    var caps: Caps
    var tested: Int64
    var untested: Bool
    var testing: Bool
    init(_ j: JSON) {
        id = j["id"].string; providerID = j["provider_id"].string; name = j["name"].string
        caps = Caps(j["caps"]); tested = j["tested"].int64; untested = j["untested"].bool; testing = j["testing"].bool
    }
    var label: String { !caps.labelUser.isEmpty ? caps.labelUser : caps.label.isEmpty ? name : caps.label }
    var shortName: String { id.split(separator: "/").last.map(String.init) ?? id }
    /// An @-token's name: the user's display name whole and as kept (a ": " in it is theirs), else
    /// the vendor's label without its "Vendor: " prefix, else the model's name.
    var mentionBase: String {
        if !caps.labelUser.isEmpty { return caps.labelUser }
        var l = caps.label
        if let r = l.range(of: ": ", options: .backwards) { l = String(l[r.upperBound...]) }
        l = l.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        return l.isEmpty ? name : l
    }
}

struct Provider: Identifiable, Hashable, Sendable {
    var id: String
    var name: String
    var kind: String
    var baseURL: String
    var hasKey: Bool
    var created: Int64
    var serviceTier: String
    /// A Claude subscription's token: when it runs out (ms; 0 none known).
    var expires: Int64
    /// The user's ChatGPT plan: its account, state, and what it may be used for (null for any other).
    var chatgptPlan: JSON
    init(_ j: JSON) {
        chatgptPlan = j["chatgpt_plan"]
        id = j["id"].string; name = j["name"].string; kind = j["kind"].string; baseURL = j["base_url"].string
        hasKey = j["has_key"].bool; created = j["created"].int64; serviceTier = j["service_tier"].string
        expires = j["expires"].int64
    }
    var subscription: Bool { kind == "claude-subscription" }
    /// A plan of the user's: its models answer agents only, never Switchboard's own calls, and have no price.
    var agentsOnly: Bool { subscription || kind == "chatgpt-plan" }
}

struct InboxItem: Identifiable, Hashable, Sendable {
    var id: String
    var projectID: String
    var threadID: String
    var kind: String  // question | approval | automation | mcp_auth
    var bodyText: String
    var body: JSON  // parsed body for approvals
    var ask: JSON
    var answer: String
    var created: Int64
    var answered: Int64
    init(_ j: JSON) {
        id = j["id"].string; projectID = j["project_id"].string; threadID = j["thread_id"].string
        kind = j["kind"].string; bodyText = j["body"].string
        body = (try? JSON(data: Data(bodyText.utf8))) ?? .null
        ask = j["ask"]; answer = j["answer"].string; created = j["created"].int64; answered = j["answered"].int64
    }
    var action: String { body["action"].string }
}

struct TodoItem: Identifiable, Hashable, Sendable {
    var id: String
    var content: String
    var status: String  // pending | in_progress | completed | cancelled
    var priority: String
    init(_ j: JSON, index: Int) {
        content = j["content"].string; status = j["status"].string; priority = j["priority"].string
        id = j["id"].stringOrNil ?? "\(index):\(content)"
    }
    init(id: String, content: String, status: String) {
        self.id = id; self.content = content; self.status = status; self.priority = ""
    }
    var isDone: Bool { status == "completed" || status == "cancelled" }
}

struct Machine: Identifiable, Hashable, Sendable {
    var id: String
    var name: String
    var labels: [String]
    var capacity: Int
    var state: String
    var price: Double
    var info: JSON
    var created: Int64
    var lastSeen: Int64
    var online: Bool
    var raw: JSON
    /// The server's own computer reads "Control Plane" (as the desktop names it).
    var displayName: String { id == "local" ? "Control Plane" : (name.isEmpty ? (raw["hostname"].stringOrNil ?? id) : name) }
    init(_ j: JSON) {
        raw = j
        id = j["id"].string; name = j["name"].string; labels = j["labels"].strings; capacity = j["capacity"].int
        state = j["state"].string; price = j["price"].double; info = j["info"]; created = j["created"].int64
        lastSeen = j["last_seen"].int64; online = j["online"].bool
    }
}

struct PendingSpawn: Identifiable, Hashable, Sendable {
    var id: String
    var projectID: String
    var parentID: String
    var role: String
    var task: String
    var model: String
    var created: Int64
    init(_ j: JSON) {
        id = j["id"].string; projectID = j["project_id"].string
        parentID = j["parent_id"].stringOrNil ?? j["thread_id"].string
        role = j["role"].string; task = j["task"].string; model = j["model"].string
        created = j["created"].int64
    }
}

struct PullRequest: Identifiable, Hashable, Sendable {
    var threadID: String
    var repo: String
    var kind: String
    var number: Int
    var url: String
    var title: String
    var branch: String
    var base: String
    var state: String
    var draft: Bool
    var checks: String
    var conflict: Bool
    var reviews: Int
    var changesRequested: Bool
    var updated: Int64
    var checked: Int64
    var id: String { "\(repo)#\(number)" }
    init(_ j: JSON) {
        threadID = j["thread_id"].string; repo = j["repo"].string; kind = j["kind"].string
        number = j["number"].int; url = j["url"].string; title = j["title"].string; branch = j["branch"].string
        base = j["base"].string; state = j["state"].string; draft = j["draft"].bool; checks = j["checks"].string
        conflict = j["conflict"].bool; reviews = j["reviews"].int; changesRequested = j["changes_requested"].bool
        updated = j["updated"].int64; checked = j["checked"].int64
    }
}

struct ArtifactSummary: Identifiable, Hashable, Sendable {
    var id: String
    var projectID: String
    var threadID: String
    var title: String
    var kind: String
    var version: Int
    var created: Int64
    var updated: Int64
    var size: Int
    var by: String
    var versions: Int
    var snippet: String
    init(_ j: JSON) {
        id = j["id"].string; projectID = j["project_id"].string; threadID = j["thread_id"].string
        title = j["title"].string; kind = j["kind"].string; version = j["version"].int
        created = j["created"].int64; updated = j["updated"].int64; size = j["size"].int
        by = j["author"].stringOrNil ?? j["by"].string; versions = j["versions"].int; snippet = j["snippet"].string
    }
}

struct Artifact: Hashable, Sendable {
    var summary: ArtifactSummary
    var content: String
    var page: String
    var canvas: Int
    var latest: Int
    init(_ j: JSON) {
        summary = ArtifactSummary(j); content = j["content"].string; page = j["page"].string
        canvas = j["canvas"].int; latest = max(j["latest"].int, summary.version)
    }
}

struct GitConnection: Identifiable, Hashable, Sendable {
    var id: String
    var kind: String
    var name: String
    var baseURL: String
    var account: String
    var expires: Int64?
    var raw: JSON
    init(_ j: JSON) {
        raw = j; id = j["id"].string; kind = j["kind"].string; name = j["name"].string
        baseURL = j["base_url"].string; account = j["account"].stringOrNil ?? j["login"].string
        expires = j["expires"].exists ? j["expires"].int64 : nil
    }
}

struct McpServer: Identifiable, Hashable, Sendable {
    var id: String
    var slug: String
    var name: String
    var url: String
    var projectID: String
    var globalOn: Bool
    var connected: Bool
    var hasKey: Bool
    var status: String
    var raw: JSON
    init(_ j: JSON) {
        raw = j; id = j["id"].string; slug = j["slug"].string; name = j["name"].string; url = j["url"].string
        projectID = j["project_id"].string; globalOn = j["global_on"].bool; connected = j["connected"].bool
        hasKey = j["has_key"].bool; status = j["status"].string
    }
}

/// One event from the stream or a chat's history (switchboard-core: docs/site/reference/events.md).
struct StreamEvent: Identifiable, Sendable {
    var id: Int64
    var projectID: String
    var threadID: String
    var type: String
    var payload: JSON
    var ts: Int64
    var ephemeral: Bool
    init(_ j: JSON) {
        id = j["id"].int64; projectID = j["project_id"].string; threadID = j["thread_id"].string
        type = j["type"].string; payload = j["payload"]; ts = j["ts"].int64; ephemeral = j["ephemeral"].bool
    }
    init(id: Int64 = 0, projectID: String = "", threadID: String, type: String, payload: JSON, ts: Int64 = 0) {
        self.id = id; self.projectID = projectID; self.threadID = threadID; self.type = type
        self.payload = payload; self.ts = ts; self.ephemeral = id == 0
    }
}

struct ChatStats: Hashable, Sendable {
    var model: String
    var context: Int
    var limit: Int
    var known: Bool
    var output: Int
    var tps: Double
    var ttftMs: Int
    var compactions: Int
    var breakdown: JSON
    var compactAt: Int
    var compactKind: String
    init(_ j: JSON) {
        model = j["model"].string; context = j["context"].int; limit = j["limit"].int
        known = j["known"].boolOrNil ?? true; output = j["output"].int; tps = j["tps"].double
        ttftMs = j["ttft_ms"].int; compactions = j["compactions"].int; breakdown = j["breakdown"]
        compactAt = j["compact_at"].int; compactKind = j["compact_kind"].string
    }
}

/// The step of a chat's start under way (section 4, "Start steps").
struct StartPhase: Hashable, Sendable {
    /// The workspace step on a machine copying the project's repositories (its first chat of the
    /// project there: they come over whole).
    var copying: Bool { phase == "workspace" && total > 0 }
    var phase: String
    var since: Int64
    var began: Int64
    var remote: Bool
    var machine: String
    var built: Bool
    var done: Int
    var total: Int
    var imageBuilt: Bool
    /// Bytes of the project's repositories a machine received so far (the `workspace` step with `total`).
    var bytes: Int64
    var took: [String: Int64]
    var now: Int64
    init(_ j: JSON) {
        phase = j["phase"].string; since = j["since"].int64; began = j["began"].int64; remote = j["remote"].bool
        machine = j["machine"].string; built = j["built"].bool; done = j["done"].int; total = j["total"].int
        imageBuilt = j["image_built"].bool; bytes = j["bytes"].int64; took = j["took"].object.mapValues { $0.int64 }; now = j["now"].int64
    }
}

struct Automation: Identifiable, Hashable, Sendable {
    var id: String
    var projectID: String
    var name: String
    var enabled: Bool
    var mode: String
    var raw: JSON
    init(_ j: JSON) {
        raw = j; id = j["id"].string; projectID = j["project_id"].string; name = j["name"].string
        enabled = j["enabled"].boolOrNil ?? !j["paused"].bool; mode = j["mode"].string
    }
}
