import SwiftUI

/// The Dashboard (CHAT-011): one page over every project, or one from the scope menu. It
/// stands in place of the chat; picking a chat, Esc or ⇧⌘H again leaves it.
struct DashboardView: View {
    @Environment(AppStore.self) private var store
    @State private var model = DashboardModel()
    @State private var width: CGFloat = 1000

    // MARK: Data

    private var allChats: [ChatThread] { store.threads.values.filter { !$0.archived } }
    private var chats: [ChatThread] { model.scope.isEmpty ? allChats : allChats.filter { $0.projectID == model.scope } }
    private var everyScoped: [ChatThread] {
        model.scope.isEmpty ? Array(store.threads.values) : store.threads.values.filter { $0.projectID == model.scope }
    }
    private var inbox: [InboxItem] { store.inbox.filter { model.scope.isEmpty || $0.projectID == model.scope } }
    private var autos: [Automation] { store.automations.filter { model.scope.isEmpty || $0.projectID == model.scope } }
    private var dayStart: Int64 { ScreensLogic.dayStart(model.now) }
    private var nowMS: Int64 { Int64(model.now.timeIntervalSince1970 * 1000) }

    private func state(_ t: ChatThread) -> AgentState { ScreensLogic.boardState(store.stateOf(t)) }
    private func projectName(_ id: String) -> String {
        store.project(id).map { $0.name.isEmpty ? $0.id : $0.name } ?? id
    }

    /// Working, then needing you, then queued (the desktop's order), newest activity first in each.
    private var activeChats: [ChatThread] {
        let order: [AgentState] = [.working, .needs, .queued]
        return order.flatMap { s in chats.filter { state($0) == s }.sorted { $0.updated > $1.updated } }
    }

