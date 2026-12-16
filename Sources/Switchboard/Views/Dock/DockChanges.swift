import SwiftUI

/// The Changes panel (client contract, "The Changes and Memory panels"; how-to "Review an
/// agent's changes line by line"): what the chat committed on its branch per repository and
/// file, each file's diff with line numbers, and review comments on its lines.
struct DockChanges: View {
    @Environment(AppStore.self) private var store
    let tid: String
    @State private var repoName = ""
    @State private var filePath: String? = nil
    @State private var chipsTall = false  // the repositories past two rows of chips: a dropdown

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
            let shown = Self.shownRepos(st.repos, selected: repo?["repo"].string ?? "")
            if shown.count > 1 || (shown.count == 1 && st.repos.count > 1) { repoChips(shown, selected: repo?["repo"].string ?? "") }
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
                    let err = repo?["error"].string ?? ""
                    let failed = !err.isEmpty && err != "Nothing committed yet."
                    DockEmpty(symbol: failed ? "exclamationmark.triangle" : "plus.forwardslash.minus",
                              title: failed ? "Couldn't read \(repo?["repo"].string ?? "this repository")" : "No changes",
                              detail: emptyText(st, repo))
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

    /// The repositories worth a chip: those the chat changed, one whose read failed (its error
    /// stays a click away) and the one picked; "Nothing committed yet." reads as unchanged.
    static func shownRepos(_ repos: [JSON], selected: String) -> [JSON] {
        repos.filter { r in
            let err = r["error"].string
            return !r["files"].array.isEmpty || (!err.isEmpty && err != "Nothing committed yet.") || r["repo"].string == selected
        }
    }

    /// The dropdown's closed box: the repository on screen with its files, else how many there are.
    static func menuTitle(_ repos: [JSON], selected: String) -> String {
        guard let r = repos.first(where: { $0["repo"].string == selected }) else { return "\(repos.count) repositories" }
        let n = r["files"].array.count
        return r["repo"].string + (n > 0 ? " · \(n) \(n == 1 ? "file" : "files")" : "")
    }

