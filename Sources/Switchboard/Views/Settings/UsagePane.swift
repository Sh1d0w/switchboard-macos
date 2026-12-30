import SwiftUI

/// Settings → Usage (SET-001): what the models used over a period, for every account and model or
/// the picked ones, and what is known of the plans' limits. One unfiltered report feeds the whole
/// page (UsageLogic filters it); an older server's page has the totals and splits only.
struct UsagePane: View {
    @Environment(AppStore.self) private var store
    @State private var model: UsageModel
    @State private var opened: Set<String> = []
    @State private var allAccounts = false
    @State private var allModels = false

    init(model: UsageModel? = nil) { _model = State(initialValue: model ?? UsageModel()) }

    static func rows(_ j: JSON) -> [UsageRow] { j.array.map(UsageRow.init) }

    private var overTime: Bool { store.whoami["usage_report"].bool }
    private var names: UsageNames { UsageNames(store.models) }
    private func provider(_ id: String) -> Provider? { store.providers.first { $0.id == id } }
    /// A Claude subscription, or the ChatGPT plan: used without a price.
    private func isPlan(_ id: String) -> Bool { ["claude-subscription", "chatgpt-plan"].contains(provider(id)?.kind) }
    private func accountName(_ id: String) -> String { provider(id)?.name ?? "Removed account" }
    private func accountKind(_ id: String) -> String {
        guard let p = provider(id) else { return "" }
        return isPlan(id) ? "Subscription" : p.hasKey ? "API key" : "No key"
    }
    private func projectName(_ l: UsageLogic.Line) -> String { l.op ? "Operator" : store.project(l.id)?.name ?? "Removed project" }

