import SwiftUI

/// The counts the dock's pills show that no view keeps: the project's connected tools and the
/// artifacts count (client contract, "The chat dock").
@MainActor @Observable
final class DockData {
    static let shared = DockData()

    private(set) var toolsProject = ""
    private(set) var servers: [JSON] = []
    private(set) var network = ""
    @ObservationIgnored private var toolsSeq = 0
    @ObservationIgnored private var toolsPending: Task<Void, Never>?

    /// Per chat (or "p:<project>" for a chat that sees the whole project): the server's count.
    private(set) var artifacts: [String: Int] = [:]
    @ObservationIgnored private var artifactSeq: [String: Int] = [:]

    /// Reads the project's tools; a burst of calls is one read, and only the newest answer counts.
    func loadTools(_ store: AppStore, _ pid: String) {
        guard !pid.isEmpty else { return }
        if pid != toolsProject { toolsProject = pid; servers = []; network = store.project(pid)?.network ?? "" }
        toolsPending?.cancel()
        toolsPending = Task {
            try? await Task.sleep(for: .milliseconds(40))
            if Task.isCancelled { return }
            toolsSeq += 1
            let seq = toolsSeq
            guard let c = store.client, let j = try? await c.get("/projects/\(pid)/mcp") else { return }  // (a failed read keeps what showed)
            guard seq == toolsSeq, pid == toolsProject else { return }
            servers = j["servers"].array
            network = j["network"].stringOrNil ?? store.project(pid)?.network ?? ""
        }
    }

    /// The chat's artifacts (or the project's, for a chat that sees the whole project), counted by the server.
    func loadArtifacts(_ store: AppStore, pid: String, tid: String, wholeProject: Bool) {
        guard let c = store.client, !pid.isEmpty else { return }
        let key = wholeProject ? "p:\(pid)" : tid
        let seq = (artifactSeq[key] ?? 0) + 1
        artifactSeq[key] = seq
        Task {
            if wholeProject {
                guard let (_, resp) = try? await c.callFull("GET", "/projects/\(pid)/artifacts", query: ["limit": "1"]),
                      artifactSeq[key] == seq else { return }
                artifacts[key] = resp.value(forHTTPHeaderField: "X-Total-Count").flatMap(Int.init) ?? artifacts[key]
            } else {
                guard let (j, resp) = try? await c.callFull("GET", "/projects/\(pid)/artifacts", query: ["limit": "1000", "chat": tid]),
                      artifactSeq[key] == seq else { return }
                // kept to this chat's: a server that doesn't know `chat` can't show the project's as the chat's
                let mine = j.array.filter { $0["thread_id"].string == tid }.count
                let total = resp.value(forHTTPHeaderField: "X-Total-Count").flatMap(Int.init)
                artifacts[key] = mine < j.array.count ? mine : (total ?? mine)
            }
        }
    }

    func artifactCount(pid: String, tid: String, wholeProject: Bool) -> Int? { artifacts[wholeProject ? "p:\(pid)" : tid] }
}

/// A row of pills under the chat header, one per view of the chat and project, each with its
/// live state (client contract, "The chat dock"). A pill opens its view over the window; Tools
/// opens a list under itself.
struct ChatDock: View {
    @Environment(AppStore.self) private var store
    let chat: ChatSession

    private var thread: ChatThread? { chat.thread }
    private var tid: String { chat.threadID }
    private var pid: String { thread?.projectID ?? "" }
    /// The coordinator: an orchestrator chat with no parent. It changes no code itself.
    private var lean: Bool { thread?.isCoordinator ?? false }
    /// A chat that sees the whole project: no parent, and the coordinator or the project's main chat.
    private var wholeProject: Bool { (thread?.parentID.isEmpty ?? false) && (lean || chat.isMain) }

