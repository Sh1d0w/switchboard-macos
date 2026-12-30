import SwiftUI

/// The Pull requests panel (client contract, "Pull request cards and the Pull requests panel"):
/// This chat (the open chat's tree) or Project, grouped by the agent that opened them.
/// The coordinator's is "Open pull requests", open ones only.
struct DockPulls: View {
    @Environment(AppStore.self) private var store
    @State private var raw: [JSON] = []
    @State private var seq = 0
    @State private var loaded = false
    @State private var error = ""
    @State private var scope = DockArtifacts.Scope.chat
    /// The request previewed in place of the list (on a server with the preview).
    @State private var open: (repo: String, number: Int, row: JSON, project: String)? = nil

    /// This chat's commits in a repository that no request shows, opened in the list's place.
    @State private var openBranch = ""

    private var tid: String { store.chat?.threadID ?? "" }
    private var lean: Bool { store.chat?.thread?.isCoordinator ?? false }

    private var tree: Set<String> {
        DockRules.tree(tid, parents: store.threads.mapValues(\.parentID))
    }

    var body: some View {
        let all = lean ? raw.filter { $0["state"].string == "open" } : raw
        let inTree = all.filter { tree.contains($0["thread_id"].string) }
        let shown = scope == .chat ? inTree : all
        SwiftUI.Group {
            if let o = open {
                PullDetailView(projectID: o.project, repo: o.repo, number: o.number, row: o.row,
                           onBack: { open = nil },
                           onOther: { r, n in open = (r, n, raw.first { $0["repo"].string == r && $0["number"].int == n } ?? .null, o.project) })
                    .id("\(o.repo)#\(o.number)")
            } else if !openBranch.isEmpty {
                BranchDetailView(tid: tid, repo: openBranch, onBack: { openBranch = "" })
            } else {
                list(all: all, shown: shown)
            }
        }
        .task(id: tid) { if !lean { DockStore.shared.ensureChanges(store, tid, age: 0) } }
        // a push, or a turn's end, changes what the branch has
        .onChange(of: store.threads[tid]?.isWorking ?? false) { _, w in if !w && !lean { DockStore.shared.fetchChanges(store, tid) } }
        .onChange(of: raw.filter { $0["thread_id"].string == tid }.map { $0["repo"].string + $0["head_sha"].string }) { _, _ in
            if !lean { DockStore.shared.fetchChanges(store, tid) }
        }
        .onChange(of: "\(DockStore.shared.openRepo)|\(loaded)", initial: true) { _, _ in openWanted() }
        // (another project's list: the preview goes back to it)
        .onChange(of: store.currentProjectID) { _, _ in open = nil }
    }

    /// A comment's link: its repository's request (the open one, else the last), or the branch.
    private func openWanted() {
        let repo = DockStore.shared.openRepo
        guard loaded, !repo.isEmpty else { return }
        DockStore.shared.openRepo = ""
        let prs = raw.filter { $0["thread_id"].string == tid && $0["repo"].string == repo }
        if let p = prs.first(where: { $0["state"].string == "open" }) ?? prs.max(by: { $0["number"].int < $1["number"].int }), store.whoami["pull_preview"].bool {
            openBranch = ""; show(p)
        } else { open = nil; openBranch = repo }
    }

    /// What the chat committed that no request shows, a row per repository.
    static func loose(repos: [JSON], pulls: [JSON], tid: String, loading: Bool) -> [JSON] {
        repos.filter { r in
            let prs = pulls.filter { $0["thread_id"].string == tid && $0["repo"].string == r["repo"].string }
            if !prs.isEmpty && loading { return false }  // (its head may be the older one)
            let err = r["error"].string
            if !err.isEmpty { return prs.isEmpty && err != "Nothing committed yet." }
            return !r["files"].array.isEmpty && !prs.contains { $0["head_sha"].string == r["head"].string }
        }
    }

    static func looseLine(_ r: JSON) -> String {
        if !r["error"].string.isEmpty { return r["error"].string }
        let files = r["files"].array, n = r["commits"].array.count, (a, d) = DiffParse.counts(files)
        return [n == 1 ? "1 commit" : "\(n) commits", DiffParse.filesLabel(files.count), "+\(a) \u{2212}\(d)"].joined(separator: "  ·  ")
    }

