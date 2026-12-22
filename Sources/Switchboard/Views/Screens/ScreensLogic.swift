import Foundation

/// The Dashboard's and Needs you's pure rules and wording (DashboardPage.qml, Ui.qml,
/// InboxPopup.qml), kept apart from the views so they can be tested.
enum ScreensLogic {
    // MARK: Numbers

    static func fmtTokens(_ n: Int) -> String {
        if n >= 1_000_000 { return String(format: "%.2fM", Double(n) / 1_000_000) }
        if n >= 1_000 { return "\(Int((Double(n) / 1_000).rounded()))K" }
        return "\(n)"
    }

    static func fmtCost(_ c: Double) -> String { String(format: "$%.2f", c) }

    // MARK: Header

    static func greeting(hour: Int) -> String {
        hour < 5 ? "Working late" : hour < 12 ? "Good morning" : hour < 18 ? "Good afternoon" : "Good evening"
    }

    static func headline(greeting: String, needs: Int, working: Int) -> String {
        if needs > 0 { return "\(greeting). \(needs) waiting on you, \(working) at work." }
        if working > 0 { return "\(greeting). \(working) at work, nothing waiting on you." }
        return "\(greeting). All quiet."
    }

    /// Local midnight of the day `now` falls in, in unix milliseconds.
    static func dayStart(_ now: Date, calendar: Calendar = .current) -> Int64 {
        Int64(calendar.startOfDay(for: now).timeIntervalSince1970 * 1000)
    }

    // MARK: Board

    /// The Dashboard's state for a chat: the sidebar's, with starting counted as working
    /// (Backend::stateOf on the desktop).
    static func boardState(_ s: AgentState) -> AgentState { s == .starting ? .working : s }

    struct Board: Equatable {
        var working = 0, needs = 0, queued = 0, idle = 0, doneToday = 0
    }

    /// The five tiles: states of the live (not archived) chats, and the chats finished today
    /// (archived ones too: finishing a chat archives it).
    static func board(live: [(ChatThread, AgentState)], every: [ChatThread], dayStart: Int64) -> Board {
        var b = Board()
        for (_, s) in live {
            switch boardState(s) {
            case .working: b.working += 1
            case .needs: b.needs += 1
            case .queued: b.queued += 1
            case .idle: b.idle += 1
            default: break
            }
        }
        b.doneToday = finishedToday(every, dayStart: dayStart).count
        return b
    }

    /// The three tiles' second lines (the desktop's board).
    struct Tiles: Equatable {
        var need = 0, needReason = ""
        var atWork = 0, atWorkReason = ""
        var done = 0, doneReason = ""
    }

    /// Need you: the inbox and the approvals put off (by kind); At work: working and queued;
    /// Done today: the scope's chats finished today, with today's cost and tokens.
    static func tiles(inboxKinds: [String], later: Int, working: Int, queued: Int, done: Int, cost: Double, tokens: Int) -> Tiles {
        var t = Tiles()
        var ap = later, q = 0, si = 0, no = 0
        for k in inboxKinds {
            switch k {
            case "question": q += 1
            case "mcp_auth": si += 1
            case "automation", "resource": no += 1
            default: ap += 1
            }
        }
        var parts: [String] = []
        if ap > 0 { parts.append(ap == 1 ? "1 approval" : "\(ap) approvals") }
        if q > 0 { parts.append(q == 1 ? "1 question" : "\(q) questions") }
        if si > 0 { parts.append(si == 1 ? "1 sign-in" : "\(si) sign-ins") }
        if no > 0 { parts.append(no == 1 ? "1 notice" : "\(no) notices") }
        t.need = inboxKinds.count + later
        t.needReason = parts.isEmpty ? "nothing waiting" : parts.joined(separator: ", ")
        t.atWork = working + queued
        t.atWorkReason = queued > 0 ? "\(queued) queued for a slot" : working > 0 ? "none queued" : "no agent at work"
        t.done = done
        t.doneReason = fmtCost(cost) + " · " + (tokens == 1 ? "1 token" : "\(fmtTokens(tokens)) tokens")
        return t
    }

    /// Every token of a usage row, cache reads and writes too (an older server sends no total).
    static func usageTokens(_ u: JSON) -> Int {
        if let n = u["tokens"].intOrNil { return n }
        return u["input"].int + u["cache_write"].int + u["cached"].int + u["output"].int
    }

