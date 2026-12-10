import SwiftUI

/// The Changes panel (client contract, "The Changes and Memory panels"; how-to "Review an
/// agent's changes line by line"): what the chat committed on its branch per repository and
/// file, each file's diff with line numbers, and review comments on its lines.
struct DockChanges: View {
    @Environment(AppStore.self) private var store
    let tid: String
    @State private var repoName = ""
    @State private var filePath: String? = nil

    private var dock: DockStore { DockStore.shared }
    private var lean: Bool { store.threads[tid]?.isCoordinator ?? false }

    var body: some View {
        if lean {
            DockEmpty(symbol: "plus.forwardslash.minus", title: "No changes here",
                      detail: "The coordinator doesn't change code itself. Open one of its agents to see what it changed.")
        } else {
            content
                .task {
                    repoName = dock.selectedRepo[tid] ?? ""
                    filePath = dock.selectedFile[tid]
                    dock.ensureChanges(store, tid)
                    await dock.loadReview(store, tid)
                }
                .onChange(of: repoName) { _, v in dock.selectedRepo[tid] = v }
                .onChange(of: filePath) { _, v in dock.selectedFile[tid] = v }
        }
    }

    private var content: some View {
        let st = dock.state(tid)
        let repo = pickRepo(st.repos)
        let files = repo?["files"].array ?? []
        let file = files.first { $0["path"].string == filePath } ?? files.first
        return VStack(spacing: 0) {
            DockHeader(title: "Changes", detail: summary(st)) {
                if st.loading { ProgressView().controlSize(.small) }
                DockIconButton(label: "Refresh", symbol: "arrow.clockwise") {
                    dock.fetchChanges(store, tid)
                    Task { await dock.loadReview(store, tid) }
                }
            }
            if st.repos.count > 1 { repoChips(st.repos, selected: repo?["repo"].string ?? "") }
            if let repo, repo["error"].string.isEmpty {
                let n = repo["commits"].array.count
                Text("\(repo["branch"].string) → \(repo["base"].string.isEmpty ? "start" : repo["base"].string) · \(n == 1 ? "1 commit" : "\(n) commits")")
                    .font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 14).padding(.bottom, 4)
            }
            if !st.error.isEmpty && !st.repos.isEmpty {
                Text("Couldn't read them again: \(Self.period(st.error)) Shown as read at \(st.readAt?.formatted(date: .omitted, time: .shortened) ?? "–").")
                    .font(.caption).foregroundStyle(.sbYellow)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 14).padding(.bottom, 4)
            }
            if files.isEmpty {
                if st.loading && !st.known {
                    ProgressView().padding(30)
                } else {
                    DockEmpty(symbol: "plus.forwardslash.minus", title: "No changes", detail: emptyText(st, repo))
                }
                Spacer()
            } else if let repo, let file {
                VSplitView {
                    fileList(files, repo: repo["repo"].string, selected: file["path"].string)
                        .frame(minHeight: 60, idealHeight: min(CGFloat(files.count) * 34 + 10, 200))
                    DockDiffReview(tid: tid, repo: repo["repo"].string, commit: repo["head"].string,
                                   file: file, truncated: repo["truncated"].bool)
                        .frame(minHeight: 160)
                }
            }
            if !dock.drafts(tid).isEmpty {
                DockReviewBar(tid: tid, onJump: { c in repoName = c["repo"].string; filePath = c["path"].string })
            }
        }
    }

    private func pickRepo(_ repos: [JSON]) -> JSON? {
        if let r = repos.first(where: { $0["repo"].string == repoName }) { return r }
        return repos.first { !$0["files"].array.isEmpty } ?? repos.first
    }

    static func period(_ s: String) -> String { s.hasSuffix(".") ? s : s + "." }

    private func summary(_ st: DockStore.Changes) -> String {
        let all = st.repos.flatMap { $0["files"].array }
        if all.isEmpty { return "" }
        let (a, d) = DiffParse.counts(all)
        let binary = all.allSatisfy { $0["added"].int < 0 }
        var s = DiffParse.filesLabel(all.count) + (binary ? "" : " +\(a) \u{2212}\(d)")
        let drafts = dock.drafts(tid).count
        if drafts > 0 { s += " · " + (drafts == 1 ? "1 comment in your review, not sent yet" : "\(drafts) comments in your review, not sent yet") }
        return s
    }

    private func emptyText(_ st: DockStore.Changes, _ repo: JSON?) -> String {
        if !st.error.isEmpty && st.repos.isEmpty { return st.error }
        guard let repo else { return "This project has no repositories, or the chat hasn't started yet." }
        let err = repo["error"].string
        if err == "Nothing committed yet." { return "Nothing committed yet. Changes show here once the agent commits on its branch." }
        if !err.isEmpty { return err }
        return "No changes compared with \(repo["base"].string.isEmpty ? "the default branch" : repo["base"].string)."
    }

    private func repoChips(_ repos: [JSON], selected: String) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(Array(repos.enumerated()), id: \.offset) { _, r in
                    let n = r["files"].array.count
                    let on = r["repo"].string == selected
                    Button {
                        repoName = r["repo"].string; filePath = nil
                    } label: {
                        Text(r["repo"].string + (n > 0 ? "  \(n)" : ""))
                            .font(.caption.weight(on ? .semibold : .regular))
                            .padding(.horizontal, 8).padding(.vertical, 3)
                            .background((on ? Color.sbAccent : Color.secondary).opacity(on ? 0.2 : 0.1), in: .capsule)
                            .foregroundStyle(on ? Color.sbAccent : Color.primary)
                    }
                    .buttonStyle(.plain)
                    .opacity(n > 0 || on ? 1 : 0.6)
                    .help(n == 1 ? "1 file changed" : n > 0 ? "\(n) files changed" : (r["error"].string.isEmpty ? "No changes here" : r["error"].string))
                }
            }
            .padding(.horizontal, 14)
        }
        .padding(.bottom, 6)
    }

    private func fileList(_ files: [JSON], repo: String, selected: String) -> some View {
        let comments = dock.comments[tid] ?? []
        return List(selection: Binding(get: { selected }, set: { filePath = $0; repoName = repo })) {
            ForEach(Array(files.enumerated()), id: \.offset) { _, f in
                let mine = comments.filter { $0["repo"].string == repo && $0["path"].string == f["path"].string }
                ChangedFileLabel(file: f, comments: mine.count, openComments: mine.filter { $0["state"].string != "resolved" }.count)
                    .tag(f["path"].string)
            }
        }
        .listStyle(.inset)
    }
}

