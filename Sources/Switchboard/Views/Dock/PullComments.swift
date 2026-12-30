import SwiftUI

/// A request's conversation: its comments, reviews' words and review threads in the order they
/// were written, and a box to answer in, on GitHub/GitLab or to the agent.
struct PullCommentsView: View {
    @Environment(AppStore.self) private var store
    let pv: JSON
    /// Whose draft the box holds, kept while the app runs.
    let draftKey: String
    /// The server posts comments (`pull_review`).
    let canComment: Bool
    /// The agent's chat is there.
    let canAsk: Bool
    let busy: Bool
    let error: String
    let now: Date
    /// Counts the comments posted from here: the list goes to its end.
    let posted: Int
    var onComment: (String) -> Void
    var onAsk: (String) -> Void
    var onLine: (String, Int) -> Void

    struct Item: Identifiable {
        enum Kind { case comment, review, thread }
        var kind: Kind
        var at: Date
        var raw: JSON
        var id: String
    }

    static func items(_ pv: JSON) -> [Item] {
        var out: [Item] = []
        func add(_ k: Item.Kind, _ i: Int, _ j: JSON, at: String) { out.append(Item(kind: k, at: PullLogic.date(at) ?? .distantPast, raw: j, id: "\(k)\(i)")) }
        for (i, c) in pv["comments"].array.enumerated() { add(.comment, i, c, at: c["at"].string) }
        for (i, r) in pv["reviews"].array.enumerated() where !r["body"].string.isEmpty { add(.review, i, r, at: r["at"].string) }
        for (i, t) in pv["threads"].array.enumerated() { add(.thread, i, t, at: t["comments"].array.first?["at"].string ?? "") }
        return out.enumerated().sorted { $0.element.at != $1.element.at ? $0.element.at < $1.element.at : $0.offset < $1.offset }.map(\.element)
    }

    private var host: String { pv["kind"].string == "merge_request" ? "GitLab" : "GitHub" }

    var body: some View {
        let items = Self.items(pv)
        let notes = ["comments_note", "threads_note", "reviews_note"].map { pv[$0].string }.filter { !$0.isEmpty }.joined(separator: "; ")
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        if !notes.isEmpty { Text(notes).foregroundStyle(.sbYellow) }
                        if items.isEmpty {
                            ContentUnavailableView("No comments yet", systemImage: "bubble.left.and.bubble.right",
                                                   description: Text("Comments and review threads on the request show here.")).padding(.top, 24)
                        }
                        ForEach(items) { i in
                            if i.kind == .thread { thread(i.raw) } else { said(i.raw, did: i.kind == .review ? Self.did(i.raw["state"].string) : "") }
                        }
                        Color.clear.frame(height: 1).id("end")
                    }
                    .frame(maxWidth: 860).padding(16).frame(maxWidth: .infinity)
                }
                .onChange(of: posted) { withAnimation { proxy.scrollTo("end", anchor: .bottom) } }
            }
            Divider()
            box.frame(maxWidth: 860).padding(.horizontal, 16).padding(.vertical, 12)
        }
    }

    static func did(_ state: String) -> String {
        ["approved": "approved", "changes_requested": "asked for changes", "dismissed": "review dismissed", "commented": "reviewed"][state] ?? ""
    }

    private func said(_ c: JSON, did: String = "") -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text(String(c["author"].string.first ?? "?").uppercased()).fontWeight(.semibold).foregroundStyle(.secondary)
                .frame(width: 28, height: 28).background(.quaternary, in: Circle()).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text(verbatim: c["author"].string).fontWeight(.semibold)
                    Text([did, PullLogic.ago(c["at"].string, now: now)].filter { !$0.isEmpty }.joined(separator: " · ")).foregroundStyle(.secondary)
                }
                MarkdownView(text: c["body"].string, size: NSFont.systemFontSize, onLink: { store.openLink($0) })
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func thread(_ t: JSON) -> some View {
        let path = t["path"].string, line = t["line"].int, done = t["resolved"].bool
        return VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Button { onLine(path, line) } label: {
                    Text(verbatim: (path.isEmpty ? "The request" : path) + (line > 0 ? ":\(line)" : "")).font(.callout.monospaced()).lineLimit(1).truncationMode(.middle)
                        .foregroundStyle(path.isEmpty || line == 0 ? Color.secondary : .sbBlue)
                }
                .buttonStyle(.plain).disabled(path.isEmpty || line == 0).frame(maxWidth: .infinity, alignment: .leading)
                Text(done ? "resolved" : "open").font(.callout).foregroundStyle(done ? Color.sbGreen : .sbYellow)
            }
            ForEach(Array(t["comments"].array.enumerated()), id: \.offset) { _, c in said(c) }
        }
        .padding(14).cardSurface(radius: 10)
    }

    private var box: some View {
        let dock = DockStore.shared
        let text = Binding(get: { dock.pullDrafts[draftKey] ?? "" }, set: { dock.pullDrafts[draftKey] = $0 })
        let said = text.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let word = !canComment ? "Update the server to comment on \(host) from here."
            : pv["comment_as"].string.isEmpty ? "" : "Comments on \(host) are posted as \(pv["comment_as"].string)."
        return VStack(alignment: .leading, spacing: 8) {
            if !error.isEmpty { Text(error).foregroundStyle(.sbRed).fixedSize(horizontal: false, vertical: true) }
            TextField(canComment ? "Comment on the request, or tell the agent what to change… (Markdown)" : "Tell the agent what to change…", text: text, axis: .vertical)
                .lineLimit(2...8).textFieldStyle(.roundedBorder).disabled(busy).accessibilityLabel("Comment")
            HStack(spacing: 8) {
                Text(word).font(.callout).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                Button("Send to Agent", systemImage: "cpu") { onAsk(said) }.disabled(!canAsk || busy || said.isEmpty)
                if canComment {
                    Button { onComment(said) } label: {
                        HStack(spacing: 5) { if busy { ProgressView().controlSize(.mini) }; Text("Comment on \(host)") }
                    }
                    .buttonStyle(.borderedProminent).disabled(busy || said.isEmpty)
                }
            }
        }
    }
}
