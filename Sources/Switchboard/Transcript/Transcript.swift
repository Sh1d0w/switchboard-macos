import Foundation

/// One row of a chat's transcript.
struct Row: Identifiable, Equatable {
    enum Kind: String {
        case user, assistant, reasoning, tool, work, agentMessage, system, error, git, artifact, agentCard, consult
        case question, approval, media, mediaGroup, agentFiles, advice, compaction, review, reviewReply, automationRan, memoryTidy
    }

    var id: String
    var kind: Kind
    var eventID: Int64 = 0
    var ts: Int64 = 0
    var title = ""
    var text = ""
    var detail = ""
    var icon = ""  // system line icon key
    var status = ""
    var payload: JSON = .null
    var streaming = false
    var queued = false
    var reached = false
    var saidAfter = ""
    var linkThread = ""
    var work: Work? = nil
    var files: [JSON] = []
    var deleted = false

    struct Step: Equatable {
        var id: String
        var cat: String
        var stage: String
        var subject: String
        var tool: String
        var ts: Int64
        var running = false
    }

    enum LogEntry: Equatable {
        case step(Step)
        case note(String, key: String)
    }

    struct Work: Equatable {
        var log: [LogEntry] = []
        var counts: [String: Int] = [:]
        var steps = 0
        var thinking = false
        var start: Int64 = 0
        var end: Int64 = 0
        var done = false
        var liveStage = ""
        var liveSubject = ""
        /// Its time runs to now while the agent works: the ticker moves `end`, no rebuild.
        var ticking = false

        var notes: [String] {
            log.compactMap { if case .note(let s, _) = $0 { return s } else { return nil } }
        }
        var caption: String { notes.last.map(Steps.caption) ?? "" }
        var key: String {
            for e in log {
                switch e {
                case .step(let s) where !s.id.isEmpty: return "step:\(s.id)"
                case .note(_, let k): return "note:\(k)"
                default: continue
                }
            }
            return ""
        }

        mutating func add(_ s: Step) {
            if let i = log.firstIndex(where: { if case .step(let x) = $0 { return x.id == s.id && !s.id.isEmpty } else { return false } }) {
                log[i] = .step(s)
            } else {
                log.append(.step(s))
                steps += 1
                counts[s.cat, default: 0] += 1
            }
            liveStage = s.stage
            liveSubject = s.subject
        }

        mutating func touch(_ t: Int64) {
            guard t > 0 else { return }
            if start == 0 || t < start { start = t }
            if t > end { end = t }
        }

        /// "Read 3 files · ran 2 commands · 4 more steps  ·  12s"
        var summary: String {
            func n(_ c: Int, _ one: String, _ many: String) -> String { c == 1 ? one : many.replacingOccurrences(of: "N", with: "\(c)") }
            var parts: [String] = []
            if let c = counts["read"], c > 0 { parts.append(n(c, "read 1 file", "read N files")) }
            if let c = counts["search"], c > 0 { parts.append(n(c, "1 search", "N searches")) }
            if let c = counts["execute"], c > 0 { parts.append(n(c, "ran 1 command", "ran N commands")) }
            if let c = counts["edit"], c > 0 { parts.append(n(c, "edited 1 file", "edited N files")) }
            if let c = counts["fetch"], c > 0 { parts.append(n(c, "fetched 1 page", "fetched N pages")) }
            let other = (counts["other"] ?? 0) + (counts["message"] ?? 0)
            if other > 0 { parts.append(parts.isEmpty ? n(other, "1 step", "N steps") : n(other, "1 more step", "N more steps")) }
            let span = end - start
            if parts.isEmpty {
                return span >= 1000 ? "Thought for \(Steps.elapsed(span))" : "Thought"
            }
            var s = parts.joined(separator: " · ")
            s = s.prefix(1).uppercased() + s.dropFirst()
            if span >= 1000 { s += "  ·  \(Steps.elapsed(span))" }
            return s
        }
    }
}

/// What the stream told about the open chat that isn't stored (yet): streamed text, running
/// tools, thinking. Laid over the rows built from stored events.
struct LiveOverlay {
    var texts: [String: (text: String, order: Int)] = [:]  // assistant_delta by message_id
    var reasoning: [String: String] = [:]
    var tools: [String: (payload: JSON, order: Int, at: Int64)] = [:]  // tool_progress by id
    var thinking = false
    var thinkingSince: Int64 = 0
    var order = 0
    var reached: Set<Int64> = []  // user_message ids that reached the busy agent (interjected)
    var reachedOlder = 0  // interjected with kinds only (older servers)
    var arrivals: [String: Date] = [:]

