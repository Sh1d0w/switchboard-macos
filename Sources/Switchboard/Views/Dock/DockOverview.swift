import SwiftUI

/// The Overview panel. In the coordinator's chat (client contract, "The coordinator's Overview
/// panel"): what needs you, its agents, their open pull requests and the project's latest
/// artifacts. In any other chat: the chat itself (state, model, branch, timers, plan) and its
/// own agents and requests, adapted for macOS where the desktop has the header and plan panel.
struct DockOverview: View {
    @Environment(AppStore.self) private var store
    @State private var allAgents = false

    private var chat: ChatSession? { store.chat }
    private var thread: ChatThread? { chat?.thread }
    private var tid: String { chat?.threadID ?? "" }
    private var pid: String { thread?.projectID ?? store.currentProjectID ?? "" }
    private var lean: Bool { thread?.isCoordinator ?? false }

    var body: some View {
        let agents = agentRows()
        let inbox = store.inbox.filter { $0.projectID == pid }.sorted { $0.created > $1.created }
        let tree = DockRules.tree(tid, parents: store.threads.mapValues(\.parentID))
        let prs = store.pulls.filter { $0.state == "open" && tree.contains($0.threadID) }
            .sorted { DockRules.prSeverity(Self.json($0)) != DockRules.prSeverity(Self.json($1))
                ? DockRules.prSeverity(Self.json($0)) < DockRules.prSeverity(Self.json($1)) : $0.number > $1.number }
        let elsewhere = store.pulls.filter { $0.state == "open" && !tree.contains($0.threadID) }.count
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                header(inbox: inbox.count, agents: agents)
                thisChat
                if lean {
                    section("Needs you", symbol: "exclamationmark.bubble", tint: .sbRed, count: inbox.count,
                            link: "Inbox", linkHelp: "Every project's questions and approvals (⌘I)", action: { store.showInbox = true }) {
                        if inbox.isEmpty { quiet("Nothing waiting on you.") }
                        ForEach(inbox.prefix(3)) { item in inboxRow(item) }
                    }
                } else {
                    planSection
                }
                section("Agents", symbol: "cpu", tint: .sbAccent, count: agents.count,
                        link: agents.count > 5 ? (allAgents ? "Show fewer" : "Show all") : nil, action: { allAgents.toggle() }) {
                    if agents.isEmpty {
                        quiet(lean ? "No agents yet. The coordinator starts them when work can run side by side." : "No agents under this chat.")
                    }
                    ForEach(agents.prefix(allAgents ? agents.count : 5)) { a in agentRow(a) }
                }
                if lean && ResourceStore.supported(store.machines) { resourcesSection }
                section("Pull requests", symbol: "arrow.triangle.pull", tint: .sbGreen, count: prs.count,
                        link: "All", linkHelp: elsewhere == 0 ? "Pull requests (⇧⌘P)" : (elsewhere == 1 ? "1 open elsewhere in the project" : "\(elsewhere) open elsewhere in the project"),
                        action: { store.dock = .pulls }) {
                    if prs.isEmpty { quiet("No open pull requests. Agents open a draft when their work is ready.") }
                    ForEach(prs.prefix(3)) { p in prRow(p) }
                }
                if lean {
                    let arts = store.artifacts.sorted { $0.updated > $1.updated }
                    section("Artifacts", symbol: "square.stack.3d.up", tint: .sbPurple, count: arts.count,
                            link: arts.isEmpty ? nil : "All \(arts.count)", linkHelp: "Every artifact of the project (⇧⌘F)",
                            action: { store.showArtifactsBrowser = true }) {
                        if arts.isEmpty { quiet("No artifacts yet. Plans, documents and designs the agents write show here, newest first.") }
                        ForEach(arts.prefix(10)) { a in
                            Button { store.openArtifact(a.id) } label: {
                                HStack(spacing: 8) {
                                    Image(systemName: ArtifactKind.symbol(a.kind)).foregroundStyle(.tint).frame(width: 18)
                                    Text(a.title.isEmpty ? "Untitled" : a.title).lineLimit(1)
                                    Spacer(minLength: 4)
                                    Text((a.version >= 2 ? "v\(a.version) · " : "") + Self.age(a.updated))
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                                .modifier(RowStyle())
                            }
                            .buttonStyle(.plain)
                            .help("\(a.kind) · version \(a.version)")
                        }
                    }
                }
            }
            .padding(.bottom, 14)
        }
        .task(id: tid) { await chat?.loadTimers() }
    }

    // MARK: Header and this chat

    private func header(inbox: Int, agents: [AgentRow]) -> some View {
        let working = agents.filter { $0.state == .working || $0.state == .starting }.count
        let queued = agents.filter { $0.state == .queued }.count
        return VStack(alignment: .leading, spacing: 6) {
            tabs
            HStack(spacing: 10) {
            if lean && inbox > 0 {
                Label(inbox == 1 ? "1 needs you" : "\(inbox) need you", systemImage: "exclamationmark.circle.fill")
                    .foregroundStyle(.sbRed)
            }
            if working > 0 { HStack(spacing: 4) { StateGlyph(state: .working); Text("\(working) working") } }
            if queued > 0 { Label("\(queued) queued", systemImage: "clock").foregroundStyle(.sbYellow) }
            if working == 0 && queued == 0 && (!lean || inbox == 0) { Text("All quiet").foregroundStyle(.secondary) }
            Spacer()
            }
            .padding(.horizontal, 8)
        }
        .font(.callout)
        .padding(.horizontal, 6).padding(.vertical, 8)
    }

    /// The views as tabs (the header's row has their icons): Overview is the one showing unless a
    /// view is open over the window.
    private var tabs: some View {
        let tree = DockRules.tree(tid, parents: store.threads.mapValues(\.parentID))
        let pulls = store.pulls.filter { tree.contains($0.threadID) || lean }.filter { !lean || $0.state == "open" }.count
        let arts = store.artifacts.count
        let items: [(DockPanel?, String, Int)] = [(nil, "Overview", 0), (.pulls, "PRs", pulls), (.artifacts, "Artifacts", arts), (.memory, "Memory", 0)]
        let open = store.dock == .overview ? nil : store.dock
        return HStack(spacing: 2) {
            ForEach(items, id: \.1) { panel, text, n in
                OverviewTab(text: text, count: n, current: open == panel) {
                    if let panel { store.dock = panel } else if open != nil { store.dock = nil }
                }
            }
            Spacer(minLength: 0)
        }
    }

    @ViewBuilder private var thisChat: some View {
        if let t = thread {
            let st = store.stateOf(t)
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    StateGlyph(state: st)
                    Text(store.chatLabel(t)).fontWeight(.semibold).lineLimit(1)
                    Text(st.word).font(.caption).foregroundStyle(.secondary)
                    Spacer()
                }
                Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 3) {
                    GridRow {
                        Text("Model").foregroundStyle(.secondary)
                        Text(store.modelLabel(t.modelID) + (t.effort.isEmpty ? "" : " · \(Steps.effortName(t.effort))")).lineLimit(1)
                    }
                    if !t.branch.isEmpty {
                        GridRow {
                            Text("Branch").foregroundStyle(.secondary)
                            Text(t.branch).font(.caption.monospaced()).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                        }
                    }
                    if let m = store.machines.first(where: { $0.id == t.machineID }) {
                        GridRow { Text("Machine").foregroundStyle(.secondary); Text(m.name).lineLimit(1) }
                    }
                    if let stats = chat?.stats, stats.limit > 0 {
                        GridRow {
                            Text("Context").foregroundStyle(.secondary)
                            Text("\(Steps.tokens(stats.context)) of \(Steps.tokens(stats.limit))")
                        }
                    }
                }
                .font(.caption)
                timers
            }
            .padding(12)
            .background(.background.secondary, in: RoundedRectangle(cornerRadius: 12))
            .padding(.horizontal, 12).padding(.bottom, 4)
        }
    }

    @ViewBuilder private var timers: some View {
        let list = chat?.timers ?? []
        if !list.isEmpty {
            Divider()
            Text("When a timer fires, the agent's next turn starts with its note.").font(.caption2).foregroundStyle(.secondary)
            ForEach(Array(list.enumerated()), id: \.offset) { _, t in
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "alarm").foregroundStyle(.tint)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("«\(t["note"].string.split(whereSeparator: \.isWhitespace).joined(separator: " "))»").lineLimit(4)
                        Text(Self.timerWhen(t)).font(.caption2).foregroundStyle(.secondary)
                    }
                    .font(.caption)
                    Spacer(minLength: 4)
                    Button("Cancel") { Task { await cancelTimer(t["id"].string) } }.controlSize(.mini)
                }
            }
        }
    }

    @ViewBuilder private var planSection: some View {
        let items = store.todos[tid] ?? []
        if !items.isEmpty {
            let done = items.filter(\.isDone).count
            section("Plan", symbol: "checklist", tint: .sbAccent, count: items.count, link: nil, action: {}) {
                ProgressView(value: Double(done), total: Double(max(1, items.count))).padding(.horizontal, 14)
                ForEach(items) { i in
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: Self.todoSymbol(i.status))
                            .foregroundStyle(i.status == "in_progress" ? Color.sbAccent : (i.isDone ? Color.sbGreen : Color.secondary))
                        Text(i.content).strikethrough(i.status == "cancelled").foregroundStyle(i.isDone ? .secondary : .primary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .font(.callout)
                    .padding(.horizontal, 14).padding(.vertical, 2)
                }
            }
        }
    }

    // MARK: Sections

    private func section<C: View>(_ title: String, symbol: String, tint: Color, count: Int, link: String?, linkHelp: String = "",
                                  action: @escaping () -> Void, @ViewBuilder content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Divider().padding(.bottom, 6)
            HStack(spacing: 8) {
                Image(systemName: symbol).font(.caption).foregroundStyle(tint)
                    .frame(width: 22, height: 22).background(tint.opacity(0.15), in: RoundedRectangle(cornerRadius: 6))
                Text(title).fontWeight(.semibold)
                if count > 0 { CountBadge(count: count, color: .secondary) }
                Spacer()
                if let link, count > 0 {
                    Button(link, action: action).buttonStyle(.link).font(.caption).help(linkHelp)
                }
            }
            .padding(.horizontal, 14)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("\(title), \(count)")
            content()
        }
        .padding(.top, 8)
    }

    private func quiet(_ s: String) -> some View {
        Text(s).font(.caption).foregroundStyle(.secondary).padding(.horizontal, 14).padding(.vertical, 2)
            .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: Needs you

    private func inboxRow(_ item: InboxItem) -> some View {
        let (symbol, text, pill) = Self.inboxWords(item, artifacts: store.artifacts)
        return Button { store.showInbox = true } label: {
            HStack(spacing: 8) {
                Image(systemName: symbol).foregroundStyle(.sbRed).frame(width: 18)
                VStack(alignment: .leading, spacing: 1) {
                    Text(text).lineLimit(1)
                    Text(whose(item) + " · " + Self.age(item.created)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 4)
                Text(pill).font(.caption2.weight(.semibold)).padding(.horizontal, 7).padding(.vertical, 2)
                    .background(Color.sbAccent.opacity(0.15), in: .capsule).foregroundStyle(Color.sbAccent)
            }
            .modifier(RowStyle())
        }
        .buttonStyle(.plain)
    }

    private func whose(_ item: InboxItem) -> String {
        if item.kind == "mcp_auth" { return "Connected tools" }
        if item.kind == "resource" { return store.machines.first { $0.id == item.body["machine_id"].string }?.displayName ?? "A machine" }
        if item.kind == "automation" { return "Automations" }
        guard let t = store.threads[item.threadID] else { return "a chat" }
        if t.isCoordinator { return "Coordinator" }
        return t.title.isEmpty ? (t.role.isEmpty ? "Agent" : t.role) : t.title
    }

    static func inboxWords(_ item: InboxItem, artifacts: [ArtifactSummary] = []) -> (String, String, String) {
        switch item.kind {
        case "approval":
            let b = item.body
            if b["action"].string == "automation_save" {
                return ("calendar.badge.clock", ScreensLogic.automationProposal(b), "Review")
            }
            let what = b["branch"].stringOrNil ?? b["name"].stringOrNil ?? b["repo"].string
            return ("checkmark.shield", "Approval · \(b["action"].string.replacingOccurrences(of: "_", with: " "))" + (what.isEmpty ? "" : " \(what)"), "Review")
        case "resource":
            return ("exclamationmark.triangle", item.body["title"].string.isEmpty ? "A machine needs you" : item.body["title"].string, "Open")
        case "mcp_auth":
            let name = item.body["name"].stringOrNil ?? item.body["server"].string
            return ("key", "\(name.isEmpty ? "A connected tool" : name) needs you to sign in again", "Sign in")
        case "automation":
            return ("calendar.badge.clock", item.body["text"].stringOrNil ?? item.bodyText.split(separator: "\n").first.map(String.init) ?? "", "Open")
        default:
            let q = ArtifactLinks.named(item.body["question"].stringOrNil ?? item.bodyText, artifacts)
            return ("questionmark.bubble", q.split(separator: "\n").first.map(String.init) ?? q, "Answer")
        }
    }

    // MARK: Agents

    struct AgentRow: Identifiable {
        var id: String
        var thread: ChatThread?
        var spawn: PendingSpawn?
        var state: AgentState
        var changed: Int64
    }

    private static let stateOrder: [AgentState] = [.needs, .working, .starting, .queued]

    private func agentRows() -> [AgentRow] {
        guard !tid.isEmpty else { return [] }
        let tree = DockRules.tree(tid, parents: store.threads.mapValues(\.parentID))
        var rows: [AgentRow] = []
        for t in store.descendants(of: tid) {
            let st = store.stateOf(t)
            // An archived agent (or one under an archived agent) shows only while it works, needs you or has messages waiting.
            if store.isArchived(t) && ![.working, .starting, .needs, .queued].contains(st) { continue }
            rows.append(AgentRow(id: "t:\(t.id)", thread: t, state: st, changed: t.updated))
        }
        for s in store.pendingSpawns where tree.contains(s.parentID) {
            rows.append(AgentRow(id: "w:\(s.id)", spawn: s, state: .queued, changed: s.created))
        }
        func rank(_ r: AgentRow) -> Int {
            if r.spawn != nil { return 4 }
            switch r.state {
            case .needs: return 0
            case .working, .starting: return 1
            case .queued, .waiting: return 2
            case .error: return 5
            case .stopped: return 6
            case .idle: return 7
            case .done: return 8
            }
        }
        return rows.sorted { a, b in
            rank(a) != rank(b) ? rank(a) < rank(b) : (a.changed != b.changed ? a.changed > b.changed : a.id < b.id)
        }
    }

    @ViewBuilder private func agentRow(_ a: AgentRow) -> some View {
        if let s = a.spawn {
            HStack(spacing: 8) {
                Image(systemName: "hourglass").foregroundStyle(.secondary).frame(width: 14)
                VStack(alignment: .leading, spacing: 1) {
                    Text(s.role.isEmpty ? "Agent" : s.role).lineLimit(1)
                    Text(s.task).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 4)
                Text("waiting · \(Self.age(s.created))").font(.caption).foregroundStyle(.secondary)
            }
            .modifier(RowStyle())
            .help("Waiting for a free agent slot. Drop it from the sidebar.")
        } else if let t = a.thread {
            let todos = store.todos[t.id] ?? []
            let done = todos.filter(\.isDone).count
            Button { store.openChat(t.id) } label: {
                HStack(spacing: 8) {
                    StateGlyph(state: a.state)
                    VStack(alignment: .leading, spacing: 1) {
                        HStack(spacing: 4) {
                            Text(t.label).lineLimit(1)
                            // what runs beside it (RES-008), from its chat's summary
                            ForEach(Res.kinds(t.resources), id: \.self) { k in
                                let s = t.resources.filter { $0["kind"].string == k }
                                Image(systemName: Res.kindIcon(k)).font(.caption2)
                                    .foregroundStyle(s.contains { $0["state"].string == "failed" } ? Color.orange
                                                     : s.contains(where: Res.busy) ? Color.sbAccent : Color.secondary)
                            }
                            .help(Res.summaryTip(t.resources))
                        }
                        Text(agentDetail(t, state: a.state, todos: todos)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    VStack(alignment: .trailing, spacing: 2) {
                        Text(a.state.word).font(.caption).foregroundStyle(.secondary)
                        if !todos.isEmpty {
                            HStack(spacing: 4) {
                                ProgressView(value: Double(done), total: Double(todos.count)).frame(width: 36)
                                Text("\(done)/\(todos.count)").font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                .modifier(RowStyle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(t.label), \(a.state.word)")
        }
    }

    // MARK: Resources

    /// What the coordinator's tree runs (RES-008): worst first, three shown; a row opens that chat
    /// with its list open; All opens Project settings → Docker & devices.
    @ViewBuilder private var resourcesSection: some View {
        let list = store.res.chat(tid, tree: true, store: store).filter { $0["state"].string != "stopped" }.sorted(by: Res.byWorst)
        section("Resources", symbol: "shippingbox", tint: list.contains { $0["state"].string == "failed" } ? .orange : .sbAccent,
                count: list.count, link: "All",
                linkHelp: "Everything the project's agents run and keep: Project settings → Docker & devices",
                action: { if let p = store.project(pid) { store.projectSettingsSection = .resources; store.projectSettingsFor = p } }) {
            if list.isEmpty { quiet("Nothing extra is running.") }
            ForEach(list.prefix(3), id: \.["id"].string) { r in
                let rt = r["thread_id"].string
                let title = rt == tid ? "Coordinator" : (store.threads[rt]?.title).flatMap { $0.isEmpty ? nil : $0 } ?? "an agent"
                let word = ["preparing": "Getting ready", "starting": "Starting", "running": "Running", "stopping": "Stopping",
                            "failed": "Couldn't start"][r["state"].string] ?? r["state"].string
                Button {
                    store.openChat(rt)
                    Task { try? await Task.sleep(for: .milliseconds(300)); store.showResources = true }
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: Res.kindIcon(r["kind"].string))
                            .foregroundStyle(r["state"].string == "failed" ? Color.orange : Color.sbAccent).frame(width: 18)
                        Text(title).lineLimit(1)
                        Spacer(minLength: 4)
                        Text([word, Res.memUsed(r) > 0 ? Res.bytes(Res.memUsed(r)) : ""].filter { !$0.isEmpty }.joined(separator: " · "))
                            .font(.caption.monospaced())
                            .foregroundStyle(r["state"].string == "failed" ? Color.orange : Color.secondary)
                    }
                    .modifier(RowStyle())
                }
                .buttonStyle(.plain)
                .help([Res.kindName(r["kind"].string) + " · " + title, Res.holdLine(r), Res.stopLine(r, serverNow: store.res.serverNow)]
                        .filter { !$0.isEmpty }.joined(separator: "\n"))
                .accessibilityLabel("\(Res.kindName(r["kind"].string)), \(title), \(word)")
            }
        }
    }

    private func agentDetail(_ t: ChatThread, state: AgentState, todos: [TodoItem]) -> String {
        if let cur = todos.first(where: { $0.status == "in_progress" }) { return cur.content }
        if let act = store.activity[t.id], state == .working { return act.subject.isEmpty ? act.stage : "\(act.stage) \(act.subject)" }
        if state == .needs { return "Waiting for you" }
        if t.pending > 0 { return t.pending == 1 ? "1 message waiting" : "\(t.pending) messages waiting" }
        let ago = Steps.ago(t.updated)
        return ago.isEmpty ? (t.role.isEmpty ? "Agent" : t.role) : "last message \(ago) ago"
    }

    // MARK: Pull requests

    private func prRow(_ p: PullRequest) -> some View {
        let j = Self.json(p)
        let g = DockPRChips.glyph(j)
        return HStack(spacing: 8) {
            HStack(spacing: 8) {
                DockPRChips.stateIcon(j).frame(width: 18)
                VStack(alignment: .leading, spacing: 1) {
                    Text(p.title.isEmpty ? "Untitled request" : p.title).lineLimit(1)
                    HStack(spacing: 6) {
                        Text("\(p.repo) #\(p.number)").font(.caption.monospaced())
                        if let g { Label(g.word, systemImage: g.symbol).font(.caption).foregroundStyle(g.color) }
                        if p.draft { Text("Draft").font(.caption).foregroundStyle(.secondary) }
                    }
                    .foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 4)
            }
            .contentShape(Rectangle())
            .onTapGesture { if let u = URL(string: p.url), !p.url.isEmpty { store.openLink(u) } }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isLink)
            if store.threads[p.threadID] != nil {
                DockIconButton(label: "Open the agent's chat", symbol: "bubble.left") { store.openChat(p.threadID) }
            }
        }
        .modifier(RowStyle())
    }

    static func json(_ p: PullRequest) -> JSON {
        ["thread_id": .string(p.threadID), "repo": .string(p.repo), "number": .num(p.number), "url": .string(p.url),
         "title": .string(p.title), "state": .string(p.state), "draft": .bool(p.draft), "checks": .string(p.checks),
         "conflict": .bool(p.conflict), "changes_requested": .bool(p.changesRequested), "reviews": .num(p.reviews),
         "base": .string(p.base), "branch": .string(p.branch), "kind": .string(p.kind)]
    }

    // MARK: Helpers

    static func age(_ ms: Int64) -> String {
        let a = Steps.ago(ms)
        return a.isEmpty ? "now" : a
    }

    static func todoSymbol(_ status: String) -> String {
        switch status {
        case "completed": return "checkmark.circle.fill"
        case "in_progress": return "circle.dotted.circle"
        case "cancelled": return "xmark.circle"
        default: return "circle"
        }
    }

    /// "in 12m", "in 2h 5m, then every 10m · fired 2 of 12".
    static func timerWhen(_ t: JSON, now: Int64 = Int64(Date().timeIntervalSince1970 * 1000)) -> String {
        let s = { (mins: Int64) -> String in
            if mins < 60 { return "\(mins)m" }
            let h = mins / 60, m = mins % 60
            return m == 0 ? "\(h)h" : "\(h)h \(m)m"
        }
        let dueMs = t["due"].int64 - now
        var out = dueMs < 60_000 ? "in under a minute" : "in " + s(Int64((Double(dueMs) / 60_000).rounded()))
        let every = t["every_s"].int64
        if every > 0 {
            out += ", then every " + s(max(1, every / 60))
            if t["max_fires"].int > 0 { out += " · fired \(t["fires"].int) of \(t["max_fires"].int)" }
        }
        return out
    }

    private func cancelTimer(_ id: String) async {
        guard let c = store.client, !tid.isEmpty else { return }
        do {
            try await c.call("DELETE", "/threads/\(tid)/timers/\(DockRules.segment(id))")
        } catch { store.toast(error.localizedDescription, error: true) }
        await chat?.loadTimers()
    }
}

private struct RowStyle: ViewModifier {
    @State private var hover = false
    func body(content: Content) -> some View {
        content
            .padding(.horizontal, 8).padding(.vertical, 5)
            .background(hover ? Color.primary.opacity(0.06) : .clear, in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
            .onHover { hover = $0 }
            .padding(.horizontal, 6)
    }
}

/// One of the Overview's tabs.
private struct OverviewTab: View {
    let text: String
    let count: Int
    let current: Bool
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Text(text).fontWeight(current ? .semibold : .regular).foregroundStyle(current ? .primary : .secondary)
                if count > 0 { Text("\(count)").font(.caption.monospacedDigit()).foregroundStyle(.secondary) }
            }
            .font(.callout)
            .padding(.horizontal, 8).frame(height: 28)
            .background(RoundedRectangle(cornerRadius: 6).fill(current ? Color.primary.opacity(0.1) : hover ? Color.primary.opacity(0.05) : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .accessibilityLabel(count > 0 ? "\(text), \(count)" : text)
        .accessibilityAddTraits(current ? [.isSelected] : [])
    }
}
