import SwiftUI

struct ChatView: View {
    @Environment(AppStore.self) private var store
    let chat: ChatSession

    var body: some View {
        VStack(spacing: 0) {
            ChatHeader(chat: chat)
            Divider()
            TranscriptView(chat: chat)
            if let banner = chat.doneBanner { DoneBanner(chat: chat, banner: banner) }
            PlanRibbon(chat: chat)
            if chat.thread?.consult == "ended" {
                ConsultEndedNote(chat: chat)
            } else {
                ComposerView(chat: chat)
            }
        }
        .modifier(DockFeed(chat: chat))
        .navigationTitle(title)
        .navigationSubtitle(subtitle)
        .dropDestination(for: URL.self) { urls, _ in
            chat.attach(urls: urls.filter(\.isFileURL)); return true
        }
        .sheet(isPresented: Binding(get: { store.showModelPicker }, set: { store.showModelPicker = $0 })) {
            ModelPicker(chat: chat)
        }
    }

    private var title: String {
        guard let t = chat.thread else { return "Switchboard" }
        if chat.isMain { return store.project(t.projectID)?.name ?? t.label }
        return t.parentID.isEmpty ? t.label : (t.role.isEmpty ? t.label : t.label)
    }

    private var subtitle: String {
        guard let t = chat.thread, !chat.isMain else { return "" }
        return store.project(t.projectID)?.name ?? ""
    }
}

// MARK: - Header

/// The chat header (CHAT-020; client contract §4, "The chat header"): one strip over the dock with
/// the crumb, the compact status pill and the speed readout, the automation chip, then at its end
/// the model-untested and consult chips, the timers chip, the model chip with the effort in effect,
/// Stop, the gear and •••. **Adapted:** the title is the window's (the toolbar shows it), not a
/// second copy in the strip.
struct ChatHeader: View {
    @Environment(AppStore.self) private var store
    let chat: ChatSession
    /// Roomy until the strip doesn't fit with the pill at its narrowest word and the speed at three
    /// figures: what they say now never flips the form.
    @State private var tight = false

    var body: some View {
        if let t = chat.thread {
            bar(t, tight: tight, measuring: false)
                .padding(.horizontal, 16).padding(.vertical, 8)
                // never ask the window for more room than there is (the split view re-runs layout
                // until it gives up when a minimum width can't be met)
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                .background(alignment: .leading) {
                    // the form, measured at the widest words the measure counts, never shown
                    ViewThatFits(in: .horizontal) {
                        bar(t, tight: false, measuring: true).preference(key: TightKey.self, value: false)
                        bar(t, tight: true, measuring: true).preference(key: TightKey.self, value: true)
                    }
                    .padding(.horizontal, 16)
                    .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                    .opacity(0).allowsHitTesting(false).accessibilityHidden(true)
                }
                .onPreferenceChange(TightKey.self) { v in if v != tight { tight = v } }
                .clipped()
                .background(.bar)
        }
    }

    private struct TightKey: PreferenceKey {
        static let defaultValue = false
        static func reduce(value: inout Bool, nextValue: () -> Bool) { value = nextValue() }
    }