    mutating func clear() {
        texts = [:]; reasoning = [:]; tools = [:]; thinking = false
    }
}

/// Builds a chat's rows from its stored events, as the desktop's ChatModel does (client contract
/// §4, "Tidy transcript and the debug view"). Building from the events, in order, makes history
/// and live viewing give the same rows.
struct TranscriptBuilder {
    var tidy: Bool
    var threadID: String
    var mcpNames: [String: String] = [:]
    var queued: Set<Int64> = []

    private var rows: [Row] = []
    private var summaries: [String] = []
    private var openWork: Int? = nil  // index of the open work row

    init(tidy: Bool, threadID: String, mcpNames: [String: String], queued: Set<Int64>) {
        self.tidy = tidy; self.threadID = threadID; self.mcpNames = mcpNames; self.queued = queued
    }

    // MARK: - Narration decisions (on stored events, with the whole list in hand)

    struct Decisions {
        var fold: Set<Int64> = []
        var hidden: Set<Int64> = []
        var saidAfter: [Int64: String] = [:]
    }

    static func turnEnds(_ e: StreamEvent) -> Bool {
        e.type == "run_started" || e.type == "run_finished"
            || (e.type == "status" && e.payload["status"].string != "running" && e.payload["status"].string != "starting")
    }

    func decide(_ events: [StreamEvent]) -> Decisions {
        var d = Decisions()
        guard tidy else { return d }
        var pending: StreamEvent? = nil
        var folded: [Int64] = []  // this turn's folded lines, in order
        var messageAfterLastFold = false
        var saidCard: Int64? = nil
        var onlyAskSinceSaid = false
        var pendingRightAfterSaid = false
        // what apply() will have drawn by then: an update to it makes no row of its own
        var seen = Seen()

        func keepPending() {
            if pending != nil { messageAfterLastFold = true }
            pending = nil
        }
        func otherRow() {
            keepPending()
            onlyAskSinceSaid = false
        }

        for e in events where e.id > 0 {
            let p = e.payload
            switch e.type {
            case "assistant_text":
                let text = p["text"].string
                if summaries.contains(text) { continue }
                keepPending()
                if Steps.isNarration(text) {
                    pending = e
                    pendingRightAfterSaid = saidCard != nil && onlyAskSinceSaid
                } else {
                    messageAfterLastFold = true
                }
                onlyAskSinceSaid = false
            case "tool_call":
                let title = p["title"].string, kind = p["kind"].string
                let tool = Steps.switchboardTool(title: title, kind: kind) ?? ""
                if tool == "report" { continue }  // tidy: no row, joins none, decides nothing
                if tool.hasPrefix("ask_user") { /* keeps "right after said" */ } else { onlyAskSinceSaid = false }
                if let pe = pending {
                    if Steps.mayMakeRow(title: title, kind: kind) { continue }
                    d.fold.insert(pe.id)
                    folded.append(pe.id)
                    messageAfterLastFold = false
                    pending = nil
                }
            case "reasoning":
                continue
            case "agent_message":
                let own = p["kind"].string == "report" && p["from"].string == e.threadID
                if p["kind"].string != "task" && !own { continue }  // a step of the run
                otherRow()
                if own { saidCard = e.id; onlyAskSinceSaid = true; messageAfterLastFold = true }
            case "question":
                otherRow()
                if !p["ask"]["rule"].exists { saidCard = e.id; onlyAskSinceSaid = true; messageAfterLastFold = true }
            case _ where Self.turnEnds(e):
                if let pe = pending {
                    if pendingRightAfterSaid, let card = saidCard, Steps.isNarration(pe.payload["text"].string) {
                        d.hidden.insert(pe.id)
                        d.saidAfter[card] = pe.payload["text"].string
                    } else {
                        messageAfterLastFold = true  // it stays a message, after the last fold
                    }
                    pending = nil
                }
                if let last = folded.last, !messageAfterLastFold { d.fold.remove(last) }
                folded = []; messageAfterLastFold = false; saidCard = nil; onlyAskSinceSaid = false
            default:
                if makesRow(e, seen: seen) { otherRow() }
            }
            seen.note(e)
        }
        return d
    }

    /// What earlier events drew, for deciding whether a later one adds a row or updates one.
    struct Seen {
        var cards: Set<String> = []
        var questions: Set<String> = []
        var tidied = false
        mutating func note(_ e: StreamEvent) {
            switch e.type {
            case "subagent_started": cards.insert(e.payload["child"].string)
            case "question": questions.insert(e.payload["id"].string)
            case "memory_tidied": tidied = true
            default: break
            }
        }
    }

