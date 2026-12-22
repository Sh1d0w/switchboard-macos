import Foundation

/// Words for what an agent is doing (client contract §4, "Stage" and "Subject").
enum Steps {
    static let concreteKinds: Set<String> = ["read", "edit", "delete", "move", "search", "execute", "fetch"]

    /// The Switchboard tool's name when the title names one ("switchboard_spawn_agent" → "spawn_agent").
    static func switchboardTool(title: String, kind: String) -> String? {
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !concreteKinds.contains(kind), t.hasPrefix("switchboard_") else { return nil }
        let rest = t.dropFirst("switchboard_".count)
        let name = rest.prefix { $0.isLowercase || $0 == "_" }
        return String(name)
    }

    static func stage(kind: String, title: String, input: JSON, mcpNames: [String: String]) -> String {
        if let tool = switchboardTool(title: title, kind: kind) {
            switch tool {
            case "spawn_agent": return "Starting an agent"
            case "wait_for_messages": return "Waiting for agents"
            case "send_message": return "Messaging an agent"
            case "read_mail": return "Reading a message"
            case "team_status": return "Checking on agents"
            case "drop_pending": return "Dropping a pending agent"
            case "report": return "Reporting back"
            case "ask_user": return "Asking you"
            case "attach": return "Attaching a file"
            case "web_search": return "Searching the web"
            case "mcp_tools": return "Checking connected tools"
            case "mcp_call":
                let slug = inputField(input, "server")
                if let name = mcpNames[slug], !name.isEmpty { return "Using \(name)" }
                return "Using a connected tool"
            case "push_branch": return "Pushing the branch"
            case "open_pull_request": return "Opening a pull request"
            case "artifact_delete": return "Deleting artifacts"
            case "artifact_search", "artifact_list", "artifact_read": return "Looking through artifacts"
            default:
                if tool.hasPrefix("memory_") { return "Using project memory" }
                if tool.hasPrefix("artifact_") { return "Writing an artifact" }
                return "Working"
            }
        }
        if !concreteKinds.contains(kind), title.lowercased().contains("todo") { return "Updating the plan" }
        switch kind {
        case "read": return "Reading"
        case "edit": return "Editing"
        case "delete": return "Deleting"
        case "move": return "Moving files"
        case "search": return "Searching the code"
        case "execute": return "Running"
        case "fetch": return "Browsing the web"
        case "think": return "Thinking"
        default: return "Working"
        }
    }

    static let bareTools: Set<String> = ["bash", "read", "write", "edit", "multiedit", "patch", "grep", "glob", "list", "ls",
                                         "webfetch", "fetch", "websearch", "task", "todowrite", "todoread"]

    static func subject(kind: String, title: String, input: JSON) -> String {
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty || bareTools.contains(t.lowercased()) { return "" }
        if let tool = switchboardTool(title: title, kind: kind) {
            if tool == "web_search" {
                let q = inputField(input, "query"), site = inputField(input, "site")
                return cut(site.isEmpty ? q : "\(q) · \(site)")
            }
            if tool == "mcp_call" { return cut(inputField(input, "tool")) }
            return ""
        }
        if !concreteKinds.contains(kind), t.lowercased().contains("todo") { return "" }
        if ["read", "edit", "delete"].contains(kind), !t.contains(" ") {
            return cut(String(t.split(separator: "/").last ?? Substring(t)))
        }
        let first = t.split(separator: "\n", omittingEmptySubsequences: false).first.map(String.init) ?? t
        return cut(first.split(whereSeparator: { $0 == " " || $0 == "\t" }).joined(separator: " "))
    }

    static func cut(_ s: String, _ n: Int = 90) -> String { s.count > n ? String(s.prefix(n)) + "…" : s }

    /// A field of a tool's input: the JSON's, or found in the text when the JSON was clipped.
    static func inputField(_ input: JSON, _ key: String) -> String {
        if case .object = input { return input[key].string }
        let s = input.string
        if let j = try? JSON(data: Data(s.utf8)), case .object = j { return j[key].string }
        // clipped JSON: "key": "value"
        if let r = s.range(of: "\"\(key)\"") {
            var rest = s[r.upperBound...].drop { $0 == " " || $0 == ":" }
            if rest.first == "\"" {
                rest = rest.dropFirst()
                var out = "", esc = false
                for c in rest {
                    if esc { out.append(c); esc = false; continue }
                    if c == "\\" { esc = true; continue }
                    if c == "\"" { break }
                    out.append(c)
                }
                return out
            }
        }
        return ""
    }

    /// The category a step counts under.
    static func category(kind: String, title: String) -> String {
        if switchboardTool(title: title, kind: kind) == "mcp_call" { return "other" }
        switch kind {
        case "read", "search", "execute", "fetch", "edit": return kind
        case "delete", "move": return "edit"
        default: return "other"
        }
    }

