import Foundation
import SwiftUI

/// A workflow's graph (switchboard-core: docs/site/reference/workflows.md, Objects): blocks and
/// outcome edges, kept as the server's objects so fields this app doesn't edit go back untouched.
struct WFGraph: Equatable {
    var blocks: [[String: JSON]] = []
    var edges: [[String: JSON]] = []

    init(_ j: JSON = .null) {
        blocks = j["blocks"].array.map(\.object)
        edges = j["edges"].array.map(\.object)
    }
    var json: JSON { ["blocks": .array(blocks.map(JSON.object)), "edges": .array(edges.map(JSON.object))] }

    func block(_ id: String) -> [String: JSON]? { blocks.first { $0["id"]?.string == id } }
    func index(_ id: String) -> Int? { blocks.firstIndex { $0["id"]?.string == id } }

    /// A free id: prefix1, prefix2…
    static func uid(_ prefix: String, _ ids: [String]) -> String {
        var n = 1
        while ids.contains(prefix + String(n)) { n += 1 }
        return prefix + String(n)
    }

    /// What a block's routes leave on: start, a join's done, an agent's or a gate's own outcomes.
    static func outcomes(_ b: [String: JSON]?) -> [(id: String, label: String)] {
        guard let b else { return [] }
        switch b["kind"]?.string ?? "" {
        case "start": return [("start", "Start")]
        case "join": return [("done", "All in")]
        case "end": return []
        default: return (b["outcomes"]?.array ?? []).map { ($0["id"].string, $0["label"].string.isEmpty ? $0["id"].string : $0["label"].string) }
        }
    }

    // MARK: Editing (the desktop's WorkflowEditor, step for step)

    /// A new block after the selected one (routed from its first free outcome), else at the end.
    mutating func add(_ kind: String, preset: WFPreset?, after sel: String, model: String) -> String {
        let from = block(sel)
        let maxX = blocks.map { $0["x"]?.double ?? 0 }.max() ?? 0
        let fx = from?["x"]?.double ?? 0, fy = from?["y"]?.double ?? 0
        let taken = blocks.contains { ($0["x"]?.double ?? 0) == fx + 190 && ($0["y"]?.double ?? 0) == fy }
        let id = Self.uid(preset?.role ?? kind, blocks.map { $0["id"]?.string ?? "" })
        var b: [String: JSON] = ["id": .string(id), "kind": .string(kind),
                                 "title": .string(preset?.title ?? ["agent": "Agent", "gate": "Approval", "join": "Join", "end": "End"][kind] ?? kind),
                                 "x": .number(from != nil ? fx + 190 : maxX + 190), "y": .number(from != nil ? fy + (taken ? 120 : 0) : 160)]
        switch kind {
        case "agent":
            b["role"] = .string(preset?.role ?? ""); b["model"] = .string(model); b["instructions"] = .string(preset?.instructions ?? "")
            b["outcomes"] = .array((preset?.outcomes ?? [("done", "Done", "")]).map { o in
                var x: [String: JSON] = ["id": .string(o.0), "label": .string(o.1)]
                if !o.2.isEmpty { x["guard"] = .string(o.2) }
                return .object(x)
            })
            b["dod"] = ["headline"]; b["outputs"] = ["headline": true, "slots": []]
            b["workspace"] = .string(preset?.workspace ?? "read-only"); b["tools"] = []
        case "gate":
            b["prompt"] = "Approve, or ask for changes."
            b["outcomes"] = [["id": "approve", "label": "Approve"], ["id": "changes", "label": "Ask for changes"]]
        case "join": b["join"] = "all"
        case "end": b["actions"] = ["report"]
        default: break
        }
        blocks.append(b)
        if let from, from["kind"]?.string != "end" {
            let fid = from["id"]?.string ?? ""
            let outs = Self.outcomes(from)
            if let free = outs.first(where: { o in !edges.contains { $0["from"]?.string == fid && $0["outcome"]?.string == o.id } }) ?? outs.first {
                edges.append(["id": .string(Self.uid("e", edges.map { $0["id"]?.string ?? "" })), "from": .string(fid),
                              "outcome": .string(free.id), "to": .string(id)])
            }
        }
        return id
    }

