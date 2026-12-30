import Foundation

// Pure logic behind the first-run screen, the project editor and Automations: request bodies,
// timetables in words and the variables text. Kept free of SwiftUI so it can be unit-tested.

// MARK: - Timetables (the presets are cron expressions of a recognisable shape)

enum Timetable {
    enum Preset: String, CaseIterable, Identifiable {
        case once, hourly, daily, weekdays, weekly, monthly, cron
        var id: String { rawValue }
        var label: String {
            switch self {
            case .once: return "Once"
            case .hourly: return "Hourly"
            case .daily: return "Daily"
            case .weekdays: return "Weekdays"
            case .weekly: return "Weekly"
            case .monthly: return "Monthly"
            case .cron: return "Cron"
            }
        }
    }

    static let hourSteps = [1, 2, 3, 4, 6, 8, 12]

    struct Spec: Equatable {
        var preset: Preset = .cron
        var minute = 0
        var hour = 9
        var every = 1
        var days: [Int] = [1]  // cron weekdays, 0 = Sunday
        var dom = 1
        var cron = ""
    }

    private static func number(_ s: Substring, _ lo: Int, _ hi: Int) -> Int? {
        guard let f = s.first, f.isASCII, f.isNumber, let v = Int(s), v >= lo, v <= hi else { return nil }
        return v
    }

    /// The preset a cron fits (anything else opens as Cron). A one-off (`onceAt` > 0) is Once.
    static func parse(_ cronIn: String, onceAt: Int64 = 0, tz: String = "") -> Spec {
        var s = Spec()
        s.cron = cronIn.split(separator: " ", omittingEmptySubsequences: true).joined(separator: " ")
        if onceAt > 0 {
            let c = calendar(tz).dateComponents([.hour, .minute], from: date(onceAt))
            s.preset = .once; s.hour = c.hour ?? 9; s.minute = c.minute ?? 0
            return s
        }
        let f = cronIn.split(whereSeparator: { $0 == " " || $0 == "\t" })
        guard f.count == 5, let m = number(f[0], 0, 59), f[3] == "*" else { return s }
        s.minute = m
        if f[2] == "*" && f[4] == "*" {
            if f[1] == "*" { s.preset = .hourly; s.every = 1; return s }
            if f[1].hasPrefix("*/"), let n = number(f[1].dropFirst(2), 1, 23), hourSteps.contains(n) {
                s.preset = .hourly; s.every = n; return s
            }
        }
        guard let h = number(f[1], 0, 23) else { return s }
        s.hour = h
        if f[2] == "*" && f[4] == "*" { s.preset = .daily; return s }
        if f[2] == "*" && f[4] == "1-5" { s.preset = .weekdays; return s }
        if f[2] == "*" {
            var days: [Int] = []
            for p in f[4].split(separator: ",", omittingEmptySubsequences: false) {
                guard let v = number(p, 0, 7) else { return s }
                if !days.contains(v % 7) { days.append(v % 7) }
            }
            s.preset = .weekly; s.days = days.sorted(); return s
        }
        if f[4] == "*", let d = number(f[2], 1, 31) { s.preset = .monthly; s.dom = d; return s }
        return s
    }

    /// The cron a spec makes ("" for Once).
    static func compose(_ s: Spec) -> String {
        let m = min(max(s.minute, 0), 59), h = min(max(s.hour, 0), 23)
        switch s.preset {
        case .once: return ""
        case .hourly: return s.every <= 1 ? "\(m) * * * *" : "\(m) */\(s.every) * * *"
        case .daily: return "\(m) \(h) * * *"
        case .weekdays: return "\(m) \(h) * * 1-5"
        case .weekly:
            var days = Array(Set(s.days.map { (($0 % 7) + 7) % 7 })).sorted()
            if days.isEmpty { days = [1] }
            return "\(m) \(h) * * \(days.map(String.init).joined(separator: ","))"
        case .monthly: return "\(m) \(h) \(min(max(s.dom, 1), 31)) * *"
        case .cron: return s.cron.split(separator: " ", omittingEmptySubsequences: true).joined(separator: " ")
        }
    }