/// A file's diff with review comments: threads under their lines, the comment box under the
/// lines it's on, outdated comments at the end.
struct DockDiffReview: View {
    @Environment(AppStore.self) private var store
    let tid: String
    let repo: String
    let commit: String
    let file: JSON
    let truncated: Bool
    @State private var selStart: Int? = nil
    @State private var selEnd: Int? = nil
    @State private var cache = DiffCache()

    private var dock: DockStore { DockStore.shared }
    private var path: String { file["path"].string }
    private var key: String { dock.composerKey(tid, repo, path) }

    var body: some View {
        let rows = cache.rows(file["patch"].string)
        let comments = (dock.comments[tid] ?? []).filter { $0["repo"].string == repo && $0["path"].string == path }
        let placed = place(comments, rows)
        let box = dock.composers[key]
        let boxRow = box.flatMap { composerRow($0, rows) }
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if rows.isEmpty {
                        Text("No text changes: a binary file or a mode change.")
                            .font(.callout).foregroundStyle(.secondary).padding(14)
                    }
                    ForEach(Array(rows.enumerated()), id: \.offset) { i, r in
                        DiffLineView(row: r, selected: isSelected(i), commented: placed.byRow[i] != nil,
                                     onComment: r.commentable && !commit.isEmpty ? { extend in comment(at: i, extend: extend, rows: rows) } : nil)
                            .id(i)
                        if let list = placed.byRow[i] {
                            ForEach(Array(list.enumerated()), id: \.offset) { _, c in
                                DockReviewThread(tid: tid, comment: c).padding(.horizontal, 10).padding(.vertical, 4)
                            }
                        }
                        if boxRow == i, box != nil {
                            DockReviewComposerView(tid: tid, key: key, moved: false, onDone: clearSelection)
                                .padding(.horizontal, 10).padding(.vertical, 6)
                                .id("composer")
                        }
                    }
                    if box != nil && boxRow == nil {
                        DockReviewComposerView(tid: tid, key: key, moved: true, onDone: clearSelection)
                            .padding(10)
                            .id("composer")
                    }
                    if truncated {
                        Text("The diff is long; it was cut short here.")
                            .font(.caption).foregroundStyle(.sbYellow).padding(10)
                    }
                    if !placed.outdated.isEmpty {
                        let n = placed.outdated.count
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 4) {
                                Text(n == 1 ? "1 outdated comment" : "\(n) outdated comments").font(.callout.weight(.semibold))
                                Text("the code changed since").font(.caption).foregroundStyle(.secondary)
                            }
                            ForEach(Array(placed.outdated.enumerated()), id: \.offset) { _, c in
                                DockReviewThread(tid: tid, comment: c)
                            }
                        }
                        .padding(10)
                    }
                }
                .padding(.bottom, 8)
            }
            .onChange(of: dock.composers[key]?.anchor) { _, a in
                if a != nil { withAnimation { proxy.scrollTo("composer", anchor: .center) } }
            }
        }
        .onChange(of: path) { _, _ in clearSelection() }
    }

    private func isSelected(_ i: Int) -> Bool {
        guard let a = selStart, let b = selEnd else { return false }
        return i >= min(a, b) && i <= max(a, b)
    }

    private func clearSelection() { selStart = nil; selEnd = nil }

    private func comment(at i: Int, extend: Bool, rows: [DiffRow]) {
        if extend, selStart != nil { selEnd = i } else { selStart = i; selEnd = i }
        guard let s = selStart, let e = selEnd, let a = DiffParse.anchor(rows, from: s, to: e) else { return }
        // A range keeps to one side and fewer than 500 lines.
        guard a.lineEnd - a.lineStart < 500 else { store.toast("A comment covers at most 500 lines.", error: true); return }
        var box = dock.composers[key] ?? ReviewComposer(repo: repo, path: path, commit: commit, anchor: a)
        box.anchor = a; box.commit = commit
        dock.composers[key] = box
    }

    /// Threads under the row of their last line; outdated ones (or lines no longer in the diff) at the end.
    private func place(_ comments: [JSON], _ rows: [DiffRow]) -> (byRow: [Int: [JSON]], outdated: [JSON]) {
        var by: [Int: [JSON]] = [:]
        var out: [JSON] = []
        for c in comments {
            if c["outdated"].bool { out.append(c); continue }
            if let r = DiffParse.row(rows, side: c["side"].string, line: c["line_end"].int) { by[r, default: []].append(c) } else { out.append(c) }
        }
        return (by, out)
    }

    /// The box stays on its lines while their code is unchanged; otherwise it waits at the end.
    private func composerRow(_ box: ReviewComposer, _ rows: [DiffRow]) -> Int? {
        guard let r = DiffParse.row(rows, side: box.anchor.side, line: box.anchor.lineEnd) else { return nil }
        if box.commit == commit { return r }
        return rows[r].text == box.anchor.snippet.split(separator: "\n", omittingEmptySubsequences: false).last.map(String.init) ? r : nil
    }
}

