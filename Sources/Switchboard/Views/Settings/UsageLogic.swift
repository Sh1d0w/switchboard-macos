import Foundation

// Settings → Usage: what the page shows of a usage report (switchboard-core:
// docs/site/reference/client-contract.md, "Usage page"). The same rules as the desktop's usage.js.

/// One row of GET /usage/report, or of GET /usage (whose rows have no bucket).
struct UsageRow: Hashable, Sendable {
    var bucket = 0
    var project = "", account = "", model = ""
    /// Operator's own requests (no project): a project of their own.
    var op = false
    var input: Int64 = 0, output: Int64 = 0, cached: Int64 = 0, cacheWrite: Int64 = 0
    var cost = 0.0
    var requests: Int64 = 0
    /// Every token, cache reads and writes too (the server's total, else the sum).
    var tokens: Int64 = 0

    init(_ j: JSON) {
        bucket = j["bucket"].int
        project = j["project_id"].string; model = j["model_id"].string; op = j["operator"].bool
        account = j["provider_id"].stringOrNil ?? model.split(separator: "/", omittingEmptySubsequences: false).first.map(String.init) ?? ""
        input = j["input"].int64; output = j["output"].int64; cached = j["cached"].int64; cacheWrite = j["cache_write"].int64
        cost = j["cost"].double; requests = j["requests"].int64
        tokens = j["tokens"].intOrNil.map(Int64.init) ?? input + cacheWrite + cached + output
    }
}

struct UsageReport: Sendable {
    struct Bucket: Hashable, Sendable { var start: Int64, local: String }
    struct Window: Hashable, Sendable { var key: String, percent: Double, resetsAt: Int64, length: Int64, limited: Bool }
    struct Plan: Hashable, Identifiable, Sendable {
        var id: String, name: String, readAt: Int64, windows: [Window], tokens5h: Int64, tokens7d: Int64
    }

    var days = 7
    /// "hour", "day" or "month"; "" for an older server's, which has nothing over time.
    var bucket = ""
    var now: Int64 = 0
    var buckets: [Bucket] = []
    var rows: [UsageRow] = []
    /// Since midnight; nil when the server doesn't say.
    var today: [UsageRow]? = nil
    var previous: [UsageRow] = []
    var previousComplete = false
    var plans: [Plan] = []
    /// The ChatGPT plan's entry (null when none is connected).
    var chatGPT: JSON = .null

    init(_ j: JSON) {
        days = j["days"].int; bucket = j["bucket"].string; now = j["now"].int64
        buckets = j["buckets"].array.map { Bucket(start: $0["start"].int64, local: $0["local"].string) }
        rows = j["rows"].array.map(UsageRow.init)
        today = j["today"].exists ? j["today"].array.map(UsageRow.init) : nil
        previous = j["previous"]["rows"].array.map(UsageRow.init)
        previousComplete = j["previous"]["complete"].bool
        plans = j["plans"].array.map { p in
            Plan(id: p["provider_id"].string, name: p["name"].string, readAt: p["read_at"].int64,
                 windows: p["windows"].array.map {
                     Window(key: $0["key"].string, percent: $0["used_percent"].double, resetsAt: $0["resets_at"].int64,
                            length: $0["length"].int64, limited: $0["limited"].bool)
                 }, tokens5h: p["tokens_5h"].int64, tokens7d: p["tokens_7d"].int64)
        }
        chatGPT = j["chatgpt_plan"].object.isEmpty ? .null : j["chatgpt_plan"]
    }

    /// An older server's GET /usage rows as a report: sums only, nothing over time.
    init(legacy j: JSON, days: Int, now: Int64) {
        self.days = days; self.now = now
        rows = j.array.map(UsageRow.init)
    }
}

enum UsageLogic {
    enum Metric: String, CaseIterable { case tokens, cost, requests }

    struct Filter: Equatable {
        var accounts: [String] = []
        /// Models' short names: one model on two accounts is one here.
        var models: [String] = []
        var on: Bool { !accounts.isEmpty || !models.isEmpty }
    }

    struct Sum: Equatable {
        var tokens: Int64 = 0, requests: Int64 = 0, cost = 0.0
        var input: Int64 = 0, cached: Int64 = 0, output: Int64 = 0
        func value(_ m: Metric) -> Double { m == .cost ? cost : Double(m == .tokens ? tokens : requests) }
    }