    /// Takes a block and its routes away (never the start).
    mutating func remove(_ id: String) {
        guard let b = block(id), b["kind"]?.string != "start" else { return }
        blocks.removeAll { $0["id"]?.string == id }
        edges.removeAll { $0["from"]?.string == id || $0["to"]?.string == id }
    }

    mutating func set(_ id: String, _ field: String, _ v: JSON) {
        guard let i = index(id) else { return }
        blocks[i][field] = v
    }

    /// A route's loop: off → back at most 3 → … → 10 → off.
    mutating func cycleLoop(_ edgeID: String) {
        guard let i = edges.firstIndex(where: { $0["id"]?.string == edgeID }) else { return }
        var e = edges[i]
        if e["back"]?.bool != true { e["back"] = true; e["max"] = .number(3) }
        else if (e["max"]?.int ?? 3) < 10 { e["max"] = .number(Double((e["max"]?.int ?? 3) + 1)) }
        else { e["back"] = nil; e["max"] = nil }
        edges[i] = e
    }

    mutating func route(from: String, outcome: String, to: String) {
        edges.append(["id": .string(Self.uid("e", edges.map { $0["id"]?.string ?? "" })), "from": .string(from), "outcome": .string(outcome), "to": .string(to)])
    }
}

/// The palette's presets: they only fill a block in.
struct WFPreset: Identifiable {
    var id: String { role }
    let role: String, title: String, symbol: String, workspace: String
    let outcomes: [(String, String, String)]
    let instructions: String

    static let all: [WFPreset] = [
        WFPreset(role: "planner", title: "Planner", symbol: "checklist", workspace: "read-only", outcomes: [("planned", "Plan ready", "")],
                 instructions: "Read the task and the code; write a plan with tasks, files and risks."),
        WFPreset(role: "implementer", title: "Implementer", symbol: "chevron.left.forwardslash.chevron.right", workspace: "write", outcomes: [("built", "Built", "tests_passed")],
                 instructions: "Implement {{from.planner.plan}} on the run's branch; small commits; run the tests you touch. Report the services you leave running."),
        WFPreset(role: "tester", title: "Tester", symbol: "checkmark.rectangle.stack", workspace: "read-only", outcomes: [("pass", "Pass", "tests_passed"), ("changes", "Needs changes", "")],
                 instructions: "Run the suites and exercise the change on the running stack; report failures with file:line."),
        WFPreset(role: "reviewer", title: "Reviewer", symbol: "arrow.left.arrow.right.square", workspace: "read-only", outcomes: [("reviewed", "Reviewed", "")],
                 instructions: "Review the run's branch against the whole codebase; list issues with file:line."),
        WFPreset(role: "verifier", title: "Verifier", symbol: "film", workspace: "write", outcomes: [("verified", "Verified", "tests_passed")],
                 instructions: "Exercise the feature end to end and record it; judge it against the plan."),
        WFPreset(role: "docs", title: "Docs writer", symbol: "book", workspace: "write", outcomes: [("done", "Done", "")],
                 instructions: "Update the docs for the user-facing changes."),
    ]
}

enum WorkflowLogic {
    static func statusLook(_ s: String) -> (text: String, color: Color) {
        switch s {
        case "running": ("Running", .sbAccent)
        case "needs_you": ("Needs you", .sbYellow)
        case "done": ("Done", .sbGreen)
        case "failed": ("Failed", .sbRed)
        case "cancelled": ("Cancelled", .secondary)
        default: (s, .secondary)
        }
    }

    static func symbol(_ b: [String: JSON]) -> String {
        switch b["kind"]?.string ?? "" {
        case "start": return "play"
        case "gate": return "checkmark.shield"
        case "join": return "arrow.triangle.merge"
        case "end": return "flag"
        default: return WFPreset.all.first { $0.role == b["role"]?.string }?.symbol ?? "cpu"
        }
    }

    /// Each block's latest pass: the highest generation, then pass.
    static func latest(_ steps: [JSON]) -> [String: JSON] {
        var out: [String: JSON] = [:]
        for s in steps {
            let id = s["block_id"].string
            if let o = out[id], !(s["generation"].int > o["generation"].int || (s["generation"].int == o["generation"].int && s["pass"].int > o["pass"].int)) { continue }
            out[id] = s
        }
        return out
    }

