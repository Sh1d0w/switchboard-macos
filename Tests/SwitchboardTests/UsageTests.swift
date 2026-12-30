import Foundation
import Testing
@testable import Switchboard

/// Settings → Usage: the desktop's usage.js and its settings tests, as arithmetic on the report.
@Suite struct UsageTests {
    static let hour: Int64 = 3_600_000
    static let now: Int64 = 1_798_029_120_000

    static func row(_ bucket: Int, _ project: String, _ account: String, _ model: String, _ tokens: Double, _ cost: Double, _ requests: Int) -> JSON {
        ["bucket": .num(bucket), "project_id": .string(project), "provider_id": .string(account), "model_id": .string("\(account)/\(model)"),
         "input": 0, "output": 0, "cached": .number(tokens), "cache_write": 0, "tokens": .number(tokens), "cost": .number(cost), "requests": .num(requests)]
    }
    static let plan: JSON = [
        "provider_id": "sub", "name": "Claude Personal", "read_at": .num64(now - 2 * 60000), "tokens_5h": 29_900_000, "tokens_7d": 60_000_000,
        "windows": [["key": "5h", "used_percent": 42, "resets_at": .num64(now + 2 * hour + 30000), "length": .num64(5 * hour)],
                    ["key": "7d", "used_percent": 88.6, "resets_at": .num64(now + 42 * hour), "length": .num64(168 * hour)]]]
    /// The desktop's usagePaneFiltersAndPlans report.
    static func report(complete: Bool = true, plan: JSON = plan, chatgpt: JSON = .null, days: Int = 7) -> JSON {
        let rows = [row(0, "p", "sub", "claude-opus-5-6", 40e6, 0, 100), row(6, "p", "sub", "claude-haiku-5-5", 20e6, 0, 60),
                    row(6, "q", "api", "claude-opus-5-6", 30e6, 12.5, 40), row(6, "q", "gone", "claude-opus-5-6", 10e6, 1, 5)]
        return ["days": .num(days), "bucket": "day", "now": .num64(now), "rows": .array(rows),
                "buckets": .array((0..<7).map { i in ["start": .num64(now - Int64(6 - i) * 24 * hour - hour), "local": .string("2026-12-\(17 + i)T00:00")] }),
                "today": .array(Array(rows[1...])), "plans": [plan], "chatgpt_plan": chatgpt,
                "previous": ["complete": .bool(complete), "rows": [row(0, "p", "sub", "claude-opus-5-6", 80e6, 0, 1)]]]
    }
    static func view(_ f: UsageLogic.Filter = .init(), _ m: UsageLogic.Metric = .tokens, _ j: JSON = report()) -> UsageLogic.View {
        UsageLogic.view(UsageReport(j), f, name: UsageNames([]).name, isPlan: { $0 == "sub" }, wanted: m)
    }

    @Test func atAGlance() {
        let v = Self.view()
        let s = UsageLogic.stats(v, days: 7, models: [])
        #expect(s.map(\.value) == ["100.0M", "60.0M", "$13.50", "Opus 5.6"])
        #expect(s.map(\.note) == ["25% more than the 7 days before", "105 requests", "$13.50 today", "80% of tokens"])
        #expect(!v.filtered && v.order == ["sub", "api", "gone"] && v.series.count == 7 && v.peak == 60e6)
        #expect(v.series[6].now && !v.series[5].now && v.series[6].parts.map(\.account) == ["sub", "api", "gone"])
    }