    struct Part: Equatable { var account: String, value: Double }

    /// An account, a model, a project or a project's model.
    struct Line: Identifiable, Equatable {
        var id: String
        var sum: Sum
        /// No price, but a plan pays for it.
        var plan = false
        var parts: [Part] = []
        /// Picked by its list's own filter.
        var shown = false
        var op = false
        var name = "", account = ""
        var models: [Line] = []
    }

    struct Bar: Equatable {
        var start: Int64, local: String
        var future = false, now = false
        var all = 0.0, value = 0.0
        var parts: [Part] = []
    }

    struct View {
        var filtered = false
        var total = Sum()
        var metric = Metric.tokens
        /// The shown tokens' share of all of them.
        var share = 0.0
        var today: Sum? = nil
        /// Against the period before; nil: nothing to compare with.
        var change: Double? = nil
        var plan = false
        /// The accounts by what each used in the whole period, filters aside: a filter never moves a colour.
        var order: [String] = []
        var accounts: [Line] = [], models: [Line] = [], projects: [Line] = []
        var series: [Bar] = []
        var peak = 0.0
        var top: (name: String, share: Double)? = nil
        var plans: [UsageReport.Plan] = []
        var chatGPT: JSON = .null
    }

    static func sum(_ rows: [UsageRow]) -> Sum {
        rows.reduce(into: Sum()) { s, r in
            s.tokens += r.tokens; s.requests += r.requests; s.cost += r.cost
            s.input += r.input + r.cacheWrite; s.cached += r.cached; s.output += r.output
        }
    }

    /// The rows by a key, in the order the keys first come.
    static func grouped<K: Hashable>(_ rows: [UsageRow], _ key: (UsageRow) -> K) -> [(K, [UsageRow])] {
        var at: [K: Int] = [:], out: [(K, [UsageRow])] = []
        for r in rows {
            let k = key(r)
            if let i = at[k] { out[i].1.append(r) } else { at[k] = out.count; out.append((k, [r])) }
        }
        return out
    }

    /// The rows' share of each account, in the order given.
    static func parts(_ rows: [UsageRow], _ order: [String], _ metric: Metric) -> [Part] {
        let by = Dictionary(uniqueKeysWithValues: grouped(rows, \.account))
        return order.compactMap { a in by[a].map { Part(account: a, value: sum($0).value(metric)) } }.filter { $0.value > 0 }
    }

