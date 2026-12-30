import Foundation

@MainActor extension AppStore {
    /// Applies one stream event to the app's state (client contract §2, "Event types").
    func handle(_ e: StreamEvent) {
        if e.id > 0 {
            if e.id <= lastEventID { return }
            lastEventID = e.id
            serverClock(e.ts)  // (a replay's older ts only gives a smaller bound: kept is the largest)
        }
        let p = e.payload
        let s = { (k: String) in p[k].string }
        let isOpenProject = e.projectID == currentProjectID

        if e.type == "chat_stats" || e.type == "run_finished" { useMark &+= 1 }
        archive.event(e, store: self)  // (what archived chats hold, and a bulk delete's end)

        switch e.type {
        case "thread":
            var t = ChatThread(p)
            if let local = threads[t.id] {
                t.unread = local.unread
                t.pending = local.pending
                if local.updated > t.updated { t.status = local.status }
                // (not on thread events: as the record said, until it's read again; archiving it or
                // marking it done ends the wait with no status of its own)
                if t.status == "error", local.modelWait.exists { t.modelWait = local.modelWait; askModelWait(t.id) }
            }
            threads[t.id] = t
        case "status":
            if var t = threads[e.threadID] {
                let st = s("status")
                t.status = st
                if e.ts > 0 { t.updated = e.ts }
                if st == "running" { t.pending = 0 } else if p["pending"].exists && st != "starting" { t.pending = p["pending"].int }
                if p["queued"].exists { t.queued = p["queued"].array.map { $0.int64 } }
                // waiting for its model (CHAT-018): any status but error ends the wait; an error
                // without model_wait may be an older server's (the record says it), or the wait's end
                if st == "error", !p["model_wait"].object.isEmpty {
                    t.modelWait = p["model_wait"]; modelWaitSeq[e.threadID] = nil
                } else if st == "error" {
                    askModelWait(e.threadID)
                } else {
                    t.modelWait = .null; modelWaitSeq[e.threadID] = nil
                }
                threads[e.threadID] = t
                if st != "running" && st != "starting" { activity[e.threadID] = nil }
            }
        case "user_message":
            if var t = threads[e.threadID], !t.isWorking { t.pending += 1; threads[e.threadID] = t }
        case "agent_message":
            let to = s("to")
            if var t = threads[to], !t.isWorking, p["starts_turn"].boolOrNil != false { t.pending += 1; threads[to] = t }
        case "thread_deleted":
            let id = s("id")
            threads[id] = nil
            chatCache.drop(id)
            if openThreadID == id { openThreadID = nil; chat?.close(); chat = nil; openMainChat() }
            Task { await loadInbox() }
        case "project":
            let pr = Project(p)
            if let i = projects.firstIndex(where: { $0.id == pr.id }) { projects[i] = pr } else { projects.append(pr) }
            if pr.id == currentProjectID, mainError[pr.id] != nil { openMainChat() }
            if pr.id == currentProjectID { NotificationCenter.default.post(name: .dockData, object: "tools") }
        case "project_deleted":
            let id = s("id")
            for t in threads.values where t.projectID == id { threads[t.id] = nil; chatCache.drop(t.id) }
            projects.removeAll { $0.id == id }
            if currentProjectID == id { currentProjectID = nil; openThreadID = nil; chat?.close(); chat = nil }
            Task { await loadAll() }
        case "error":
            // an error row on a chat that waits for its model: a server that says the wait's end
            // (6 hours) with nothing but that row; its record says whether it still waits
            if p["kind"].string != "model_unreachable", threads[e.threadID]?.modelWait.exists == true { askModelWait(e.threadID) }
        case "question", "answer", "approval", "approval_resolved", "mcp_auth", "automation_notice", "resource_notice":
            if ["answer", "approval_resolved"].contains(e.type) { settle(s("id")) }
            Task { await loadInbox() }
            if e.type == "mcp_auth" { NotificationCenter.default.post(name: .dockData, object: "tools") }
        case "project_mcp":
            if p["project_id"].stringOrNil.map({ $0 == currentProjectID }) ?? true { NotificationCenter.default.post(name: .dockData, object: "tools") }
        case "inbox_resolved":
            settle(s("id"))
            Task { await loadInbox(); await loadMcpServers() }
        case "machines":
            Task {
                await loadMachines()
                // (a server that shows resources only now: a machine just reported its capability)
                if !res.loaded, ResourceStore.supported(machines) { await res.load(self) }
            }
        case "resource", "resource_gone", "resource_shared":
            res.event(e.type, p)
        case "models", "provider":
            Task { await loadModels(); await loadProviders() }
        case "connection":
            Task { await loadConnections() }
        case "mcp_servers":
            Task { await loadMcpServers() }
            NotificationCenter.default.post(name: .dockData, object: "tools")
        case "handoff":
            Task { if let c = client, let list = try? await c.get("/threads") { mergeThreads(list.array.map(ChatThread.init), snapshot: true) } }
        case "todo_update":
            todos[e.threadID] = p["items"].array.enumerated().map { TodoItem($1, index: $0) }
        case "tool_progress":
            let st = Steps.stage(kind: s("kind"), title: s("title"), input: p["input"], mcpNames: mcpNames)
            activity[e.threadID] = (st, Steps.subject(kind: s("kind"), title: s("title"), input: p["input"]))
        case "reasoning_delta":
            activity[e.threadID] = ("Thinking", "")
        case "assistant_delta", "run_started", "run_finished":
            activity[e.threadID] = nil
        case "pending_spawn":
            Task { await loadPendingSpawns() }
        case "pulls":
            if isOpenProject { Task { await loadPulls() } }
        case "pr_status":
            if isOpenProject { Task { await loadPulls() } }
        case "artifact", "artifacts_deleted":
            if isOpenProject { Task { await loadArtifacts() }; NotificationCenter.default.post(name: .dockData, object: "artifacts") }
            if e.type == "artifacts_deleted", let open = openArtifactID, p["ids"].strings.contains(open) { openArtifactID = nil }
            if e.type == "artifacts_deleted" { VideoManifests.shared.markGone(p["ids"].strings) }
        case "build":
            Task { await loadProjects() }
        case "work":
            work.moved(e.projectID, store: self)
        case "feed":
            feed.event(e.payload, store: self)
        case "auth_confirmation":
            Task { await sec.loadApprovals() }
        case "build_log":
            if isOpenProject {
                buildLog += s("text") + "\n"
                if buildLog.count > 40_000 { buildLog = String(buildLog.suffix(30_000)) }
            }
        case "automation":
            Task { await loadAutomations() }
            if p["notify"].bool { toast("\(p["automation"]["name"].stringOrNil ?? s("name")): \(s("reason").isEmpty ? s("action") : s("reason"))") }
        case "skill_saved", "skill_deleted":
            NotificationCenter.default.post(name: .skillsChanged, object: nil)
        default:
            break
        }

        work.streamEvent(e, store: self)
        DockStore.shared.event(e)
        if e.type == "backup" || e.type == "backup_config" { Task { await loadBackup() } }
        if ["advisor", "backup", "backup_config", "websearch"].contains(e.type) {
            NotificationCenter.default.post(name: .init("sb.settings.\(e.type)"), object: nil)
        }

        // Unread: in a chat that isn't open.
        if ["assistant_text", "question", "subagent_finished"].contains(e.type), e.threadID != openThreadID, e.id > 0 {
            threads[e.threadID]?.unread = true
        }

        if !e.threadID.isEmpty { chatCache.add(e, tidy: !showDetails) }
        notifier.streamEvent(e, store: self)

        // The open chat's transcript.
        if let chat {
            if e.threadID == chat.threadID || (e.type == "agent_message" && s("to") == chat.threadID && e.threadID != chat.threadID) {
                if e.threadID == chat.threadID { chat.receive(e) }
            }
            if e.type == "chat_done" && s("chat") != chat.threadID { /* the parent's copy came too */ }
            chat.projectEvent(e)
        }
    }
}