/// The last patch parsed, so typing in a comment box doesn't parse the diff again.
final class DiffCache {
    private var patch: String? = nil
    private var parsed: [DiffRow] = []
    func rows(_ p: String) -> [DiffRow] {
        if p != patch { patch = p; parsed = DiffParse.parse(p) }
        return parsed
    }
}

/// The comment box: Add to review (⌘↩) / Start a review, Send now (⇧⌘↩), Cancel (Esc).
struct DockReviewComposerView: View {
    @Environment(AppStore.self) private var store
    let tid: String
    let key: String
    let moved: Bool
    let onDone: () -> Void
    @State private var busy = false
    @State private var preview = false
    @State private var armedCancel = false

    private var dock: DockStore { DockStore.shared }

    var body: some View {
        if let box = dock.composers[key] {
            VStack(alignment: .leading, spacing: 6) {
                if moved {
                    Text("The code moved; this comment will attach to the old lines. Cancel it, or press + on a line to move it there (your text stays).")
                        .font(.caption).foregroundStyle(.sbYellow).fixedSize(horizontal: false, vertical: true)
                }
                HStack {
                    Text((box.anchor.lineEnd > box.anchor.lineStart ? "Comment on lines \(box.anchor.lineStart)–\(box.anchor.lineEnd)" : "Comment on line \(box.anchor.lineStart)")
                         + (box.anchor.side == "old" ? " (removed)" : ""))
                        .font(.caption.weight(.semibold))
                    Spacer()
                    DockIconButton(label: preview ? "Write" : "Preview the Markdown", symbol: preview ? "pencil" : "eye") { preview.toggle() }
                }
                if preview {
                    MarkdownView(text: box.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Nothing to preview" : box.text)
                        .frame(maxWidth: .infinity, minHeight: 60, alignment: .topLeading)
                } else {
                    TextField("Ask a question or ask for a change… (Markdown)", text: Binding(
                        get: { dock.composers[key]?.text ?? "" }, set: { dock.composers[key]?.text = $0; armedCancel = false }), axis: .vertical)
                        .lineLimit(3...12)
                        .textFieldStyle(.roundedBorder)
                }
                HStack(spacing: 8) {
                    Text("Allow:").font(.caption).foregroundStyle(.secondary)
                    Toggle("push", isOn: Binding(get: { dock.composers[key]?.push ?? false }, set: { dock.composers[key]?.push = $0 }))
                    Toggle("open PR/MR", isOn: Binding(get: { dock.composers[key]?.pr ?? false }, set: { dock.composers[key]?.pr = $0 }))
                }
                .toggleStyle(.checkbox).font(.caption)
                HStack {
                    Spacer()
                    // With text, Esc (or Cancel) asks once more: "again to discard".
                    Button(armedCancel ? "Discard?" : "Cancel") {
                        let empty = box.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        if empty || armedCancel { dock.composers[key] = nil; armedCancel = false; onDone() } else { armedCancel = true }
                    }
                    .keyboardShortcut(.cancelAction)
                    .foregroundStyle(armedCancel ? Color.sbRed : Color.primary)
                    .help(armedCancel ? "Esc again to discard" : "Cancel (Esc)")
                    Button("Send now") { run { await dock.sendNow(store, tid, key) } }
                        .keyboardShortcut(.return, modifiers: [.command, .shift])
                        .help("Send just this comment to the agent now (⇧⌘↩)")
                    Button(dock.drafts(tid).isEmpty ? "Start a review" : "Add to review") { run { await dock.addDraft(store, tid, key) } }
                        .keyboardShortcut(.return, modifiers: .command)
                        .buttonStyle(.borderedProminent)
                        .help("Collect it with your other comments and send them together (⌘↩)")
                }
                .controlSize(.small)
                .disabled(busy)
            }
            .padding(10)
            .background(.background.secondary, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.sbAccent.opacity(0.5)))
        }
    }