    /// `name`: a model id's short name. `isPlan`: whether an account is a subscription. `wanted`:
    /// the chart's metric; where nothing shown cost anything, tokens stand in for the cost.
    static func view(_ report: UsageReport, _ filter: Filter, name: (String) -> String, isPlan: (String) -> Bool, wanted: Metric) -> View {
        var names: [String: String] = [:], plans: [String: Bool] = [:]
        for r in report.rows + (report.today ?? []) + report.previous {
            if names[r.model] == nil { names[r.model] = name(r.model) }
            if plans[r.account] == nil { plans[r.account] = isPlan(r.account) }
        }
        func nameOf(_ r: UsageRow) -> String { names[r.model] ?? r.model }
        func inAccounts(_ r: UsageRow) -> Bool { filter.accounts.isEmpty || filter.accounts.contains(r.account) }
        func inModels(_ r: UsageRow) -> Bool { filter.models.isEmpty || filter.models.contains(nameOf(r)) }
        func both(_ r: UsageRow) -> Bool { inAccounts(r) && inModels(r) }
        func covered(_ rs: [UsageRow]) -> Bool { !rs.isEmpty && sum(rs).cost == 0 && rs.allSatisfy { plans[$0.account] == true } }

        var v = View()
        let rows = report.rows.filter(both)
        let all = sum(report.rows)
        v.total = sum(rows)
        v.filtered = filter.on
        v.metric = wanted == .cost && !(v.total.cost > 0) ? .tokens : wanted
        v.order = grouped(report.rows, \.account).map { ($0.0, sum($0.1).tokens) }.sorted { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0 < $1.0 }.map(\.0)
        let order = v.order, metric = v.metric

        func line(_ id: String, _ rs: [UsageRow], shown: Bool = false) -> Line {
            Line(id: id, sum: sum(rs), plan: covered(rs), parts: parts(rs, order, .tokens), shown: shown)
        }
        func byTokens(_ a: Line, _ b: Line) -> Bool { a.sum.tokens != b.sum.tokens ? a.sum.tokens > b.sum.tokens : a.id < b.id }
        // (each of the two lists ignores its own filter, so the others can be added)
        v.accounts = grouped(report.rows.filter(inModels), \.account).map { line($0.0, $0.1, shown: filter.accounts.contains($0.0)) }.sorted(by: byTokens)
        v.models = grouped(report.rows.filter(inAccounts), nameOf).map { line($0.0, $0.1, shown: filter.models.contains($0.0)) }.sorted(by: byTokens)
        v.projects = grouped(rows) { $0.op ? " operator" : $0.project }.map { id, rs in
            var l = line(id, rs)
            l.op = rs[0].op
            l.models = grouped(rs, \.model).map { m, ms in
                var x = line(m, ms)
                x.name = nameOf(ms[0]); x.account = ms[0].account
                return x
            }.sorted(by: byTokens)
            return l
        }.sorted(by: byTokens)

        let at = Dictionary(uniqueKeysWithValues: grouped(report.rows, \.bucket))
        v.series = report.buckets.enumerated().map { i, b in
            let here = at[i] ?? [], shown = here.filter(both)
            let next = i + 1 < report.buckets.count ? report.buckets[i + 1].start : nil
            return Bar(start: b.start, local: b.local, future: b.start > report.now, now: b.start <= report.now && (next.map { $0 > report.now } ?? true),
                       all: sum(here).value(metric), value: sum(shown).value(metric), parts: parts(shown, order, metric))
        }
        v.peak = v.series.map(\.all).max() ?? 0

        let before = report.previousComplete ? sum(report.previous.filter(both)).tokens : 0
        v.change = before > 0 ? Double(v.total.tokens - before) / Double(before) : nil
        v.share = all.tokens > 0 ? Double(v.total.tokens) / Double(all.tokens) : 0
        v.today = report.today.map { sum($0.filter(both)) }
        v.plan = covered(rows)
        if let t = grouped(rows, nameOf).map({ ($0.0, sum($0.1).tokens) }).max(by: { $0.1 != $1.1 ? $0.1 < $1.1 : $0.0 > $1.0 }) {
            v.top = (t.0, v.total.tokens > 0 ? Double(t.1) / Double(v.total.tokens) : 0)
        }
        func account(_ id: String) -> Bool { filter.accounts.isEmpty || filter.accounts.contains(id) }
        v.plans = report.plans.filter { account($0.id) }
        v.chatGPT = account(report.chatGPT["provider_id"].string) ? report.chatGPT : .null
        return v
    }

    // MARK: Plan limits

    enum Level { case ok, warn, bad }
    struct PlanWindow: Equatable {
        var key: String, percent: Double, resetsAt: Int64, left: Int64
        /// How much of the window has passed, 0…1.
        var passed: Double
        /// It has reset since the reading: its percentage no longer says anything.
        var reset: Bool
        var limited: Bool
        var level: Level
    }

    /// A plan's windows at a time (ms). Only what Anthropic reported: never worked out from tokens.
    static func windows(_ plan: UsageReport.Plan, now: Int64) -> [PlanWindow] {
        plan.windows.map { w in
            let reset = w.resetsAt <= now, limited = !reset && w.limited
            let passed = w.length > 0 ? 1 - Double(w.resetsAt - now) / Double(w.length) : 0
            return PlanWindow(key: w.key, percent: w.percent, resetsAt: w.resetsAt, left: w.resetsAt - now, passed: max(0, min(1, passed)),
                              reset: reset, limited: limited, level: reset ? .ok : limited || w.percent >= 100 ? .bad : w.percent >= 80 ? .warn : .ok)
        }
    }

    /// The line under a plan's bars ("" when there is nothing to say).
    static func planNote(_ plan: UsageReport.Plan, now: Int64, modelFilter: Bool) -> String {
        if plan.readAt <= 0 {
            return "Counted by Switchboard. Anthropic doesn't publish the plan's token allowance, so this can't be shown as a share of the limit. Percentages appear after the next request on this plan."
        }
        let ws = windows(plan, now: now)
        if ws.contains(where: \.limited) { return "Chats on this plan move to their project's fallback model, or wait if it has none." }
        if ws.allSatisfy(\.reset) { return "" }
        return modelFilter ? "Limits count every model on this plan. The mark shows how much of the window has passed."
            : "The mark on each bar shows how much of the window has passed."
    }