    @Test func aRowIsTheFilterForItself() {
        let v = Self.view(.init(accounts: ["sub"]), .cost)
        #expect(v.filtered && v.share == 0.6 && v.plan && v.total.tokens == 60_000_000)
        #expect(v.accounts.count == 3 && v.accounts.filter(\.shown).map(\.id) == ["sub"])  // (the others can still be added)
        #expect(v.models.map(\.id) == ["Opus 5.6", "Haiku 5.5"])
        #expect(v.order == ["sub", "api", "gone"])  // a filter never moves a colour
        #expect(v.metric == .tokens)  // nothing shown cost anything
        #expect(Self.view(.init(), .cost).metric == .cost)
        #expect(v.series[6].all == 60e6 && v.series[6].value == 20e6)
        let s = UsageLogic.stats(v, days: 7, models: [])
        #expect(s[2] == .init(label: "API cost", value: "None", note: "covered by the plan"))
        #expect(UsageLogic.costText(v.accounts.first { $0.id == "sub" }!) == "Plan")
        #expect(UsageLogic.costText(.init(id: "x", sum: .init())) == "—")
        #expect(UsageLogic.showing(accounts: ["Claude Personal"], models: [], share: v.share, days: 7) == "Showing Claude Personal, 60% of all tokens in these 7 days")

        let both = Self.view(.init(accounts: ["sub"], models: ["Haiku 5.5"]))
        #expect(both.share == 0.2 && both.accounts.map(\.id) == ["sub"] && both.models.count == 2)
        #expect(UsageLogic.stats(both, days: 7, models: ["Haiku 5.5"]).map(\.label) == ["Tokens, last 7 days", "Today so far", "API cost", "Requests"])
        #expect(UsageLogic.showing(accounts: ["a", "b", "c"], models: ["Opus 5.6"], share: 0.001, days: 365) == "Showing Opus 5.6 on 3 accounts, <1% of all tokens in these 12 months")
        // the plan limits follow the account, never the model
        #expect(both.plans.count == 1 && Self.view(.init(accounts: ["api"])).plans.isEmpty)
    }

    @Test func projectsOpenOnTheirModelsAndOperatorIsOne() {
        let j: JSON = ["days": 1, "now": 5, "rows": [
            ["project_id": "", "operator": true, "provider_id": "api", "model_id": "api/m", "tokens": 5, "requests": 1],
            ["project_id": "", "provider_id": "api", "model_id": "api/m", "tokens": 7, "requests": 1],
            ["project_id": "p", "provider_id": "api", "model_id": "api/m", "input": 1, "cache_write": 2, "cached": 3, "output": 4, "requests": 2]]]
        let v = Self.view(.init(), .tokens, j)
        #expect(v.projects.map(\.id) == ["p", "", " operator"] && v.projects[2].op && v.projects[0].sum.tokens == 10)
        #expect(v.projects[0].sum.input == 3 && v.projects[0].models.map(\.name) == ["m"] && v.today == nil && v.series.isEmpty)
    }

    @Test func thePeriodBefore() {
        #expect(Self.view(.init(), .tokens, Self.report(complete: false)).change == nil)
        #expect(UsageLogic.stats(Self.view(.init(), .tokens, Self.report(complete: false)), days: 7, models: [])[0].note == "205 requests")
        #expect(UsageLogic.changeText(0.004, days: 1) == "About the same as this time yesterday")
        #expect(UsageLogic.changeText(-0.304, days: 30) == "30% less than the 30 days before")
        #expect(UsageLogic.changeText(12, days: 7) == "Over 10 times the 7 days before")
        #expect(Self.view(.init(accounts: ["api"])).change == nil)  // nothing of it before
    }