    var body: some View {
        let names = names
        let v = model.report.map { UsageLogic.view($0, model.filter, name: names.name, isPlan: isPlan, wanted: model.metric) }
        let some = v != nil && model.report?.rows.isEmpty == false
        let days = model.report?.days ?? model.days
        Form {
            Section {
                HStack(spacing: 12) {
                    Picker("Period", selection: $model.days) {
                        Text("Today").tag(1)
                        Text("7 days").tag(7)
                        Text("30 days").tag(30)
                        if overTime { Text("1 year").tag(365) }
                    }
                    .pickerStyle(.segmented).labelsHidden().fixedSize()
                    Spacer(minLength: 0)
                    if let v, some { filters(v, names) }
                }
                if let v, some, v.filtered {
                    HStack {
                        Label(UsageLogic.showing(accounts: model.filter.accounts.map(accountName), models: model.filter.models, share: v.share, days: days),
                              systemImage: "line.3.horizontal.decrease.circle.fill")
                        Spacer()
                        Button("Clear Filters") { model.filter = .init() }.controlSize(.small)
                    }
                }
                if !model.loaded { ProgressView().controlSize(.small).frame(maxWidth: .infinity) }
                if let v, some { stats(v, days: days) }
            }
            if let v {
                ForEach(v.plans) { p in UsagePlanSection(plan: p, now: model.now, modelFilter: !model.filter.models.isEmpty) }
                if v.chatGPT.exists { UsageChatGPTSection(plan: v.chatGPT, now: model.now, days: days) }
                if some {
                    if !v.series.isEmpty { chartSection(v, days: days) }
                    listsSection(v)
                    if !v.projects.isEmpty { projectsSection(v) }
                    if !v.filtered { kindsSection(v) }
                } else {
                    Section {
                        ContentUnavailableView {
                            Label(days == 1 ? "No usage today" : "No usage in the \(UsageLogic.lastDays(days))", systemImage: "gauge.with.dots.needle.0percent")
                        } description: {
                            Text("Tokens show up here as soon as agents use a model.")
                        } actions: {
                            if days < 30 { Button("Show the Last 30 Days") { model.days = 30 } }
                        }
                    }
                }
            }
            ErrorLine(text: $model.err)
        }
        .formStyle(.grouped)
        .task(id: "\(store.serverURL ?? "")|\(model.days)|\(overTime)") {
            guard let c = store.client else { return }
            func ask(_ path: String, _ q: [String: String]) async throws -> JSON { try await c.get(path, query: q) }
            await model.fetch(overTime: overTime, ask: ask)
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(60))
                if !Task.isCancelled { await model.fetch(overTime: overTime, quiet: true, ask: ask) }
            }
        }
        .task {
            // (the limits' countdown)
            while !Task.isCancelled { try? await Task.sleep(for: .seconds(15)); model.tick() }
        }
    }

    // MARK: Filters

    @ViewBuilder private func filters(_ v: UsageLogic.View, _ names: UsageNames) -> some View {
        let accounts = v.order + model.filter.accounts.filter { !v.order.contains($0) }
        let models = Set((model.report?.rows ?? []).map { names.name($0.model) } + model.filter.models).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        filterMenu("All accounts", "accounts", "key", accounts.map { ($0, accountName($0)) }, picked: model.filter.accounts,
                   flip: { model.flip(account: $0) }, clear: { model.filter.accounts = [] })
        filterMenu("All models", "models", "cpu", models.map { ($0, $0) }, picked: model.filter.models,
                   flip: { model.flip(model: $0) }, clear: { model.filter.models = [] })
    }

    private func filterMenu(_ all: String, _ several: String, _ symbol: String, _ options: [(String, String)], picked: [String],
                            flip: @escaping (String) -> Void, clear: @escaping () -> Void) -> some View {
        let title = picked.isEmpty ? all : picked.count == 1 ? options.first { $0.0 == picked[0] }?.1 ?? picked[0] : "\(picked.count) \(several)"
        return Menu {
            Toggle(all, isOn: Binding(get: { picked.isEmpty }, set: { _ in clear() }))
            Divider()
            ForEach(options, id: \.0) { id, name in
                Toggle(name, isOn: Binding(get: { picked.contains(id) }, set: { _ in flip(id) }))
            }
        } label: { Label(title, systemImage: symbol).lineLimit(1) }
            .frame(maxWidth: 170)
            .accessibilityLabel("Filter by \(several): \(title)")
    }

    // MARK: At a glance

    private func stats(_ v: UsageLogic.View, days: Int) -> some View {
        HStack(alignment: .top, spacing: 12) {
            ForEach(Array(UsageLogic.stats(v, days: days, models: model.filter.models).enumerated()), id: \.offset) { i, s in
                if i > 0 { Divider() }
                VStack(alignment: .leading, spacing: 4) {
                    Text(s.label).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    Text(s.value).font(i == 0 ? .title.weight(.semibold) : .title2.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.55)
                        .frame(height: 30, alignment: .leading)
                    Text(s.note).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .combine)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.vertical, 4)
    }

    // MARK: Over time

    private func chartSection(_ v: UsageLogic.View, days: Int) -> some View {
        let unit = model.report?.bucket ?? "day"
        return Section {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                legend(v)
                Spacer(minLength: 0)
                Picker("Measure", selection: Binding(get: { v.metric }, set: { model.metric = $0 })) {
                    Text("Tokens").tag(UsageLogic.Metric.tokens)
                    if v.total.cost > 0 { Text("API cost").tag(UsageLogic.Metric.cost) }
                    Text("Requests").tag(UsageLogic.Metric.requests)
                }
                .pickerStyle(.segmented).labelsHidden().controlSize(.small).fixedSize()
            }
            UsageChart(series: v.series, peak: v.peak, ghost: v.filtered, unit: unit, days: days, metric: v.metric,
                       color: { UsageColors.color($0, v.order) }, name: accountName)
        } header: { Text(unit == "hour" ? "Per hour" : unit == "month" ? "Per month" : "Per day") }
    }

    private func legend(_ v: UsageLogic.View) -> some View {
        let used = Set(v.series.flatMap { $0.parts.map(\.account) })
        let shown = v.order.filter(used.contains)
        let one = model.filter.models.count == 1 && shown.count == 1 ? model.filter.models[0] + " on " : ""
        let named = shown.filter { (v.order.firstIndex(of: $0) ?? 0) < UsageColors.tints.count }
        var keys = named.map { (UsageColors.color($0, v.order), one + accountName($0)) }
        if shown.count > named.count { keys.append((.gray, "Other accounts")) }
        if v.filtered { keys.append((Color.secondary.opacity(0.35), "Everything else")) }
        return HStack(spacing: 12) {
            ForEach(Array(keys.enumerated()), id: \.offset) { _, k in
                HStack(spacing: 5) { Circle().fill(k.0).frame(width: 8, height: 8); Text(k.1).lineLimit(1) }
            }
        }
        .font(.caption).foregroundStyle(.secondary)
    }

    // MARK: Where it went

    private func listsSection(_ v: UsageLogic.View) -> some View {
        let color = { UsageColors.color($0, v.order) }
        return Section {
            HStack(alignment: .top, spacing: 20) {
                UsageList(title: model.filter.models.count == 1 ? "Accounts using \(model.filter.models[0])" : "By account", rows: v.accounts,
                          picking: !model.filter.accounts.isEmpty, open: $allAccounts, name: { accountName($0.id) }, note: { accountKind($0.id) }, color: color) { model.flip(account: $0) }
                Divider()
                UsageList(title: model.filter.accounts.count == 1 ? "Models on \(accountName(model.filter.accounts[0]))" : "By model", rows: v.models,
                          picking: !model.filter.models.isEmpty, open: $allModels, name: \.id, note: { _ in "" }, color: color) { model.flip(model: $0) }
            }
            .padding(.vertical, 4)
        }
    }

    private func figures(_ l: UsageLogic.Line, strong: Bool) -> some View {
        Group {
            Text(Fmt.tokens(l.sum.tokens)).fontWeight(strong ? .semibold : .regular)
            Text(l.sum.requests.formatted()).foregroundStyle(.secondary)
            Text(UsageLogic.costText(l)).foregroundStyle(.secondary)
        }
        .monospacedDigit().frame(width: 72, alignment: .trailing)
    }

    private func projectsSection(_ v: UsageLogic.View) -> some View {
        let longest = Double(v.projects.map(\.sum.tokens).max() ?? 0)
        let color = { UsageColors.color($0, v.order) }
        return Section {
            ForEach(v.projects) { p in
                let open = opened.contains(p.id)
                VStack(alignment: .leading, spacing: 8) {
                    Button { if open { opened.remove(p.id) } else { opened.insert(p.id) } } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary).rotationEffect(.degrees(open ? 90 : 0))
                            Text(projectName(p)).lineLimit(1).frame(width: 150, alignment: .leading)
                            UsageBar(parts: p.parts, of: longest, color: color)
                            figures(p, strong: true)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint(open ? "Hides its models" : "Shows its models")
                    if open {
                        ForEach(p.models) { m in
                            HStack(spacing: 8) {
                                Circle().fill(color(m.account)).frame(width: 8, height: 8)
                                Text("\(m.name)  ·  \(accountName(m.account))").foregroundStyle(.secondary).lineLimit(1)
                                Spacer(minLength: 0)
                                figures(m, strong: false)
                            }
                            .padding(.leading, 20)
                        }
                    }
                }
            }
        } header: {
            HStack(spacing: 8) {
                Text("By project")
                Spacer()
                ForEach(["Tokens", "Requests", "API cost"], id: \.self) { Text($0).font(.caption).foregroundStyle(.secondary).frame(width: 72, alignment: .trailing) }
            }
        }
    }

    // MARK: What the tokens were, and where costs come from

    private func kindsSection(_ v: UsageLogic.View) -> some View {
        let kinds: [(String, Int64, Color)] = [("Cached", v.total.cached, .secondary.opacity(0.4)), ("Input", v.total.input, .secondary), ("Output", v.total.output, .primary)]
        let plans = v.order.filter(isPlan).map(accountName)
        return Section {
            if v.total.tokens > 0 {
                VStack(alignment: .leading, spacing: 8) {
                    UsageBar(parts: kinds.filter { $0.1 > 0 }.map { UsageLogic.Part(account: $0.0, value: Double($0.1)) }, of: Double(v.total.tokens), height: 10) { k in
                        kinds.first { $0.0 == k }?.2 ?? .gray
                    }
                    HStack(spacing: 16) {
                        ForEach(kinds, id: \.0) { k in
                            HStack(spacing: 5) { Circle().fill(k.2).frame(width: 8, height: 8); Text("\(k.0) \(Fmt.tokens(k.1))").monospacedDigit() }
                        }
                        Spacer()
                        Text("Cached tokens are context read again, at a fraction of the input price").foregroundStyle(.secondary)
                    }
                    .font(.caption)
                }
            }
            HStack {
                Text("API cost uses the prices set on each model when it was used."
                     + (plans.count == 1 ? " \(plans[0]) is covered by its plan." : plans.count > 1 ? " \(plans.joined(separator: ", ")) are covered by their plans." : ""))
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Set Prices", systemImage: "tag") { store.settingsPane = "models" }
            }
        } header: { if v.total.tokens > 0 { Text("What the tokens were") } }
    }
}