    /// Moving now: chats at work, then queued, then any with steps left (newest first in each),
    /// then automations whose last run failed and that aren't running.
    static func moving(_ chats: [(ChatThread, AgentState)], stepsLeft: (String) -> Bool, failedAutos: [Automation]) -> [MovingRow] {
        var ranked: [(ChatThread, AgentState, Int)] = []
        for (t, st) in chats {
            let r = st == .working ? 0 : st == .queued ? 1 : stepsLeft(t.id) ? 2 : -1
            if r >= 0 { ranked.append((t, st, r)) }
        }
        ranked.sort { $0.2 != $1.2 ? $0.2 < $1.2 : $0.0.updated > $1.0.updated }
        return ranked.map { MovingRow.chat($0.0, $0.1) } + failedAutos.map { MovingRow.automation($0) }
    }

    enum MovingRow: Identifiable {
        case chat(ChatThread, AgentState)
        case automation(Automation)
        var id: String {
            switch self {
            case .chat(let t, _): return t.id
            case .automation(let a): return "auto/" + a.id
            }
        }
    }

    static func finishedToday(_ chats: [ChatThread], dayStart: Int64) -> [ChatThread] {
        chats.filter { $0.status == "done" && $0.updated >= dayStart }.sorted { $0.updated > $1.updated }
    }

    // MARK: Needs you items

    /// A Needs you item's symbol and the word on its button (Ui.inboxLook).
    static func inboxLook(kind: String) -> (symbol: String, action: String) {
        switch kind {
        case "question": return ("questionmark.circle", "Answer")
        case "mcp_auth": return ("person.badge.key", "Sign in")
        case "automation": return ("calendar.badge.clock", "Open")
        case "resource": return ("shippingbox", "Open")
        default: return ("checkmark.shield", "Review")
        }
    }

    /// A Needs you item in one line (Ui.inboxTitle).
    static func inboxTitle(kind: String, bodyText: String, body: JSON) -> String {
        if kind == "question" {
            return String(bodyText.split(separator: "\n", omittingEmptySubsequences: false).first ?? "")
        }
        if kind == "mcp_auth" {
            let n = body["server_name"].string
            return "\(n.isEmpty ? "A connected tool" : n) needs you to sign in again"
        }
        if kind == "resource" { return body["title"].string.isEmpty ? "A machine needs you" : body["title"].string }
        if kind == "automation" {
            return body["action"].string == "automations_paused" ? "Automations paused after a restore"
                : "Automation couldn't start: \(body["name"].string)"
        }
        let action = body["action"].string
        if action.isEmpty { return "Approval" }
        if action == "automation_save" { return automationProposal(body) }
        if action == "push_branch" || action == "push" {
            return body["chat_branch"].string.isEmpty ? "Approval · push" : "Approval · push \(body["chat_branch"].string)"
        }
        let names = ["pr": "pull request", "pull_request": "pull request", "open_pull_request": "pull request",
                     "automation_save": "an automation", "automation_failed": "a failed automation",
                     "automations_paused": "paused automations", "bootstrap_save": "the bootstrap script",
                     "mcp_call": "a tool call", "tool": "a command", "skill_save": "a skill",
                     "skill_import": "a skill", "skill_delete": "deleting a skill", "workflow_save": "a workflow"]
        return "Approval · \(names[action] ?? action)"
    }

    /// An agent's automation proposal in one line (AUTO-008).
    static func automationProposal(_ body: JSON) -> String {
        (body["op"].string == "edit" ? "Approve changes to the automation: " : "Approve automation: ") + body["name"].string
    }

    /// The word over an item's card in Needs you.
    static func kindWord(kind: String, action: String) -> String {
        if kind == "automation" || action == "automation_save" { return "Automation" }
        if kind == "mcp_auth" { return "Sign-in" }
        if kind == "resource" { return "Machine" }
        return kind == "approval" ? "Approval" : "Question"
    }

    /// How Needs you answers an item: which card or row it gets.
    enum InboxForm: Equatable { case question, git, mcp, skill, automationSave, bootstrap, automationNotice, signIn, resourceNotice, workflowSave }

    static func inboxForm(kind: String, action: String) -> InboxForm {
        switch kind {
        case "question": return .question
        case "mcp_auth": return .signIn
        case "resource": return .resourceNotice
        case "automation": return action == "automation_save" ? .automationSave : .automationNotice
        default:
            switch action {
            case "mcp_call": return .mcp
            case "skill_save", "skill_import", "skill_delete": return .skill
            case "automation_save": return .automationSave
            case "automation_failed", "automations_paused": return .automationNotice
            case "bootstrap_save": return .bootstrap
            case "workflow_save": return .workflowSave
            default: return .git
            }
        }
    }

    // MARK: Pull requests