    @Test func planWindows() {
        let p = UsageReport(Self.report()).plans[0]
        let w = UsageLogic.windows(p, now: Self.now)
        #expect(w.map(\.level) == [.ok, .warn] && w[1].percent == 88.6 && abs(w[1].passed - 0.75) < 0.001)
        #expect(UsageLogic.span(w[0].left) == "2 h 1 min" && UsageLogic.span(w[1].left) == "1 d 18 h")
        #expect(UsageLogic.planSource(p, now: Self.now) == "Reported by Anthropic, 2 min ago")
        #expect(UsageLogic.planNote(p, now: Self.now, modelFilter: true).hasPrefix("Limits count every model"))
        // the 5-hour one has reset since the reading
        let later = Self.now + 3 * Self.hour
        #expect(UsageLogic.windows(p, now: later)[0].reset && UsageLogic.windows(p, now: later)[0].level == .ok)
        #expect(UsageLogic.planSource(p, now: later) == "Last reading 3 h ago")
        // used up, then nothing read at all
        var one = p
        one.windows = [.init(key: "7d", percent: 97, resetsAt: Self.now + Self.hour, length: 168 * Self.hour, limited: true)]
        #expect(UsageLogic.windows(one, now: Self.now)[0].level == .bad)
        #expect(UsageLogic.planNote(one, now: Self.now, modelFilter: false).contains("move to their project's fallback model"))
        #expect(!UsageLogic.windows(one, now: Self.now + 2 * Self.hour)[0].limited)
        one.windows = []; one.readAt = 0
        #expect(UsageLogic.planSource(one, now: Self.now) == "No reading yet" && UsageLogic.planNote(one, now: Self.now, modelFilter: false).hasPrefix("Counted by Switchboard."))
    }

    @Test func chatGPTPlan() {
        #expect(UsageLogic.ChatGPT(["state": "limit", "consent": true]).text == "Usage limit reached")
        #expect(UsageLogic.ChatGPT(["state": "limit", "consent": false]).fix == "Confirm in Models")
        #expect(UsageLogic.ChatGPT(["state": "reconnect", "consent": false]).fix == "Reconnect")
        #expect(UsageLogic.ChatGPT(["state": "ok"]) == .working && UsageLogic.ChatGPT(["state": "ok"]).fix == nil)
        let j = Self.report(chatgpt: ["provider_id": "pv_g", "requests": 412])
        #expect(Self.view(.init(), .tokens, j).chatGPT["requests"].int == 412)
        #expect(!Self.view(.init(accounts: ["sub"]), .tokens, j).chatGPT.exists && !Self.view().chatGPT.exists)
    }

    @Test func bucketsReadTheServersClock() {
        let us = Locale(identifier: "en_US")
        func bar(_ l: String, now: Bool = false) -> UsageLogic.Bar { .init(start: 0, local: l, now: now) }
        #expect(UsageLogic.label(bar("2026-12-17T09:00"), unit: "hour", days: 1) == "09:00")
        #expect(UsageLogic.label(bar("2026-12-01T00:00"), unit: "month", days: 365, locale: us) == "Dec")
        #expect(UsageLogic.title(bar("2026-12-01T00:00"), unit: "month", locale: us) == "December 2026")
        #expect(UsageLogic.label(bar("2026-12-17T00:00"), unit: "day", days: 7, locale: us) == "Thu 17")
        #expect(UsageLogic.label(bar("2026-12-17T00:00", now: true), unit: "day", days: 7) == "Today")
    }

    @Test func chartStacksAndSkipsLabels() {
        let s = UsageChart.segments(Self.view().series)
        #expect(s.count == 4 && s[0].from == 0 && s[2].from == 20e6 && s[2].to == 50e6 && s[3].to == 60e6)
        #expect(UsageChart.labelled(7, slot: 90) == Array(0..<7))
        let month = UsageChart.labelled(30, slot: 20)
        #expect(month.last == 29 && month[0] == 2 && month.count == 10)
        #expect(UsageColors.color("e", ["a", "b", "c", "d", "e"]) == .gray && UsageColors.color("a", ["a"]) == .sbAccent)
    }