    static func timeText(_ hour: Int, _ minute: Int) -> String {
        var c = DateComponents(); c.hour = min(max(hour, 0), 23); c.minute = min(max(minute, 0), 59)
        let d = Calendar(identifier: .gregorian).date(from: c) ?? Date()
        return d.formatted(date: .omitted, time: .shortened)
    }

    static let dayNames = ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"]
    static let shortDays = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"]

    /// The timetable in words, as the desktop says it.
    static func describe(_ cron: String, onceAt: Int64 = 0, tz: String = "") -> String {
        if onceAt > 0 { return "Once, \(when(onceAt, tz: tz))" }
        let s = parse(cron)
        let at = timeText(s.hour, s.minute)
        switch s.preset {
        case .hourly:
            let mm = String(format: ":%02d", s.minute)
            return s.every <= 1 ? "Every hour at \(mm)" : "Every \(s.every) hours at \(mm)"
        case .daily: return "Every day at \(at)"
        case .weekdays: return "Weekdays at \(at)"
        case .weekly:
            if s.days.count == 7 { return "Every day at \(at)" }
            if s.days == [1, 2, 3, 4, 5] { return "Weekdays at \(at)" }
            if s.days == [0, 6] { return "Weekends at \(at)" }
            let ordered = s.days.sorted { ($0 + 6) % 7 < ($1 + 6) % 7 }  // Monday first
            let names = ordered.map { s.days.count == 1 ? dayNames[$0] : shortDays[$0] }
            let list = names.count == 2 ? "\(names[0]) and \(names[1])" : names.joined(separator: ", ")
            return "Every \(list) at \(at)"
        case .monthly: return "Monthly on day \(s.dom) at \(at)"
        default:
            let c = s.cron
            return c.isEmpty ? "No timetable" : "Custom: \(c)"
        }
    }

    static func date(_ ms: Int64) -> Date { Date(timeIntervalSince1970: Double(ms) / 1000) }
    static func nowMs() -> Int64 { Int64(Date().timeIntervalSince1970 * 1000) }

    static func zone(_ tz: String) -> TimeZone { (tz.isEmpty ? nil : TimeZone(identifier: tz)) ?? .current }

