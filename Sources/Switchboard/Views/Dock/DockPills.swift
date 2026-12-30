import Foundation

/// What each pill of the chat dock shows (client contract, "The chat dock"): pure, for the row
/// and the tests.
enum DockPills {
    enum Tint: Equatable { case none, green, yellow, red, purple }
    struct Glyph: Equatable { var symbol: String; var tint: Tint }

    // MARK: Pull requests

    struct PullsLook: Equatable {
        var symbol = "arrow.triangle.pull"
        var tint = Tint.none
        var word = ""  // "Draft", "Merged", "Pull requests", "No PR", "open", …
        var number = ""  // "#42", "2", …: drawn strong
        var numberFirst = false
        var glyph: Glyph? = nil
        var dimmed = false
        var tip = ""
        /// Review comments not sent yet.
        var drafts = 0

        func with(drafts n: Int) -> PullsLook {
            guard n > 0 else { return self }
            var l = self
            l.drafts = n; l.dimmed = false
            l.tip += n == 1 ? "\n1 comment not sent" : "\n\(n) comments not sent"
            return l
        }
    }

    static func glyph(_ p: PullRequest) -> Glyph? {
        if p.conflict { return Glyph(symbol: "exclamationmark.triangle.fill", tint: .red) }
        if p.changesRequested { return Glyph(symbol: "text.bubble", tint: .yellow) }
        switch p.checks {
        case "failing": return Glyph(symbol: "xmark.circle", tint: .red)
        case "pending": return Glyph(symbol: "circle.dotted", tint: .yellow)
        case "passing": return Glyph(symbol: "checkmark.circle", tint: .green)
        default: return nil
        }
    }

    static func severity(_ p: PullRequest) -> Int {
        if p.conflict { return 0 }
        if p.changesRequested { return 1 }
        switch p.checks { case "failing": return 2; case "pending": return 3; case "passing": return 4; default: return 5 }
    }

    static func trouble(_ p: PullRequest) -> Bool { severity(p) <= 2 }

    static func line(_ p: PullRequest) -> String {
        var parts = ["\(p.repo) #\(p.number)"]
        if p.state == "open" {
            if p.draft { parts.append("Draft") }
            switch p.checks {
            case "failing": parts.append("Checks failing")
            case "pending": parts.append("Checks running")
            case "passing": parts.append("Checks passing")
            default: break
            }
            if p.changesRequested { parts.append("Changes requested") }
            if p.conflict { parts.append("Conflicts") }
        } else {
            parts.append(p.state == "merged" ? "Merged" : "Closed")
        }
        return parts.joined(separator: " · ")
    }