    @Test(arguments: [("claude-opus-5-6", "", "Opus 5.6"), ("claude-haiku-5-5-20260901", "Claude Haiku 5.5", "Haiku 5.5"),
                      ("claude-3-5-sonnet-20241022", "Claude Sonnet 3.5 (Old)", "Sonnet 3.5"), ("claude-opus-4-20250514", "", "Opus 4"),
                      ("anthropic/claude-opus-5.6", "Anthropic: Claude Opus 5.6", "Opus 5.6"),
                      ("anthropic/claude-opus-5.6:batch", "Anthropic: Claude Opus 5.6 (batch)", "Opus 5.6 (batch)"), ("openai/gpt-5", "", "gpt-5")])
    func shortNames(id: String, label: String, name: String) { #expect(UsageNames.short(id: id, label: label) == name) }

    @Test func twoOfOneAccountThatReadTheSame() {
        func m(_ p: String, _ n: String, own: String = "") -> LLMModel {
            LLMModel(["id": .string("\(p)/\(n)"), "provider_id": .string(p), "name": .string(n), "caps": ["label_user": .string(own)]])
        }
        let n = UsageNames([m("a", "claude-haiku-5-5-20260901"), m("a", "claude-haiku-5-5-20260801"), m("b", "claude-haiku-5-5"), m("b", "x", own: "Claude big: mine")])
        #expect(n.name("a/claude-haiku-5-5-20260901") == "claude-haiku-5-5-20260901" && n.name("b/claude-haiku-5-5") == "Haiku 5.5")
        #expect(n.name("b/x") == "Claude big: mine" && n.name("gone/claude-opus-5-6") == "Opus 5.6")
    }

    // MARK: Asking

    /// The desktop's usagePaneOfAnOlderServer.
    @MainActor @Test func anOlderServerHasTotalsAndSplits() async {
        let m = UsageModel()
        m.days = 365
        var asked: [String] = []
        await m.fetch(overTime: false) { path, q in
            asked.append(path + "?days=" + (q["days"] ?? ""))
            return [["project_id": "p", "model_id": "a/claude-opus-5-6", "input": 400000, "output": 310000, "cached": 1800000, "cache_write": 200000, "tokens": 2710000, "cost": 0, "requests": 120],
                    ["project_id": "p", "model_id": "b/gpt", "input": 128000, "output": 26000, "cached": 360000, "cache_write": 0, "cost": 0.49, "requests": 40]]
        }
        #expect(asked == ["/usage?days=30"] && m.days == 30)
        let v = UsageLogic.view(m.report!, .init(), name: UsageNames([]).name, isPlan: { _ in false }, wanted: .tokens)
        #expect(Fmt.tokens(v.total.tokens) == "3.2M" && Fmt.tokens(v.total.cached) == "2.2M" && Fmt.tokens(v.total.input) == "728k" && Fmt.tokens(v.total.output) == "336k")
        #expect(v.today == nil && v.change == nil && v.series.isEmpty && v.plans.isEmpty && v.order == ["a", "b"])
        #expect(UsageLogic.stats(v, days: 30, models: []).map(\.value) == ["3.2M", "160", "$0.49", "Opus 5.6"])
    }

    @MainActor @Test func anOlderAnswerNeverReplacesANewerOnes() async {
        let m = UsageModel()
        var out = false
        let (gate, open) = AsyncStream<Void>.makeStream()
        let slow = Task { @MainActor in
            await m.fetch(overTime: true) { _, _ in out = true; for await _ in gate { break }; return Self.report(days: 7) }
        }
        while !out { await Task.yield() }
        m.days = 30
        await m.fetch(overTime: true) { _, q in #expect(q["days"] == "30"); return Self.report(days: 30) }
        open.yield()
        await slow.value
        #expect(m.report?.days == 30)
        // the minute's own read that fails leaves what's shown; the user's says why
        await m.fetch(overTime: true, quiet: true) { _, _ in throw AppError.message("down") }
        #expect(m.report?.days == 30 && m.err.isEmpty)
        await m.fetch(overTime: true) { _, _ in throw AppError.message("down") }
        #expect(m.report == nil && m.err == "down")
        m.flip(account: "a"); m.flip(account: "b"); m.flip(account: "a")
        #expect(m.filter.accounts == ["b"])
    }

    @Test func billions() { #expect(Fmt.tokens(1_250_000_000) == "1.25B" && Fmt.tokens(999_400_000) == "999.4M") }
}