    var body: some View {
        let board = ScreensLogic.board(live: chats.map { ($0, state($0)) }, every: everyScoped, dayStart: dayStart)
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                header(board)
                tiles(board)
                // the feed | on it now | needs you, tasks, machines: one fixed height, each scrolling
                // inside itself, so the row never grows with what they hold (stacked when narrow)
                if width >= 1200 {
                    HStack(alignment: .top, spacing: 12) {
                        feedCard.frame(maxWidth: .infinity)
                        onItNow.frame(maxWidth: .infinity)
                        ScrollView { rightColumn }.scrollIndicators(.never).frame(width: 360)
                    }
                    .frame(height: Self.rowH)
                    HStack(alignment: .top, spacing: 12) {
                        automationsCard.frame(maxWidth: .infinity)
                        pullsCard.frame(maxWidth: .infinity)
                        todayCard.frame(maxWidth: .infinity)
                    }
                } else if width >= 900 {
                    HStack(alignment: .top, spacing: 12) {
                        feedCard.frame(maxWidth: .infinity)
                        onItNow.frame(maxWidth: .infinity)
                    }
                    .frame(height: Self.rowH)
                    rightColumn
                    HStack(alignment: .top, spacing: 12) {
                        automationsCard.frame(maxWidth: .infinity)
                        pullsCard.frame(maxWidth: .infinity)
                        todayCard.frame(maxWidth: .infinity)
                    }
                } else {
                    feedCard.frame(height: Self.rowH)
                    onItNow.frame(height: Self.rowH)
                    rightColumn
                    automationsCard
                    pullsCard
                    todayCard
                }
            }
            .padding(.horizontal, 28).padding(.vertical, 24)
        }
        // The page asks the split view for no width of its own, and a new width changes the layout
        // after the window's layout pass, not inside it: changing the split view's minimum while
        // AppKit updates constraints (the window leaving full screen, from the wide layout's fixed
        // column) raised an exception that ended the app.
        .frame(minWidth: 0, maxWidth: .infinity)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { w in
            DispatchQueue.main.async { if width != w { width = w } }
        }
        .accentBackdrop()
        .background {
            Button("Leave the Dashboard") { store.showDashboard = false }
                .keyboardShortcut(.cancelAction)
                .opacity(0).frame(width: 0, height: 0).accessibilityHidden(true)
        }
        // (again once the store connects or the projects change: the page may show before either)
        .task(id: "\(store.connected)|" + store.projects.map(\.id).joined(separator: ",")) { await model.refresh(store) }
        // the feed's page for the scope: again on a reconnect (which reloads rather than replays)
        .task(id: "\(store.connected)|\(store.whoami["feed"].bool)|\(model.scope)") {
            if store.connected { await store.feed.load(store, scope: model.scope) }
        }
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(30))
                model.now = Date()
            }
        }
        .onChange(of: model.scope) { Task { await model.refresh(store) } }
        .onChange(of: store.threads.count) { model.loadTodos(store) }
        .onChange(of: store.inbox.count) { model.loadTodos(store) }
        .navigationTitle("Dashboard")
    }

    // MARK: Header

    private func header(_ b: ScreensLogic.Board) -> some View {
        HStack(alignment: .bottom, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(model.now.formatted(.dateTime.weekday(.wide).day().month(.wide)).uppercased())
                    .font(.caption.weight(.semibold)).tracking(1.2).foregroundStyle(.tint)
                Text("Dashboard").font(.largeTitle.bold())
                Text(ScreensLogic.headline(greeting: ScreensLogic.greeting(hour: Calendar.current.component(.hour, from: model.now)),
                                           needs: b.needs, working: b.working))
                    .foregroundStyle(.secondary)
            }
            Spacer()
            scopeMenu
            Button { Task { await model.refresh(store) } } label: {
                Label(model.now.formatted(date: .omitted, time: .shortened), systemImage: "arrow.clockwise")
                    .monospacedDigit()
            }
            .help("Reload the dashboard")
            .accessibilityLabel("Reload the dashboard")
        }
    }

    private var scopeMenu: some View {
        Menu {
            Section("Show work from") {
                scopeItem(id: "", name: "All projects")
                ForEach(store.projects) { p in scopeItem(id: p.id, name: p.name.isEmpty ? p.id : p.name) }
            }
        } label: {
            Label(model.scope.isEmpty ? "All projects" : projectName(model.scope),
                  systemImage: model.scope.isEmpty ? "square.stack.3d.up" : "folder")
        }
        .fixedSize()
        .tint(model.scope.isEmpty ? nil : .sbAccent)
        .help("Show work from every project, or one")
    }

    private func scopeItem(id: String, name: String) -> some View {
        let cs = id.isEmpty ? allChats : allChats.filter { $0.projectID == id }
        let working = cs.filter { state($0) == .working }.count
        let needs = cs.filter { state($0) == .needs }.count
        var extra: [String] = []
        if working > 0 { extra.append("\(working) working") }
        if needs > 0 { extra.append("\(needs) need you") }
        return Button {
            model.scope = id
        } label: {
            if model.scope == id { Image(systemName: "checkmark") }
            Text(name)
            if !extra.isEmpty { Text(extra.joined(separator: " · ")) }
        }
    }

    // MARK: Status board

    private func tiles(_ b: ScreensLogic.Board) -> some View {
        HStack(spacing: 12) {
            StatTile(n: b.working, label: "working", state: .working)
            StatTile(n: b.needs, label: "need you", state: .needs)
            StatTile(n: b.queued, label: "queued", state: .queued)
            StatTile(n: b.idle, label: "idle", state: .idle)
            StatTile(n: b.doneToday, label: "done today", state: .done)
        }
    }

    static let rowH: CGFloat = 440

    private var feedCard: some View {
        FeedCard(scope: model.scope, now: model.now, projectName: projectName)
    }

    // MARK: On it now

    private var onItNow: some View {
        let active = activeChats
        let finished = active.count < 8 ? Array(ScreensLogic.finishedToday(everyScoped, dayStart: dayStart).prefix(8 - active.count)) : []
        return DashCard(title: "On it now", symbol: "waveform.path.ecg", count: active.count, scrolls: true,
                        more: active.isEmpty ? nil : "Open chat", onMore: { if let f = active.first { store.openChat(f.id) } },
                        empty: active.isEmpty && finished.isEmpty, emptyText: "No agent at work", emptySymbol: "cpu") {
            ForEach(active.prefix(8)) { t in
                DashRow(action: { store.openChat(t.id) }) { chatRow(t, state: state(t)) }
            }
            if !finished.isEmpty {
                HStack(spacing: 8) {
                    Text("finished today").font(.caption.monospaced()).foregroundStyle(.secondary)
                    VStack { Divider() }
                }
                .padding(.horizontal, 8).padding(.top, active.isEmpty ? 2 : 10)
                ForEach(finished) { t in
                    DashRow(action: { store.openChat(t.id) }) { chatRow(t, state: .done) }
                }
            }
        }
    }

    private func chatRow(_ t: ChatThread, state st: AgentState) -> some View {
        let todos = store.todos[t.id] ?? []
        let done = todos.filter(\.isDone).count
        let current = todos.first { $0.status == "in_progress" }?.content ?? ""
        let act = st == .working ? store.activity[t.id] : nil
        let line = st == .done ? "" : !current.isEmpty ? current
            : act.map { $0.stage + ($0.subject.isEmpty ? "" : " · " + $0.subject) } ?? ""
        return HStack(spacing: 10) {
            HStack(spacing: 6) {
                StateGlyph(state: st)
                Text(st.word).font(.caption).foregroundStyle(tone(st))
            }
            .frame(width: 92, alignment: .leading)
            VStack(alignment: .leading, spacing: 3) {
                Text(store.chatLabel(t)).fontWeight(st == .done ? .regular : .medium).lineLimit(1)
                if !line.isEmpty { Text(line).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                if !todos.isEmpty && st != .done {
                    ProgressView(value: Double(done), total: Double(todos.count))
                        .tint(tone(st)).frame(maxWidth: 260)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if !t.role.isEmpty { DashTag(text: t.role, tone: .sbPurple) }
            DashTag(text: projectName(t.projectID), tone: .sbTeal)
            Text(Steps.ago(t.updated, now: nowMS)).font(.caption.monospaced()).foregroundStyle(.secondary)
                .frame(minWidth: 34, alignment: .trailing)
        }
        .padding(.vertical, todos.isEmpty ? 4 : 6)
    }

    private func tone(_ s: AgentState) -> Color {
        switch s {
        case .working, .starting: return .sbAccent
        case .needs, .error: return .sbRed
        case .queued: return .sbYellow
        case .done: return .sbGreen
        default: return .secondary
        }
    }

    // MARK: Right column

    private var rightColumn: some View {
        VStack(spacing: 12) {
            needsYouCard
            tasksCard
            machinesCard
        }
    }

    private var needsYouCard: some View {
        DashCard(title: "Needs you", symbol: "tray.full", tint: .sbRed, count: inbox.count,
                 more: "Inbox (⌘I)", onMore: { store.showInbox = true },
                 empty: inbox.isEmpty, emptyText: "Nothing waiting on you", emptySymbol: "checkmark.circle") {
            ForEach(inbox.prefix(4)) { item in
                let look = ScreensLogic.inboxLook(kind: item.kind)
                let tint: Color = item.kind == "question" ? .sbRed : .sbOrange
                DashRow(action: { store.showInbox = true }) {
                    HStack(spacing: 10) {
                        Image(systemName: look.symbol).foregroundStyle(tint)
                            .frame(width: 26, height: 26).background(tint.opacity(0.14), in: RoundedRectangle(cornerRadius: 6))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(ScreensLogic.inboxTitle(kind: item.kind, bodyText: item.bodyText, body: item.body))
                                .font(.callout.weight(.medium)).lineLimit(1)
                            Text(where_(item) + " · " + Steps.ago(item.created, now: nowMS))
                                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        Text(look.action).font(.caption.weight(.semibold))
                            .padding(.horizontal, 8).padding(.vertical, 3)
                            .background(Color.sbAccent.opacity(0.14), in: RoundedRectangle(cornerRadius: 5))
                            .foregroundStyle(.tint)
                    }
                    .padding(.vertical, 3)
                }
            }
        }
    }

    private func where_(_ item: InboxItem) -> String {
        if let t = store.threads[item.threadID] { return store.chatLabel(t) }
        return projectName(item.projectID)
    }

    private var tasksCard: some View {
        let flight = chats.filter { t in
            let todos = store.todos[t.id] ?? []
            return !todos.isEmpty && todos.filter(\.isDone).count < todos.count
        }.sorted { $0.updated > $1.updated }
        return DashCard(title: "Tasks in flight", symbol: "checklist", count: flight.count,
                        empty: flight.isEmpty, emptyText: "No task lists running", emptySymbol: "list.bullet") {
            ForEach(flight.prefix(4)) { t in
                let todos = store.todos[t.id] ?? []
                let done = todos.filter(\.isDone).count
                DashRow(action: { store.openChat(t.id) }) {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(store.chatLabel(t)).font(.callout).lineLimit(1)
                            Spacer()
                            Text("\(done)/\(todos.count)").font(.caption.monospaced().weight(.semibold)).foregroundStyle(.tint)
                        }
                        ProgressView(value: Double(done), total: Double(todos.count))
                    }
                    .padding(.vertical, 4)
                }
            }
        }
    }

    private var machinesCard: some View {
        let ms = store.machines
        return DashCard(title: "Machines", symbol: "server.rack", tint: .sbTeal,
                        countText: ms.isEmpty ? nil : "\(ms.filter(\.online).count)/\(ms.count)",
                        empty: ms.isEmpty, emptyText: "No machines yet", emptySymbol: "externaldrive") {
            ForEach(ms) { m in MachineRow(machine: m, usage: model.machUsage[m.id],
                                          chats: allChats.filter { $0.machineID == m.id }.count) }
        }
    }

    // MARK: Bottom row

    private var automationsCard: some View {
        DashCard(title: "Automations", symbol: "calendar.badge.clock", tint: .sbPurple, count: autos.count,
                 more: "Open (⇧⌘T)", onMore: { store.showAutomations = true },
                 empty: autos.isEmpty, emptyText: "No automations", emptySymbol: "calendar.badge.clock") {
            ForEach(autos.prefix(4)) { a in
                let running = !a.raw["running_thread"].string.isEmpty
                let failing = a.raw["failing"].bool
                let next = a.raw["next"].array.first?.int64 ?? 0
                DashRow(action: { store.showAutomations = true }) {
                    HStack(spacing: 10) {
                        Group {
                            if running { StateGlyph(state: .working) }
                            else { Image(systemName: failing ? "xmark.circle" : "clock").foregroundStyle(failing ? .sbRed : .secondary) }
                        }
                        .frame(width: 16)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(a.name).font(.callout.weight(.medium)).lineLimit(1)
                            Text(running ? "running now" : failing ? "last run failed" : a.raw["describe"].string)
                                .font(.caption.monospaced()).foregroundStyle(failing && !running ? .sbRed : .secondary).lineLimit(1)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        if next > 0 {
                            DashTag(text: "next " + Date(timeIntervalSince1970: Double(next) / 1000).formatted(date: .omitted, time: .shortened),
                                tone: .secondary, mono: true)
                        }
                    }
                    .padding(.vertical, 3)
                }
            }
        }
    }

    private var pullsFailedText: String {
        let names = model.pullsFailed.map { projectName($0) }
        return "Couldn't read the pull requests of " + (names.count <= 2 ? names.joined(separator: " and ") : "\(names.count) projects")
    }
    private var pullsEmptyText: String {
        if !model.pullsKnown { return "Loading pull requests…" }
        if !model.pullsFailed.isEmpty { return pullsFailedText }
        return "No pull requests"
    }

    private var pullsCard: some View {
        let sorted = ScreensLogic.sortPulls(model.pulls, state: { $0.pr.state }, number: { $0.pr.number })
        return DashCard(title: "Pull requests", symbol: "arrow.triangle.pull", tint: .sbGreen,
                        count: model.pulls.filter { $0.pr.state == "open" }.count,
                        empty: model.pulls.isEmpty, emptyText: pullsEmptyText,
                        emptySymbol: !model.pullsFailed.isEmpty ? "exclamationmark.triangle" : "arrow.triangle.pull") {
            if !model.pullsFailed.isEmpty && !model.pulls.isEmpty {
                Label(pullsFailedText, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption).foregroundStyle(.sbYellow).lineLimit(2)
                    .padding(.horizontal, 14).padding(.vertical, 4)
            }
            ForEach(sorted.prefix(6)) { p in
                let look = ScreensLogic.prLook(state: p.pr.state, draft: p.pr.draft)
                let checks = ScreensLogic.checksShort(p.pr.checks)
                DashRow(action: { if let u = URL(string: p.pr.url), !p.pr.url.isEmpty { store.openLink(u) } }) {
                    HStack(spacing: 10) {
                        Image(systemName: look.symbol).foregroundStyle(color(look.tone))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(p.pr.title).font(.callout.weight(.medium)).lineLimit(1)
                            HStack(spacing: 6) {
                                Text("\(projectName(p.projectID))#\(p.pr.number)").font(.caption.monospaced()).foregroundStyle(.secondary)
                                if !checks.isEmpty {
                                    Text("· " + checks).font(.caption)
                                        .foregroundStyle(p.pr.checks == "passing" ? .sbGreen : p.pr.checks == "failing" ? .sbRed : .secondary)
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        DashTag(text: look.text, tone: color(look.tone))
                    }
                    .padding(.vertical, 3)
                }
                .help(p.pr.url)
            }
        }
    }

    private func color(_ t: ScreensLogic.Tone) -> Color {
        switch t {
        case .ok: return .sbGreen
        case .bad: return .sbRed
        case .merged: return .sbPurple
        case .plain: return .secondary
        }
    }

    /// Server-wide, like Machines: not narrowed by the scope.
    private var todayCard: some View {
        let every = Array(store.threads.values)
        let tin = model.todayIn, tout = model.todayOut
        return DashCard(title: "Today", symbol: "bolt", tint: .sbYellow) {
            VStack(alignment: .leading, spacing: 12) {
                Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 12) {
                    GridRow {
                        Stat(value: ScreensLogic.fmtCost(model.todayCost), label: "cost today", tone: .sbAccent)
                        Stat(value: ScreensLogic.fmtTokens(tin + tout), label: "tokens")
                    }
                }
                VStack(spacing: 5) {
                    GeometryReader { g in
                        let share = tin + tout > 0 ? Double(tin) / Double(tin + tout) : 0
                        HStack(spacing: 0) {
                            Rectangle().fill(Color.sbTeal).frame(width: g.size.width * share)
                            Rectangle().fill(Color.sbPurple.opacity(tin + tout > 0 ? 0.7 : 0.15))
                        }
                        .clipShape(Capsule())
                    }
                    .frame(height: 4)
                    HStack {
                        Text("in " + ScreensLogic.fmtTokens(tin)).foregroundStyle(.sbTeal)
                        Spacer()
                        Text("out " + ScreensLogic.fmtTokens(tout)).foregroundStyle(.sbPurple)
                    }
                    .font(.caption.monospaced())
                }
                Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 12) {
                    GridRow {
                        Stat(value: "\(every.filter { $0.created >= dayStart }.count)", label: "chats started")
                        Stat(value: "\(model.todayRequests)", label: "model requests")
                    }
                    GridRow {
                        Stat(value: "\(store.machines.filter(\.online).count)", label: "machines online")
                        Stat(value: "\(ScreensLogic.finishedToday(every, dayStart: dayStart).count)", label: "chats finished")
                    }
                }
            }
            .padding(8)
        }
    }
}

