import Foundation

// Operator, the server's own assistant (switchboard-core: docs/site/reference/operator.md;
// OPS-001..006): its deep links, its text with no way out of the app, and its transcript's rows.

enum OperatorLinks {
    /// A `switchboard:` deep link, in the exact forms the server keeps.
    struct DeepLink: Equatable, Hashable {
        enum Kind: String { case settings, project, machine, chat, automation, draft }
        var kind: Kind
        var id = ""
        var tab = ""      // settings
        var section = ""  // project
        var text = ""     // draft
        var href = ""

        var icon: String {
            switch kind {
            case .settings: return "gearshape"
            case .project: return "folder"
            case .machine: return "desktopcomputer"
            case .chat: return "bubble.left"
            case .automation: return "calendar.badge.clock"
            case .draft: return "square.and.pencil"
            }
        }
    }

    static let tabs: Set<String> = ["models", "connections", "operator", "web-search", "chat", "notifications", "server",
                                    "machines", "resources", "backups", "usage", "export"]
    static let sections: Set<String> = ["general", "image", "environment", "models", "permissions", "network", "machines",
                                        "automations", "resources", "danger"]

    /// The deep link `href` is, or nil for any other form (shown as plain text).
    static func deepLink(_ href: String) -> DeepLink? {
        let prefix = "switchboard:"
        guard href.hasPrefix(prefix) else { return nil }
        var rest = String(href.dropFirst(prefix.count))
        if rest.hasPrefix("/") || rest.contains("#") || rest.contains("..") { return nil }
        var query = ""
        if let q = rest.firstIndex(of: "?") { query = String(rest[rest.index(after: q)...]); rest = String(rest[..<q]) }
        if rest.contains("%") { return nil }
        let parts = rest.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        func idOK(_ s: String) -> Bool { !s.isEmpty && s.allSatisfy { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" || $0 == "." } && s.allSatisfy(\.isASCII) }
        if !query.isEmpty && parts.first != "draft" { return nil }
        switch parts.first {
        case "settings":
            guard parts.count == 2, tabs.contains(parts[1]) else { return nil }
            return DeepLink(kind: .settings, tab: parts[1], href: href)
        case "project":
            guard parts.count == 3, parts[1].hasPrefix("pj_"), idOK(parts[1]), sections.contains(parts[2]) else { return nil }
            return DeepLink(kind: .project, id: parts[1], section: parts[2], href: href)
        case "machine":
            guard parts.count == 2, idOK(parts[1]) else { return nil }
            return DeepLink(kind: .machine, id: parts[1], href: href)
        case "chat":
            guard parts.count == 2, parts[1].hasPrefix("t"), idOK(parts[1]) else { return nil }
            return DeepLink(kind: .chat, id: parts[1], href: href)
        case "automation":
            guard parts.count == 2, idOK(parts[1]) else { return nil }
            return DeepLink(kind: .automation, id: parts[1], href: href)
        case "draft":
            guard parts.count == 2, parts[1].hasPrefix("t"), idOK(parts[1]) else { return nil }
            var text = ""
            if !query.isEmpty {
                let items = query.split(separator: "&")
                guard items.count == 1, items[0].hasPrefix("text=") else { return nil }
                let v = String(items[0].dropFirst(5)).replacingOccurrences(of: "+", with: " ")
                guard let t = v.removingPercentEncoding else { return nil }
                text = t
            }
            return DeepLink(kind: .draft, id: parts[1], text: text, href: href)
        default:
            return nil
        }
    }

    /// Operator's markdown with no way out of the app: a link to anything but a deep link is its
    /// label then its address in parentheses, as text; an image is its alt text; a deep link's
    /// label stays (bold) and the link becomes a button under the message.
    static func prepare(_ text: String) -> (String, [DeepLink]) {
        var links: [DeepLink] = []
        func add(_ d: DeepLink) { if !links.contains(d) { links.append(d) } }
        let ns = text as NSString
        let re = try! NSRegularExpression(pattern: #"(!?)\[([^\]\n]*)\]\(\s*<?([^)\s>]*)>?(?:\s+"[^"]*")?\s*\)|<((?:https?|mailto|switchboard):[^>\s]*)>"#)
        var out = ""
        var last = 0
        for m in re.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            out += ns.substring(with: NSRange(location: last, length: m.range.location - last))
            last = m.range.location + m.range.length
            if m.range(at: 4).location != NSNotFound {  // <autolink>
                let href = ns.substring(with: m.range(at: 4))
                if let d = deepLink(href) { add(d); out += "`\(href)`" } else { out += Self.plain(href) }
                continue
            }
            let image = ns.substring(with: m.range(at: 1)) == "!"
            let label = ns.substring(with: m.range(at: 2))
            let href = ns.substring(with: m.range(at: 3))
            if image { out += label; continue }
            if let d = deepLink(href) {
                add(d)
                out += label.isEmpty ? "" : "**\(label)**"
            } else {
                out += label.isEmpty ? Self.plain(href) : "\(label) (\(Self.plain(href)))"
            }
        }
        out += ns.substring(from: last)
        // bare deep links in the text: buttons too
        let bare = try! NSRegularExpression(pattern: #"switchboard:[A-Za-z0-9_./?=&%+\-]+"#)
        let ns2 = out as NSString
        for m in bare.matches(in: out, range: NSRange(location: 0, length: ns2.length)) {
            var href = ns2.substring(with: m.range)
            while let c = href.last, ".,;".contains(c) { href.removeLast() }
            if let d = deepLink(href) { add(d) }
        }
        // (an address left in the text isn't made a link by the parser: a word joiner after its colon)
        out = out.replacingOccurrences(of: "://", with: ":\u{2060}//")
        return (out, links)
    }

    /// An address as text the markdown parser won't make a link of.
    private static func plain(_ href: String) -> String {
        href.replacingOccurrences(of: "://", with: ":\u{2060}//")
    }
}

// MARK: - The transcript

/// One row of an Operator conversation.
struct OpRow: Identifiable, Equatable {
    enum Kind: Equatable { case user, assistant, reasoning, steps, note, error, proposal, health, post }
    var id: String
    var kind: Kind
    var text = ""
    var streaming = false
    var steps: [Step] = []
    var meta: JSON = .null
    var ts: Int64 = 0

    struct Step: Equatable { var id: String; var title: String; var status: String }
}

enum OperatorTranscript {
    /// The contract's event types alone, each with its own fields: nothing of a chat's rows (a
    /// file, a pull request, an approval) can be made by Operator's stream.
    static let rowTypes: Set<String> = ["user_message", "run_started", "assistant_delta", "assistant_text", "reasoning_delta",
                                        "reasoning", "tool_progress", "tool_call", "run_finished", "error",
                                        "op_proposal", "op_health", "op_feed_post"]

    /// The rows of stored events, then the live ones (deltas, steps under way) on top.
    static func build(_ events: [StreamEvent], live: [StreamEvent] = [], running: Bool = false) -> [OpRow] {
        var rows: [OpRow] = []
        var proposals: [String: Int] = [:]
        var texts: Set<String> = []
        var thoughts: Set<String> = []  // reasoning stored: its live deltas are in it already
        func lastSteps() -> Int? {
            guard let i = rows.indices.last, rows[i].kind == .steps else { return nil }
            return i
        }
        func step(_ p: JSON, done: Bool) {
            let s = OpRow.Step(id: p["id"].string, title: Self.clean(p["title"].string),
                               status: done ? (p["status"].string == "failed" ? "failed" : "completed") : "running")
            if let i = lastSteps() {
                if let j = rows[i].steps.firstIndex(where: { $0.id == s.id && !s.id.isEmpty }) { rows[i].steps[j] = s }
                else { rows[i].steps.append(s) }
            } else {
                rows.append(OpRow(id: "steps-\(s.id)-\(rows.count)", kind: .steps, steps: [s]))
            }
        }
        for e in events + live where rowTypes.contains(e.type) {
            let p = e.payload
            switch e.type {
            case "user_message":
                rows.append(OpRow(id: "u\(e.id)-\(rows.count)", kind: .user, text: p["text"].string, ts: e.ts))
            case "assistant_delta":
                let mid = p["message_id"].string
                if texts.contains(mid) { break }
                if let i = rows.lastIndex(where: { $0.kind == .assistant && $0.id == "a" + mid }) {
                    rows[i].text += p["text"].string
                } else {
                    rows.append(OpRow(id: "a" + mid, kind: .assistant, text: p["text"].string, streaming: true, ts: e.ts))
                }
            case "assistant_text":
                let mid = p["message_id"].string
                texts.insert(mid)
                if let i = rows.lastIndex(where: { $0.kind == .assistant && $0.id == "a" + mid }) {
                    rows[i].text = p["text"].string; rows[i].streaming = false
                } else {
                    rows.append(OpRow(id: "a" + (mid.isEmpty ? "\(e.id)" : mid), kind: .assistant, text: p["text"].string, ts: e.ts))
                }
            case "reasoning_delta":
                let mid = p["message_id"].string
                if thoughts.contains(mid) { break }
                if let i = rows.lastIndex(where: { $0.kind == .reasoning && $0.id == "r" + mid }) { rows[i].text += p["text"].string }
                else { rows.append(OpRow(id: "r" + mid, kind: .reasoning, text: p["text"].string, streaming: true)) }
            case "reasoning":
                let mid = p["message_id"].string
                if !mid.isEmpty { thoughts.insert(mid) }
                if let i = rows.lastIndex(where: { $0.kind == .reasoning && $0.id == "r" + mid }) { rows[i].text = p["text"].string; rows[i].streaming = false }
                else {
                    // the server stores a step's reasoning at the step's end, after its text: it goes
                    // above that text, where its thinking showed, not as a row under the answer
                    let r = OpRow(id: "r" + (mid.isEmpty ? "\(e.id)" : mid), kind: .reasoning, text: p["text"].string)
                    if !mid.isEmpty, let i = rows.lastIndex(where: { $0.kind == .assistant && $0.id == "a" + mid }) { rows.insert(r, at: i) }
                    else { rows.append(r) }
                }
            case "tool_progress": step(p, done: false)
            case "tool_call": step(p, done: true)
            case "run_finished":
                let note: String
                switch p["reason"].string {
                case "stopped": note = "Stopped."
                case "cap": note = "Operator reached today's token cap."
                case "error": note = "Operator's turn ended with an error."
                case "restart": note = "The server restarted during this turn."
                default: note = ""
                }
                let extra = p["note"].string
                if !note.isEmpty || !extra.isEmpty {
                    rows.append(OpRow(id: "f\(e.id)-\(rows.count)", kind: .note, text: [note, extra].filter { !$0.isEmpty }.joined(separator: " ")))
                }
            case "error":
                rows.append(OpRow(id: "e\(e.id)-\(rows.count)", kind: .error, text: p["message"].string))
            case "op_proposal":
                let pid = p["id"].string
                if let i = proposals[pid] { rows[i].meta = p }
                else { proposals[pid] = rows.count; rows.append(OpRow(id: "p" + pid, kind: .proposal, meta: p)) }
            case "op_health":
                rows.append(OpRow(id: "h\(e.id)-\(rows.count)", kind: .health, meta: p))
            case "op_feed_post":
                rows.append(OpRow(id: "post" + p["item_id"].string, kind: .post, text: p["title"].string, meta: p))
            default: break
            }
        }
        // a step still under way once the turn is over: it ended with it
        if !running {
            for i in rows.indices where rows[i].kind == .steps {
                for j in rows[i].steps.indices where rows[i].steps[j].status == "running" { rows[i].steps[j].status = "completed" }
            }
            for i in rows.indices where rows[i].streaming { rows[i].streaming = false }
        }
        return rows
    }

    /// A server-written line, as one line of plain text.
    static func clean(_ s: String) -> String { ScreenAction.clean(s, 300) }

    /// A proposal's state in words.
    static func stateWord(_ s: String) -> String {
        ["applied": "Applied", "denied": "Denied", "stale": "Not applied: something changed since", "expired": "Expired",
         "cancelled": "Cancelled", "failed": "Failed"][s] ?? s
    }

    /// The change kinds Operator may propose, in words (one this app doesn't know: its own name).
    static func kindName(_ k: String) -> String {
        let names = [
            "set_model_label": "A model's display name", "set_model_prices": "A model's prices",
            "set_model_context": "A model's context size", "set_project_models": "A project's models",
            "set_project_effort": "A project's default effort", "set_project_advisor": "A project's advisor model",
            "set_project_resources": "A project's Docker, Android devices and browser",
            "set_project_machines": "Which machines a project's agents run on",
            "tighten_project_permissions": "Tighter project permissions", "set_machine_limits": "A machine's limits",
            "disable_automation": "Turning an automation off", "set_advisor_model": "The default advisor model",
            "stop_chat": "Stopping an agent", "restart_chat": "Restarting an agent", "retry_start": "Retrying an agent's start",
            "send_message": "Sending a message to an agent",
        ]
        if let n = names[k] { return n }
        var w = k.hasPrefix("set_") ? String(k.dropFirst(4)) : k
        w = w.replacingOccurrences(of: "_", with: " ")
        return Res.cap(w)
    }

    /// A health area's name.
    static func areaName(_ a: String) -> String {
        ["server": "Server", "machines": "Machines", "models": "Models", "agents": "Agents", "automations": "Automations",
         "backups": "Backups"][a] ?? Res.cap(a)
    }

    /// When a feed post is due, as the Dashboard says a day: "today 17:00", "tomorrow 09:00", "3 Jan 09:00".
    static func due(_ ms: Int64, now: Date = Date()) -> String {
        guard ms > 0 else { return "" }
        let at = Date(timeIntervalSince1970: Double(ms) / 1000)
        let cal = Calendar.current
        let days = cal.dateComponents([.day], from: cal.startOfDay(for: now), to: cal.startOfDay(for: at)).day ?? 0
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        let d = DateFormatter()
        d.dateFormat = "d MMM"
        let name = days == 0 ? "today" : days == 1 ? "tomorrow" : d.string(from: at)
        return "\(name) \(f.string(from: at))"
    }

    static let suggestions = ["Run a health check", "What did agents cost this week?", "Anything waiting on me?", "Which models are slow?"]
}
