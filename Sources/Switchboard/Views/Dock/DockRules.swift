import Foundation

extension Notification.Name {
    /// A stream event the dock's panels care about (memory_write, skill_saved, skill_deleted,
    /// review_changed, review_reply, user_message with review). `object` is the StreamEvent
    /// boxed in `DockEventBox`.
    static let dockEvent = Notification.Name("sb.dockEvent")
}

final class DockEventBox: @unchecked Sendable {
    let event: StreamEvent
    init(_ e: StreamEvent) { event = e }
}

/// The dock's pure rules, kept apart from the views so they can be tested.
enum DockRules {
    // MARK: Paths

    /// One path segment, percent-encoded strictly (unreserved characters only).
    static func segment(_ s: String) -> String {
let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
        return s.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
    }

    /// A slash-separated path, each segment encoded on its own.
    static func path(_ p: String) -> String {
        p.split(separator: "/", omittingEmptySubsequences: false).map { segment(String($0)) }.joined(separator: "/")
    }

    // MARK: Memory

    /// RULES.md, MEMORY.md, notes and other files, work/ (newest first), archive/.
    static func memoryRank(_ p: String) -> Int {
        if p == "RULES.md" { return 0 }
        if p == "MEMORY.md" { return 1 }
        if p.hasPrefix("work/") { return 3 }
        if p.hasPrefix("archive/") { return 4 }
        return 2
    }

    static func memoryOrder(_ list: [String]) -> [String] {
        list.sorted { a, b in
            let ra = memoryRank(a), rb = memoryRank(b)
            if ra != rb { return ra < rb }
            return ra == 3 ? a > b : a < b
        }
    }

    static func memoryIcon(_ p: String) -> String {
        ["checkmark.shield", "book", "doc.text", "clock.arrow.circlepath", "archivebox"][memoryRank(p)]
    }

    /// RULES.md and MEMORY.md are memory's own: edited, never deleted.
    static func memoryKept(_ p: String) -> Bool { p == "RULES.md" || p == "MEMORY.md" }

    /// A new note's name: letters, digits, `.`, `_`, `/`, `-`, ending in `.md`, no `..`.
    static func validNoteName(_ p: String) -> Bool {
        guard p.hasSuffix(".md"), p.count > 3, !p.contains("..") else { return false }
        return p.unicodeScalars.allSatisfy { c in
            ("a"..."z").contains(c) || ("A"..."Z").contains(c) || ("0"..."9").contains(c) || "._/-".unicodeScalars.contains(c)
        }
    }

    // MARK: Skills

    /// 1 to 40 lower-case letters, digits and dashes.
    static func validSkillName(_ s: String) -> Bool {
        !s.isEmpty && s.count <= 40 && s.unicodeScalars.allSatisfy { ("a"..."z").contains($0) || ("0"..."9").contains($0) || $0 == "-" }
    }

    /// `github.com/owner/repo/dir@<sha>` → ("owner/repo/dir @ 1234567", the folder's URL at that commit).
    static func skillOrigin(_ origin: String) -> (label: String, url: URL?)? {
        guard !origin.isEmpty else { return nil }
        let parts = origin.split(separator: "@", maxSplits: 1).map(String.init)
        let loc = parts[0]
        let sha = parts.count > 1 ? parts[1] : ""
        var segs = loc.split(separator: "/").map(String.init)
        if segs.first == "github.com" { segs.removeFirst() }
        let label = segs.joined(separator: "/") + (sha.isEmpty ? "" : " @ " + String(sha.prefix(7)))
        var url: URL? = nil
        if segs.count >= 2 {
            let dir = segs.dropFirst(2).joined(separator: "/")
            url = URL(string: "https://github.com/\(segs[0])/\(segs[1])" + (sha.isEmpty ? "" : "/tree/\(sha)" + (dir.isEmpty ? "" : "/\(dir)")))
        }
        return (label, url)
    }

    static func byteSize(_ n: Int) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(n), countStyle: .file)
    }

    // MARK: Pull requests

    /// Worst first: conflict, changes requested, checks failing, running, passing, none.
    static func prSeverity(_ p: JSON) -> Int {
        if p["conflict"].bool { return 0 }
        if p["changes_requested"].bool { return 1 }
        switch p["checks"].string {
        case "failing": return 2
        case "pending": return 3
        case "passing": return 4
        default: return 5
        }
    }

    static func prTrouble(_ p: JSON) -> Bool { prSeverity(p) <= 2 }

    /// "N open · N merged · N closed".
    static func prSummary(_ list: [JSON]) -> String {
        let open = list.filter { $0["state"].string == "open" }.count
        let merged = list.filter { $0["state"].string == "merged" }.count
        let closed = list.filter { $0["state"].string == "closed" }.count
        return "\(open) open · \(merged) merged · \(closed) closed"
    }

    /// "checked just now" / "checked N min ago" / "checked N h ago" / "checked <date>" / "not checked yet".
    static func checkedLabel(_ ms: Int64, now: Int64 = Int64(Date().timeIntervalSince1970 * 1000)) -> String {
        if ms <= 0 { return "not checked yet" }
        let s = max(0, (now - ms) / 1000)
        if s < 50 { return "checked just now" }
        if s < 3600 { return "checked \(max(1, Int((Double(s) / 60).rounded()))) min ago" }
        if s < 86400 { return "checked \(Int((Double(s) / 3600).rounded())) h ago" }
        return "checked " + Date(timeIntervalSince1970: Double(ms) / 1000).formatted(date: .abbreviated, time: .omitted)
    }

    /// The ids of a chat's tree: it and every chat under it.
    static func tree(_ root: String, parents: [String: String]) -> Set<String> {
        var out: Set<String> = [root]
        var changed = true
        while changed {
            changed = false
            for (id, parent) in parents where !out.contains(id) && out.contains(parent) {
                out.insert(id); changed = true
            }
        }
        return out
    }

    // MARK: Review

    /// "lines 3–5" / "line 3".
    static func lineLabel(_ start: Int, _ end: Int) -> String {
        end > start ? "lines \(start)–\(end)" : "line \(start)"
    }

    static func stateWord(_ state: String) -> String {
        switch state {
        case "draft": return "Draft"
        case "open": return "Open"
        case "replied": return "Replied"
        case "resolved": return "Resolved"
        default: return state
        }
    }

    /// "just now" / "N min ago" / "N h ago" / the date.
    static func ago(_ ms: Int64, now: Int64 = Int64(Date().timeIntervalSince1970 * 1000)) -> String {
        let s = max(0, (now - ms) / 1000)
        if s < 50 { return "just now" }
        if s < 3600 { return "\(max(1, Int((Double(s) / 60).rounded()))) min ago" }
        if s < 86400 { return "\(Int((Double(s) / 3600).rounded())) h ago" }
        return Date(timeIntervalSince1970: Double(ms) / 1000).formatted(date: .abbreviated, time: .omitted)
    }
}