    static func pulls(tree: [PullRequest], others: [PullRequest], lean: Bool) -> PullsLook {
        var l = PullsLook()
        let open = tree.filter { $0.state == "open" }.sorted { severity($0) < severity($1) }
        let merged = tree.filter { $0.state == "merged" }, closed = tree.filter { $0.state == "closed" }
        let elsewhereOpen = others.filter { $0.state == "open" }
        let worst = open.min { severity($0) < severity($1) }
        var tip = [lean ? "Pull requests from this chat's agents" : "Pull requests from this chat"]
        if lean {
            l.word = "Pull requests"
            if !open.isEmpty {
                l.number = "\(open.count)"
                if open.contains(where: trouble) { l.glyph = Glyph(symbol: "exclamationmark.triangle.fill", tint: .red) }
                tip += open.map(line)
                if !elsewhereOpen.isEmpty { tip.append("\(elsewhereOpen.count) open elsewhere in the project") }
            } else {
                l.dimmed = true
                tip = [elsewhereOpen.isEmpty ? "None open. Agents open a draft when their work is ready."
                    : "None open from this chat's agents. \(elsewhereOpen.count) open elsewhere in the project."]
            }
        } else if open.count == 1, let p = open.first {
            l.tint = p.draft ? .none : .green
            l.word = p.draft ? "Draft" : ""
            l.number = "#\(p.number)"
            l.glyph = glyph(p)
            tip += open.map(line)
        } else if open.count > 1 {
            l.tint = .green
            l.number = "\(open.count)"; l.numberFirst = true; l.word = "open"
            l.glyph = worst.flatMap(glyph)
            tip += open.map(line)
        } else if !merged.isEmpty {
            l.symbol = "arrow.triangle.merge"; l.tint = .purple
            if merged.count == 1 { l.word = "Merged"; l.number = "#\(merged[0].number)" } else { l.number = "\(merged.count)"; l.numberFirst = true; l.word = "merged" }
            tip += merged.map(line)
        } else if !closed.isEmpty {
            l.symbol = "xmark.circle"; l.dimmed = true
            if closed.count == 1 { l.word = "Closed"; l.number = "#\(closed[0].number)" } else { l.number = "\(closed.count)"; l.numberFirst = true; l.word = "closed" }
            tip += closed.map(line)
        } else {
            l.word = "No PR"; l.dimmed = true
            tip = [elsewhereOpen.isEmpty ? "No pull request yet. Agents open a draft when their work is ready."
                : "None from this chat. \(elsewhereOpen.count) open elsewhere in the project."]
        }
        if !lean && !open.isEmpty && !elsewhereOpen.isEmpty { tip.append("\(elsewhereOpen.count) open elsewhere in the project") }
        // trouble elsewhere, when the tree's own requests have none
        let troubled = elsewhereOpen.filter(trouble).sorted { severity($0) < severity($1) }
        if !troubled.isEmpty && !open.contains(where: trouble) {
            if l.glyph == nil || !(l.glyph.map { $0.tint == .red || $0.tint == .yellow } ?? false) {
                l.glyph = lean ? Glyph(symbol: "exclamationmark.triangle.fill", tint: .red) : glyph(troubled[0])
            }
            l.dimmed = false
            tip.append("Needs attention elsewhere in the project:")
            tip += troubled.prefix(3).map(line)
            if troubled.count > 3 { tip.append("and \(troubled.count - 3) more") }
        }
        tip.append("(⇧⌘P)")
        l.tip = tip.joined(separator: "\n")
        return l
    }

    // MARK: Tools

    struct ToolsLook: Equatable {
        var count = 0
        var offline = false  // the project has no network
        var alert: Tint = .none
        var tip = ""
        var dimmed: Bool { offline || count == 0 }
        var symbol: String { offline ? "powerplug" : "powerplug.fill" }
    }

    /// A server's state as Settings says it.
    static func state(_ s: JSON) -> (word: String, tint: Tint) {
        switch s["status"].string {
        case "connected": return ("Connected", .green)
        case "needs_auth": return (s["auth"].string == "header" ? "Key refused" : "Sign in again", .yellow)
        case "error": return ("Can't be reached", .red)
        default: return (s["auth"].string == "oauth" ? "Not signed in" : "Not checked", .none)
        }
    }

    static func tools(servers: [JSON], network: String) -> ToolsLook {
        let on = servers.filter { $0["enabled"].bool }
        var l = ToolsLook(count: on.count, offline: network == "none")
        if l.offline { l.tip = "Connected tools are off: this project has no network access."; return l }
        if on.contains(where: { $0["status"].string == "error" }) { l.alert = .red }
        else if on.contains(where: { $0["status"].string != "connected" }) { l.alert = .yellow }
        if on.isEmpty { l.tip = "Connected tools: none on for this project." }
        else if l.alert != .none {
            l.tip = (["Connected tools:"] + on.filter { $0["status"].string != "connected" }.map { "\($0["name"].string): \(state($0).word)" })
                .joined(separator: "\n")
        } else {
            l.tip = "Connected tools: " + on.map { $0["name"].string }.joined(separator: ", ")
        }
        return l
    }
}