    struct PRLook: Equatable { var text: String; var symbol: String; var tone: Tone }
    enum Tone: Equatable { case ok, bad, merged, plain }

    static func prLook(state: String, draft: Bool) -> PRLook {
        if state == "merged" { return PRLook(text: "Merged", symbol: "arrow.triangle.merge", tone: .merged) }
        if state == "closed" { return PRLook(text: "Closed", symbol: "xmark.circle", tone: .bad) }
        if draft { return PRLook(text: "Draft", symbol: "arrow.triangle.pull", tone: .plain) }
        return PRLook(text: "Open", symbol: "arrow.triangle.pull", tone: .ok)
    }

    static func checksShort(_ s: String) -> String {
        ["passing": "passing", "failing": "failing", "pending": "running", "none": "no checks"][s] ?? ""
    }

    /// Open first, then merged, then closed; newest number first within each.
    static func sortPulls<T>(_ list: [T], state: (T) -> String, number: (T) -> Int) -> [T] {
        let ord = ["open": 0, "merged": 1, "closed": 2]
        return list.sorted {
            let a = ord[state($0)] ?? 3, b = ord[state($1)] ?? 3
            return a != b ? a < b : number($0) > number($1)
        }
    }

    // MARK: Machines

    /// The server's low-disk floor: 15% of the disk, at least 5 GiB, at most 100 GiB.
    /// What a machine's storage says it can free: what Tidy now frees (a server from before
    /// `totals.tidy`: what the buttons free in all).
    static func freeText(_ t: JSON) -> String {
        guard t["tidy"].exists else {
            return t["reclaimable"].int64 > 0
                ? "Up to \(Fmt.bytes(t["reclaimable"].int64)) can be freed with the buttons below; everything removed comes back by itself when a chat needs it."
                : "Nothing to free here now."
        }
        let tidy = t["tidy"].int64, all = t["reclaimable"].int64
        let more = all > tidy ? " The buttons below free up to \(Fmt.bytes(all)) in all." : ""
        return (tidy > 0 ? "Tidy now frees about \(Fmt.bytes(tidy)); what chats start from stays." : "Tidy now has nothing to free.") + more
    }

    static let tidyNote = "Removes what this machine no longer needs: copies of finished and deleted chats, projects none of whose chats needs them here (their images too), earlier images, the build cache unused for a day, and the stopped Docker, browser and device disks of done chats and of chats idle for a day. What chats here start from stays: their current images, the shared image cache, package caches under their cap."

    static func lowDisk(free: Int64, total: Int64) -> Bool { total > 0 && free < lowDiskFloor(total) }

    static func lowDiskFloor(_ total: Int64) -> Int64 {
        let gib: Int64 = 1 << 30
        return min(max(Int64(Double(total) * 0.15), 5 * gib), 100 * gib)
    }

    /// "CPU 12% · RAM 40% · disk 70%" (or "disk –"); which part is in trouble (≥ 90%, or low disk).
    static func load(_ r: MachineReading) -> [(text: String, bad: Bool)] {
        func pct(_ v: Double) -> String { "\(Int((v * 100).rounded()))%" }
        return [("CPU " + pct(r.cpu), r.cpu >= 0.9), ("RAM " + pct(r.mem), r.mem >= 0.9),
                r.hasDisk ? ("disk " + pct(r.disk), r.diskLow) : ("disk –", false)]
    }

    struct MachineReading: Equatable {
        var cpu: Double = 0, mem: Double = 0, disk: Double = 0
        var hasDisk = false, diskLow = false
        var memUsed: Int64 = 0, memTotal: Int64 = 0, diskFree: Int64 = 0, diskTotal: Int64 = 0
    }

    /// cpu, memory and the disk Docker keeps images on (else the first), from
    /// GET /machines/{id}/usage; low below 5 GiB free.
    static func reading(_ u: JSON) -> MachineReading {
        var r = MachineReading()
        r.cpu = u["cpu"]["percent"].double / 100
        r.memUsed = u["memory"]["used"].int64; r.memTotal = u["memory"]["total"].int64
        r.mem = r.memTotal > 0 ? Double(r.memUsed) / Double(r.memTotal) : 0
        let disks = u["disks"].array
        if let d = disks.first(where: { $0["roles"].strings.contains("docker") }) ?? disks.first {
            r.hasDisk = true
            r.diskFree = d["free"].int64; r.diskTotal = d["total"].int64
            r.disk = r.diskTotal > 0 ? 1 - Double(r.diskFree) / Double(r.diskTotal) : 0
            r.diskLow = r.diskTotal > 0 && r.diskFree < lowDiskFloor(r.diskTotal)
        }
        return r
    }
}