// MARK: - Pieces

private struct StatTile: View {
    let n: Int
    let label: String
    let state: AgentState

    var body: some View {
        let lit = n > 0
        let tone: Color = switch state {
        case .working: .sbAccent
        case .needs: .sbRed
        case .queued: .sbYellow
        case .done: .sbGreen
        default: .secondary
        }
        VStack(alignment: .leading, spacing: 2) {
            Text("\(n)").font(.system(size: 32, weight: .bold, design: .rounded)).monospacedDigit()
                .foregroundStyle(lit ? AnyShapeStyle(tone.gradient) : AnyShapeStyle(.tertiary))
                .contentTransition(.numericText())
            Text(label).font(.callout.weight(.medium)).foregroundStyle(lit ? .primary : .secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16).padding(.vertical, 14)
        .overlay(alignment: .topTrailing) {
            Group {
                if state == .idle { Image(systemName: "circle") }
                else if state == .working && !lit { Circle().fill(Color.secondary.opacity(0.6)).frame(width: 7, height: 7) }
                else { StateGlyph(state: state) }
            }
            .font(.system(size: 16)).foregroundStyle(lit ? tone : .secondary.opacity(0.6))
            .opacity(lit || state == .idle ? 1 : 0.5)
            .padding(14)
        }
        .cardSurface(tint: lit ? tone : nil, stroke: lit && state == .needs ? tone.opacity(0.5) : nil)
        .overlay {
            // the bar follows the card's corners: drawn across the top, clipped to the card
            VStack(spacing: 0) {
                Rectangle().fill(lit ? AnyShapeStyle(tone.gradient) : AnyShapeStyle(Color.secondary.opacity(0.25))).frame(height: 3)
                Spacer(minLength: 0)
            }
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(n) \(label)")
    }
}

/// A Dashboard card: a header with its symbol, title, count and link, then rows (or, while
/// it has none, a quiet empty note).
private struct DashCard<Content: View>: View {
    let title: String
    let symbol: String
    var tint: Color = .sbAccent
    var countText: String? = nil
    var more: String? = nil
    var onMore: () -> Void = {}
    var empty = false
    var emptyText = "Nothing here yet"
    var emptySymbol = "circle.dashed"
    /// It fills the height it's given and its rows scroll inside it.
    var scrolls = false
    @ViewBuilder var content: Content

    init(title: String, symbol: String, tint: Color = .sbAccent, count: Int? = nil, scrolls: Bool = false, countText: String? = nil,
         more: String? = nil, onMore: @escaping () -> Void = {}, empty: Bool = false,
         emptyText: String = "Nothing here yet", emptySymbol: String = "circle.dashed", @ViewBuilder content: () -> Content) {
        self.title = title; self.symbol = symbol; self.tint = tint
        self.countText = countText ?? count.flatMap { $0 > 0 ? "\($0)" : nil }
        self.more = more; self.onMore = onMore; self.empty = empty; self.scrolls = scrolls
        self.emptyText = emptyText; self.emptySymbol = emptySymbol; self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 9) {
                IconTile(symbol: symbol, color: tint, size: 24)
                Text(title).font(.headline)
                if let c = countText, c != "0" {
                    Text(c).font(.caption.monospaced().weight(.semibold)).foregroundStyle(tint)
                        .padding(.horizontal, 5).padding(.vertical, 1)
                        .background(tint.opacity(0.16), in: RoundedRectangle(cornerRadius: 4))
                }
                Spacer()
                if let more {
                    Button(action: onMore) {
                        HStack(spacing: 4) { Text(more); Image(systemName: "arrow.right") }.font(.caption)
                    }
                    .buttonStyle(.borderless).foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 14).frame(height: 44)
            Divider()
            if empty {
                VStack(spacing: 8) {
                    SoftIcon(symbol: emptySymbol, color: tint, size: 38)
                    Text(emptyText).font(.caption).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity).padding(.vertical, 28)
            } else if scrolls {
                ScrollView {
                    VStack(alignment: .leading, spacing: 2) { content }.padding(8)
                }
            } else {
                VStack(alignment: .leading, spacing: 2) { content }.padding(8)
            }
            if scrolls { Spacer(minLength: 0) }
        }
        .cardSurface()
    }
}

/// A card's row: lit while the pointer is on it, a click acts (GlanceRow.qml).
private struct DashRow<Content: View>: View {
    let action: () -> Void
    @ViewBuilder var content: Content
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            content
                .padding(.horizontal, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .background(hover ? Color.sbAccent.opacity(0.1) : .clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
    }
}

private struct DashTag: View {
    let text: String
    var tone: Color = .secondary
    var mono = false
    var body: some View {
        Text(text).font(mono ? .caption.monospaced() : .caption).lineLimit(1)
            .padding(.horizontal, 6).padding(.vertical, 2)
            .foregroundStyle(tone)
            .background(tone.opacity(0.14), in: RoundedRectangle(cornerRadius: 4))
    }
}

private struct Stat: View {
    let value: String
    let label: String
    var tone: Color = .primary
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value).font(.system(size: 24, weight: .bold, design: .rounded)).monospacedDigit().foregroundStyle(tone)
            Text(label).font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct MachineRow: View {
    let machine: Machine
    let usage: JSON?
    let chats: Int

    var body: some View {
        let m = machine
        let outdated = m.raw["outdated"]
        let r = ScreensLogic.reading(usage ?? .null)
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Circle().fill(outdated.exists ? Color.sbYellow : m.online ? .sbGreen : .sbRed).frame(width: 7, height: 7)
                Text(m.name.isEmpty ? (m.raw["hostname"].string.isEmpty ? m.id : m.raw["hostname"].string) : m.name)
                    .font(.callout.monospaced().weight(.semibold)).lineLimit(1)
                Spacer()
                Text(chats == 1 ? "1 chat" : "\(chats) chats").font(.caption).foregroundStyle(.secondary)
                if !m.online || outdated.exists {
                    Text(outdated.exists ? (outdated["self_update"].bool ? "updating itself" : "outdated: update it by hand") : "offline")
                        .font(.caption.monospaced()).foregroundStyle(outdated.exists ? .sbYellow : .sbRed)
                }
            }
            if m.online {
                HStack(spacing: 8) {
                    meter("cpu", r.cpu, .sbAccent, text: "\(Int((r.cpu * 100).rounded()))%")
                    meter("mem", r.mem, .sbTeal, text: "\(Int((r.mem * 100).rounded()))%")
                    meter("disk", r.disk, r.diskLow ? .sbRed : .sbPurple, text: r.hasDisk ? "\(Int((r.disk * 100).rounded()))%" : "–", bad: r.diskLow)
                }
                .padding(.leading, 15)
            }
        }
        .padding(.horizontal, 8).padding(.vertical, 6)
        .help(m.online ? tip(r) : "")
    }

    private func meter(_ name: String, _ v: Double, _ c: Color, text: String, bad: Bool = false) -> some View {
        HStack(spacing: 4) {
            Text(name).font(.caption2.monospaced()).foregroundStyle(.secondary)
            ProgressView(value: max(0, min(1, v))).tint(c)
            Text(text).font(.caption2.monospaced()).foregroundStyle(bad ? .sbRed : .primary).frame(width: 30, alignment: .trailing)
        }
    }

    private func tip(_ r: ScreensLogic.MachineReading) -> String {
        guard let usage, usage["cpu"].exists || usage["memory"].exists else { return "no reading yet" }
        let f = { (b: Int64) in ByteCountFormatter.string(fromByteCount: b, countStyle: .memory) }
        var s = "cpu \(Int((r.cpu * 100).rounded()))%  ·  mem \(f(r.memUsed)) of \(f(r.memTotal))"
        if r.hasDisk { s += "  ·  disk \(f(r.diskFree)) free of \(f(r.diskTotal))" }
        return s
    }
}
