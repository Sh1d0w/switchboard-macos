import SwiftUI

/// One request, previewed in full (the server's /pulls/{repo}/{n}/preview; the desktop's
/// PullDetail), in three tabs: Overview (gates, description, checks, reviews, commits, the agent,
/// the related requests), Changes (each file's diff, with line comments for the agent) and
/// Comments (the conversation, and a box to answer in), over the merge bar.
/// A merge is only ever this click, at the head the user has seen, with every gate green: a
/// push while the user reads asks them to look at the new commit first.
struct PullDetailView: View {
    @Environment(AppStore.self) private var store
    let projectID: String
    let repo: String
    let number: Int
    /// The list's row, shown while the preview loads.
    let row: JSON
    var onBack: () -> Void
    var onOther: (String, Int) -> Void

    @State private var pv: JSON = .null
    @State private var error = ""
    @State private var loading = false
    @State private var seen = ""
    @State private var method = "squash"
    @State private var merging = false
    @State private var confirming = false
    /// The confirm step sits where the click that opened it was: a double-click mustn't merge.
    @State private var armed = false
    @State private var mergeError = ""
    @State private var pendingLink: URL? = nil
    @State private var now = Date()
    enum Tab: String { case overview, changes, comments }
    @State private var tab = Tab.overview
    @State private var again = false
    /// GET …/diff, on a server with `pull_review`; else the agent's branch as it is now shows.
    @State private var diff: JSON = .null
    @State private var diffError = ""
    @State private var diffLoading = false
    @State private var diffPath = ""
    @State private var posting = false
    @State private var postError = ""
    @State private var posted = 0
    @State private var desc = SandboxController()
    @State private var descHeight: CGFloat = 60
    @FocusState private var focused: Bool

    private var path: String { "/projects/\(projectID)/pulls/\(repo.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(["/"])) ?? repo)/\(number)" }
    private var has: Bool { pv.exists }
    private var mode: PullLogic.Mode { PullLogic.mode(pv, seen: seen, merging: merging, confirming: confirming) }
    private var canMerge: Bool { has && PullLogic.canMerge(pv, seen: seen, merging: merging) }
    private var commits: [JSON] { pv["commits"].array.reversed() }  // newest first
    private var runs: [JSON] { pv["checks"]["runs"].array }