    @ViewBuilder
    private func bar(_ t: ChatThread, tight: Bool, measuring: Bool) -> some View {
        HStack(spacing: 10) {
            if !chat.isMain, let p = store.project(t.projectID) {
                Button { store.openMainChat() } label: {
                    HStack(spacing: 2) {
                        Text(p.name).lineLimit(1).frame(maxWidth: 120, alignment: .leading).fixedSize(horizontal: false, vertical: true)
                        Image(systemName: "chevron.right").font(.caption2)
                    }
                    .fixedSize()
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
                .help("Open \(p.name)'s coordinator")
            }
            if t.role == "consult" || !t.consult.isEmpty, let asker = store.threads[t.parentID] {
                Button { store.openChat(asker.id) } label: {
                    HStack(spacing: 2) { Text(store.chatLabel(asker)).lineLimit(1); Image(systemName: "chevron.right").font(.caption2) }
                        .fixedSize()
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
                .help("Open the chat that asked it")
            }
            StatusPill(chat: chat, measuring: measuring)
            SpeedReadout(chat: chat, measuring: measuring)
            if !t.automation.isEmpty { AutomationChip(id: t.automation, tight: tight) }
            if !measuring { ResourceChipSlot(chat: chat, tight: tight) }
            ChatDock(chat: chat)
            // the room left over: everything else is laid out first (the model's name elides only
            // under a real shortage)
            Spacer(minLength: 8).layoutPriority(-1)
            if let m = store.models.first(where: { $0.id == t.modelID }), m.untested || m.testing {
                Button { store.testModel(m.id) } label: {
                    HStack(spacing: 4) {
                        Image(systemName: m.testing ? "hourglass" : "exclamationmark.circle")
                        if !tight { Text(m.testing ? "testing model" : "model untested") }
                    }
                    .font(.caption).fixedSize()
                }
                .buttonStyle(.bordered).tint(.sbYellow).controlSize(.small)
                .disabled(m.testing)
                .help("This model hasn't been tested yet, so this chat can't see images. Switchboard tests it on its own; click to test it now.")
                .accessibilityLabel(m.testing ? "Testing model" : "Model untested")
            }
            if !t.consult.isEmpty {
                Label(ConsultCard.name(t.role) + (t.consult == "ended" ? " · ended" : ""),
                      systemImage: t.consult == "ended" ? "lock" : "bubble.left.and.bubble.right")
                    .font(.caption).padding(.horizontal, 6).padding(.vertical, 2)
                    .background(.quaternary, in: .capsule)
                    .fixedSize()
            }
            if !tight { TimersChip(chat: chat) }
            if t.isWorking && t.consult != "ended" {
                Button { chat.stop(tree: !(t.parentID.isEmpty == false)) } label: {
                    Image(systemName: "stop.fill").foregroundStyle(.sbRed)
                }
                .controlSize(.small)
                .help(t.parentID.isEmpty ? "Stop this chat and its agents (⇧⌘.)" : "Stop this agent (⌘.)")
                .accessibilityLabel(t.parentID.isEmpty ? "Stop chat and its agents" : "Stop")
            }
            if t.parentID.isEmpty, let p = store.project(t.projectID) {
                Button { store.projectSettingsFor = p } label: { Image(systemName: "gearshape") }
                    .buttonStyle(.borderless).controlSize(.small)
                    .help("Project settings (⌥⌘,)")
                    .accessibilityLabel("Project settings")
            }
            OverflowMenu(chat: chat, tight: tight)
        }
    }
}

/// The compact status pill: the state's word alone, the sidebar's mark; its tooltip and its name
/// to a screen reader say what it doesn't (the start's step, what it's doing now).
struct StatusPill: View {
    @Environment(AppStore.self) private var store
    let chat: ChatSession
    /// Laid out at its narrowest word ("Idle"), for the header's measure.
    var measuring = false

    var body: some View {
        if let t = chat.thread {
            let st = measuring ? AgentState.idle : store.stateOf(t)
            let word = Self.word(st)
            let full = measuring ? word : text(st, t)
            HStack(spacing: 6) {
                StateGlyph(state: st)
                Text(word)
                    .font(.callout.weight(st == .needs ? .semibold : .regular))
                    .monospacedDigit()
                    .lineLimit(1)
            }
            .padding(.horizontal, 10).padding(.vertical, 4)
            .fixedSize()
            .background(Self.tint(st).opacity(0.12), in: .capsule)
            .foregroundStyle(Self.tint(st) == .secondary ? Color.primary : Self.tint(st))
            .help(full)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Status: \(full)")
        }
    }

    static func tint(_ s: AgentState) -> Color {
        switch s {
        case .needs, .error: return .sbRed
        case .queued: return .sbYellow
        case .done: return .sbGreen
        case .working, .starting: return .sbAccent
        default: return .secondary
        }
    }

    static func word(_ st: AgentState) -> String {
        switch st {
        case .needs: return "Needs you"
        case .starting, .working: return "Working"
        case .queued: return "Queued"
        case .idle: return "Idle"
        case .done: return "Done"
        case .stopped: return "Stopped"
        case .error: return "Error"
        case .waiting: return "Waiting"
        }
    }

    /// The whole of it: the start's step, or what it's doing now.
    private func text(_ st: AgentState, _ t: ChatThread) -> String {
        switch st {
        case .needs: return "Needs you"
        case .starting:
            if let s = chat.start { return StartWords.pill(s) }
            return "Starting"
        case .working:
            if t.status == "starting" { return chat.start.map(StartWords.pill) ?? "Starting" }
            if chat.command != nil { return chat.commandLine() }
            let a = store.activity[t.id]
            if let a, !a.stage.isEmpty { return a.subject.isEmpty ? a.stage : "\(a.stage) \(a.subject)" }
            return "Working"
        case .waiting: return "Waiting for the model"
        default: return Self.word(st)
        }
    }
}

/// The speed readout: a gauge tinted by how full the context is, and "58 tok/s" ("–" while there
/// is none); hovering it shows the context panel.
struct SpeedReadout: View {
    let chat: ChatSession
    var measuring = false
    @State private var hover = false
    private var stats: ChatStats? { chat.stats.flatMap { $0.limit > 0 ? $0 : nil } }

    var body: some View {
        let used = stats.map { min(1, Double($0.context) / Double(max(1, $0.limit))) } ?? 0
        let tint: Color = used > 0.85 ? .sbRed : used > 0.6 ? .sbYellow : .sbAccent
        HStack(spacing: 4) {
            Image(systemName: "gauge.with.dots.needle.50percent").font(.system(size: 12)).foregroundStyle(stats == nil ? Color.secondary : tint)
            Text(measuring ? "120 tok/s" : label).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
        }
        .fixedSize()
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .popover(isPresented: $hover, arrowEdge: .bottom) {
            ContextPanel(stats: stats ?? ChatStats(.null), chat: chat, tint: tint, used: used)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(stats == nil ? "No context figures yet" : "Context \(Int((used * 100).rounded())) percent full, " + (label == "–" ? "no speed yet" : label.replacingOccurrences(of: "tok/s", with: "tokens per second")))
    }

    private var label: String {
        guard let s = stats, s.tps > 0 else { return "–" }
        return "\(Int(s.tps.rounded())) tok/s"
    }
}

/// For a chat an automation started: opens it.
struct AutomationChip: View {
    @Environment(AppStore.self) private var store
    let id: String
    let tight: Bool
    var body: some View {
        let name = store.automations.first { $0.id == id }?.name ?? "Automation"
        Button {
            OnbAutomationsFocus.shared.selectID = id
            store.showAutomations = true
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "calendar.badge.clock")
                if !tight { Text(name).lineLimit(1) }
            }
            .font(.caption).fixedSize()
        }
        .buttonStyle(.bordered).controlSize(.small)
        .help("Started by the automation \(name): open it")
        .accessibilityLabel("Automation: \(name)")
    }
}

/// The chat's model and the effort in effect, in the composer's tools row: the one model control
/// (⌘K opens the same picker). A consult agent's is the model it was asked of: static.
struct ComposerModelChip: View {
    @Environment(AppStore.self) private var store
    let chat: ChatSession
    @State private var hover = false

