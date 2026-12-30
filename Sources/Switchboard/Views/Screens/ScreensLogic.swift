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

    // MARK: Board

    /// The state a chat counts as: the sidebar's, with starting counted as working.
    static func boardState(_ s: AgentState) -> AgentState { s == .starting ? .working : s }

    /// Every token of a usage row, cache reads and writes too (an older server sends no total).
    static func usageTokens(_ u: JSON) -> Int {
        if let n = u["tokens"].intOrNil { return n }
        return u["input"].int + u["cache_write"].int + u["cached"].int + u["output"].int
    }

    // MARK: Needs you items

    /// A Needs you item's symbol and the word on its button (Ui.inboxLook).
    static func inboxLook(kind: String) -> (symbol: String, action: String) {
        switch kind {
        case "question": return ("questionmark.circle", "Answer")
        case "mcp_auth": return ("person.badge.key", "Sign in")
        case "automation": return ("calendar.badge.clock", "Open")
        case "resource": return ("exclamationmark.triangle", "Open")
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
                     "skill_import": "a skill", "skill_delete": "deleting a skill"]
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
    enum InboxForm: Equatable { case question, git, mcp, skill, automationSave, bootstrap, automationNotice, signIn, resourceNotice }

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