    /// Whether this event makes a row in the tidy view, exactly as apply() draws it.
    func makesRow(_ e: StreamEvent, seen: Seen) -> Bool {
        let p = e.payload
        switch e.type {
        case "subagent_finished": return !seen.cards.contains(p["child"].string)
        case "chat_done":
            let chat = p["chat"].string
            return chat == threadID || chat.isEmpty
        case "answer": return !seen.questions.contains(p["id"].string)
        case "mcp_call": return p["policy"].string == "automation"
        case "automation": return ["paused", "deleted"].contains(p["action"].string)
        case "placed": return !p["warning"].string.isEmpty
        case "memory_reverted": return !seen.tidied
        default: return Self.makesRow(e, tidy: true)
        }
    }

    /// Whether a stored event makes a row of its own (and so keeps an undecided text).
    static func makesRow(_ e: StreamEvent, tidy: Bool) -> Bool {
        switch e.type {
        case "user_message", "subagent_started", "advice", "media", "error", "egress_blocked", "context_compacted",
             "context_cleared", "context_refreshed", "approval", "pushed", "pull_request", "artifact", "artifacts_deleted",
             "memory_write", "skill_saved", "skill_deleted", "timer", "warning", "handoff", "interrupted", "interrupt_deferred", "rate_limited",
             "review_reply", "automation_ran", "schedule_ran", "consult", "consult_freed", "memory_tidied", "effort", "resource_note":
            return true
        case "start_hook": return !e.payload["ok"].bool
        case "runner": return ["ready", "fresh_session"].contains(e.payload["state"].string)
        case "subagent_finished", "chat_done", "answer": return true
        default: return false
        }
    }

    // MARK: - Building

    mutating func build(_ events: [StreamEvent], overlay: LiveOverlay, working: Bool) -> [Row] {
        rows = []; openWork = nil; summaries = []
        // context_cleared: the chat shows from its newest clear on.
        var start = 0
        if let i = events.lastIndex(where: { $0.type == "context_cleared" }) { start = i }
        let evs = Array(events[start...])
        for e in evs where e.type == "context_compacted" { summaries.append(e.payload["summary"].string) }
        summaries.removeAll { $0.isEmpty }
        let decisions = decide(evs)
        for e in evs { apply(e, decisions) }
        applyOverlay(overlay, working: working)
        return rows
    }

    private mutating func closeWork() {
        if let i = openWork { rows[i].work?.done = true }
        openWork = nil
    }

    private mutating func append(_ r: Row) {
        closeWork()
        rows.append(r)
    }

    private func index(_ kind: Row.Kind, _ id: String) -> Int? {
        rows.lastIndex { $0.kind == kind && $0.id == id }
    }

    private mutating func workRow(at ts: Int64, eventID: Int64) -> Int {
        if let i = openWork, i == rows.count - 1 { return i }
        closeWork()
        var r = Row(id: "w\(eventID)", kind: .work, eventID: eventID, ts: ts)
        r.work = Row.Work()
        rows.append(r)
        openWork = rows.count - 1
        return rows.count - 1
    }

    private mutating func addStep(_ p: JSON, ts: Int64, eventID: Int64, running: Bool) {
        let kind = p["kind"].string, title = p["title"].string
        let step = Row.Step(
            id: p["id"].string, cat: Steps.category(kind: kind, title: title),
            stage: Steps.stage(kind: kind, title: title, input: p["input"], mcpNames: mcpNames),
            subject: Steps.subject(kind: kind, title: title, input: p["input"]),
            tool: Steps.switchboardTool(title: title, kind: kind).map { "switchboard_" + $0 } ?? "", ts: ts, running: running)
        let i = workRow(at: ts, eventID: eventID)
        rows[i].work?.add(step)
        rows[i].work?.touch(ts)
    }

    private mutating func system(_ e: StreamEvent, _ title: String, icon: String = "", detail: String = "") {
        var r = Row(id: "e\(e.id)", kind: .system, eventID: e.id, ts: e.ts)
        r.title = title; r.icon = icon; r.detail = detail
        append(r)
    }