    var body: some View {
        if let t = chat.thread {
            let id = t.modelID.isEmpty ? (store.project(t.projectID)?.defaultModel ?? "") : t.modelID
            let label = store.modelLabel(id)
            let model = label.isEmpty ? "Default model" : label
            let locked = !t.consult.isEmpty
            let eff = locked ? nil : ModelChip.effort(store, t)
            let effText = eff.map { $0.level.isEmpty ? "Default" : Steps.effortName($0.level).capitalized }
            let content = HStack(spacing: 7) {
                Circle().fill(Color.sbGreen).frame(width: 6, height: 6)
                Text(model).lineLimit(1).truncationMode(.tail).frame(maxWidth: 200, alignment: .leading).fixedSize(horizontal: true, vertical: false)
                if let eff, let effText {
                    EffortBars(level: eff.level, own: eff.own, levels: eff.levels)
                    Text(effText).foregroundStyle(.secondary)
                }
                if !locked { Image(systemName: "chevron.down").font(.system(size: 10, weight: .semibold)).foregroundStyle(hover ? .primary : .secondary) }
            }
            .font(.system(size: 12))
            .padding(.horizontal, 10).frame(height: 26)
            .background(Capsule().fill(hover && !locked ? Color.primary.opacity(0.08) : .clear))
            .overlay(Capsule().strokeBorder(hover && !locked ? Color.primary.opacity(0.12) : .clear))
            .contentShape(Capsule())
            let name = "Model: \(model)" + (effText.map { ", reasoning effort: \($0)" } ?? "")
            if locked {
                content.help("The model this consult agent was asked of")
                    .accessibilityElement(children: .ignore).accessibilityLabel(name)
            } else {
                Button { store.showModelPicker = true } label: { content }
                    .buttonStyle(.plain)
                    .onHover { hover = $0 }
                    .help(eff == nil ? "Switch model (⌘K)" : "Switch model or effort (⌘K)")
                    .accessibilityLabel(name)
            }
        }
    }
}

/// The effort in effect for a chat (MODEL-006).
@MainActor enum ModelChip {
    /// The level in effect: the chat's own when the model takes it, else the project's default
    /// when it takes that, else "" (Default). Nil for a model without levels.
    static func effort(_ store: AppStore, _ t: ChatThread) -> (level: String, own: Bool, levels: [String])? {
        guard let m = store.models.first(where: { $0.id == t.modelID }), let levels = m.caps.efforts, !levels.isEmpty else { return nil }
        if !t.effort.isEmpty, levels.contains(t.effort) { return (t.effort, true, levels) }
        let proj = store.project(t.projectID)?.defaultEffort ?? ""
        if !proj.isEmpty, levels.contains(proj) { return (proj, false, levels) }
        return ("", false, levels)
    }
}

/// Five bars, filled to the level's place among the model's levels.
struct EffortBars: View {
    let level: String
    let own: Bool
    let levels: [String]
    var body: some View {
        let i = levels.firstIndex(of: level).map { $0 + 1 } ?? 0
        let filled = levels.isEmpty || i == 0 ? 0 : max(1, Int((Double(i) / Double(levels.count) * 5).rounded()))
        HStack(alignment: .bottom, spacing: 1.5) {
            ForEach(0..<5, id: \.self) { b in
                RoundedRectangle(cornerRadius: 0.75)
                    .fill(b < filled ? (own ? Color.sbAccent : Color.secondary) : Color.secondary.opacity(0.3))
                    .frame(width: 2.5, height: 4 + CGFloat(b) * 2)
            }
        }
        .frame(height: 12, alignment: .bottom)
        .accessibilityHidden(true)
    }
}

/// ••• : the dock's views with their counts, this chat's actions, and where it runs.
struct OverflowMenu: View {
    @Environment(AppStore.self) private var store
    let chat: ChatSession
    let tight: Bool
    @State private var deleting = false
    @State private var showTimers = false