    static func calendar(_ tz: String) -> Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = zone(tz)
        return c
    }

    /// "Mon 7 Dec 09:00" (with the year when it isn't this year), in the zone given.
    static func when(_ ms: Int64, tz: String = "", timeOnly: Bool = false) -> String {
        let d = date(ms)
        let cal = calendar(tz)
        let c = cal.dateComponents([.year, .month, .day, .weekday, .hour, .minute], from: d)
        let time = timeText(c.hour ?? 0, c.minute ?? 0)
        if timeOnly { return time }
        let months = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
        let wd = shortDays[((c.weekday ?? 1) - 1) % 7]
        let mon = months[((c.month ?? 1) - 1) % 12]
        if c.year != cal.component(.year, from: Date()) {
            return "\(wd) \(c.day ?? 1) \(mon) \(c.year ?? 0) \(time)"
        }
        return "\(wd) \(c.day ?? 1) \(mon) \(time)"
    }

    /// "next in 5 h" within a day, else "next Mon 09:00".
    static func nextText(_ ms: Int64, now: Int64) -> String {
        if ms <= 0 { return "" }
        let diff = ms - now
        if diff < 60_000 { return "next in under a minute" }
        if diff < 3_600_000 { return "next in \((diff + 30_000) / 60_000) min" }
        if diff < 86_400_000 { return "next in \(max(1, (diff + 1_800_000) / 3_600_000)) h" }
        let c = Calendar.current.dateComponents([.weekday, .hour, .minute], from: date(ms))
        let time = timeText(c.hour ?? 0, c.minute ?? 0)
        if diff < 6 * 86_400_000 { return "next \(shortDays[((c.weekday ?? 1) - 1) % 7]) \(time)" }
        return "next \(date(ms).formatted(date: .numeric, time: .omitted)) \(time)"
    }

    static func ago(_ ms: Int64, now: Int64) -> String {
        let s = max(0, (now - ms) / 1000)
        if s < 60 { return "just now" }
        if s < 3600 { return "\(s / 60)m" }
        if s < 86400 { return "\(s / 3600)h" }
        return "\(s / 86400)d"
    }

    static func duration(_ ms: Int64) -> String {
        let s = max(0, ms / 1000)
        if s < 60 { return "\(s) s" }
        if s < 3600 { return "\((s + 30) / 60) min" }
        let mins = (s + 30) / 60
        return mins % 60 != 0 ? "\(mins / 60) h \(mins % 60) min" : "\(mins / 60) h"
    }

    /// A run's outcome in words (the Runs tab).
    static func runText(_ r: JSON) -> String {
        let st = r["status"].string, err = r["error"].string
        let started = r["started"].int64, ended = r["ended"].int64
        let took = ended > 0 && started > 0 ? duration(ended - started) : ""
        switch st {
        case "starting": return "Starting"
        case "running": return "Running"
        case "done": return took.isEmpty ? "Finished" : "Finished · \(took)"
        case "needs_you": return r["answered"].bool ? "Needed you · answered" : "Needs you"
        case "error": return err.isEmpty ? "Failed" : "Failed: \(err)"
        case "stopped": return err.isEmpty ? "Stopped" : "Stopped: \(err)"
        case "skipped":
            let n = r["repeats"].int
            return n > 1 ? "Skipped ×\(n): the previous run was still going" : "Skipped: the previous run was still going"
        case "start_failed":
            let n = r["attempts"].int
            return n > 1 ? "Couldn't start: \(err) (tried \(n)×)" : "Couldn't start: \(err)"
        default: return st
        }
    }

    enum Tone { case ok, warn, bad, muted }

    /// The last run's outcome on a row: nothing if it never ran.
    static func lastRun(_ last: JSON, now: Int64) -> (text: String, tone: Tone)? {
        guard last.exists, !last["status"].string.isEmpty else { return nil }
        let at = last["ended"].int64 > 0 ? last["ended"].int64 : last["started"].int64
        let a = ago(at, now: now)
        switch last["status"].string {
        case "done": return (last["answered"].bool ? "answered \(a)" : "ok \(a)", .ok)
        case "needs_you": return ("needs you", .warn)
        case "error": return ("failed \(a)", .bad)
        case "stopped": return ("stopped \(a)", .bad)
        case "start_failed": return ("couldn't start, retrying", .warn)
        case "skipped": return ("skipped \(a)", .muted)
        default: return nil
        }
    }

    /// IANA zone ids (Area/City and UTC), sorted.
    static let zones: [String] = TimeZone.knownTimeZoneIdentifiers
        .filter { $0 == "UTC" || ($0.contains("/") && !$0.hasPrefix("Etc/")) }
        .sorted()

    static func findZones(_ query: String, limit: Int = 200) -> [String] {
        let words = query.lowercased().replacingOccurrences(of: "_", with: " ")
            .split(whereSeparator: { $0 == " " || $0 == "/" }).map(String.init)
        var out: [String] = []
        for z in zones {
            let hay = z.lowercased().replacingOccurrences(of: "_", with: " ")
            if words.allSatisfy({ hay.contains($0) }) { out.append(z) }
            if out.count >= limit { break }
        }
        return out
    }
}

// MARK: - Automations: the editable draft and what goes to the server

struct AutomationDraft: Equatable {
    var projectID = ""
    var name = ""
    var task = ""
    var cron = ""
    var onceAt: Int64 = 0
    var tz = ""
    var repos: [String] = []
    var model = ""
    var mode = "helper"
    var notify = "attention"
    var after = "archive"
    var allowPush = false
    var allowPR = false
    var allowMcpAsk = false
    var enabled = true

    init() {}

    init(_ a: JSON) {
        projectID = a["project_id"].string; name = a["name"].string; task = a["task"].string
        cron = a["cron"].string; onceAt = a["once_at"].int64; tz = a["tz"].string
        repos = a["repos"].strings.sorted(); model = a["model"].string
        mode = a["mode"].string.isEmpty ? "helper" : a["mode"].string
        notify = a["notify"].string.isEmpty ? "attention" : a["notify"].string
        after = a["after"].string.isEmpty ? "archive" : a["after"].string
        allowPush = a["allow_push"].bool; allowPR = a["allow_pr"].bool; allowMcpAsk = a["allow_mcp_ask"].bool
        enabled = a["enabled"].boolOrNil ?? true
    }