    private mutating func apply(_ e: StreamEvent, _ d: Decisions) {
        let p = e.payload
        let s = { (k: String) in p[k].string }

        // Steps and thinking: a work row (tidy) or tool/reasoning rows (debug).
        switch e.type {
        case "tool_call":
            let title = s("title"), kind = s("kind")
            let tool = Steps.switchboardTool(title: title, kind: kind)
            if tidy {
                if tool == "report" { return }  // its card is the report
                if tool == "send_message" { return }  // the message is the step
                addStep(p, ts: e.ts, eventID: e.id, running: false)
            } else {
                var r = Row(id: "t:" + s("id"), kind: .tool, eventID: e.id, ts: e.ts)
                r.title = title; r.status = s("status"); r.text = s("output"); r.payload = p
                if let i = index(.tool, r.id) { rows[i] = r } else { append(r) }
            }
            return
        case "reasoning":
            if tidy {
                let i = workRow(at: e.ts, eventID: e.id)
                rows[i].work?.thinking = true
                rows[i].work?.touch(e.ts)
            } else {
                var r = Row(id: "r:" + s("message_id") + ":\(e.id)", kind: .reasoning, eventID: e.id, ts: e.ts)
                r.text = s("text")
                append(r)
            }
            return
        case "run_started", "run_finished":
            closeWork(); return
        case "status":
            if !["running", "starting"].contains(s("status")) { closeWork() }
            return
        default: break
        }

        if d.hidden.contains(e.id) { return }

        switch e.type {
        case "assistant_text":
            let text = s("text")
            if summaries.contains(text) { return }
            if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return }
            if d.fold.contains(e.id) {
                // joins the open run, or opens a run of its own
                let i = workRow(at: e.ts, eventID: e.id)
                rows[i].work?.log.append(.note(text, key: "\(e.id):\(s("message_id"))"))
                rows[i].work?.touch(e.ts)
                return
            }
            // The streamed text's id ("s:" + message id), so the finished message takes the
            // streaming row's place instead of replacing its view (which made the text jump).
            let mid = s("message_id")
            let sid = "s:" + mid
            let id = !mid.isEmpty && index(.assistant, sid) == nil ? sid : "a\(e.id)"
            var r = Row(id: id, kind: .assistant, eventID: e.id, ts: e.ts)
            r.text = text; r.payload = p
            append(r)

        case "user_message":
            var r = Row(id: "e\(e.id)", kind: p["review"].exists ? .review : .user, eventID: e.id, ts: e.ts)
            r.text = s("text"); r.payload = p; r.files = p["attachments"].array
            r.queued = queued.contains(e.id)
            append(r)

        case "agent_message":
            let own = s("kind") == "report" && s("from") == e.threadID
            if tidy && s("kind") != "task" && !own {
                let stage = s("kind") == "report" ? "Hearing back from an agent" : "Messaging between agents"
                let i = workRow(at: e.ts, eventID: e.id)
                rows[i].work?.add(Row.Step(id: "m\(e.id)", cat: "message", stage: stage, subject: "", tool: "", ts: e.ts))
                rows[i].work?.touch(e.ts)
                return
            }
            var r = Row(id: "e\(e.id)", kind: .agentMessage, eventID: e.id, ts: e.ts)
            r.text = s("text"); r.payload = p; r.saidAfter = d.saidAfter[e.id] ?? ""
            append(r)

        case "subagent_started":
            var r = Row(id: "agent:" + s("child"), kind: .agentCard, eventID: e.id, ts: e.ts)
            r.title = s("title").isEmpty ? s("role") : s("title")
            r.text = String(s("task").prefix(400)); r.payload = p; r.linkThread = s("child")
            if let i = index(.agentCard, r.id) { rows[i].payload = p } else { append(r) }
        case "subagent_finished":
            if let i = index(.agentCard, "agent:" + s("child")) {
                if rows[i].status != "done" { rows[i].status = "reported" }
            } else {
                var r = Row(id: "e\(e.id)", kind: .system, eventID: e.id, ts: e.ts)
                r.title = "Agent reported back: " + (s("title").isEmpty ? s("role") : s("title"))
                r.icon = "done"; r.linkThread = s("child")
                append(r)
            }
        case "chat_done":
            if s("chat") == threadID || s("chat").isEmpty {
                system(e, s("by") == "user" ? "Marked done by you: the container and its files were freed"
                    : "Marked done: the container and its files were freed", icon: "done")
            } else if let i = index(.agentCard, "agent:" + s("chat")) {
                rows[i].status = "done"
            }

        case "consult":
            let id = "consult:" + s("child")
            if let i = index(.consult, id) {
                var merged = rows[i].payload.object
                for (k, v) in p.object { merged[k] = v }
                rows[i].payload = .object(merged)
                rows[i].status = s("state")
                if !s("title").isEmpty { rows[i].title = s("title") }
            } else {
                var r = Row(id: id, kind: .consult, eventID: e.id, ts: e.ts)
                r.title = s("title"); r.status = s("state"); r.payload = p; r.linkThread = s("child")
                append(r)
            }
        case "consult_ack":
            if let i = index(.consult, "consult:" + s("child")) {
                var o = rows[i].payload.object
                o["ack"] = p["outcome"]; o["ackNote"] = p["note"]
                rows[i].payload = .object(o)
            }
        case "consult_freed":
            let why = s("why"), unconfirmed = p["left"].int < 0
            let title: String
            if p["confirmed"].bool {
                title = "Confirmed: the consult's runner, processes and files were freed."
            } else if unconfirmed {
                title = why.isEmpty || s("outcome") == "finished"
                    ? "Consult ended. Switchboard couldn't confirm yet that its runner and processes stopped, and keeps trying. This chat is read-only now."
                    : "Consult ended (\(why)). Switchboard couldn't confirm yet that its runner and processes stopped, and keeps trying. This chat is read-only now."
            } else {
                title = s("outcome") == "finished" ? "Consult ended after its report: its runner, processes and files were freed. This chat is read-only now."
                    : why.isEmpty ? "Consult ended: its runner, processes and files were freed. This chat is read-only now."
                    : "Consult ended (\(why)): its runner, processes and files were freed. This chat is read-only now."
            }
            system(e, title, icon: unconfirmed ? "warning" : "done")

        case "question":
            var r = Row(id: "q:" + s("id"), kind: .question, eventID: e.id, ts: e.ts)
            r.text = s("text"); r.payload = p; r.status = "pending"; r.saidAfter = d.saidAfter[e.id] ?? ""
            append(r)
        case "answer":
            if let i = index(.question, "q:" + s("id")) {
                rows[i].status = "answered"
                var o = rows[i].payload.object; o["answer"] = p["text"]; o["answer_via"] = p["via"]; rows[i].payload = .object(o)
            } else {
                system(e, (s("via") == "operator" ? "Answered via Operator: " : "You answered: ") + oneLine(s("text"), 120), icon: "answer")
            }
        case "approval":
            var r = Row(id: "ap:" + s("id"), kind: .approval, eventID: e.id, ts: e.ts)
            r.payload = p; r.status = "pending"
            append(r)
        case "approval_resolved":
            if let i = index(.approval, "ap:" + s("id")) {
                rows[i].status = p["approved"].bool ? "approved" : "denied"
                var o = rows[i].payload.object; o["outcome"] = p["outcome"]
                if !s("automation_id").isEmpty { o["automation_id"] = p["automation_id"] }
                if !s("message").isEmpty { o["message"] = p["message"] }
                rows[i].payload = .object(o)
            }

        case "media":
            if !s("from").isEmpty {
                if let last = rows.indices.last, rows[last].kind == .agentFiles, rows[last].payload["from"].string == s("from") {
                    rows[last].files.append(p)
                    return
                }
                var r = Row(id: "e\(e.id)", kind: .agentFiles, eventID: e.id, ts: e.ts)
                r.payload = p; r.files = [p]; r.linkThread = s("from")
                append(r)
            } else {
                // A run of the agent's pictures and videos (two or more, nothing between: a text
                // still streaming after them doesn't count) is one block of tiles; a document or a
                // file is a row of its own and breaks the run.
                if Media.tileable(s("mime")), let i = rows.indices.last(where: { !rows[$0].streaming }),
                   rows[i].kind == .mediaGroup || (rows[i].kind == .media && Media.tileable(rows[i].payload["mime"].string)) {
                    rows[i].kind = .mediaGroup
                    rows[i].files.append(p)
                    rows[i].text = ""
                    return
                }
                var r = Row(id: "e\(e.id)", kind: .media, eventID: e.id, ts: e.ts)
                r.payload = p; r.files = [p]; r.text = s("caption")
                append(r)
            }
        case "advice":
            var r = Row(id: "e\(e.id)", kind: .advice, eventID: e.id, ts: e.ts)
            r.payload = p; r.text = s("advice")
            append(r)
        case "error":
            // its model couldn't be reached: it waits for it, a muted line, not a red row (CHAT-018)
            if s("kind") == "model_unreachable" { system(e, s("message"), icon: "unplug"); return }
            var r = Row(id: "e\(e.id)", kind: .error, eventID: e.id, ts: e.ts)
            r.text = s("message")
            if s("kind").hasPrefix("plan_") { r.status = s("kind"); r.payload = p }  // the ChatGPT plan stopped the chat
            append(r)
        case "egress_blocked":
            var r = Row(id: "e\(e.id)", kind: .error, eventID: e.id, ts: e.ts)
            // (the chat's Android device or browser asked: marked so)
            let what = s("via") == "device" ? " for the Android device" : s("via") == "browser" ? " for the browser" : ""
            r.text = "Network blocked\(what): \(s("host")) (\(s("reason")))"; append(r)
        case "resource_note":
            // what ran beside the chat stopped, failed or was prepared (RES-002), with its kind's icon
            let t = oneLine(s("text"), 500)
            if t.isEmpty { return }
            system(e, Res.cap(t), icon: "res:" + s("kind"))
        case "start_hook":
            if !p["ok"].bool {
                var r = Row(id: "e\(e.id)", kind: .error, eventID: e.id, ts: e.ts)
                r.text = "Start hook failed:\n" + s("output"); append(r)
            }
        case "mcp_call":
            let automation = s("policy") == "automation"
            if tidy && !automation { return }
            var line = "\(oneLine(s("server_name"), 40)) · \(String(s("tool").prefix(128))) · \(p["ms"].int64) ms"
            let outcome = s("outcome")
            if !outcome.isEmpty && outcome != "ok" {
                line += " · " + (outcome == "tool_error" ? "the tool reported an error" : outcome == "refused" ? "refused"
                    : outcome == "declined" ? "declined" : outcome == "stale" ? "not run: the tool changed"
                    : outcome == "unknown" ? "no answer in time" : "failed")
            }
            if automation { line += " · ran without asking: this automation may" }
            system(e, line, icon: "plug")

        case "context_compacted":
            // the summary also came as the agent's text: drop that row
            let summary = s("summary")
            if !summary.isEmpty, let i = rows.indices.suffix(200).last(where: { rows[$0].kind == .assistant && rows[$0].text == summary }) {
                rows.remove(at: i)
                if let w = openWork, w > i { openWork = w - 1 }
            }
            var r = Row(id: "e\(e.id)", kind: .compaction, eventID: e.id, ts: e.ts)
            let from = p["from"].int
            r.title = from > 0 ? "Context compacted at \(from.formatted()) tokens: the conversation so far was summarised"
                : "Context compacted: the conversation so far was summarised"
            r.text = summary
            append(r)
        case "context_cleared":
            system(e, "Context cleared: the agent starts afresh from here", icon: "eraser")
        case "context_refreshed":
            let from = p["from"].int
            system(e, from > 0 ? "Context refreshed at \(from / 1000)k tokens: the coordinator continues from the project's current state and your recent messages"
                : "Context refreshed: the coordinator continues from the project's current state and your recent messages", icon: "refresh")
        case "interrupted":
            system(e, "Interrupted: the agent reads your message now", icon: "zap")
        case "interrupt_deferred":
            // the user's Send now while a shell command runs: the messages wait for it (CHAT-014)
            var r = Row(id: "e\(e.id)", kind: .system, eventID: e.id, ts: e.ts)
            r.title = "Your message reaches the agent when its command ends: " + oneLine(p["command"]["title"].string, 200)
            r.icon = "deferred"; r.payload = p
            append(r)
        case "handoff":
            let from = s("from").split(separator: "/").last.map(String.init) ?? s("from")
            let to = s("to").split(separator: "/").last.map(String.init) ?? s("to")
            system(e, s("reason") == "rate_limited" ? "Rate limited: switched model \(from) → \(to)" : "Switched model: \(from) → \(to)", icon: "handoff")
        case "rate_limited":
            let secs = p["retry_after"].int
            system(e, secs > 0 ? "\(s("provider")) is limiting requests; retrying in \(secs) s" : "\(s("provider")) is limiting requests; retrying", icon: "warning")
        case "warning":
            system(e, s("message"), icon: "warning")
        case "placed":
            if !s("warning").isEmpty { system(e, s("warning"), icon: "warning") }
        case "effort":
            system(e, s("to").isEmpty ? "Effort set to the default" : "Effort set to \(Steps.effortName(s("to")))", icon: "effort")
        case "memory_write":
            system(e, "Saved to memory: " + s("path"), icon: "memory", detail: s("reason"))
        case "memory_tidied":
            var r = Row(id: "e\(e.id)", kind: .memoryTidy, eventID: e.id, ts: e.ts)
            r.payload = p; r.title = Self.tidyLine(p); r.detail = s("diff")
            r.status = p["commits"].array.isEmpty ? "empty" : "done"
            append(r)
        case "memory_reverted":
            if let i = rows.lastIndex(where: { $0.kind == .memoryTidy }) { rows[i].status = "reverted" }
            else { system(e, "Memory changes reverted", icon: "memory") }
        case "skill_saved":
            system(e, (s("action") == "created" ? "Skill added: /" : "Skill updated: /") + s("name"), icon: "skill", detail: s("description"))
        case "skill_deleted":
            system(e, "Skill deleted: /" + s("name"), icon: "delete")
        case "timer":
            let tm = p["timer"]
            let note = oneLine(tm["note"].string, 200)
            let quoted = note.isEmpty ? "" : " — «\(note)»"
            switch s("action") {
            case "set":
                var t = "Timer set: in " + Steps.timeSpan(tm["due"].int64 - e.ts)
                if tm["every_s"].int64 > 0 { t += ", then every " + Steps.timeSpan(tm["every_s"].int64 * 1000) }
                system(e, t + quoted, icon: "timer")
            case "fired": system(e, "Timer fired" + quoted, icon: "timer")
            case "cancelled":
                let by = s("by")
                system(e, by == "user" ? "You cancelled a timer" : by == "stop" ? "Timer cancelled: chat stopped" : "Timer cancelled", icon: "timer")
            default: break
            }
        case "artifact":
            let id = "art:" + s("id")
            if let i = index(.artifact, id) {
                rows[i].payload = p; rows[i].title = s("title")
            } else {
                var r = Row(id: id, kind: .artifact, eventID: e.id, ts: e.ts)
                r.payload = p; r.title = s("title")
                append(r)
            }
        case "artifacts_deleted":
            let ids = p["ids"].strings
            for a in ids { if let i = index(.artifact, "art:" + a) { rows[i].deleted = true } }
            var t = ids.count == 1 ? "Deleted an artifact" : "Deleted \(ids.count) artifacts"
            if !s("reason").isEmpty { t += ": " + s("reason") }
            system(e, t, icon: "delete", detail: p["titles"].strings.joined(separator: ", "))
        case "pushed":
            var r = Row(id: "e\(e.id)", kind: .git, eventID: e.id, ts: e.ts)
            r.title = "Pushed \(s("branch")) to \(s("repo"))"; r.payload = p
            append(r)
        case "pull_request":
            let word = s("kind") == "merge_request" ? "merge request" : "pull request"
            var r = Row(id: "e\(e.id)", kind: .git, eventID: e.id, ts: e.ts)
            r.title = p["exists"].bool ? "Updated \(word) #\(p["number"].int)" : "Opened \(word) #\(p["number"].int)"
            r.payload = p; r.linkThread = s("from")
            append(r)
        case "pr_status":
            for i in rows.indices where rows[i].kind == .git && rows[i].payload["url"].string == s("url") && !s("url").isEmpty {
                var o = rows[i].payload.object; o["status"] = p; rows[i].payload = .object(o)
            }
        case "runner":
            if s("state") == "ready" {
                system(e, Self.readyLine(p), icon: "clock")
            } else if s("state") == "fresh_session" {
                system(e, "The agent's session couldn't be restored; it continues from a summary of this chat.", icon: "warning")
            }
        case "schedule_ran":
            var r = Row(id: "e\(e.id)", kind: .system, eventID: e.id, ts: e.ts)
            r.title = "Scheduled run started: " + s("schedule"); r.linkThread = s("child"); r.icon = "calendar"
            append(r)
        case "automation_ran":
            var r = Row(id: "e\(e.id)", kind: .automationRan, eventID: e.id, ts: e.ts)
            r.title = s("name") + " started"; r.payload = p; r.linkThread = s("child")
            append(r)
        case "automation":
            let a = s("action")
            if a == "paused" || a == "deleted" {
                var r = Row(id: "e\(e.id)", kind: .automationRan, eventID: e.id, ts: e.ts)
                r.title = (a == "paused" ? "Paused " : "Deleted ") + oneLine(p["automation"]["name"].stringOrNil ?? s("name"), 80)
                r.payload = p; r.status = a
                append(r)
            }
        case "review_reply":
            var r = Row(id: "e\(e.id)", kind: .reviewReply, eventID: e.id, ts: e.ts)
            r.payload = p; r.text = s("text")
            append(r)
        default:
            break
        }
    }

    static func readyLine(_ p: JSON) -> String {
        let total = p["server_ms"].int64 + p["runner_ms"].int64
        var parts: [String] = []
        if p["repos"].int > 0 {
            if p["prepare_ms"].exists { parts.append("repositories " + Steps.readyTime(p["prepare_ms"].int64)) }
            if p["workspace_ms"].exists { parts.append("checkout " + Steps.readyTime(p["workspace_ms"].int64)) }
        }
        if p["hook_ms"].exists { parts.append("start script " + Steps.readyTime(p["hook_ms"].int64)) }
        if p["agent_ms"].exists { parts.append("agent " + Steps.readyTime(p["agent_ms"].int64)) }
        return "Ready in " + Steps.readyTime(total) + (parts.isEmpty ? "" : ": " + parts.joined(separator: ", "))
    }

    static func tidyLine(_ p: JSON) -> String {
        func n(_ k: String) -> Int { p[k].int }
        var parts: [String] = []
        if n("removed") > 0 { parts.append(n("removed") == 1 ? "1 line removed" : "\(n("removed")) lines removed") }
        if n("added") > 0 { parts.append("\(n("added")) added") }
        if n("notes_added") > 0 { parts.append(n("notes_added") == 1 ? "1 note added" : "\(n("notes_added")) notes added") }
        if n("notes_changed") > 0 { parts.append(n("notes_changed") == 1 ? "1 note changed" : "\(n("notes_changed")) notes changed") }
        if n("notes_removed") > 0 { parts.append(n("notes_removed") == 1 ? "1 note deleted" : "\(n("notes_removed")) notes deleted") }
        if n("changes") > 0 { parts.append(n("changes") == 1 ? "1 change" : "\(n("changes")) changes") }
        if p["rules_changed"].bool { parts.append("rules changed") }
        if n("questions") > 0 { parts.append(n("questions") == 1 ? "1 question for you" : "\(n("questions")) questions for you") }
        return parts.isEmpty ? "Memory tidied: nothing needed changing" : "Memory tidied: " + parts.joined(separator: ", ")
    }

    // MARK: - The live overlay

    private mutating func applyOverlay(_ o: LiveOverlay, working: Bool) {
        // marks on the user's bubbles
        var older = o.reachedOlder
        for i in rows.indices.reversed() where rows[i].kind == .user {
            if o.reached.contains(rows[i].eventID) { rows[i].reached = true; rows[i].queued = false }
            else if older > 0, !rows[i].reached { rows[i].reached = true; older -= 1 }
        }
        guard working else {
            closeWork()
            return
        }
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        // running tools, in the order they came
        for (id, t) in o.tools.sorted(by: { $0.value.order < $1.value.order }) {
            if tidy {
                addStep(t.payload, ts: t.at, eventID: Int64(-t.order), running: true)
                if let i = openWork { rows[i].work?.touch(now); rows[i].work?.ticking = true }
            } else {
                var r = Row(id: "t:" + id, kind: .tool, ts: t.at)
                r.title = t.payload["title"].string; r.status = "running"; r.payload = t.payload
                if index(.tool, r.id) == nil { append(r) }
            }
        }
        if o.thinking {
            if tidy {
                let i = workRow(at: o.thinkingSince, eventID: -999_999)
                rows[i].work?.thinking = true
                rows[i].work?.liveStage = "Thinking"
                rows[i].work?.liveSubject = ""
                rows[i].work?.touch(o.thinkingSince)
            } else {
                for (mid, text) in o.reasoning {
                    var r = Row(id: "r:" + mid + ":live", kind: .reasoning)
                    r.text = text; r.streaming = true
                    append(r)
                }
            }
        }
        if let i = openWork, i == rows.count - 1 { rows[i].work?.touch(now); rows[i].work?.ticking = true }
        for (mid, t) in o.texts.sorted(by: { $0.value.order < $1.value.order }) {
            let text = t.text
            if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { continue }
            if rows.contains(where: { $0.kind == .assistant && $0.payload["message_id"].string == mid }) { continue }
            var r = Row(id: "s:" + mid, kind: .assistant)
            r.text = text; r.streaming = true
            append(r)
            // the work row before it is done (its line is a message now)
        }
        // A live work row stays open only while it's the last row.
        if let i = openWork, i != rows.count - 1 { rows[i].work?.done = true }
    }
}

func oneLine(_ s: String, _ n: Int) -> String {
    let t = s.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    return t.count > n ? String(t.prefix(n)) + "…" : t
}