    var body: some View {
        if let t = chat.thread {
            let pid = t.projectID
            let lean = t.isCoordinator
            let wholeProject = t.parentID.isEmpty && (lean || chat.isMain)
            let data = DockData.shared
            let tree = DockRules.tree(chat.threadID, parents: store.threads.mapValues(\.parentID))
            let prs = store.pulls
            let pulls = DockPills.pulls(tree: prs.filter { tree.contains($0.threadID) }, others: prs.filter { !tree.contains($0.threadID) }, lean: lean)
            let arts = data.artifactCount(pid: pid, tid: chat.threadID, wholeProject: wholeProject)
            let tools = DockPills.tools(servers: data.toolsProject == pid ? data.servers : [],
                                        network: data.toolsProject == pid ? data.network : store.project(pid)?.network ?? "")
            let liveTimers = chat.timers.filter { $0["active"].boolOrNil != false }
            Menu {
                Section("Views") {
                    Button { open(.pulls) } label: {
                        Label(title("Pull requests", pulls.number.isEmpty ? nil : pulls.number), systemImage: pulls.glyph?.symbol ?? "arrow.triangle.pull")
                    }
                    Button { open(.artifacts) } label: { Label(title("Artifacts", (arts ?? 0) > 0 ? "\(arts!)" : nil), systemImage: "square.stack.3d.up") }
                    Button { open(.memory) } label: { Label("Memory", systemImage: "book") }
                    Button { open(.skills) } label: { Label("Skills", systemImage: "wand.and.stars") }
                    Button {
                        if let p = store.project(pid) { store.projectSettingsSection = .network; store.projectSettingsFor = p }
                    } label: {
                        Label(title("Connected tools", tools.offline ? "no network" : (tools.count > 0 ? "\(tools.count)" : nil)),
                              systemImage: tools.offline ? "cable.connector.slash" : (tools.alert == .none ? "powerplug" : "exclamationmark.triangle"))
                    }
                }
                Section("This chat") {
                    if store.work.supported, t.id == store.work.chat, store.work.cards.contains(where: \.isNew) {
                        Button { store.work.markAllSeen() } label: { Label("Mark all work seen", systemImage: "checkmark.circle") }
                    }
                    if t.parentID.isEmpty, let p = store.project(pid) {
                        Button { store.projectSettingsFor = p } label: { Label("Project settings…", systemImage: "gearshape") }
                        Button { store.openArchived(pid) } label: { Label("Archived chats", systemImage: "archivebox") }
                    }
                    if store.op.supported {
                        Button { store.op.askAbout(t.id) } label: { Label("Ask Operator about this chat", systemImage: "headset") }
                            .help(store.op.global ? "Operator, with this chat named in the message box" : "A new conversation with Operator about this chat, in its project")
                    }
                    if let r = resourcesRow(t) {
                        Button { store.showResources = true } label: {
                            Label(title(r.tree ? "Agents' resources" : "Resources", r.detail), systemImage: r.failed ? "exclamationmark.triangle" : "shippingbox")
                        }
                    }
                    if tight && !liveTimers.isEmpty {
                        Button { showTimers = true } label: { Label(title("Timers", "\(liveTimers.count)"), systemImage: "alarm") }
                    }
                    if t.isWorking && t.consult != "ended" {
                        Button(role: .destructive) { chat.stop(tree: t.parentID.isEmpty) } label: {
                            Label(t.parentID.isEmpty ? "Stop chat and its agents" : "Stop", systemImage: "stop.fill")
                        }
                    }
                    if !t.parentID.isEmpty && !t.isWorking && t.doneBy.isEmpty && !chat.isMain && t.consult.isEmpty {
                        Button { chat.markDone() } label: { Label("Mark done", systemImage: "checkmark.circle") }
                            .help("Archive this agent with its agents and free their containers and files. Its transcript, artifacts and committed branch stay.")
                    }
                    if !t.consult.isEmpty && t.consult != "ended" {
                        Button {
                            Task {
                                do { _ = try await store.api().call("POST", "/threads/\(t.id)/end-consult") }
                                catch { store.toast(error.localizedDescription, error: true) }
                            }
                        } label: { Label("End", systemImage: "xmark.circle") }
                            .help("End this consult agent now: it reports back and everything of it is freed")
                    }
                    // an archived chat, opened to read
                    if t.archived && !t.isWorking && !t.parentID.isEmpty {
                        if t.consult != "ended" {
                            Button { store.setArchived(t.id, false) } label: { Label("Restore from Archive", systemImage: "tray.and.arrow.up") }
                        }
                        Button(role: .destructive) { deleting = true } label: { Label("Delete Chat…", systemImage: "trash") }
                    }
                }
                let place = placeLine(t)
                if place != nil || !branchLine(t).isEmpty {
                    Section("Where it runs") {
                        if let place {
                            Label(place.text, systemImage: place.warning ? "exclamationmark.triangle" : "desktopcomputer")
                                .help(place.tip)
                        }
                        if !branchLine(t).isEmpty {
                            Label(branchLine(t), systemImage: "arrow.triangle.branch")
                        }
                    }
                }
            } label: {
                Image(systemName: "ellipsis")
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .help("More: views, this chat, where it runs")
            .accessibilityLabel("More")
            .popover(isPresented: $showTimers, arrowEdge: .bottom) { TimersList(chat: chat) }
            .alert("Delete “\(t.label)”?", isPresented: $deleting) {
                Button("Delete Chat", role: .destructive) { store.deleteChat(t.id) }
                Button("Cancel", role: .cancel) {}.keyboardShortcut(.defaultAction)
            } message: {
                Text("Its transcript, branch, files and agents go too" + (t.unsaved ? ", with work that isn't merged or saved." : "."))
            }
            .onChange(of: store.openThreadID) { _, _ in showTimers = false }
        }
    }

    private func title(_ s: String, _ detail: String?) -> String { detail.map { "\(s)  ·  \($0)" } ?? s }

    /// The Resources row (RES-002): on a server with chat resources, in a project where something
    /// may run beside its chats (or something is kept); "2 running", or what the stopped keep.
    private func resourcesRow(_ t: ChatThread) -> (tree: Bool, detail: String?, failed: Bool)? {
        guard ResourceStore.supported(store.machines) else { return nil }
        let tree = t.isCoordinator
        let list = store.res.chat(t.id, tree: tree, store: store)
        let p = store.project(t.projectID)?.raw ?? .null
        let browserOn = p["browser"].string == "on" && ResourceStore.kindSupported(store.machines, "browser")
        guard p["docker"].string != "off" || p["android"].string == "on" || browserOn || !list.isEmpty else { return nil }
        let on = list.filter { $0["state"].string != "stopped" }.count
        let kept = list.reduce(Int64(0)) { $0 + $1["disk"]["own"].int64 }
        let detail = on > 0 ? "\(on) running" : kept > 0 ? "\(Res.bytes(kept)) kept" : nil
        return (tree, detail, list.contains { $0["state"].string == "failed" })
    }

    private func open(_ p: DockPanel) {
        if let held = DockStore.shared.editHolds, held != p, store.dock == held { store.toast("Save or cancel the edit first."); return }
        store.dock = p
    }

    /// "on MACHINE" when it runs on a pool machine, or "on the server" when the server chose its
    /// own among several; its tip the placement's reason (and warning) only when the server chose.
    private func placeLine(_ t: ChatThread) -> (text: String, tip: String, warning: Bool)? {
        let pl = chat.placement
        // the server chose the place: the placement names where it runs now
        let here = pl["machine"].exists && pl["machine"].string == (t.machineID.isEmpty ? "local" : t.machineID)
        let warn = here ? pl["warning"].string : ""
        let tip = here ? (["Started here: " + pl["reason"].string, warn].filter { !$0.isEmpty }.joined(separator: "\n")) : ""
        let name = t.machineID.isEmpty ? "" : store.machines.first(where: { $0.id == t.machineID })?.name ?? ""
        if !name.isEmpty { return ("on \(name)", tip, !warn.isEmpty) }
        if here && store.machines.count > 1 { return ("on the server", tip, !warn.isEmpty) }
        return nil
    }

    /// The agent's own branch; a coordinator has no checkout of its own.
    private func branchLine(_ t: ChatThread) -> String {
        t.isCoordinator ? "plans and delegates · base sb/main" : t.branch
    }
}

enum StartWords {
    static func pill(_ s: StartPhase) -> String {
        switch s.phase {
        case "machine": return s.machine.isEmpty ? "Waiting for a machine" : "Waiting for \(s.machine)"
        case "image": return s.built ? "Building image" : "Checking image"
        case "sending": return "Sending image"
        case "repos": return "Fetching repositories"
        case "pulling": return s.total > 0 ? "Downloading image \(s.done)/\(s.total)" : "Downloading image"
        case "building": return "Building image"
        case "workspace": return s.total > 0 ? "Copying repositories \(s.done)/\(s.total)" : "Preparing workspace"
        case "agent": return "Starting agent"
        default: return "Starting"
        }
    }

