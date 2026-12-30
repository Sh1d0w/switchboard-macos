import Foundation

/// Ready to merge (GIT-016): a request's preview read as the desktop's PullDetail reads it.
enum PullLogic {
    static func short(_ sha: String) -> String { String(sha.prefix(7)) }

    static func runs(_ pv: JSON, _ status: String) -> [JSON] { pv["checks"]["runs"].array.filter { $0["status"].string == status } }

    /// The gates with a chip (the advisor holds nothing any more: only where it does, or reviews).
    static func shownGates(_ pv: JSON) -> [JSON] {
        pv["gates"].array.filter { g in
            g["key"].string != "open" && !(g["key"].string == "advisor" && g["ok"].bool && pv["agent"]["advisor"].string == "none")
        }
    }
    /// No checks ran, which holds nothing.
    static func noChecks(_ g: JSON, _ pv: JSON) -> Bool { g["key"].string == "checks" && g["ok"].bool && pv["checks"]["state"].string == "none" }
    static func checksPending(_ g: JSON, _ pv: JSON) -> Bool {
        g["key"].string == "checks" && !g["ok"].bool && pv["checks"]["state"].string == "pending" && runs(pv, "failing").isEmpty
    }
    /// A gate chip's look as a stage's state; "" a plain passed or failed gate.
    static func gateState(_ g: JSON, _ pv: JSON) -> String {
        if !g["state"].string.isEmpty { return g["state"].string }
        return noChecks(g, pv) ? "missing" : checksPending(g, pv) ? "running" : ""
    }

    static func checksBlocker(_ pv: JSON) -> String {
        let failing = runs(pv, "failing"), note = pv["checks"]["note"].string
        if !failing.isEmpty { return failing.map { $0["name"].string }.joined(separator: ", ") + " failing" }
        switch pv["checks"]["state"].string {
        case "failing": return "checks failing"
        case "pending": return note.isEmpty ? "checks still running" : note
        case "none": return "no checks ran"  // (a server that holds the merge for it)
        default: return note.isEmpty ? "checks unknown" : note
        }
    }
    /// The Checks section without runs or a note.
    static func checksEmpty(_ pv: JSON) -> String {
        ["passing": "Checks passing", "failing": "Checks failing", "pending": "Checks still running", "unknown": "Checks unknown"][pv["checks"]["state"].string]
            ?? "No checks ran on this commit"
    }

    /// A gate's words on its chip (checks counted, threads counted).
    static func gateText(_ g: JSON, _ pv: JSON) -> String {
        if noChecks(g, pv) { return g["label"].string }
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
                out.append(checksBlocker(pv))
            case "conflict": out.append("conflicts with \(pv["base"].string)")
            case "draft": out.append("still a draft")
            case "advisor":
                let a = pv["agent"]["advisor"].string
                out.append(a == "running" ? "the advisor is still reviewing" : a == "stale" ? "the advisor reviewed an older commit" : "no advisor review yet")
            case "tester", "reviewer":
                let l = g["label"].string
                out.append(l.prefix(1).lowercased() + l.dropFirst())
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
            let n = shownGates(pv).filter { !noChecks($0, pv) }.count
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
            return pv["checks"]["state"].string != "pending" ? "You merge what you've seen: look at the new commit first."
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
         "stale": "advisor reviewed an older commit"][a] ?? ""
    }

    static func date(_ iso: String) -> Date? {
        let f = ISO8601DateFormatter()
        if let t = f.date(from: iso) { return t }
        f.formatOptions.insert(.withFractionalSeconds)
        return f.date(from: iso)
    }

    /// GET …/diff's files in the shape the branch's have (a binary file's counts are -1).
    static func diffFiles(_ diff: JSON) -> [JSON] {
        diff["files"].array.map { f in
            let bin = f["omitted"].string == "binary"
            return ["path": f["path"], "old_path": f["old_path"], "patch": f["patch"], "omitted": f["omitted"],
                    "added": bin ? -1 : f["additions"], "removed": bin ? -1 : f["deletions"]]
        }
    }

    /// The planner's part, on the agent's line (the tester's and reviewer's are in the gates).
    static func planWords(_ agent: JSON) -> String {
        guard let s = agent["stages"].array.first(where: { $0["stage"].string == "planner" }) else { return "" }
        return s["state"].string == "passed" ? "planned by the planner" : s["state"].string == "running" ? "planner at work" : "planner skipped"
    }

    static func ago(_ iso: String, now: Date) -> String {
        guard let t = date(iso) else { return "" }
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