    private func looseRows(_ rows: [JSON]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("On this chat's branch").foregroundStyle(.secondary)
            VStack(spacing: 0) {
                ForEach(rows, id: \.["repo"].string) { r in
                    let bad = !r["error"].string.isEmpty
                    Button { openBranch = r["repo"].string } label: {
                        HStack(spacing: 10) {
                            Image(systemName: bad ? "exclamationmark.triangle" : "circle.and.line.horizontal").foregroundStyle(bad ? Color.sbYellow : .secondary).frame(width: 24)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(r["repo"].string).fontWeight(.medium)
                                Text(Self.looseLine(r)).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(10).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .background(.background.secondary, in: RoundedRectangle(cornerRadius: 12))
        }
    }

    /// A row opens its preview in the app; a server from before the preview opens it on the host.
    private func show(_ p: JSON) {
        if store.whoami["pull_preview"].bool, let pid = store.currentProjectID {
            open = (p["repo"].string, p["number"].int, p, pid)
        } else if let u = URL(string: p["url"].string), !p["url"].string.isEmpty {
            store.openLink(u)
        }
    }

    @ViewBuilder private func list(all: [JSON], shown: [JSON]) -> some View {
        VStack(spacing: 0) {
            DockHeader(title: lean ? "Open pull requests" : "Pull requests",
                       detail: lean ? "\(shown.count) open" : DockRules.prSummary(shown)) {
                DockIconButton(label: "Check again on GitHub/GitLab", symbol: "arrow.clockwise") {
                    Task { await load(refresh: true) }
                    if !lean { DockStore.shared.fetchChanges(store, tid) }
                }
            }
            Picker("Scope", selection: $scope) {
                ForEach(DockArtifacts.Scope.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented).labelsHidden().padding(.horizontal, 14).padding(.bottom, 6)
            if !error.isEmpty { Text(error).font(.caption).foregroundStyle(.sbRed).padding(.horizontal, 14) }
            let st = DockStore.shared.state(tid)
            let loose = lean ? [] : Self.loose(repos: st.repos, pulls: raw, tid: tid, loading: st.loading)
            if shown.isEmpty && loose.isEmpty {
                empty(all: all)
                Spacer()
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        let gs = groups(shown)
                        ForEach(Array(gs.enumerated()), id: \.element.id) { i, g in
                            if scope == .project && !tree.contains(g.id) && (i == 0 || tree.contains(gs[i - 1].id)) {
                                Text("Elsewhere in the project").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                                    .padding(.top, 4)
                            }
                            group(g)
                        }
                        if !lean && shown.contains(where: { $0["state"].string != "open" }) {
                            Text("Merged and closed requests stay here for a week (the latest 20).")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        if !loose.isEmpty { looseRows(loose) }
                    }
                    .padding(14).frame(maxWidth: 900).frame(maxWidth: .infinity)
                }
            }
        }
        .task { await load() }
        .onChange(of: store.pulls) { _, _ in Task { await load() } }
    }

    struct Group: Identifiable { var id: String; var items: [JSON] }

    /// The open chat's own group, then the rest of its tree, then the others; each in the
    /// list's order (newest first).
    private func groups(_ list: [JSON]) -> [Group] {
        var order: [String] = []
        var byID: [String: [JSON]] = [:]
        for p in list {
            let t = p["thread_id"].string
            if byID[t] == nil { order.append(t) }
            byID[t, default: []].append(p)
        }
        let rank = { (id: String) -> Int in id == tid ? 0 : (tree.contains(id) ? 1 : 2) }
        let sorted = order.enumerated().sorted { a, b in
            rank(a.element) != rank(b.element) ? rank(a.element) < rank(b.element) : a.offset < b.offset
        }
        return sorted.map { Group(id: $0.element, items: byID[$0.element] ?? []) }
    }

    @ViewBuilder private func group(_ g: Group) -> some View {
        let t = store.threads[g.id]
        VStack(alignment: .leading, spacing: 6) {
            Button {
                if t != nil { store.openChat(g.id) }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "cpu").foregroundStyle(.secondary)
                    Text(t.map(store.chatLabel) ?? "An agent").fontWeight(.semibold).lineLimit(1)
                    if g.id == tid { Text("this chat").font(.caption).foregroundStyle(.secondary) }
                }
            }
            .buttonStyle(.plain)
            .disabled(t == nil)
            VStack(spacing: 0) {
                ForEach(Array(g.items.enumerated()), id: \.offset) { i, p in
                    if i > 0 { Divider() }
                    DockPullRow(pr: p, canOpenChat: t != nil && g.id != tid, onOpen: { show(p) })
                }
            }
            .background(.background.secondary, in: RoundedRectangle(cornerRadius: 12))
        }
    }

    @ViewBuilder private func empty(all: [JSON]) -> some View {
        if all.isEmpty {
            DockEmpty(symbol: "arrow.triangle.pull", title: lean ? "No open pull requests" : "No pull requests yet",
                      detail: "Agents open a draft when their work is ready, and Switchboard follows it until it's merged.")
        } else {
            VStack(spacing: 10) {
                DockEmpty(symbol: "arrow.triangle.pull", title: lean ? "None open from this chat's agents" : "None from this chat lately",
                          detail: lean ? "Others in the project have open requests."
                                       : "This chat's agents have no open or recently closed request. Others in the project have.")
                Button(showLabel(all.count)) { scope = .project }
            }
        }
    }

    private func showLabel(_ n: Int) -> String {
        if lean { return n == 1 ? "Show the project's open request" : "Show the project's \(n) open requests" }
        return n == 1 ? "Show the project's request" : "Show the project's \(n) requests"
    }

    private func load(refresh: Bool = false) async {
        guard let c = store.client, let pid = store.currentProjectID else { return }
        seq += 1
        let mine = seq
        do {
            // refresh=1 asks GitHub/GitLab again; without it the server answers from what it holds
            let list = try await c.get("/projects/\(pid)/pulls", query: refresh ? ["refresh": "1"] : [:]).array
            guard mine == seq else { return }  // a newer answer is on its way or here
            raw = list
            error = ""
        } catch {
            guard mine == seq else { return }
            self.error = error.localizedDescription
        }
        loaded = true
    }
}

struct DockPullRow: View {
    @Environment(AppStore.self) private var store
    let pr: JSON
    var canOpenChat = true
    /// Opens the request (its preview, or the host's page).
    var onOpen: (() -> Void)? = nil

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            DockPRChips.stateIcon(pr).font(.title3).frame(width: 24)
            VStack(alignment: .leading, spacing: 4) {
                Text(pr["title"].string.isEmpty ? "Untitled request" : pr["title"].string).fontWeight(.medium).lineLimit(2)
                Text("\(pr["repo"].string) #\(pr["number"].int)" + (pr["branch"].string.isEmpty ? "" : " · \(pr["branch"].string) → \(pr["base"].string)"))
                    .font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                DockPRChips(pr: pr, showChecked: true)
            }
            Spacer(minLength: 0)
            if canOpenChat, store.threads[pr["thread_id"].string] != nil {
                DockIconButton(label: "Open the agent's chat", symbol: "bubble.left") { store.openChat(pr["thread_id"].string) }
            }
        }
        .padding(10)
        .contentShape(Rectangle())
        .onTapGesture {
            if let onOpen { onOpen() } else if let u = URL(string: pr["url"].string), !pr["url"].string.isEmpty { store.openLink(u) }
        }
        .contextMenu {
            if let u = URL(string: pr["url"].string), !pr["url"].string.isEmpty {
                Button("Open in Browser") { store.openLink(u) }
                Button("Copy Link") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(pr["url"].string, forType: .string)
                }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isLink)
    }
}