    static let stageWords: [String] = [
        "Starting an agent", "Waiting for agents", "Messaging an agent", "Reading a message", "Checking on agents",
        "Dropping a pending agent", "Reporting back",
        "Asking you", "Attaching a file", "Searching the web", "Checking connected tools", "Using a connected tool",
        "Pushing the branch", "Opening a pull request", "Using project memory", "Deleting artifacts",
        "Looking through artifacts", "Writing an artifact", "Updating the plan", "Reading", "Editing", "Deleting",
        "Moving files", "Searching the code", "Running", "Browsing the web", "Thinking", "Working",
        "Hearing back from an agent", "Messaging between agents",
    ]

    /// Switchboard tools whose call may make a row of its own (a card, approval or line):
    /// such a call decides nothing about the narration before it.
    static let quietTools: Set<String> = [
        "wait_for", "wait_for_messages", "send_message", "read_mail", "team_status", "list_agents", "web_search", "mcp_tools",
        "memory_read", "memory_search", "memory_list", "artifact_list", "artifact_read", "artifact_search",
        "project_bootstrap", "project_pull_requests", "list_pull_requests", "read_issue", "automation_list", "skill",
        "drop_pending",
    ]

    static func mayMakeRow(title: String, kind: String) -> Bool {
        guard let tool = switchboardTool(title: title, kind: kind) else { return false }
        return !quietTools.contains(tool)
    }

    // MARK: - Narration (client contract §4, "Narration")

    nonisolated(unsafe) private static let structure = try! NSRegularExpression(
        pattern: #"(?:^|\n)[ \t]*(?:[-*+][ \t]|\d{1,3}[.)][ \t]|#{1,6}(?:[ \t\n]|$)|>|\||```|~~~)|:?-{3,}:?[ \t]*\||\|[ \t]*:?-{3,}"#)

    static func isNarration(_ text: String) -> Bool {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty || t.utf16.count > 280 || t.hasSuffix("?") { return false }
        let ns = t as NSString
        return structure.firstMatch(in: t, range: NSRange(location: 0, length: ns.length)) == nil
    }

    static func caption(_ text: String) -> String {
        var s = text.replacingOccurrences(of: "`", with: "").replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "__", with: "")
        s = s.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        return s.count > 300 ? String(s.prefix(300)) + "…" : s
    }

    // MARK: - Time words

    static func elapsed(_ ms: Int64) -> String {
        let s = max(0, ms / 1000)
        return s < 60 ? "\(s)s" : "\(s / 60)m \(s % 60)s"
    }

    /// "N.N s" under 10 s (at least 0.1 s), whole seconds under a minute, else "M min S s".
    static func readyTime(_ ms: Int64) -> String {
        if ms < 10_000 { return String(format: "%.1f s", locale: Locale(identifier: "en_US_POSIX"), max(0.1, Double(ms) / 1000)) }
        let s = ms / 1000
        if s < 60 { return "\(s) s" }
        return s % 60 == 0 ? "\(s / 60) min" : "\(s / 60) min \(s % 60) s"
    }

    static func timeSpan(_ ms: Int64) -> String {
        let min = Int((Double(ms) / 60000).rounded())
        if min < 1 { return "under a minute" }
        if min < 60 { return "\(min)m" }
        return min % 60 == 0 ? "\(min / 60)h" : "\(min / 60)h \(min % 60)m"
    }

    /// k(n) for the context gauge: 1.2M, 54k, 999.
    static func k(_ n: Int) -> String {
        if n >= 9_950_000 { return "\(Int((Double(n) / 1e6).rounded()))M" }
        if n >= 999_500 { return String(format: "%.1fM", locale: Locale(identifier: "en_US_POSIX"), Double(n) / 1e6) }
        if n >= 1000 { return "\(Int((Double(n) / 1000).rounded()))k" }
        return "\(n)"
    }

    /// Token counts on the context panel's rows: 999, 54.2k, 150k, 1.2M, 12M.
    static func tokens(_ n: Int) -> String {
        if n >= 9_950_000 { return "\(Int((Double(n) / 1e6).rounded()))M" }
        if n >= 999_500 { return String(format: "%.1fM", locale: Locale(identifier: "en_US_POSIX"), Double(n) / 1e6) }
        if n >= 99_950 { return "\(Int((Double(n) / 1000).rounded()))k" }
        if n >= 1000 { return String(format: "%.1fk", locale: Locale(identifier: "en_US_POSIX"), Double(n) / 1000) }
        return "\(n)"
    }

    static func ago(_ ms: Int64, now: Int64 = Int64(Date().timeIntervalSince1970 * 1000)) -> String {
        let m = max(0, (now - ms) / 60000)
        if m < 1 { return "" }
        if m < 60 { return "\(m)m" }
        if m < 60 * 24 { return "\(m / 60)h" }
        return "\(m / 1440)d"
    }

    static func effortName(_ level: String) -> String { level == "xhigh" ? "extra high" : level }
}