    var body: some View {
        let data = DockData.shared
        let dock = DockStore.shared
        let st = dock.state(tid)
        let changes = DockPills.changes(repos: st.repos, error: st.error, known: st.known, readAt: st.readAt,
                                        drafts: dock.drafts(tid).count, working: thread?.isWorking ?? false)
        let tree = DockRules.tree(tid, parents: store.threads.mapValues(\.parentID))
        let prs = store.pulls
        let pulls = DockPills.pulls(tree: prs.filter { tree.contains($0.threadID) }, others: prs.filter { !tree.contains($0.threadID) }, lean: lean)
        let arts = data.artifactCount(pid: pid, tid: tid, wholeProject: wholeProject)
        let tools = DockPills.tools(servers: data.toolsProject == pid ? data.servers : [],
                                    network: data.toolsProject == pid ? data.network : store.project(pid)?.network ?? "")
        ViewThatFits(in: .horizontal) {
            ForEach(0..<4) { form in
                row(form: form, changes: changes, pulls: pulls, arts: arts, tools: tools)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                row(form: 3, changes: changes, pulls: pulls, arts: arts, tools: tools)
            }
            .id(tid)
        }
        .padding(.horizontal, 16).padding(.bottom, 8)
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
        .clipped()
        .background(.bar)
        .task(id: pid) { data.loadTools(store, pid) }
        .task(id: tid) { data.loadArtifacts(store, pid: pid, tid: tid, wholeProject: wholeProject) }
        .onChange(of: store.project(pid)?.network) { _, _ in data.loadTools(store, pid) }
        .onChange(of: store.connected) { _, now in if now { data.loadTools(store, pid) } }
        .onReceive(NotificationCenter.default.publisher(for: .dockData)) { n in
            guard let kind = n.object as? String else { return }
            if kind == "tools" { data.loadTools(store, pid) }
            if kind == "artifacts" { data.loadArtifacts(store, pid: pid, tid: tid, wholeProject: wholeProject) }
        }
    }

    private func row(form: Int, changes: DockPills.ChangesLook, pulls: DockPills.PullsLook, arts: Int?, tools: DockPills.ToolsLook) -> some View {
        HStack(spacing: 6) {
            if !lean { changesPill(changes, form: form) }
            pullsPill(pulls, form: form)
            Rectangle().fill(.separator).frame(width: 1, height: 14).padding(.horizontal, 2)
            DockPill(active: store.dock == .artifacts, dimmed: (arts ?? 0) == 0,
                     help: artifactsTip(arts), action: { open(.artifacts) }) {
                Image(systemName: "square.stack.3d.up")
                if form < 1 { Text("Artifacts") }
                if let arts, arts > 0 { Text("\(arts)").fontWeight(.semibold) }
            }
            DockPill(active: store.dock == .memory, help: "Project memory: rules, facts and notes agents read (⇧⌘M)", action: { open(.memory) }) {
                Image(systemName: "book")
                if form < 1 { Text("Memory") }
            }
            DockPill(active: store.dock == .skills, help: "Skills: run one with /name (⇧⌘K)", action: { open(.skills) }) {
                Image(systemName: "wand.and.stars")
                if form < 1 { Text("Skills") }
            }
            ToolsPill(look: tools, form: form, pid: pid)
        }
        .fixedSize()
    }

    private func changesPill(_ c: DockPills.ChangesLook, form: Int) -> some View {
        DockPill(active: store.dock == .changes, dimmed: c.dimmed, help: c.tip, action: { open(.changes) }) {
            Image(systemName: "plus.forwardslash.minus")
            if let n = c.files {
                Text(form < 2 ? (n == 1 ? "1 file" : "\(n) files") : "\(n)").fontWeight(.semibold)
                if c.lines && form < 3 {
                    Text("+\(c.added)").font(.system(size: 11).monospaced()).foregroundStyle(.sbGreen)
                    Text("\u{2212}\(c.deleted)").font(.system(size: 11).monospaced()).foregroundStyle(.sbRed)
                }
            } else if form < 3 || c.warn {
                Text("Changes")
            }
            if c.warn { Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 11)).foregroundStyle(.sbYellow) }
            if c.drafts > 0 {
                Image(systemName: "text.bubble").font(.system(size: 11)).foregroundStyle(.sbYellow)
                Text("\(c.drafts)").foregroundStyle(.sbYellow)
            }
        }
    }

    private func pullsPill(_ p: DockPills.PullsLook, form: Int) -> some View {
        DockPill(active: store.dock == .pulls, dimmed: p.dimmed, help: p.tip, action: { open(.pulls) }) {
            Image(systemName: p.symbol).foregroundStyle(Self.color(p.tint) ?? .primary)
            let word = form >= 2 && (p.word == "Draft" || p.word == "Merged" || p.word == "Closed" || (lean && p.word == "Pull requests")) ? "" : p.word
            if p.numberFirst {
                Text(p.number).fontWeight(.semibold)
                if !word.isEmpty { Text(word) }
            } else {
                if !word.isEmpty { Text(word) }
                if !p.number.isEmpty { Text(p.number).fontWeight(.semibold) }
            }
            if let g = p.glyph { Image(systemName: g.symbol).font(.system(size: 11)).foregroundStyle(Self.color(g.tint) ?? .secondary) }
        }
    }

    private func artifactsTip(_ n: Int?) -> String {
        if wholeProject { return "Artifacts: \(n ?? 0) in the project (⇧⌘A). Search and delete: ⇧⌘F" }
        let made = (n ?? 0) == 0 ? "none made in this chat yet" : (n == 1 ? "1 made in this chat" : "\(n!) made in this chat")
        return "Artifacts: \(made) (⇧⌘A). The whole project's, to search and delete: ⇧⌘F"
    }

    private func open(_ p: DockPanel) {
        if let held = DockStore.shared.editHolds, held != p, store.dock == held { store.toast("Save or cancel the edit first."); return }
        store.dock = store.dock == p ? nil : p
    }

    static func color(_ t: DockPills.Tint) -> Color? {
        switch t {
        case .none: return nil
        case .green: return .sbGreen
        case .yellow: return .sbYellow
        case .red: return .sbRed
        case .purple: return .sbPurple
        }
    }
}