    /// A new one: weekdays at 09:00 in this computer's zone, on.
    static func template(projectID: String) -> AutomationDraft {
        var d = AutomationDraft()
        d.projectID = projectID
        d.cron = "0 9 * * 1-5"
        d.tz = TimeZone.current.identifier
        return d
    }

    /// Every field a save carries (not `enabled`: the switch changes it at once).
    var fields: [String: JSON] {
        [
            "project_id": .string(projectID), "name": .string(name), "task": .string(task),
            "cron": .string(onceAt > 0 ? "" : cron), "once_at": .num64(onceAt), "tz": .string(tz),
            "repos": .array(repos.map { .string($0) }), "model": .string(model), "mode": .string(mode),
            "notify": .string(notify), "after": .string(after), "allow_push": .bool(allowPush),
            "allow_pr": .bool(allowPR), "allow_mcp_ask": .bool(allowMcpAsk),
        ]
    }

    func differs(from b: AutomationDraft) -> Bool { fields != b.fields }

    /// POST /automations: every field, and on (a new one is otherwise created paused).
    var createBody: JSON {
        var o = fields
        o["enabled"] = .bool(enabled)
        return .object(o)
    }

    /// PATCH /automations/{id}: only what changed against `base`, with `if_rev`. The timetable
    /// (cron, once_at, tz) always travels together; a one-off that already ran, given a new
    /// time in the future, is switched on again.
    func patchBody(base: AutomationDraft, rev: Int, now: Int64) -> JSON {
        var o: [String: JSON] = ["if_rev": .num(rev)]
        let mine = fields, was = base.fields
        for (k, v) in mine where was[k] != v { o[k] = v }
        o["project_id"] = nil  // an automation stays in its project
        if o["cron"] != nil || o["once_at"] != nil || o["tz"] != nil {
            o["cron"] = mine["cron"]; o["once_at"] = mine["once_at"]; o["tz"] = mine["tz"]
            if base.onceAt > 0 && base.onceAt <= now && onceAt > now { o["enabled"] = true }
        }
        return .object(o)
    }

    /// Allow pull request turns Allow push on; Allow push off turns Allow pull request off.
    mutating func setPush(_ on: Bool) { allowPush = on; if !on { allowPR = false } }
    mutating func setPR(_ on: Bool) { allowPR = on; if on { allowPush = true } }

    /// A repository on or off; false (and no change) when it would leave none. All chosen is `[]`.
    @discardableResult
    mutating func toggleRepo(_ name: String, all: [String]) -> Bool {
        var cur = repos.isEmpty ? all : repos
        if let i = cur.firstIndex(of: name) {
            if cur.count == 1 { return false }
            cur.remove(at: i)
        } else {
            cur.append(name)
        }
        cur.sort()
        repos = Set(cur) == Set(all) ? [] : cur
        return true
    }

    var duplicate: AutomationDraft {
        var d = self
        d.name = (name.isEmpty ? "Automation" : name) + " copy"
        d.enabled = false
        return d
    }

    var problem: String? {
        if name.trimmingCharacters(in: .whitespaces).isEmpty { return "Give it a name" }
        if task.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "Write its instructions" }
        return nil
    }
}

// MARK: - Projects