    private func run(_ f: @escaping () async -> Void) {
        guard !(dock.composers[key]?.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true) else { return }
        busy = true
        Task {
            await f()
            busy = false
            if dock.composers[key] == nil { onDone() }
        }
    }
}

/// A comment's thread: its state, lines, text and replies; a draft can be edited or deleted,
/// a sent one resolved, reopened and replied to (the reply goes to the agent).
struct DockReviewThread: View {
    @Environment(AppStore.self) private var store
    let tid: String
    let comment: JSON
    @State private var open: Bool? = nil
    @State private var editing = false
    @State private var editText = ""
    @State private var replying = false
    @State private var replyText = ""
    @State private var busy = false

    private var dock: DockStore { DockStore.shared }
    private var id: String { comment["id"].string }
    private var state: String { comment["state"].string }

    var body: some View {
        let isOpen = open ?? (state != "resolved")
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text("You").font(.caption.weight(.semibold))
                SkillChip(text: DockRules.stateWord(state), color: stateColor)
                if comment["outdated"].bool { SkillChip(text: "Outdated", color: .secondary) }
                Text(DockRules.lineLabel(comment["line_start"].int, comment["line_end"].int)).font(.caption).foregroundStyle(.secondary)
                let n = comment["replies"].array.count
                if n > 0 { Text(n == 1 ? "1 reply" : "\(n) replies").font(.caption).foregroundStyle(.secondary) }
                Spacer(minLength: 0)
                if state == "draft" {
                    DockIconButton(label: "Edit", symbol: "pencil") { editText = comment["body"].string; editing = true }
                    DockArmedButton(title: "Delete this draft", armedTitle: "Click again to delete this draft", symbol: "trash") {
                        Task { await dock.reviewCall(store, tid, "DELETE", "/comments/\(id)") }
                    }
                    .labelStyle(.iconOnly).buttonStyle(.borderless)
                } else {
                    DockIconButton(label: state == "resolved" ? "Reopen" : "Resolve", symbol: state == "resolved" ? "arrow.uturn.backward.circle" : "checkmark.circle") {
                        let next = state == "resolved" ? "open" : "resolved"
                        open = next != "resolved"
                        Task { await dock.reviewCall(store, tid, "PATCH", "/comments/\(id)", body: ["state": .string(next)]) }
                    }
                }
                DockIconButton(label: isOpen ? "Fold" : "Open", symbol: isOpen ? "chevron.up" : "chevron.down") { open = !isOpen }
            }
            if isOpen {
                if comment["outdated"].bool {
                    Text("Was on \(DockRules.lineLabel(comment["line_start"].int, comment["line_end"].int)) (\(comment["side"].string == "old" ? "removed side" : "new side")) at \(String(comment["commit"].string.prefix(7)))")
                        .font(.caption).foregroundStyle(.secondary)
                    Text(comment["snippet"].string).font(.caption.monospaced()).foregroundStyle(.secondary)
                        .padding(6).frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 6))
                }
                if editing {
                    TextField("Comment", text: $editText, axis: .vertical).lineLimit(2...10).textFieldStyle(.roundedBorder)
                    HStack {
                        Spacer()
                        Button("Cancel") { editing = false }
                        Button("Save") {
                            busy = true
                            Task {
                                if await dock.reviewCall(store, tid, "PATCH", "/comments/\(id)", body: ["body": .string(editText)]) != nil { editing = false }
                                busy = false
                            }
                        }
                        .buttonStyle(.borderedProminent).disabled(busy || editText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                    .controlSize(.small)
                } else {
                    MarkdownView(text: comment["body"].string)
                }
                ForEach(Array(comment["replies"].array.enumerated()), id: \.offset) { _, r in
                    VStack(alignment: .leading, spacing: 2) {
                        Text((r["author"].string == "agent" ? "Agent" : "You") + " · " + DockRules.ago(r["created"].int64))
                            .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        Text(r["body"].string).font(.callout).textSelection(.enabled)
                    }
                    .padding(.leading, 10)
                    .overlay(alignment: .leading) { Rectangle().fill(.quaternary).frame(width: 2) }
                }
                if state != "draft" {
                    if replying {
                        TextField("Reply to the agent on this comment…", text: $replyText, axis: .vertical)
                            .lineLimit(2...8).textFieldStyle(.roundedBorder)
                        HStack {
                            Spacer()
                            Button("Cancel") { replying = false }
                            Button("Reply") {
                                busy = true
                                Task {
                                    let body: JSON = ["body": .string(replyText), "grant": ["push": false, "pr": false]]
                                    if await dock.reviewCall(store, tid, "POST", "/comments/\(id)/replies", body: body) != nil {
                                        replyText = ""; replying = false
                                    }
                                    busy = false
                                }
                            }
                            .buttonStyle(.borderedProminent).disabled(busy || replyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }
                        .controlSize(.small)
                    } else {
                        Button("Reply… (goes to the agent)") { replying = true }.buttonStyle(.link).font(.caption)
                    }
                }
            }
        }
        .padding(10)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(state == "draft" ? Color.sbYellow.opacity(0.6) : Color.secondary.opacity(0.2)))
    }

    private var stateColor: Color {
        switch state {
        case "draft": return .sbYellow
        case "resolved": return .sbGreen
        case "replied": return .sbAccent
        default: return .secondary
        }
    }
}