/// One pill: rest, hover, active (its view showing) and dimmed; the tooltip is its accessible name.
struct DockPill<Content: View>: View {
    var active = false
    var dimmed = false
    let help: String
    let action: () -> Void
    @ViewBuilder let content: () -> Content
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) { content() }
                .font(.system(size: 12))
                .padding(.horizontal, 10)
                .frame(height: 26)
                .foregroundStyle(active ? Color.sbAccent : (dimmed ? Color.secondary : Color.primary))
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(active ? Color.sbAccent.opacity(0.14) : (dimmed && !hover ? Color.clear : Color.primary.opacity(hover ? 0.09 : 0.04))))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(active ? Color.sbAccent.opacity(0.55) : Color.primary.opacity(0.1), lineWidth: 1))
                .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .help(help)
        .accessibilityLabel(help)
    }
}

/// Tools: the project's connected tools its agents get; a click lists them under the pill.
struct ToolsPill: View {
    @Environment(AppStore.self) private var store
    let look: DockPills.ToolsLook
    let form: Int
    let pid: String
    @State private var showing = false

    var body: some View {
        DockPill(active: showing, dimmed: look.dimmed, help: look.tip, action: { showing.toggle() }) {
            Image(systemName: look.symbol)
            if form < 1 { Text("Tools") }
            if look.count > 0 && !look.offline { Text("\(look.count)").fontWeight(.semibold) }
            if !look.offline, let c = ChatDock.color(look.alert) {
                Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 11)).foregroundStyle(c)
            }
        }
        .popover(isPresented: $showing, arrowEdge: .bottom) { list }
        .onChange(of: store.openThreadID) { _, _ in showing = false }
    }

    private var list: some View {
        let servers = DockData.shared.toolsProject == pid ? DockData.shared.servers.filter { $0["enabled"].bool } : []
        return VStack(alignment: .leading, spacing: 10) {
            if look.offline {
                Text("Off: this project has no network access, so its agents get none of these.").foregroundStyle(.sbYellow)
            } else if servers.isEmpty {
                Text("None are on for this project. Turn some on, or add the project's own, in its settings.").foregroundStyle(.secondary)
            } else {
                Text("Every chat, agent and automation in this project may use these, with your sign-in.").foregroundStyle(.secondary)
            }
            if !look.offline {
                ForEach(servers, id: \.self) { s in
                    let st = DockPills.state(s)
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: s["project_id"].string.isEmpty ? "globe" : "folder").foregroundStyle(.secondary).frame(width: 16)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(s["name"].string).fontWeight(.medium)
                            Text("\(Self.host(s)) · \(s["allowed"].int) allowed · \(s["asked"].int) ask · \(s["off"].int) off")
                                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer(minLength: 8)
                        Text(st.word).font(.caption).foregroundStyle(ChatDock.color(st.tint) ?? .secondary)
                    }
                }
            }
            Divider()
            Button("Choose in project settings") {
                showing = false
                if let p = store.project(pid) { store.projectSettingsSection = .network; store.projectSettingsFor = p }
            }
            .buttonStyle(.link)
        }
        .font(.callout)
        .padding(14)
        .frame(width: 380, alignment: .leading)
    }

    static func host(_ s: JSON) -> String {
        let h = s["host"].string
        if !h.isEmpty { return String(h.split(separator: ":").first ?? "") }
        return URL(string: s["url"].string)?.host() ?? s["url"].string
    }
}

extension Notification.Name {
    /// A pill's count may have changed: object "tools" or "artifacts".
    static let dockData = Notification.Name("sb.dockData")
}