enum ProjectForm {
    /// The variables text: NAME → value, and the first line that isn't NAME=value ("" when none).
    /// Empty lines and lines starting with # are skipped.
    static func parseVars(_ text: String) -> (map: [String: String], bad: String) {
        var map: [String: String] = [:]
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let s = line.trimmingCharacters(in: .whitespaces)
            if s.isEmpty || s.hasPrefix("#") { continue }
            guard let i = s.firstIndex(of: "="), i != s.startIndex else { return (map, s) }
            map[String(s[..<i]).trimmingCharacters(in: .whitespaces)] = String(s[s.index(after: i)...])
        }
        return (map, "")
    }

    /// The variables as text, one NAME=value a line, sorted by name.
    static func varsText(_ env: [String: String]) -> String {
        env.keys.sorted().map { "\($0)=\(env[$0] ?? "")" }.joined(separator: "\n")
    }

    /// Labels typed with commas: trimmed, lowercase, empty ones dropped.
    static func labels(_ text: String) -> [String] {
        text.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces).lowercased() }.filter { !$0.isEmpty }
    }

    /// Hosts typed with commas or spaces.
    static func hosts(_ text: String) -> [String] {
        text.split(whereSeparator: { $0 == "," || $0 == " " || $0 == "\n" || $0 == "\t" }).map(String.init)
    }

    /// One shape for the same repository: lowercase scheme, host and (remote URLs only) path,
    /// no trailing slash, no trailing ".git". Local paths keep their case.
    static func normURL(_ u: String) -> String {
        var s = u.trimmingCharacters(in: .whitespaces)
        if s.isEmpty { return "" }
        if let r = s.range(of: "://"), s[s.startIndex..<r.lowerBound].allSatisfy({ $0.isLetter || $0.isNumber || "+.-".contains($0) }) {
            s = s.lowercased()
        }
        while s.hasSuffix("/") { s.removeLast() }
        if s.lowercased().hasSuffix(".git") { s.removeLast(4) }
        return s
    }

    /// A repository's name from its URL: the last path part without ".git".
    static func repoName(_ url: String) -> String {
        var s = url.trimmingCharacters(in: .whitespaces)
        while s.hasSuffix("/") { s.removeLast() }
        var last = String(s.split(whereSeparator: { $0 == "/" || $0 == ":" }).last ?? "")
        if last.lowercased().hasSuffix(".git") { last.removeLast(4) }
        return last
    }

    /// A name not yet taken: "name", then "name-2", "name-3"…
    static func uniqueName(_ name: String, taken: [String]) -> String {
        var n = name, i = 2
        while taken.contains(n) { n = "\(name)-\(i)"; i += 1 }
        return n
    }
}

/// The project editor's form: what Save sends (POST /projects or PATCH /projects/{id}).
struct ProjectDraft: Equatable {
    var name = ""
    var repos: [Repo] = []
    var bootstrap = ""
    var startHook = ""
    var envText = ""
    var network = "open"
    var allowPresets: [String] = []  // "@name"
    var allowHosts = ""  // the other hosts, as typed
    var permission = "auto"
    var labelsText = ""
    var defaultModel = ""
    var agentModel = ""
    var fallbackModel = ""
    var advisor = ""  // "" the server's default, "off", or a model id
    var effort = ""
    var agentEffort = ""
    /// planner, advisor, tester and reviewer: each one's model ("" none) and effort.
    struct Stage: Equatable { var model = "", effort = "" }
    var stages: [String: Stage] = [:]
    /// What the server knows: stage agents (else only the advisor), the agent model's effort.
    var staged = false
    var agentEfforts = false
    static let stageKeys = ["planner", "advisor", "tester", "reviewer"]

    init() {}

    init(_ p: Project) {
        name = p.name; repos = p.repos; bootstrap = p.bootstrap; startHook = p.startHook
        envText = ProjectForm.varsText(p.env)
        network = p.network.isEmpty ? "open" : p.network
        permission = p.permission.isEmpty ? "auto" : p.permission
        allowPresets = p.allow.filter { $0.hasPrefix("@") }
        allowHosts = p.allow.filter { !$0.hasPrefix("@") }.joined(separator: ", ")
        labelsText = p.machineLabels.joined(separator: ", ")
        defaultModel = p.defaultModel; agentModel = p.defaultAgentModel; fallbackModel = p.fallbackModel
        advisor = p.advisor; effort = p.defaultEffort
        agentEffort = p.raw["default_agent_effort"].string
        for (k, v) in p.raw["stages"].object { stages[k] = Stage(model: v["model"].string, effort: v["effort"].string) }
    }

    var allow: [String] { allowPresets + ProjectForm.hosts(allowHosts) }

    var envProblem: String { ProjectForm.parseVars(envText).bad }

