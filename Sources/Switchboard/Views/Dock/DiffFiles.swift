import SwiftUI

/// Changed files and the picked one's diff: a pull request's Changes, or a branch's. The files sit
/// in a column beside the diff, above it when narrow. While `reviewable`, lines take comments for
/// the chat `tid`; its unsent ones keep their bar once the request is merged, too.
struct DiffFilesView: View {
    @Environment(AppStore.self) private var store
    let tid: String
    let repo: String
    /// The commit the diff ends at (new comments anchor to it).
    let commit: String
    /// `[{path, old_path, added, removed, patch, omitted}]`
    let files: [JSON]
    var truncated = false
    var reviewable = false
    var loading = false
    var error = ""
    var emptyText = "No changed files."
    var note = ""
    /// Where a diff left out here can be read.
    var hostURL = ""
    @Binding var path: String
    var onRetry: () -> Void
    @State private var width: CGFloat = 900

    private var dock: DockStore { DockStore.shared }

    /// The file shown: the one picked while it's there, else the first with something to read.
    static func pick(_ files: [JSON], _ path: String) -> JSON? {
        files.first { $0["path"].string == path } ?? files.first { !$0["patch"].string.isEmpty } ?? files.first
    }

    var body: some View {
        let file = Self.pick(files, path)
        VStack(spacing: 0) {
            if !note.isEmpty && !files.isEmpty {
                Label(note, systemImage: "info.circle").font(.callout).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 16).padding(.vertical, 8)
                Divider()
            }
            if let file {
                let beside = width >= 860
                let layout = beside ? AnyLayout(HStackLayout(spacing: 0)) : AnyLayout(VStackLayout(spacing: 0))
                layout {
                    list(selected: file["path"].string)
                        .frame(width: beside ? max(260, min(380, width * 0.28)) : nil, height: beside ? nil : min(CGFloat(files.count) * 34 + 10, 168))
                    Divider()
                    VStack(spacing: 0) {
                        head(file)
                        Divider()
                        diff(file)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            } else {
                empty
            }
            if !tid.isEmpty && !dock.drafts(tid).isEmpty {
                DockReviewBar(tid: tid, onJump: { c in
                    guard c["repo"].string == repo, files.contains(where: { $0["path"].string == c["path"].string }) else {
                        store.toast("That comment is on \(c["repo"].string): \(c["path"].string)"); return
                    }
                    path = c["path"].string
                    dock.reveal = DiffReveal(path: c["path"].string, side: c["side"].string, line: c["line_end"].int)
                })
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { w in DispatchQueue.main.async { if width != w { width = w } } }
        // a comment's link: its file, once this diff is here
        .onChange(of: "\(dock.reveal?.path ?? "")|\(files.count)|\(loading)", initial: true) { _, _ in
            guard let r = dock.reveal, !files.isEmpty else { return }
            if files.contains(where: { $0["path"].string == r.path }) { path = r.path }
            else if !loading { dock.reveal = nil; store.toast("\(r.path) is no longer changed here") }
        }
        .task(id: tid) { if !tid.isEmpty { await dock.loadReview(store, tid) } }
    }

    @ViewBuilder private func diff(_ file: JSON) -> some View {
        let why = file["omitted"].string
        if file["patch"].string.isEmpty && !why.isEmpty {
            VStack(spacing: 12) {
                Text(why == "large" ? "This file's diff is too large to show here." : why == "renamed" ? "Renamed, nothing else changed."
                     : "No text changes: a binary file or a mode change.").foregroundStyle(.secondary)
                if why == "large", let u = URL(string: hostURL), !hostURL.isEmpty { Button("Read It on GitHub/GitLab") { store.openLink(u) } }
                Spacer()
            }
            .padding(.top, 48).frame(maxWidth: .infinity)
        } else {
            DockDiffReview(tid: reviewable ? tid : "", repo: repo, commit: reviewable ? commit : "", file: file,
                           truncated: truncated && file["path"].string == files.last?["path"].string)
        }
    }

    private func head(_ f: JSON) -> some View {
        let old = f["old_path"].string, p = f["path"].string
        return HStack(spacing: 10) {
            Text(verbatim: old.isEmpty || old == p ? p : old + " → " + p).font(.callout.monospaced()).lineLimit(1).truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
            DiffCounts(added: f["added"].int, removed: f["removed"].int)
        }
        .padding(.horizontal, 14).frame(height: 34)
    }

    private func list(selected: String) -> some View {
        let comments = reviewable ? (dock.comments[tid] ?? []).filter { $0["repo"].string == repo } : []
        return List(selection: Binding(get: { selected }, set: { path = $0 })) {
            ForEach(files, id: \.["path"].string) { f in
                let mine = comments.filter { $0["path"].string == f["path"].string }
                ChangedFileLabel(file: f, comments: mine.count, openComments: mine.filter { $0["state"].string != "resolved" }.count)
                    .tag(f["path"].string)
            }
        }
        .listStyle(.inset)
    }

    private var empty: some View {
        VStack(spacing: 12) {
            if loading { ProgressView().controlSize(.small) } else {
                Image(systemName: error.isEmpty ? "plus.forwardslash.minus" : "exclamationmark.triangle").font(.title)
                    .foregroundStyle(error.isEmpty ? Color.secondary : .sbYellow)
            }
            Text(loading ? "Reading the changes…" : error.isEmpty ? emptyText : error).foregroundStyle(.secondary).multilineTextAlignment(.center)
            if !loading && !error.isEmpty { Button("Try Again", action: onRetry) }
            Spacer()
        }
        .frame(maxWidth: 420).padding(.top, 48).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// A line a comment's link leads to, taken by the diff that shows its file.
struct DiffReveal: Equatable {
    var path: String
    var side: String
    var line: Int
}

/// The open chat's commits in a repository that no request shows yet, in the request's place.
struct BranchDetailView: View {
    @Environment(AppStore.self) private var store
    let tid: String
    let repo: String
    var onBack: () -> Void
    @State private var path = ""

    var body: some View {
        let st = DockStore.shared.state(tid)
        let e = st.repos.first { $0["repo"].string == repo } ?? .null
        let n = e["commits"].array.count
        VStack(spacing: 0) {
            HStack(alignment: .top, spacing: 6) {
                DockIconButton(label: "All pull requests", symbol: "chevron.left", action: onBack).padding(.top, 2)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Changes on this chat's branch").font(.headline)
                    Text(!e.exists ? repo : [repo, (e["base"].string.isEmpty ? "start" : e["base"].string) + " ← " + e["branch"].string, n == 1 ? "1 commit" : "\(n) commits"].joined(separator: "  ·  "))
                        .font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 4)
                if st.loading { ProgressView().controlSize(.small) } else {
                    DockIconButton(label: "Read the branch again", symbol: "arrow.clockwise") { DockStore.shared.fetchChanges(store, tid) }
                }
            }
            .padding(10)
            Divider()
            DiffFilesView(tid: tid, repo: repo, commit: e["head"].string, files: e["files"].array, truncated: e["truncated"].bool, reviewable: true,
                          loading: st.loading, error: e["error"].string.isEmpty ? st.error : e["error"].string, path: $path,
                          onRetry: { DockStore.shared.fetchChanges(store, tid) })
        }
        .onEscape(onBack)
    }
}

/// Esc for a view in another's place: the diff in it takes it first (its comment box, its cursor).
private struct EscapeStep: ViewModifier {
    let act: () -> Void
    func body(content: Content) -> some View {
        content.background {
            Button("Back") { if DockStore.shared.diffHoldsEsc { DockStore.shared.diffEsc += 1 } else { act() } }
                .keyboardShortcut(.cancelAction).opacity(0).frame(width: 0, height: 0).accessibilityHidden(true)
        }
    }
}
extension View {
    func onEscape(_ act: @escaping () -> Void) -> some View { modifier(EscapeStep(act: act)) }
}