/// While there are drafts: "N comments in your review", an overall message, Discard (asks
/// once) and Send review ("Send without file:line?" when a box still holds text).
struct DockReviewBar: View {
    @Environment(AppStore.self) private var store
    let tid: String
    let onJump: (JSON) -> Void
    @State private var busy = false
    @State private var confirmLeave = false
    @State private var jump = 0

    private var dock: DockStore { DockStore.shared }

    var body: some View {
        let drafts = dock.drafts(tid)
        let left = dock.unfinished(tid)
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Button {
                    guard !drafts.isEmpty else { return }
                    onJump(drafts[jump % drafts.count]); jump += 1
                } label: {
                    Text(drafts.count == 1 ? "1 comment" : "\(drafts.count) comments").fontWeight(.semibold)
                }
                .buttonStyle(.link)
                .help("Your review's comments, not sent yet. Click to go to each.")
                Text("in your review").foregroundStyle(.secondary)
                Spacer()
            }
            .font(.callout)
            TextField("Overall message (optional)", text: Binding(get: { dock.overall[tid] ?? "" }, set: { dock.overall[tid] = $0 }), axis: .vertical)
                .lineLimit(1...5).textFieldStyle(.roundedBorder)
                .onSubmit { send(left) }
            HStack(spacing: 8) {
                Text("Allow:").font(.caption).foregroundStyle(.secondary)
                Toggle("push", isOn: Binding(get: { dock.reviewPush[tid] ?? false }, set: { dock.reviewPush[tid] = $0 }))
                Toggle("open PR/MR", isOn: Binding(get: { dock.reviewPR[tid] ?? false }, set: { dock.reviewPR[tid] = $0 }))
                Spacer()
                DockArmedButton(title: "Discard", armedTitle: "Discard all?") {
                    Task { busy = true; await dock.discardDrafts(store, tid); busy = false }
                }
                Button(confirmLeave && !left.isEmpty ? "Send without \(left.joined(separator: ", "))?" : "Send review") { send(left) }
                    .buttonStyle(.borderedProminent)
                    .help("Send all \(drafts.count) to the agent as one message")
            }
            .toggleStyle(.checkbox).font(.caption).controlSize(.small)
            .disabled(busy)
        }
        .padding(12)
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
    }

    private func send(_ left: [String]) {
        if !left.isEmpty && !confirmLeave { confirmLeave = true; return }
        confirmLeave = false
        busy = true
        Task { await dock.sendReview(store, tid); busy = false }
    }
}