/// The request's status chips as the contract words them (state, checks, conflicts, changes
/// requested, reviews; panel rows add when it was last checked).
struct DockPRChips: View {
    let pr: JSON
    var showChecked = false

    var body: some View {
        let open = pr["state"].string == "open"
        let watched = pr["checked"].int64 > 0
        let mr = ["gitlab", "merge_request"].contains(pr["kind"].string) || pr["url"].string.contains("/merge_requests/")
        FlowChips {
            chip(stateWord, Self.stateColor(pr), filled: true)
            if open && watched {
                switch pr["checks"].string {
                case "passing": chip("Checks passing", .sbGreen, symbol: "checkmark.circle")
                case "failing": chip("Checks failing", .sbRed, symbol: "xmark.circle")
                case "pending": chip("Checks running", .sbYellow, symbol: "circle.dotted")
                case "none": chip("No checks", .secondary, symbol: "circle.dashed")
                default:
                    chip("Checks unknown", .secondary, symbol: "questionmark.circle")
                        .help(mr ? "Switchboard can't read this request's pipeline."
                                 : "Switchboard can't read this request's checks: the GitHub App needs the Checks and Commit statuses read permissions (GitHub → Settings → Developer settings → GitHub Apps → Permissions & events).")
                }
            }
            if open && pr["conflict"].bool {
                chip("Conflicts", .sbRed, symbol: "exclamationmark.triangle")
                    .help("The branch conflicts with \(pr["base"].string.isEmpty ? "its target" : pr["base"].string): the agent is asked to merge it in.")
            }
            if open && pr["changes_requested"].bool { chip("Changes requested", .sbYellow, symbol: "text.bubble") }
            if pr["reviews"].int > 0 {
                chip(pr["reviews"].int == 1 ? "1 review" : "\(pr["reviews"].int) reviews", .secondary)
                    .help("Reviews and review comments so far")
            }
            if showChecked && open {
                Label(DockRules.checkedLabel(pr["checked"].int64), systemImage: "clock")
                    .font(.caption2).foregroundStyle(.secondary)
            }
        }
    }