/// Accounts or models with their share of the tokens: each row is the filter for itself.
private struct UsageList: View {
    let title: String
    let rows: [UsageLogic.Line]
    /// This list's own filter is on: the rows say "Shown" or "Add" in place of a share.
    let picking: Bool
    @Binding var open: Bool
    let name: (UsageLogic.Line) -> String
    let note: (UsageLogic.Line) -> String
    let color: (String) -> Color
    let flip: (String) -> Void
    static let most = 6

    var body: some View {
        let longest = Double(rows.map(\.sum.tokens).max() ?? 0), total = rows.reduce(0) { $0 + $1.sum.tokens }
        VStack(alignment: .leading, spacing: 10) {
            Text(title).fontWeight(.semibold).lineLimit(1)
            ForEach(open ? rows : Array(rows.prefix(Self.most))) { r in
                let off = picking && !r.shown
                Button { flip(r.id) } label: {
                    VStack(alignment: .leading, spacing: 5) {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text(name(r)).lineLimit(1).foregroundStyle(off ? .secondary : .primary)
                            Text(note(r)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            Spacer(minLength: 4)
                            Text(Fmt.tokens(r.sum.tokens)).monospacedDigit().fontWeight(off ? .regular : .semibold).foregroundStyle(off ? .secondary : .primary)
                            Text(picking ? (r.shown ? "Shown" : "Add") : "\(UsageLogic.percent(total > 0 ? Double(r.sum.tokens) / Double(total) : 0))%")
                                .font(.caption).monospacedDigit().foregroundStyle(.secondary).frame(width: 40, alignment: .trailing)
                        }
                        UsageBar(parts: r.parts, of: longest, color: off ? { _ in .secondary.opacity(0.4) } : color)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(r.shown ? .isSelected : [])
                .help(r.shown ? "Take it out of the filter" : "Show only this, or add it to what's shown")
            }
            if rows.count > Self.most {
                Button(open ? "Show Fewer" : "Show \(rows.count - Self.most) More") { open.toggle() }.buttonStyle(.link).font(.caption)
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }
}

/// A Claude subscription's limits as Anthropic last reported them. Only the windows a reply named
/// are drawn, and never a percentage from Switchboard's own token counts.
struct UsagePlanSection: View {
    let plan: UsageReport.Plan
    let now: Int64
    /// The page shows some models only (the limits count them all).
    let modelFilter: Bool

    var body: some View {
        let ws = UsageLogic.windows(plan, now: now), stale = ws.contains(where: \.reset)
        Section {
            if plan.readAt > 0 {
                if !ws.isEmpty { HStack(alignment: .top, spacing: 28) { ForEach(ws, id: \.key) { window($0) } }.padding(.vertical, 2) }
            } else {
                HStack(spacing: 20) {
                    UsageFigure(value: Fmt.tokens(plan.tokens5h), label: "tokens in the last 5 hours")
                    UsageFigure(value: Fmt.tokens(plan.tokens7d), label: "in 7 days")
                }
            }
            let note = UsageLogic.planNote(plan, now: now, modelFilter: modelFilter)
            if !note.isEmpty { Text(note).font(.caption).foregroundStyle(.secondary) }
        } header: {
            HStack {
                Text("\(plan.name) plan limits")
                Spacer()
                Label(UsageLogic.planSource(plan, now: now), systemImage: plan.readAt <= 0 ? "circle.dashed" : stale ? "clock.arrow.circlepath" : "checkmark.circle")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func window(_ w: UsageLogic.PlanWindow) -> some View {
        let tint: Color = w.level == .bad ? .sbRed : w.level == .warn ? .sbYellow : .sbAccent
        let title = w.key == "5h" ? "5-hour window" : "Weekly window"
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(title).foregroundStyle(.secondary)
                Spacer()
                if w.reset { Text("Reset \(UsageLogic.clock(w.resetsAt, now: now))").foregroundStyle(.secondary) } else {
                    if w.level != .ok { Image(systemName: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(tint) }
                    // (no rounding up to a limit that isn't reached)
                    Text("\(Int(w.percent.rounded(.down)))%").font(.title3.weight(.semibold)).monospacedDigit()
                    Text("used").font(.caption).foregroundStyle(.secondary)
                }
            }
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(.quaternary).frame(height: 8)
                    if !w.reset {
                        Capsule().fill(tint).frame(width: g.size.width * min(1, max(0, w.percent / 100)), height: 8)
                        RoundedRectangle(cornerRadius: 1).fill(.primary).frame(width: 2, height: 14).offset(x: g.size.width * w.passed - 1)
                    }
                }
                .frame(height: 14)
            }
            .frame(height: 14)
            HStack {
                Text(w.reset ? "A new reading comes with the next request" : "Resets \(UsageLogic.clock(w.resetsAt, now: now))").lineLimit(1)
                Spacer()
                if !w.reset { Text("in \(UsageLogic.span(w.left))") }
            }
            .font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }
}

private struct UsageFigure: View {
    let value: String, label: String
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(value).font(.title3.weight(.semibold)).monospacedDigit()
            Text(label).foregroundStyle(.secondary)
        }
    }
}

/// The ChatGPT plan's part: OpenAI tells an app only that a limit was reached, so there is no
/// share, window or reset time to show.
struct UsageChatGPTSection: View {
    @Environment(AppStore.self) private var store
    let plan: JSON
    let now: Int64
    let days: Int

    var body: some View {
        let state = UsageLogic.ChatGPT(plan)
        Section {
            HStack(spacing: 20) {
                UsageFigure(value: plan["requests"].int64.formatted(), label: plan["requests"].int64 == 1 ? "request" : "requests")
                UsageFigure(value: Fmt.tokens(plan["tokens"].int64), label: "tokens " + (days == 1 ? "today" : "in the \(UsageLogic.lastDays(days))"))
            }
            if plan["last_limit_at"].int64 > 0 { Text("Last hit a limit \(UsageLogic.clock(plan["last_limit_at"].int64, now: now)).") }
            HStack {
                Text("Counted by Switchboard. OpenAI doesn't tell apps how much of a plan is used or when a limit ends.").font(.caption).foregroundStyle(.secondary)
                Spacer()
                if let fix = state.fix { Button(fix) { store.settingsPane = "models" } }
                else if !plan["usage_url"].string.isEmpty {
                    Button("Manage Usage", systemImage: "arrow.up.forward.square") { store.openExternal(plan["usage_url"].string) }
                }
            }
        } header: {
            HStack {
                Text(plan["name"].string)
                Spacer()
                Label { Text(state.text).foregroundStyle(.secondary) } icon: {
                    Image(systemName: state == .lost ? "powerplug" : state == .unconfirmed ? "questionmark.circle" : state == .limited ? "gauge.with.dots.needle.100percent" : "checkmark.circle")
                        .foregroundStyle(state == .lost ? .sbRed : state == .working ? .sbGreen : .sbYellow)
                }
                .font(.caption)
            }
        }
    }
}