    static func planSource(_ plan: UsageReport.Plan, now: Int64) -> String {
        guard plan.readAt > 0 else { return "No reading yet" }
        let ago = ago(now - plan.readAt)
        return windows(plan, now: now).contains(where: \.reset) ? "Last reading \(ago)" : "Reported by Anthropic, \(ago)"
    }

    /// What is known of the ChatGPT plan: OpenAI tells an app only that a limit was reached.
    enum ChatGPT: Equatable {
        case lost, unconfirmed, limited, working
        init(_ p: JSON) {
            self = p["state"].string == "reconnect" ? .lost : p["consent"].boolOrNil == false ? .unconfirmed
                : p["state"].string == "limit" ? .limited : .working
        }
        var text: String {
            switch self {
            case .lost: "Sign in again"
            case .unconfirmed: "Not confirmed"
            case .limited: "Usage limit reached"
            case .working: "Working"
            }
        }
        /// Its button: to Settings → Models, or (nil) to the plan's own usage page.
        var fix: String? { self == .lost ? "Reconnect" : self == .unconfirmed ? "Confirm in Models" : nil }
    }

    // MARK: Words

    static func span(_ ms: Int64) -> String {
        let min = max(1, Int((Double(ms) / 60000).rounded())), h = min / 60, d = h / 24
        return d > 0 ? "\(d) d \(h % 24) h" : h > 0 ? "\(h) h \(min % 60) min" : "\(min) min"
    }

    static func ago(_ ms: Int64) -> String {
        let min = ms / 60000, h = min / 60
        return min < 1 ? "just now" : h < 1 ? "\(min) min ago" : h < 48 ? "\(h) h ago" : "\(h / 24) d ago"
    }

    /// "today at 17:00", "Fri 25 Dec at 09:00": a moment, in this Mac's zone.
    static func clock(_ ms: Int64, now: Int64, cal: Calendar = .current) -> String {
        let t = Date(timeIntervalSince1970: Double(ms) / 1000), n = Date(timeIntervalSince1970: Double(now) / 1000)
        let at = t.formatted(date: .omitted, time: .shortened)
        return cal.isDate(t, inSameDayAs: n) ? "today at \(at)" : "\(t.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated))) at \(at)"
    }

    static func lastDays(_ days: Int) -> String { days == 365 ? "last 12 months" : "last \(days) days" }

    static func changeText(_ change: Double?, days: Int) -> String {
        guard let change else { return "" }
        let by = Int((min(abs(change), 1e6) * 100).rounded())
        let before = days == 1 ? "this time yesterday" : "the \(days) days before"
        return by < 1 ? "About the same as \(before)" : by > 999 ? "Over 10 times \(before)"
            : change > 0 ? "\(by)% more than \(before)" : "\(by)% less than \(before)"
    }

    static func percent(_ share: Double) -> String { share > 0 && share < 0.01 ? "<1" : "\(Int((share * 100).rounded()))" }

    /// "Showing Opus 5.6 on 2 accounts, 60% of all tokens in these 7 days"
    static func showing(accounts: [String], models: [String], share: Double, days: Int) -> String {
        func named(_ l: [String], _ several: String) -> String { l.count <= 2 ? l.joined(separator: ", ") : "\(l.count) \(several)" }
        let a = named(accounts, "accounts"), m = named(models, "models")
        let what = accounts.isEmpty ? m : models.isEmpty ? a : "\(m) on \(a)"
        let when = days == 1 ? "today" : days == 365 ? "in these 12 months" : "in these \(days) days"
        return "Showing \(what), \(percent(share))% of all tokens \(when)"
    }

    static func costText(_ l: Line) -> String { l.sum.cost > 0 ? Fmt.money(l.sum.cost) : l.plan ? "Plan" : "—" }
    static func requests(_ n: Int64) -> String { n == 1 ? "1 request" : "\(n.formatted()) requests" }
    static func figure(_ v: Double, _ m: Metric) -> String {
        m == .cost ? Fmt.money(v) : m == .requests ? Int64(v).formatted() : Fmt.tokens(Int64(v))
    }