    var body: some View {
        VStack(spacing: 0) {
            header
            if has && !error.isEmpty {
                HStack {
                    Image(systemName: "exclamationmark.triangle").foregroundStyle(.sbRed)
                    Text(error).font(.caption).foregroundStyle(.sbRed).lineLimit(3)
                    Spacer()
                    Button { error = "" } label: { Image(systemName: "xmark") }.buttonStyle(.borderless).accessibilityLabel("Dismiss")
                }
                .padding(.horizontal, 14).padding(.top, 6)
            }
            if has {
                tabs
                Divider()
                // (each tab stays as it was left while another shows)
                ZStack {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 20) {
                            gates
                            overview
                            checksSection
                            reviewsSection
                            commitsSection
                            agentSection
                            if pv["related"].array.count > 1 { relatedSection }
                        }
                        .padding(14)
                    }
                    .shown(tab == .overview)
                    if tab == .changes { changes }
                    PullCommentsView(pv: pv, draftKey: draftKey, canComment: hostReviews, canAsk: !agentThread.isEmpty, busy: posting, error: postError,
                                     now: now, posted: posted, onComment: { t in Task { await comment(t) } }, onAsk: { t in Task { await ask(t) } },
                                     onLine: { p, l in diffPath = p; DockStore.shared.reveal = DiffReveal(path: p, side: "new", line: l); tab = .changes })
                        .shown(tab == .comments)
                }
                .frame(maxHeight: .infinity)
            } else {
                Spacer()
                Text(error.isEmpty ? "Reading the request from GitHub/GitLab…" : error)
                    .foregroundStyle(error.isEmpty ? Color.secondary : .sbRed).multilineTextAlignment(.center).padding(24)
                Spacer()
            }
            if let u = pendingLink { linkBar(u) }
            if has { mergeBar }
        }
        .focusable().focused($focused).focusEffectDisabled()
        .onEscape { if confirming { confirming = false } else { onBack() } }
        .onChange(of: tab) { _, t in if t == .changes { Task { await loadDiff(false) } } }
        .onChange(of: pv["head_sha"].string) { _, h in if !h.isEmpty { Task { await loadDiff(false) } } }
        // (a turn's end publishes the branch)
        .onChange(of: store.threads[agentThread]?.isWorking ?? false) { _, w in if !w && tab == .changes { Task { await loadDiff(false) } } }
        .task(id: "\(repo)#\(number)") { reset(); await load(false) }
        // a push, a check or a review while the user reads: seen on the next look
        .task(id: "\(repo)#\(number)|poll") {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(30))
                now = Date()
                if pv["state"].string == "open" && !merging { await load(false) }
            }
        }
        .onChange(of: canMerge) { _, ok in if !ok { confirming = false } }
        .onChange(of: confirming) { _, c in
            armed = false
            if c {
                focused = true
                Task { try? await Task.sleep(for: .milliseconds(Int(NSEvent.doubleClickInterval * 1000) + 100)); armed = true }
            }
        }
        .onAppear {
            focused = true
            desc.onLink = { u in pendingLink = u }
            desc.media = { [store] p, range in
                guard let c = store.client else { throw URLError(.notConnectedToInternet) }
                return try await c.media(p, range: range)
            }
        }
        .onDisappear { desc.clear() }
    }

    private var hostReviews: Bool { store.whoami["pull_review"].bool }
    private var isOpen: Bool { pv["state"].string == "open" }
    private var agentThread: String { let t = pv["agent"]["thread_id"].string; return store.threads[t] == nil ? "" : t }
    private var draftKey: String { "\(projectID)/\(repo)#\(number)" }

    // MARK: Changes

    private var branch: JSON { agentThread.isEmpty ? .null : DockStore.shared.state(agentThread).repos.first { $0["repo"].string == repo } ?? .null }

    private var changes: some View {
        let st = DockStore.shared.state(agentThread), br = branch
        let head = hostReviews ? diff["head_sha"].string : br["head"].string
        let files = hostReviews ? PullLogic.diffFiles(diff) : br["files"].array
        // line comments live on the agent's branch: only while it is what the diff shows
        let reviewable = isOpen && !agentThread.isEmpty && !head.isEmpty && br["head"].string == head
        var note = ""
        if hostReviews && diff["files_truncated"].bool {
            note = "Only the first \(files.count) files are listed: the rest are on GitHub/GitLab."
        } else if head != pv["head_sha"].string {
            note = !hostReviews ? "The agent's branch as it is now; the request is at \(PullLogic.short(pv["head_sha"].string))."
                : diffError.isEmpty ? "A new commit came in: reading it…" : "The new commit's changes couldn't be read: \(diffError)"
        } else if isOpen && !br["head"].string.isEmpty && br["head"].string != head {
            note = "The agent's branch and this request are at different commits: lines take comments again once it is pushed."
        }
        return DiffFilesView(tid: agentThread, repo: repo, commit: head, files: files, truncated: !hostReviews && br["truncated"].bool, reviewable: reviewable,
                             loading: hostReviews ? diffLoading : st.loading,
                             error: hostReviews ? diffError : br["error"].string.isEmpty ? st.error : br["error"].string,
                             emptyText: hostReviews ? "This request changes no files."
                                : isOpen && !agentThread.isEmpty ? "The agent's branch has no changes to show." : "Update the server to read this request's changes here.",
                             note: note, hostURL: pv["url"].string, path: $diffPath, onRetry: { Task { await loadDiff(true) } })
    }

    private func loadDiff(_ refresh: Bool) async {
        guard has, let c = store.client else { return }
        if tab == .changes && !agentThread.isEmpty && (isOpen || !hostReviews) { DockStore.shared.fetchChanges(store, agentThread) }
        let head = pv["head_sha"].string
        guard hostReviews, !diffLoading, refresh || diff["head_sha"].string != head else { return }
        diffLoading = true
        let want = draftKey
        do {
            let j = try await c.get(path + "/diff", query: refresh ? ["refresh": "1"] : [:])
            guard want == draftKey else { return }
            diffError = j["files_note"].string
            if diffError.isEmpty { diff = j }
        } catch {
            guard want == draftKey else { return }
            diffError = error.localizedDescription
        }
        diffLoading = false
        if pv["head_sha"].string != head { await loadDiff(false) }  // (a push while it was read)
    }

    // MARK: Comments

    private func post(_ path: String, _ body: JSON) async -> JSON? {
        guard !posting, let c = store.client else { return nil }
        posting = true; postError = ""
        let key = draftKey
        do {
            let j = try await c.call("POST", path, body: body)
            DockStore.shared.pullDrafts[key] = nil
            guard key == draftKey else { return nil }
            posting = false
            return j
        } catch {
            guard key == draftKey else { return nil }
            posting = false; postError = error.localizedDescription
            return nil
        }
    }

    private func comment(_ text: String) async {
        guard let c = await post(path + "/comments", ["body": .string(text)]) else { return }
        var o = pv.object
        o["comments"] = .array(pv["comments"].array + [c])
        pv = .object(o)
        posted += 1
        await load(true)
    }

    private func ask(_ text: String) async {
        let about = "About \(repo) #\(number) “\(pv["title"].string)” (\(pv["url"].string)):"
        if await post("/threads/\(agentThread)/messages", ["text": .string(about + "\n\n" + text)]) != nil { store.toast("Sent to the agent") }
    }

    // MARK: Header and gates

    private var header: some View {
        let title = has ? pv["title"].string : row["title"].string
        var meta = ["\(repo) #\(number)"]
        if has {
            meta.append(pv["base"].string + " ← " + pv["branch"].string)
            meta.append("head " + PullLogic.short(pv["head_sha"].string))
            let n = pv["commits"].array.count
            meta.append(n == 1 ? "1 commit" : "\(n) commits")
            let f = pv["changed_files"].int
            meta.append((f == 1 ? "1 file" : "\(f) files") + "  +\(pv["additions"].int) −\(pv["deletions"].int)")
        }
        let tid = pv["agent"]["thread_id"].string
        return HStack(alignment: .top, spacing: 6) {
            DockIconButton(label: "All pull requests", symbol: "chevron.left", action: onBack)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text(title).font(.headline).lineLimit(2)
                    // (an open request's state is in its gates; the chip says only draft, merged or closed)
                    if has && (pv["state"].string != "open" || pv["draft"].bool) {
                        Text(pv["state"].string == "merged" ? "Merged" : pv["state"].string == "closed" ? "Closed" : "Draft")
                            .font(.caption2.weight(.semibold)).padding(.horizontal, 6).padding(.vertical, 2)
                            .background(DockPRChips.stateColor(pv).opacity(0.22), in: .capsule).foregroundStyle(DockPRChips.stateColor(pv))
                    }
                }
                Text(meta.joined(separator: "  ·  ")).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer(minLength: 4)
            if has && !tid.isEmpty && store.threads[tid] != nil {
                Button("Open Chat", systemImage: "bubble.left") { store.pullOpen = nil; store.dock = nil; store.openChat(tid) }
            }
            if let u = URL(string: pv["url"].string), has, !pv["url"].string.isEmpty {
                DockIconButton(label: "Open on GitHub/GitLab", symbol: "arrow.up.forward.square") { store.openLink(u) }
            }
            Button { Task { await load(true) }; Task { await loadDiff(true) } } label: {
                if loading { ProgressView().controlSize(.small) } else { Image(systemName: "arrow.clockwise") }
            }
            .buttonStyle(.borderless).disabled(loading).help("Check again on GitHub/GitLab").accessibilityLabel("Check again on GitHub/GitLab")
        }
        .padding(.horizontal, 10).padding(.top, 8)
    }

    private var gates: some View {
        FlowChips(spacing: 16) {
            ForEach(Array(PullLogic.shownGates(pv).enumerated()), id: \.offset) { _, g in
                let ok = g["ok"].bool, state = PullLogic.gateState(g, pv)
                let tint: Color = ok ? .sbGreen : ["advisor", "draft"].contains(g["key"].string) ? .sbYellow : .sbRed
                HStack(spacing: 5) {
                    if state.isEmpty { Image(systemName: ok ? "checkmark.circle" : "xmark.circle").foregroundStyle(tint) } else { StageIcon(state: state) }
                    Text(PullLogic.gateText(g, pv)).lineLimit(1)
                }
                .help(g["detail"].string)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var tabs: some View {
        let items: [(Tab, String, Int)] = [(.overview, "Overview", 0), (.changes, "Changes", pv["changed_files"].int),
                                           (.comments, "Comments", PullCommentsView.items(pv).count)]
        return HStack(spacing: 2) {
            ForEach(items, id: \.0) { t, label, n in
                Button { tab = t } label: {
                    Text(label + (n > 0 ? "  \(n)" : "")).fontWeight(tab == t ? .semibold : .regular).foregroundStyle(tab == t ? .primary : .secondary)
                        .padding(.horizontal, 10).padding(.vertical, 7)
                        .overlay(alignment: .bottom) { if tab == t { Capsule().fill(Color.sbAccent).frame(height: 2).padding(.horizontal, 10) } }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(tab == t ? .isSelected : [])
            }
            Spacer()
        }
        .padding(.horizontal, 8).padding(.top, 6)
    }

    // MARK: Sections

    private func label(_ s: String) -> some View {
        Text(s).fontWeight(.semibold).lineLimit(1).accessibilityAddTraits(.isHeader)
    }

    private func card<C: View>(@ViewBuilder _ c: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 0) { c() }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.background.secondary, in: RoundedRectangle(cornerRadius: 10))
    }

    private var overview: some View {
        let html = pv["description_html"].string
        return VStack(alignment: .leading, spacing: 8) {
            label("Description")
            if html.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Text("No description").foregroundStyle(.secondary)
            } else {
                SandboxView(controller: desc, source: html, kind: "pr", canvas: false)
                    .frame(height: descHeight)
                    .task(id: html) {
                        // the page's height, once drawn (images may grow it: read again for a while)
                        for _ in 0..<8 {
                            try? await Task.sleep(for: .milliseconds(400))
                            if let h = await desc.evaluate("document.documentElement.scrollHeight") as? Double, h > 0 {
                                descHeight = min(max(60, CGFloat(h)), 1600)
                            }
                        }
                    }
                if descHeight >= 1600 {
                    Text("The description is longer than its box: scroll over it to read the rest.").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    private var commitsSection: some View {
        let head = pv["head_sha"].string
        return VStack(alignment: .leading, spacing: 8) {
            label(commits.count == 1 ? "Commits · 1" : "Commits · \(commits.count), newest first")
            card {
                ForEach(Array(commits.enumerated()), id: \.offset) { i, c in
                    if i > 0 { Divider().padding(.leading, 12) }
                    HStack(spacing: 10) {
                        Text(PullLogic.short(c["sha"].string)).font(.caption.monospaced())
                            .foregroundStyle(c["sha"].string == head ? Color.sbAccent : .sbBlue)
                        Text(c["title"].string).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                        Text([c["author"].string, PullLogic.ago(c["at"].string, now: now)].filter { !$0.isEmpty }.joined(separator: " · ")
                             + (c["sha"].string == head ? "  ·  head" : ""))
                            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    .padding(.horizontal, 12).padding(.vertical, 7)
                }
            }
        }
    }

    private var checksSection: some View {
        let failing = PullLogic.runs(pv, "failing"), rest = PullLogic.runs(pv, "pending") + PullLogic.runs(pv, "passing")
        let passed = PullLogic.runs(pv, "passing").count
        return VStack(alignment: .leading, spacing: 8) {
            label(runs.isEmpty ? "Checks" : "Checks · \(passed) of \(runs.count) passed on \(PullLogic.short(pv["head_sha"].string))")
            if runs.isEmpty || !pv["checks"]["note"].string.isEmpty {
                Text(pv["checks"]["note"].string.isEmpty ? PullLogic.checksEmpty(pv) : pv["checks"]["note"].string).foregroundStyle(.secondary)
            }
            ForEach(Array(failing.enumerated()), id: \.offset) { _, r in
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        Image(systemName: "xmark.circle").foregroundStyle(.sbRed)
                        Text(r["name"].string).fontWeight(.semibold).lineLimit(1)
                        Text(r["seconds"].int > 0 ? "failed after \(PullLogic.duration(r["seconds"].int))" : "failed")
                            .font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        if let u = URL(string: r["url"].string), !r["url"].string.isEmpty {
                            Button("Log", systemImage: "arrow.up.forward.square") { store.openLink(u) }.buttonStyle(.link).font(.caption)
                        }
                    }
                    ForEach(Array(r["annotations"].array.enumerated()), id: \.offset) { _, a in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(a["path"].string + (a["line"].int > 0 ? ":\(a["line"].int)" : "")).font(.caption.monospaced()).foregroundStyle(.sbBlue)
                            Text(a["message"].string).font(.callout).textSelection(.enabled)
                        }
                    }
                    if !r["log_tail"].string.isEmpty {
                        // (the end of the log is where it failed)
                        ScrollViewReader { p in
                            ScrollView {
                                Text(r["log_tail"].string).font(.caption.monospaced()).textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading).padding(8)
                                Color.clear.frame(height: 1).id("end")
                            }
                            .frame(maxHeight: 240)
                            .background(.background, in: RoundedRectangle(cornerRadius: 6))
                            .onAppear { p.scrollTo("end", anchor: .bottom) }
                        }
                    }
                }
                .padding(12)
                .background(Color.sbRed.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
            }
            if !rest.isEmpty {
                card {
                    ForEach(Array(rest.enumerated()), id: \.offset) { i, r in
                        if i > 0 { Divider().padding(.leading, 12) }
                        let pending = r["status"].string == "pending"
                        HStack(spacing: 8) {
                            StageIcon(state: pending ? "running" : "passed")
                            Text(r["name"].string).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                            Text(pending ? "running" : PullLogic.duration(r["seconds"].int)).font(.caption).foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 12).padding(.vertical, 5)
                    }
                }
            }
        }
    }

    private var reviewsSection: some View {
        let th = pv["threads"].array, un = pv["unresolved"].int
        var parts = ["Reviews"]
        if !th.isEmpty { parts.append(un > 0 ? (un == 1 ? "1 thread open" : "\(un) threads open") : th.count == 1 ? "1 thread, resolved" : "\(th.count) threads, resolved") }
        return VStack(alignment: .leading, spacing: 8) {
            label(parts.joined(separator: " · "))
            if pv["reviews"].array.isEmpty && th.isEmpty {
                Text(pv["threads_note"].string.isEmpty ? "No reviews yet" : pv["threads_note"].string).foregroundStyle(.secondary)
            }
            ForEach(Array(pv["reviews"].array.enumerated()), id: \.offset) { _, r in
                let st = r["state"].string
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: st == "approved" ? "checkmark.circle" : st == "changes_requested" ? "xmark.circle" : "text.bubble")
                        .foregroundStyle(st == "approved" ? Color.sbGreen : st == "changes_requested" ? .sbRed : .secondary)
                    Text(r["author"].string + "  " + (st == "approved" ? "approved" : st == "changes_requested" ? "asked for changes" : st == "dismissed" ? "dismissed" : "commented")
                         + (r["body"].string.isEmpty ? "" : ": " + r["body"].string))
                        .frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
                    Text(PullLogic.ago(r["at"].string, now: now)).font(.caption).foregroundStyle(.secondary)
                }
            }
            if !th.isEmpty {
                Button(un == 1 ? "Read the Open Thread" : un > 1 ? "Read the \(un) Open Threads" : "Read the Threads") { tab = .comments }
            }
        }
    }

    private var agentSection: some View {
        let a = pv["agent"]
        return VStack(alignment: .leading, spacing: 8) {
            label("Agent")
            HStack(spacing: 10) {
                IconTile(symbol: "cpu", color: .sbPurple, size: 26)
                VStack(alignment: .leading, spacing: 2) {
                    Text(a["title"].string.isEmpty ? "An agent" : a["title"].string).fontWeight(.semibold).lineLimit(1)
                    Text([a["role"].string, a["status"].string, PullLogic.planWords(a), PullLogic.advisorWords(a["advisor"].string)].filter { !$0.isEmpty }.joined(separator: "  ·  "))
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
            }
            .padding(12)
            .background(.background.secondary, in: RoundedRectangle(cornerRadius: 10))
        }
    }

    private var relatedSection: some View {
        let rel = pv["related"].array
        return VStack(alignment: .leading, spacing: 8) {
            label("Related · \(rel.count) requests, merge order: the project's repository order")
            card {
                ForEach(Array(rel.enumerated()), id: \.offset) { i, r in
                    if i > 0 { Divider().padding(.leading, 12) }
                    let cur = r["current"].bool
                    Button { if !cur { onOther(r["repo"].string, r["number"].int) } } label: {
                        HStack(spacing: 8) {
                            Text("\(r["order"].int)").font(.caption.weight(.semibold)).foregroundStyle(cur ? Color.sbAccent : .secondary)
                                .frame(width: 20, height: 20).background(cur ? Color.sbAccent.opacity(0.16) : Color.secondary.opacity(0.12), in: Circle())
                            Text("\(r["repo"].string) #\(r["number"].int)").fontWeight(.medium)
                            Text((cur ? "this request" : r["title"].string) + "  ·  " + PullLogic.short(r["head_sha"].string))
                                .font(.caption).foregroundStyle(.secondary).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                            let open = r["state"].string == "open"
                            let word = open ? ["passing": "Checks passing", "failing": "Checks failing", "pending": "Checks running", "none": "No checks"][r["checks"].string] ?? "Checks unknown"
                                : r["state"].string == "merged" ? "Merged" : "Closed"
                            let tint: Color = open ? (["passing": Color.sbGreen, "failing": .sbRed, "pending": .sbYellow][r["checks"].string] ?? .secondary)
                                : r["state"].string == "merged" ? .sbPurple : .sbRed
                            Text(word).font(.caption2.weight(.medium)).padding(.horizontal, 6).padding(.vertical, 2)
                                .background(tint.opacity(0.13), in: .capsule).foregroundStyle(tint)
                        }
                        .padding(.horizontal, 12).padding(.vertical, 7).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).disabled(cur)
                }
            }
        }
    }

    // MARK: Bars

    /// A link in the description: only the user opens it.
    private func linkBar(_ u: URL) -> some View {
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 8) {
                Text(u.absoluteString).font(.caption.monospaced()).lineLimit(1).truncationMode(.middle).frame(maxWidth: .infinity, alignment: .leading)
                Button("Open in Browser") { store.openLink(u); pendingLink = nil }.controlSize(.small)
                Button { pendingLink = nil } label: { Image(systemName: "xmark") }.buttonStyle(.borderless).help("Ignore").accessibilityLabel("Ignore")
            }
            .padding(.horizontal, 14).padding(.vertical, 8)
        }
    }

    private var mergeBar: some View {
        let m = mode
        let note = mergeError.isEmpty ? PullLogic.barNote(m, pv) : mergeError
        let (symbol, tint): (String, Color) = switch m {
        case .merged: ("arrow.triangle.merge", .sbGreen)
        case .confirm: ("arrow.triangle.merge", .sbGreen)
        case .ready: ("checkmark.shield", .sbGreen)
        case .moved: ("circle.and.line.horizontal", .sbYellow)
        case .closed: ("xmark.circle", .secondary)
        case .merging: ("hourglass", .secondary)
        case .blocked: ("exclamationmark.triangle", .sbRed)
        }
        return VStack(spacing: 0) {
            Divider()
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: symbol).foregroundStyle(tint).font(.title3)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(PullLogic.barText(m, pv, seen: seen, number: number)).fixedSize(horizontal: false, vertical: true)
                        if !note.isEmpty {
                            Text(note).font(.caption).foregroundStyle(mergeError.isEmpty ? Color.secondary : .sbRed).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    Spacer(minLength: 0)
                }
                if m == .confirm {
                    Picker("Merge method", selection: $method) {
                        ForEach(PullLogic.methods(pv), id: \.key) { Text($0.label).tag($0.key) }
                    }
                    .pickerStyle(.segmented).labelsHidden()
                }
                if [.ready, .blocked, .merging, .moved, .confirm].contains(m) {
                    HStack(spacing: 8) {
                        Spacer()
                        if m == .moved {
                            Button("Review new commit") { seen = pv["head_sha"].string; confirming = false; tab = .changes }
                                .buttonStyle(.borderedProminent)
                        }
                        if m == .confirm { Button("Cancel") { confirming = false }.keyboardShortcut(.cancelAction) }
                        Button {
                            if m != .confirm { confirming = true } else if armed { Task { await merge() } }
                        } label: {
                            HStack(spacing: 5) {
                                if merging { ProgressView().controlSize(.small) } else { Image(systemName: "arrow.triangle.merge") }
                                Text(m == .confirm ? "Confirm merge" : m == .ready || m == .merging ? PullLogic.methodAt(method, PullLogic.short(pv["head_sha"].string)) : "Merge")
                            }
                        }
                        .buttonStyle(.borderedProminent).tint(.sbGreen)
                        .disabled(!canMerge)
                    }
                }
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
        }
        .background(.bar)
    }

    // MARK: Loading and merging

    private func reset() {
        pv = .null; error = ""; seen = ""; mergeError = ""; pendingLink = nil; merging = false; confirming = false
        method = "squash"; loading = false; again = false; descHeight = 60
        tab = .overview; diff = .null; diffError = ""; diffLoading = false; diffPath = ""; posting = false; postError = ""
    }

    private func load(_ refresh: Bool) async {
        guard let c = store.client else { return }
        if loading { if refresh { again = true }; return }
        loading = true
        let want = "\(repo)#\(number)"
        defer { if want == "\(repo)#\(number)" { loading = false } }
        do {
            let j = try await c.get(path + "/preview", query: refresh ? ["refresh": "1"] : [:])
            guard want == "\(repo)#\(number)" else { return }
            now = Date()
            if again { again = false; loading = false; await load(true); return }
            error = ""
            // (the same answer rebuilds nothing: a text selection and the scroll stay)
            var o = j.object; o["fetched"] = nil
            if pv != .object(o) { pv = .object(o) }
            if seen.isEmpty { seen = j["head_sha"].string }
            if DockStore.shared.reveal != nil { tab = .changes }  // (opened by a comment's link)
        } catch {
            if error is CancellationError { return }
            guard want == "\(repo)#\(number)" else { return }
            self.error = error.localizedDescription
        }
    }

    private func merge() async {
        guard canMerge, let c = store.client else { return }
        confirming = false
        merging = true
        mergeError = ""
        let want = "\(repo)#\(number)"
        do {
            let j = try await c.confirmed("POST", path + "/merge", body: ["sha": .string(pv["head_sha"].string), "method": .string(method)],
                                          purpose: "Merge \(repo) #\(number)", timeout: 120)
            guard want == "\(repo)#\(number)" else { return }
            merging = false
            if j.exists { var o = j.object; o["fetched"] = nil; pv = .object(o) }
            await store.loadPulls()
        } catch {
            guard want == "\(repo)#\(number)" else { return }
            merging = false
            if let e = error as? ConfirmRefused, e.reason == ConfirmRefused.cancelled.reason { return }
            mergeError = error.localizedDescription
            await load(true)
        }
    }
}

private extension View {
    /// Kept in place, unseen and out of reach, while another tab shows.
    func shown(_ on: Bool) -> some View { opacity(on ? 1 : 0).allowsHitTesting(on).disabled(!on).accessibilityHidden(!on) }
}