    static func line(_ phase: String, _ s: StartPhase) -> String {
        let m = s.machine
        switch phase {
        case "machine": return m.isEmpty ? "Waiting for a machine to come online" : "Waiting for \(m) to come online"
        case "image": return s.imageBuilt ? "Built the project's image" : (s.built && s.phase == "image" ? "Building the project's image" : "Project image")
        case "sending": return "Sending the image to \(m)"
        case "repos": return "Fetching the repositories"
        case "pulling": return "Downloading the image"
        case "building": return "Building the image on \(m)"
        case "workspace": return phase == s.phase && s.copying ? "Copying the repositories to \(m)" : "Preparing the workspace"
        case "agent": return "Starting the agent"
        default: return phase
        }
    }
}

struct ContextPanel: View {
    let stats: ChatStats
    var chat: ChatSession? = nil
    let tint: Color
    let used: Double

    static let categories: [(key: String, name: String, color: Color)] = [
        ("system", "System prompt", Color.primary.opacity(0.25)),
        ("instructions", "Instructions (AGENTS.md, memory)", Color.primary.opacity(0.45)),
        ("agent_tools", "Agent tools", Color.sbCyan),
        ("mcp_tools", "Switchboard & MCP tools", Color.sbCyan.opacity(0.55)),
        ("conversation", "Conversation", Color.primary.opacity(0.7)),
        ("tool_results", "Tool results", Color.sbGreen),
        ("output", "Last answer", Color.sbPink),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if stats.limit > 0 { figures }
            if let chat { ChatUseView(chat: chat, divided: stats.limit > 0) }
        }
        .padding(16)
        .frame(width: 440)
    }

