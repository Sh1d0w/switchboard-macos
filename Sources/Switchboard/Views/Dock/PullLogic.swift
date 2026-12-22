import Foundation

/// Ready to merge (GIT-016): a request's preview read as the desktop's PullDetail reads it.
enum PullLogic {
    static func short(_ sha: String) -> String { String(sha.prefix(7)) }

    static func runs(_ pv: JSON, _ status: String) -> [JSON] { pv["checks"]["runs"].array.filter { $0["status"].string == status } }

    /// A gate's words on its chip (checks counted, threads counted).
    static func gateText(_ g: JSON, _ pv: JSON) -> String {
        if g["key"].string == "checks" {
            let all = pv["checks"]["runs"].array, failing = runs(pv, "failing"), passed = runs(pv, "passing")
            let why = failing.count == 1 ? " · " + failing[0]["name"].string : failing.count > 1 ? " · \(failing.count) failing" : ""
            return all.isEmpty ? "Checks" : "Checks \(passed.count)/\(all.count)" + why
        }
        if g["key"].string == "threads" {
            let n = pv["unresolved"].int
            return g["ok"].bool ? "Threads resolved" : n == 1 ? "1 open thread" : "\(n) open threads"
        }
        return g["label"].string
    }

    /// What keeps it from merging, as the merge bar says it ("ui-tests failing, 1 open thread").
    static func blockers(_ pv: JSON) -> String {
        var out: [String] = []
        for g in pv["gates"].array where !g["ok"].bool && g["key"].string != "open" {
            switch g["key"].string {
            case "checks":
                let failing = runs(pv, "failing")
                out.append(!failing.isEmpty ? failing.map { $0["name"].string }.joined(separator: ", ") + " failing"
                           : !runs(pv, "pending").isEmpty ? "checks still running" : "no passing checks")
            case "conflict": out.append("conflicts with \(pv["base"].string)")
            case "draft": out.append("still a draft")
            case "advisor":
                let a = pv["agent"]["advisor"].string
                out.append(a == "running" ? "the advisor is still reviewing" : a == "stale" ? "the advisor reviewed an older commit" : "no advisor review yet")
            case "changes": out.append(pv["reviews_note"].string.isEmpty ? "changes requested" : pv["reviews_note"].string)
            case "threads":
                let n = pv["unresolved"].int
                out.append(!pv["threads_note"].string.isEmpty ? pv["threads_note"].string : n == 1 ? "1 open thread" : "\(n) open threads")
            default: out.append(g["detail"].string.isEmpty ? g["label"].string : g["detail"].string)
            }
        }
        return out.joined(separator: ", ")
    }

    enum Mode: Equatable { case merged, closed, moved, merging, blocked, confirm, ready }

    static func mode(_ pv: JSON, seen: String, merging: Bool, confirming: Bool) -> Mode {
        let state = pv["state"].string
        if state == "merged" { return .merged }
        if state != "open" { return .closed }
        if !seen.isEmpty && pv["head_sha"].string != seen { return .moved }
        if merging { return .merging }
        if !pv["mergeable"].bool { return .blocked }
        return confirming ? .confirm : .ready
    }

    static func canMerge(_ pv: JSON, seen: String, merging: Bool) -> Bool {
        pv["state"].string == "open" && pv["mergeable"].bool && !merging && (seen.isEmpty || pv["head_sha"].string == seen)
    }

    /// The merge bar's line.
    static func barText(_ m: Mode, _ pv: JSON, seen: String, number: Int) -> String {
        let head = short(pv["head_sha"].string)
        switch m {
        case .merged: return "Merged. \(head) is on \(pv["base"].string)."
        case .closed: return "Closed without merging."
        case .moved:
            let newest = pv["commits"].array.last
            return "New commit since you opened this: \(short(seen)) → \(head)" + (newest.map { " “" + $0["title"].string + "”" } ?? "")
        case .merging: return "Merging at \(head)…"
        case .confirm: return "Merge #\(number) into \(pv["base"].string) at exactly \(head)?"
        case .ready:
            let n = pv["gates"].array.filter { $0["key"].string != "open" }.count
            return n == 1 ? "The gate is green. Merges exactly \(head); refused if the branch moves."
                : "All \(n) gates green. Merges exactly \(head); refused if the branch moves."
        case .blocked:
            let b = blockers(pv)
            return "Can't merge yet: " + (!b.isEmpty ? b : !pv["blocked"].string.isEmpty ? pv["blocked"].string : "a gate is red") + "."
        }
    }

    /// The bar's second line.
    static func barNote(_ m: Mode, _ pv: JSON) -> String {
        switch m {
        case .moved:
            return pv["checks"]["state"].string == "passing" ? "You merge what you've seen: look at the new commit first."
                : "Waiting for checks on \(short(pv["head_sha"].string)). You merge what you've seen: look at the new commit first."
        case .confirm: return "Pick how it merges. Nothing else merges with it."
        case .blocked: return pv["agent"]["title"].string.isEmpty ? "" : "The agent on it: \(pv["agent"]["title"].string)"
        default: return ""
        }
    }

    /// GitLab merges or squashes; GitHub also rebases.
    static func methods(_ pv: JSON) -> [(key: String, label: String)] {
        let base: [(key: String, label: String)] = [("merge", "Merge commit"), ("squash", "Squash and merge")]
        return pv["kind"].string == "merge_request" ? base : base + [("rebase", "Rebase and merge")]
    }

    static func methodAt(_ method: String, _ sha: String) -> String {
        switch method {
        case "squash": return "Squash and merge at \(sha)"
        case "rebase": return "Rebase and merge at \(sha)"
        default: return "Merge at \(sha)"
        }
    }

    static func advisorWords(_ a: String) -> String {
        ["reviewed": "advisor reviewed", "running": "advisor reviewing", "missing": "no advisor review yet",
         "stale": "advisor reviewed an older commit", "none": "no advisor in this project"][a] ?? ""
    }

    static func ago(_ iso: String, now: Date) -> String {
        let f = ISO8601DateFormatter()
        guard let t = f.date(from: iso) ?? { f.formatOptions.insert(.withFractionalSeconds); return f.date(from: iso) }() else { return "" }
        let s = max(0, now.timeIntervalSince(t))
        if s < 60 { return "just now" }
        if s < 3600 { return "\(Int((s / 60).rounded())) min ago" }
        if s < 86400 { return "\(Int((s / 3600).rounded())) h ago" }
        return t.formatted(date: .numeric, time: .omitted)
    }

    static func duration(_ sec: Int) -> String {
        sec <= 0 ? "" : sec < 60 ? "\(sec)s" : String(format: "%dm %02ds", sec / 60, sec % 60)
    }
}