    private var stateWord: String {
        if pr["draft"].bool && pr["state"].string == "open" { return "Draft" }
        switch pr["state"].string {
        case "merged": return "Merged"
        case "closed": return "Closed"
        default: return "Open"
        }
    }

    private func chip(_ s: String, _ c: Color, symbol: String? = nil, filled: Bool = false) -> some View {
        HStack(spacing: 3) {
            if let symbol { Image(systemName: symbol) }
            Text(s)
        }
        .font(.caption2.weight(.medium))
        .padding(.horizontal, 6).padding(.vertical, 2)
        .background(c.opacity(filled ? 0.22 : 0.12), in: .capsule)
        .foregroundStyle(c)
    }

    static func stateColor(_ pr: JSON) -> Color {
        if pr["draft"].bool && pr["state"].string == "open" { return .secondary }
        switch pr["state"].string {
        case "merged": return .sbPurple
        case "closed": return .sbRed
        default: return .sbGreen
        }
    }

    static func stateSymbol(_ pr: JSON) -> String {
        if pr["draft"].bool && pr["state"].string == "open" { return "circle.dashed" }
        switch pr["state"].string {
        case "merged": return "arrow.triangle.merge"
        case "closed": return "xmark.circle"
        default: return "arrow.triangle.pull"
        }
    }

    static func stateIcon(_ pr: JSON) -> some View {
        Image(systemName: stateSymbol(pr)).foregroundStyle(stateColor(pr))
    }

    /// The one status glyph a request shows (overview rows), worst first.
    static func glyph(_ pr: JSON) -> (symbol: String, word: String, color: Color)? {
        switch DockRules.prSeverity(pr) {
        case 0: return ("exclamationmark.triangle", "Conflicts", .sbRed)
        case 1: return ("text.bubble", "Changes requested", .sbYellow)
        case 2: return ("xmark.circle", "Checks failing", .sbRed)
        case 3: return ("circle.dotted", "Checks running", .sbYellow)
        case 4: return ("checkmark.circle", "Checks passing", .sbGreen)
        default: return nil
        }
    }
}

/// Lays chips out in rows, wrapping when they don't fit.
struct FlowChips: Layout {
    var spacing: CGFloat = 5

    init(spacing: CGFloat = 5) { self.spacing = spacing }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, row: CGFloat = 0, maxX: CGFloat = 0
        for s in subviews {
            let sz = s.sizeThatFits(.unspecified)
            if x > 0 && x + sz.width > width { y += row + spacing; x = 0; row = 0 }
            x += sz.width + spacing; row = max(row, sz.height); maxX = max(maxX, x - spacing)
        }
        return CGSize(width: min(maxX, width), height: y + row)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, row: CGFloat = 0
        for s in subviews {
            let sz = s.sizeThatFits(.unspecified)
            if x > bounds.minX && x + sz.width > bounds.maxX { y += row + spacing; x = bounds.minX; row = 0 }
            s.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(sz))
            x += sz.width + spacing; row = max(row, sz.height)
        }
    }
}