/// Copies of the last 16 opened chats' events, kept up to date from the stream, so opening one
/// again shows it at once (client contract §2, "Copies of opened chats").
struct ChatCache {
    private(set) var events: [String: [StreamEvent]] = [:]
    private(set) var tidy: [String: Bool] = [:]
    private var order: [String] = []

    mutating func put(_ id: String, _ evs: [StreamEvent], tidy t: Bool) {
        events[id] = evs; tidy[id] = t
        order.removeAll { $0 == id }; order.append(id)
        while order.count > 16 { let old = order.removeFirst(); events[old] = nil; tidy[old] = nil }
    }

    mutating func add(_ e: StreamEvent, tidy t: Bool) {
        guard e.id > 0, var list = events[e.threadID], tidy[e.threadID] == t else { return }
        if let last = list.last, last.id >= e.id { return }
        list.append(ChatCache.lean(e, tidy: t))
        events[e.threadID] = list
    }

    mutating func drop(_ id: String) { events[id] = nil; tidy[id] = nil; order.removeAll { $0 == id } }

    static func lean(_ e: StreamEvent, tidy: Bool) -> StreamEvent {
        guard tidy else { return e }
        var x = e
        if e.type == "tool_call", case .object(var o) = e.payload { o["output"] = nil; x.payload = .object(o) }
        if e.type == "reasoning", case .object(var o) = e.payload { o["text"] = nil; x.payload = .object(o) }
        return x
    }
}