    @ViewBuilder private var figures: some View {
        HStack(alignment: .firstTextBaseline) {
            Text("\(stats.context.formatted()) / \(stats.limit.formatted()) tokens").font(.headline.monospacedDigit())
            Spacer()
            Text("\(Int((used * 100).rounded()))%").font(.headline).foregroundStyle(.tint)
        }
        if !stats.known {
            Text("This model's context size isn't known: set it in Settings → Models.").font(.caption).foregroundStyle(.secondary)
        }
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(.quaternary)
                Capsule().fill(tint).frame(width: max(6, g.size.width * used))
                if stats.compactAt > 0 {
                    Rectangle().fill(.sbYellow).frame(width: 2)
                        .offset(x: g.size.width * min(1, Double(stats.compactAt) / Double(max(1, stats.limit))))
                }
            }
        }
        .frame(height: 6)
        if stats.compactAt > 0 {
            Text(stats.compactKind == "refresh" ? "starts afresh at ≈\(Steps.k(stats.compactAt))" : "summarises at ≈\(Steps.k(stats.compactAt))")
                .font(.caption).foregroundStyle(.secondary)
        }
        if stats.breakdown.exists {
            let vals = Self.categories.map { c in (c, c.key == "output" ? stats.output : stats.breakdown[c.key].int) }
            let sum = max(1, vals.reduce(0) { $0 + $1.1 })
            GeometryReader { g in
                HStack(spacing: 0) {
                    ForEach(vals.filter { $0.1 > 0 }, id: \.0.key) { c, v in
                        Rectangle().fill(c.color).frame(width: g.size.width * Double(v) / Double(sum))
                    }
                }
                .clipShape(Capsule())
            }
            .frame(height: 7)
            if stats.breakdown["cached"].int > 0 {
                Text("≈\(Steps.k(stats.breakdown["cached"].int)) of the input came from cache"
                     + (stats.breakdown["new"].int > 0 ? " · ≈\(Steps.k(stats.breakdown["new"].int)) new" : ""))
                    .font(.caption).foregroundStyle(.secondary)
            }
            VStack(spacing: 2) {
                ForEach(vals.sorted { $0.1 > $1.1 }, id: \.0.key) { c, v in
                    HStack(spacing: 8) {
                        RoundedRectangle(cornerRadius: 2).fill(c.color).frame(width: 10, height: 10)
                        Text(c.name).lineLimit(1)
                        Spacer()
                        ZStack(alignment: .leading) {
                            Capsule().fill(.quaternary)
                            Capsule().fill(c.color).frame(width: 60 * Double(v) / Double(max(1, stats.context)))
                        }.frame(width: 60, height: 4)
                        Text((c.key == "output" ? "" : "≈") + Steps.tokens(v)).monospacedDigit().frame(width: 60, alignment: .trailing)
                        Text("\(Int((Double(v) * 100 / Double(max(1, stats.context))).rounded()))%").monospacedDigit()
                            .foregroundStyle(.secondary).frame(width: 36, alignment: .trailing)
                    }
                    .font(.callout)
                    .frame(height: 22)
                }
            }
        }
        let meta = [stats.tps > 0 ? "\(Int(stats.tps.rounded())) tok/s" : nil,
                    stats.ttftMs > 0 ? String(format: "first token %.1f s", locale: Locale(identifier: "en_US_POSIX"), Double(stats.ttftMs) / 1000) : nil,
                    stats.compactions > 0 ? "summarised \(stats.compactions)×" : nil].compactMap { $0 }
        if !meta.isEmpty { Text(meta.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary) }
    }
}