    /// What Save would send. Throws with the desktop's words when a variables line isn't NAME=value.
    func body() throws -> JSON {
        let v = ProjectForm.parseVars(envText)
        if !v.bad.isEmpty { throw AppError.message("Variables must be KEY=VALUE: \(v.bad)") }
        var o = bodyWith(env: .object(v.map.mapValues { .string($0) })).object
        // (a new project names only the stages that are set)
        if staged { o["stages"] = .object(o["stages"]!.object.filter { !$0.value["model"].string.isEmpty }) }
        if o["stages"]?.object.isEmpty == true { o["stages"] = nil }
        return .object(o)
    }

    private var stagesJSON: JSON {
        .object(Dictionary(uniqueKeysWithValues: Self.stageKeys.map { k in
            let s = stages[k] ?? Stage()
            return (k, ["model": .string(s.model), "effort": .string(s.model.isEmpty ? "" : s.effort)])
        }))
    }

    /// For comparing: malformed variables give their text instead of failing.
    var draftBody: JSON {
        let v = ProjectForm.parseVars(envText)
        return bodyWith(env: v.bad.isEmpty ? .object(v.map.mapValues { .string($0) }) : .string(envText))
    }

    private func bodyWith(env: JSON) -> JSON {
        let rs: [JSON] = repos.compactMap { r in
            let n = r.name.trimmingCharacters(in: .whitespaces), u = r.url.trimmingCharacters(in: .whitespaces)
            if n.isEmpty && u.isEmpty { return nil }
            return Repo(name: n.isEmpty ? ProjectForm.repoName(u) : n, url: u,
                        branch: r.branch.trimmingCharacters(in: .whitespaces), conn: r.conn).json
        }
        var o: [String: JSON] = [
            "name": .string(name.trimmingCharacters(in: .whitespaces)), "repos": .array(rs), "bootstrap": .string(bootstrap),
            "start_hook": .string(startHook), "env": env, "network": .string(network),
            "allow": .array(allow.map { .string($0) }), "permission": .string(permission),
            "machine_labels": .array(ProjectForm.labels(labelsText).map { .string($0) }),
            "fallback_model": .string(fallbackModel), "default_agent_model": .string(agentModel),
            "default_effort": .string(effort), "default_model": .string(defaultModel),
        ]
        if agentEfforts { o["default_agent_effort"] = .string(agentEffort) }
        if staged { o["stages"] = stagesJSON } else { o["advisor"] = .string(advisor) }
        return .object(o)
    }

    /// What a Save of an existing project sends: only the fields that differ from `base` (any
    /// other in the body, even at its present value, makes the server ask for a confirmation).
    func patch(from base: ProjectDraft) throws -> JSON {
        _ = try body()  // (a malformed variable)
        let a = draftBody.object, b = base.draftBody
        var out = a.filter { b[$0.key] != $0.value }
        // only the stages that changed
        if let s = out["stages"] { out["stages"] = .object(s.object.filter { b["stages"][$0.key] != $0.value }) }
        return .object(out)
    }

    enum Section: String, CaseIterable, Identifiable {
        case general, image, environment, models, permissions, network, machines, resources, automations, danger
        var id: String { rawValue }
    }

    /// The sections whose fields differ from `base`.
    func changedSections(from base: ProjectDraft) -> Set<Section> {
        let a = draftBody, b = base.draftBody
        func d(_ keys: [String]) -> Bool { keys.contains { a[$0] != b[$0] } }
        var out: Set<Section> = []
        if d(["name", "repos"]) { out.insert(.general) }
        if d(["bootstrap"]) { out.insert(.image) }
        if d(["start_hook", "env"]) { out.insert(.environment) }
        if d(["default_model", "default_agent_model", "default_effort", "default_agent_effort", "fallback_model", "advisor", "stages"]) { out.insert(.models) }
        if d(["permission"]) { out.insert(.permissions) }
        if d(["network", "allow"]) { out.insert(.network) }
        if d(["machine_labels"]) { out.insert(.machines) }
        return out
    }
}

enum EffortLevels {
    static let all = ["minimal", "low", "medium", "high", "xhigh", "max"]
}