    /// Chips while they fit two rows; past that, a dropdown (the chips measured out of sight).
    private func repoChips(_ repos: [JSON], selected: String) -> some View {
        let flow = FlowChips(spacing: 6) {
            ForEach(Array(repos.enumerated()), id: \.offset) { _, r in chip(r, on: r["repo"].string == selected) }
        }
        return Group {
            if chipsTall {
                Menu {
                    ForEach(Array(repos.enumerated()), id: \.offset) { _, r in
                        let n = r["files"].array.count
                        Button(r["repo"].string + (n > 0 ? "  \(n)" : (r["error"].string.isEmpty ? "" : "  ⚠︎"))) {
                            repoName = r["repo"].string; filePath = nil
                        }
                    }
                } label: {
                    Text(Self.menuTitle(repos, selected: selected)).lineLimit(1).truncationMode(.middle)
                }
                .menuStyle(.borderlessButton).fixedSize().font(.caption)
                .accessibilityLabel("Repository")
            } else {
                flow
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(alignment: .topLeading) {
            flow.hidden().accessibilityHidden(true)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { h in
                    let tall = h > 50  // more than two rows
                    if tall != chipsTall { DispatchQueue.main.async { chipsTall = tall } }
                }
        }
        .padding(.horizontal, 14)
        .padding(.bottom, 6)
    }

    private func chip(_ r: JSON, on: Bool) -> some View {
        let n = r["files"].array.count
        let failed = !r["error"].string.isEmpty && n == 0 && r["error"].string != "Nothing committed yet."
        return Button {
            repoName = r["repo"].string; filePath = nil
        } label: {
            HStack(spacing: 4) {
                if failed { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.sbYellow) }
                Text(r["repo"].string).lineLimit(1).truncationMode(.middle).frame(maxWidth: 200, alignment: .leading).fixedSize(horizontal: false, vertical: true)
                if n > 0 { Text("\(n)").monospacedDigit().foregroundStyle(on ? Color.sbAccent : .secondary) }
            }
            .font(.caption.weight(on ? .semibold : .regular))
            .padding(.horizontal, 8).padding(.vertical, 3)
            .background((on ? Color.sbAccent : Color.secondary).opacity(on ? 0.2 : 0.1), in: .capsule)
            .foregroundStyle(on ? Color.sbAccent : Color.primary)
        }
        .buttonStyle(.plain)
        .help(n == 1 ? "1 file changed" : n > 0 ? "\(n) files changed" : (r["error"].string.isEmpty ? "No changes here" : r["error"].string))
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
    /// The keyboard's line cursor (a row), and whether the diff itself has the keys.
    @State private var cursor: Int? = nil
    @FocusState private var keysHere: Bool
    /// Where each shown line is in the "diff" space, for a drag across the line numbers.
    @State private var frames = RowFrames()
    @State private var dragging = false
    @State private var gutterHost = GutterHost()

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
                        let can = r.commentable && !commit.isEmpty
                        DiffLineView(row: r, selected: isSelected(i), commented: placed.byRow[i] != nil,
                                     cursor: cursor == i && keysHere,
                                     onComment: can ? { extend in comment(at: i, extend: extend, rows: rows) } : nil,
                                     gutterTaken: true)
                            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("diff")) } action: { frames.byRow[i] = $0 }
                            .onDisappear { frames.byRow[i] = nil }  // (a line not built has no place to drag to)
                            .id(i)
                        if let list = placed.byRow[i] {
                            ForEach(list, id: \.["id"].string) { c in
                                DockReviewThread(tid: tid, comment: c).padding(.horizontal, 10).padding(.vertical, 4)
                                    .id("thread " + c["id"].string)
                            }
                        }
                        if boxRow == i, box != nil {
                            DockReviewComposerView(tid: tid, key: key, moved: false, onDone: { clearSelection(); keysHere = true })
                                .padding(.horizontal, 10).padding(.vertical, 6)
                                .id("composer")
                        }
                    }
                    if box != nil && boxRow == nil {
                        DockReviewComposerView(tid: tid, key: key, moved: true, onDone: { clearSelection(); keysHere = true })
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
                            ForEach(placed.outdated, id: \.["id"].string) { c in
                                DockReviewThread(tid: tid, comment: c).id("thread " + c["id"].string)
                            }
                        }
                        .padding(10)
                    }
                }
                .overlay(alignment: .topLeading) {
                    // presses on the line numbers: a click comments, a drag selects lines
                    GutterInput(host: gutterHost, hits: { p in gutterRow(at: p, rows: rows) != nil }) { from, to, ended in
                        drag(from, to, ended, rows: rows)
                    }
                    .frame(width: 76)
                }
                .padding(.bottom, 8)
                .coordinateSpace(.named("diff"))
            }
            .focusable()
            .focusEffectDisabled()
            .focused($keysHere)
            .onKeyPress(phases: .down) { k in
                key(k, rows: rows, threads: Array(placed.byRow.keys), proxy: proxy)
            }
            .onChange(of: dock.composers[key]?.anchor) { _, a in
                if a != nil { withAnimation { proxy.scrollTo("composer", anchor: .center) } }
            }
        }
        .onChange(of: path) { _, _ in clearSelection(); cursor = nil; frames.byRow = [:] }
        .onAppear { keysHere = true }  // (the diff has the keys when Changes opens)
        .onChange(of: holdsEsc, initial: true) { _, v in dock.diffHoldsEsc = v }
        .onChange(of: dock.diffEsc) { _, _ in escape() }
        .onDisappear { dock.diffHoldsEsc = false }
    }

    /// The diff's own keys, only while it has them (not a comment box or thread in it), and never
    /// with Command, Control or Option: ↑/↓ (or K/J) move the line cursor, Shift with them selects
    /// lines, Return or C comments, N / P go to the next / previous comment, Esc clears.
    private func key(_ k: KeyPress, rows: [DiffRow], threads: [Int], proxy: ScrollViewProxy) -> KeyPress.Result {
        // (the diff's own window: the key window is nil while the app isn't active)
        guard keysHere, !(gutterHost.view?.window?.firstResponder is NSText),
              k.modifiers.isDisjoint(with: [.command, .control, .option]) else { return .ignored }
        let shift = k.modifiers.contains(.shift)
        func move(_ d: Int) -> KeyPress.Result {
            guard let to = DiffParse.step(rows, from: cursor, d) else { return .handled }
            if shift { if selStart == nil { selStart = cursor ?? to }; selEnd = to } else { clearSelection() }
            cursor = to
            proxy.scrollTo(to)
            return .handled
        }
        switch k.key {
        case .downArrow: return move(1)
        case .upArrow: return move(-1)
        case .return: break
        case .escape:
            // the comment box first (its Cancel), then the cursor; with neither Esc closes Changes
            guard dock.composers[key] == nil, cursor != nil || selStart != nil else { return .ignored }
            clearSelection(); cursor = nil
            return .handled
        default:
            switch k.characters.lowercased() {
            case "j": return move(1)
            case "k": return move(-1)
            case "c": break
            case "n", "p":
                if let to = DiffParse.jump(threads, from: cursor, k.characters.lowercased() == "n" ? 1 : -1) {
                    cursor = to
                    withAnimation { proxy.scrollTo(to, anchor: .center) }
                }
                return .handled
            default: return .ignored
            }
        }
        // Return or C: a comment on the selected lines, else on the cursor's
        guard let c = cursor, !commit.isEmpty else { return .ignored }
        if let a = selStart, let b = selEnd { open(min(a, b), max(a, b), rows: rows) } else { open(c, c, rows: rows) }
        return .handled
    }

    /// The commentable line at `p` (the review's space), or nil: a thread or box under a line is no line.
    private func gutterRow(at p: CGPoint, rows: [DiffRow]) -> Int? {
        guard !commit.isEmpty, let r = frames.row(at: p.y), rows.indices.contains(r), rows[r].commentable else { return nil }
        return r
    }

    /// A press on a line number starts a range there (Shift: from the cursor); dragging across
    /// the numbers grows it; the release opens the box on it.
    private func drag(_ from: CGPoint, _ to: CGPoint, _ ended: Bool, rows: [DiffRow]) {
        if !dragging {
            guard let i = gutterRow(at: from, rows: rows) else { return }
            dragging = true
            keysHere = true
            let shift = NSEvent.modifierFlags.contains(.shift)
            selStart = shift ? (selStart ?? cursor ?? i) : i
            selEnd = i
        }
        if let r = gutterRow(at: CGPoint(x: from.x, y: to.y), rows: rows) { selEnd = r }
        if ended {
            dragging = false
            guard let a = selStart, let b = selEnd else { return }
            open(min(a, b), max(a, b), rows: rows)
        }
    }

    /// The box on rows `lo…hi`; the cursor goes to its last line.
    private func open(_ lo: Int, _ hi: Int, rows: [DiffRow]) {
        guard let a = DiffParse.anchor(rows, from: lo, to: hi) else { return }
        guard a.lineEnd - a.lineStart < 500 else { store.toast("A comment covers at most 500 lines.", error: true); return }
        var box = dock.composers[key] ?? ReviewComposer(repo: repo, path: path, commit: commit, anchor: a)
        box.anchor = a; box.commit = commit
        dock.composers[key] = box
        selStart = lo; selEnd = hi
        cursor = a.row
    }

    /// Esc: the comment box first (closed when empty, else asked once: "Discard?"), then the
    /// cursor and selection.
    private func escape() {
        if let box = dock.composers[key] {
            if box.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || dock.armedDiscard.contains(key) {
                dock.composers[key] = nil
                dock.armedDiscard.remove(key)
                clearSelection(); keysHere = true
            } else {
                dock.armedDiscard.insert(key)
            }
        } else {
            clearSelection(); cursor = nil
        }
    }

    private var holdsEsc: Bool { cursor != nil || selStart != nil || dock.composers[key] != nil }

    private func isSelected(_ i: Int) -> Bool {
        guard let a = selStart, let b = selEnd else { return false }
        return i >= min(a, b) && i <= max(a, b)
    }

    private func clearSelection() { selStart = nil; selEnd = nil }

    /// The line's comment button (Shift: from the selection's start, or the cursor).
    private func comment(at i: Int, extend: Bool, rows: [DiffRow]) {
        let from = extend ? (selStart ?? cursor ?? i) : i
        open(min(from, i), max(from, i), rows: rows)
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

/// A transparent view over the line numbers that takes the mouse in AppKit (so the first click
/// on an inactive window counts too): `onDrag(from, to, ended)` in its points from its top-left.
/// Only where `hits` says there's a line: a press elsewhere goes through to what's under it.
struct GutterInput: NSViewRepresentable {
    var host: GutterHost
    var hits: (CGPoint) -> Bool
    var onDrag: (CGPoint, CGPoint, Bool) -> Void

    func makeNSView(context: Context) -> InputView { let v = InputView(); host.view = v; return v }
    func updateNSView(_ v: InputView, context: Context) { v.hits = hits; v.onDrag = onDrag; host.view = v }

    final class InputView: NSView {
        var hits: (CGPoint) -> Bool = { _ in false }
        var onDrag: (CGPoint, CGPoint, Bool) -> Void = { _, _, _ in }
        private var from: CGPoint?
        private var last: NSEvent?
        private var timer: Timer?
        override var isFlipped: Bool { true }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? {
            guard let s = superview else { return nil }
            let p = convert(point, from: s)
            return bounds.contains(p) && hits(p) ? self : nil
        }
        override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
        private func at(_ e: NSEvent) -> CGPoint { convert(e.locationInWindow, from: nil) }
        override func mouseDown(with e: NSEvent) {
            let p = at(e); from = p; last = e
            onDrag(p, p, false)
            // past the scroll view's edge the drag goes on scrolling while the pointer is still
            timer = Timer.scheduledTimer(withTimeInterval: 0.03, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, let f = self.from, let e = self.last, self.autoscroll(with: e) else { return }
                    self.onDrag(f, self.at(e), false)
                }
            }
        }
        override func mouseDragged(with e: NSEvent) {
            last = e
            if let f = from { onDrag(f, at(e), false) }
            autoscroll(with: e)
        }
        override func mouseUp(with e: NSEvent) {
            timer?.invalidate(); timer = nil
            if let f = from { onDrag(f, at(e), true) }
            from = nil; last = nil
        }
    }
}

/// The gutter's view, for the window the diff is in.
final class GutterHost {
    weak var view: NSView?
}

/// The shown lines' frames (kept out of observation: a drag reads them, nothing redraws for them).
final class RowFrames {
    var byRow: [Int: CGRect] = [:]
    /// The line under `y`, or nil (a thread or a box under a line is no line).
    func row(at y: CGFloat) -> Int? { byRow.first { $0.value.minY <= y && y < $0.value.maxY }?.key }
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
    private var armedCancel: Bool {
        get { dock.armedDiscard.contains(key) }
        nonmutating set { if newValue { dock.armedDiscard.insert(key) } else { dock.armedDiscard.remove(key) } }
    }
    @FocusState private var typing: Bool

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
                        .focused($typing)
                        // a box opened (by C, Return, a click or a drag) takes the keyboard; moved to
                        // other lines, it takes it again
                        .onAppear { typing = true }
                        .onChange(of: box.anchor) { _, _ in typing = true }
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