struct TimersChip: View {
    let chat: ChatSession
    @State private var show = false
    var body: some View {
        let live = chat.timers.filter { $0["active"].boolOrNil != false }
        if !live.isEmpty {
            Button { show.toggle() } label: {
                Label("\(live.count)", systemImage: "alarm").font(.caption).fixedSize()
            }
            .buttonStyle(.bordered).controlSize(.small)
            .help(live.count == 1 ? "1 timer" : "\(live.count) timers")
            .popover(isPresented: $show) { TimersList(chat: chat) }
            .onChange(of: AppStore.shared.openThreadID) { _, _ in show = false }
        }
    }
}

/// The chat's timers, each with Cancel (the chip's list, and the ••• menu's at the tight form).
struct TimersList: View {
    let chat: ChatSession
    var body: some View {
        let live = chat.timers.filter { $0["active"].boolOrNil != false }
        VStack(alignment: .leading, spacing: 8) {
            Text("Timers").font(.headline)
            if live.isEmpty { Text("No timers").foregroundStyle(.secondary) }
            ForEach(Array(live.enumerated()), id: \.offset) { _, tm in
                let due = tm["due"].int64 - Int64(Date().timeIntervalSince1970 * 1000)
                HStack {
                    VStack(alignment: .leading) {
                        Text(tm["note"].string.isEmpty ? "Timer" : "«\(oneLine(tm["note"].string, 80))»").lineLimit(2)
                        Text("in " + Steps.timeSpan(due) + (tm["every_s"].int64 > 0 ? ", then every " + Steps.timeSpan(tm["every_s"].int64 * 1000) : ""))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Cancel") {
                        Task {
                            try? await AppStore.shared.client?.call("DELETE", "/threads/\(chat.threadID)/timers/\(tm["id"].string)")
                            await chat.loadTimers()
                        }
                    }
                }
            }
        }
        .padding(16).frame(width: 340)
    }
}