    struct Stat: Equatable { var label: String, value: String, note: String }
    /// The figures at a glance.
    static func stats(_ v: View, days: Int, models: [String]) -> [Stat] {
        var all: [Stat] = []
        let today = days == 1 ? nil : v.today
        // (the requests have a figure of their own when today has none, or one model shows)
        let apart = today == nil || models.count == 1
        let change = changeText(v.change, days: days)
        all.append(Stat(label: days == 1 ? "Tokens today" : "Tokens, \(lastDays(days))", value: Fmt.tokens(v.total.tokens),
                        note: !change.isEmpty ? change : apart ? "" : requests(v.total.requests)))
        if let today { all.append(Stat(label: "Today so far", value: Fmt.tokens(today.tokens), note: requests(today.requests))) }
        else { all.append(Stat(label: "Requests", value: v.total.requests.formatted(), note: days == 1 ? "today" : "")) }
        all.append(v.total.cost > 0 ? Stat(label: "API cost", value: Fmt.money(v.total.cost), note: today.map { "\(Fmt.money($0.cost)) today" } ?? "")
                   : v.plan ? Stat(label: "API cost", value: "None", note: "covered by the plan") : Stat(label: "API cost", value: "—", note: "no prices set"))
        if models.count != 1 { all.append(Stat(label: "Top model", value: v.top?.name ?? "—", note: v.top.map { "\(percent($0.share))% of tokens" } ?? "")) }
        else if today == nil {
            all.append(Stat(label: "Cached", value: v.total.tokens > 0 ? "\(percent(Double(v.total.cached) / Double(v.total.tokens)))%" : "—", note: "of tokens"))
        } else { all.append(Stat(label: "Requests", value: v.total.requests.formatted(), note: lastDays(days))) }
        return all
    }

    // MARK: A bucket's label

    /// A bucket's start on the server's clock ("2026-12-17T00:00"), read as it is: never through this
    /// Mac's time zone.
    static func localDate(_ local: String) -> Date? {
        let p = local.split(whereSeparator: { "-T:".contains($0) }).compactMap { Int($0) }
        guard p.count >= 3 else { return nil }
        return utc.date(from: DateComponents(year: p[0], month: p[1], day: p[2]))
    }
    private static let utc: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = .gmt; return c }()
    private static func format(_ local: String, _ template: String, _ locale: Locale) -> String {
        guard let d = localDate(local) else { return local }
        let f = DateFormatter()
        f.locale = locale; f.timeZone = .gmt; f.calendar = utc
        f.setLocalizedDateFormatFromTemplate(template)
        return f.string(from: d)
    }

    static func label(_ b: Bar, unit: String, days: Int, locale: Locale = .current) -> String {
        switch unit {
        case "hour": return String(b.local.dropFirst(11).prefix(5))
        case "month": return format(b.local, "MMM", locale)
        default: return b.now ? "Today" : format(b.local, days <= 7 ? "EEE d" : "d MMM", locale)
        }
    }
    static func title(_ b: Bar, unit: String, locale: Locale = .current) -> String {
        unit == "hour" ? String(b.local.dropFirst(11).prefix(5)) : format(b.local, unit == "month" ? "MMMM yyyy" : "EEE d MMM", locale)
    }
}

/// The models' short names, as the contract's "Model picker" gives them, for grouping one model's
/// use across accounts.
struct UsageNames {
    private var names: [String: String] = [:]

    init(_ models: [LLMModel]) {
        var having: [String: Int] = [:]
        func key(_ m: LLMModel) -> String { Self.short(m).lowercased() + "|" + m.providerID }
        for m in models { having[key(m), default: 0] += 1 }
        // (two of one account that read the same show their ids; never in place of the user's own name)
        for m in models { names[m.id] = having[key(m)]! > 1 && m.caps.labelUser.isEmpty ? m.name : Self.short(m) }
    }

    func name(_ id: String) -> String { names[id] ?? Self.short(id: id, label: "") }
    static func short(_ m: LLMModel) -> String { ModelNames.shortName(m) }
    static func short(id: String, label: String) -> String { ModelNames.shortName(id: id, label: label, own: "") }
}