    static func state(_ s: JSON?) -> String {
        guard let s else { return "" }
        return s["stale_by"].string.isEmpty ? s["status"].string : "outdated"
    }

    static func tint(_ state: String) -> Color {
        switch state {
        case "running", "waiting": .sbAccent
        case "done": .sbGreen
        case "needs_you": .sbYellow
        case "failed": .sbRed
        default: .secondary
        }
    }

    /// A run card's numbers: agent blocks done (not outdated) of all, and what's on now.
    static func progress(_ run: JSON) -> (done: Int, of: Int, now: [String]) {
        let blocks = run["graph"]["blocks"].array
        let agents = Set(blocks.filter { $0["kind"].string == "agent" }.map { $0["id"].string })
        let steps = run["steps"].array
        let done = Set(steps.filter { $0["status"].string == "done" && $0["stale_by"].string.isEmpty && agents.contains($0["block_id"].string) }.map { $0["block_id"].string })
        let now = steps.filter { ["running", "needs_you", "waiting"].contains($0["status"].string) }.map { s in
            let b = blocks.first { $0["id"].string == s["block_id"].string }
            return b.map { $0["title"].string.isEmpty ? s["block_id"].string : $0["title"].string } ?? s["block_id"].string
        }
        return (done.count, agents.count, now)
    }

    static func newestFirst(_ qs: [JSON]) -> [JSON] {
        qs.sorted { a, b in a["created"].int64 != b["created"].int64 ? a["created"].int64 > b["created"].int64 : a["id"].string > b["id"].string }
    }

    /// A problem's place, by the block's title when the graph has it.
    static func problemText(_ p: JSON, _ g: JSON) -> String {
        let id = p["block"].string
        var at = p["edge"].string
        if !id.isEmpty {
            let b = g["blocks"].array.first { $0["id"].string == id }
            at = b.map { $0["title"].string.isEmpty ? id : $0["title"].string } ?? id
        }
        return (at.isEmpty ? "" : at + ": ") + p["message"].string
    }

    /// The `$` being typed: only at the message's start, its query the slug's letters before the caret.
    static func dollarQuery(_ beforeCaret: String) -> String? {
        guard let r = beforeCaret.range(of: #"^\$([A-Za-z0-9-]*)$"#, options: .regularExpression) else { return nil }
        return String(beforeCaret[r].dropFirst()).lowercased()
    }

    /// The picker's rows: the slug or name holds the query, a slug that starts with it first.
    static func matches(_ ws: [JSON], _ q: String) -> [JSON] {
        let hit = ws.filter { $0["slug"].string.contains(q) || $0["name"].string.lowercased().contains(q) }
        return hit.filter { $0["slug"].string.hasPrefix(q) } + hit.filter { !$0["slug"].string.hasPrefix(q) }
    }

    /// A message that names a runnable workflow first: (its slug, the task).
    static func typed(_ text: String) -> (slug: String, task: String)? {
        guard let r = text.range(of: #"^\$([a-z0-9-]+)(\s+[\s\S]*)?$"#, options: .regularExpression), r == text.startIndex..<text.endIndex else { return nil }
        let body = text.dropFirst()
        let slug = String(body.prefix { $0.isLetter || $0.isNumber || $0 == "-" })
        let task = String(body.dropFirst(slug.count)).trimmingCharacters(in: .whitespacesAndNewlines)
        return (slug, task)
    }

    /// A proposal's changes, a line each ("+" added, "-" removed, "~" changed).
    static func changeMark(_ line: String) -> String {
        line.range(of: #"^(added|new)\b"#, options: [.regularExpression, .caseInsensitive]) != nil ? "+"
            : line.range(of: #"^removed\b"#, options: [.regularExpression, .caseInsensitive]) != nil ? "-" : "~"
    }

    static func time(_ ms: Int64) -> String {
        guard ms > 0 else { return "" }
        return Date(timeIntervalSince1970: Double(ms) / 1000).formatted(date: .omitted, time: .shortened)
    }
}