/// Where the Resources chip goes (RES-002): nothing until the server has chat resources.
struct DoneBanner: View {
    let chat: ChatSession
    let banner: JSON
    @State private var armed: Date? = nil

    var body: some View {
        let uncommitted = banner["uncommitted"].array
        VStack(alignment: .leading, spacing: 8) {
            if uncommitted.isEmpty {
                Text(banner["error"].string).textSelection(.enabled)
                HStack { Spacer(); Button("Dismiss") { chat.doneBanner = nil } }
            } else {
                Text("\(chat.thread?.label ?? "This agent") has work that isn't committed. Marking it done deletes its workspace, so this would be lost:")
                ForEach(Array(uncommitted.enumerated()), id: \.offset) { _, u in
                    let who = u["chat"].string != chat.threadID ? (AppStore.shared.threads[u["chat"].string]?.label ?? "agent") + " · " : ""
                    Text(who + u["repo"].string + ":  " + u["files"].strings.joined(separator: ", "))
                        .font(.callout.monospaced()).textSelection(.enabled)
                }
                Text("Ask the agent to commit it, or discard it.").foregroundStyle(.secondary)
                HStack {
                    Spacer()
                    Button("Keep It") { chat.doneBanner = nil }
                    Button(armed == nil ? "Discard and Mark Done" : "Discard for Good?", role: .destructive) {
                        if let a = armed {
                            if Date().timeIntervalSince(a) < 0.5 { return }
                            chat.markDone(discard: true)
                        } else { armed = Date() }
                    }
                }
            }
        }
        .padding(12)
        .background(Color.sbYellow.opacity(0.15), in: RoundedRectangle(cornerRadius: 10))
        .padding(.horizontal, 16).padding(.bottom, 8)
    }
}

struct ConsultEndedNote: View {
    @Environment(AppStore.self) private var store
    let chat: ChatSession
    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "lock").foregroundStyle(.secondary)
            Text("This consult agent has ended: its chat is a read-only record. Its report and changes are with the chat that asked it.")
                .font(.callout).foregroundStyle(.secondary)
            Spacer()
            if let asker = chat.thread?.parentID, store.threads[asker] != nil {
                Button("Open that chat") { store.openChat(asker) }
            }
        }
        .padding(12)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 12))
        .padding(.horizontal, 16).padding(.bottom, 12)
        .frame(maxWidth: TranscriptView.column + 32)
    }
}
