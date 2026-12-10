import SwiftUI

/// The Artifacts panel: in a chat that sees the whole project (the coordinator, the main chat)
/// the project's artifacts; in an agent's chat the ones made in it, as the server counts them
/// (`?chat=`), with a switch to the project's. A row opens the artifact.
struct DockArtifacts: View {
    @Environment(AppStore.self) private var store
    @State private var mine: [ArtifactSummary] = []
    @State private var seq = 0
    @State private var mineTotal: Int? = nil
    @State private var projectTotal: Int? = nil
    @State private var scope = Scope.chat
    @State private var query = ""
    @State private var error = ""

    enum Scope: String, CaseIterable { case chat = "This chat", project = "Project" }

    private var thread: ChatThread? { store.chat?.thread }
    /// No parent, and the coordinator or the project's main chat: it sees the whole project.
    private var wholeProject: Bool {
        guard let t = thread else { return true }
        return t.parentID.isEmpty && (t.kind == "orchestrator" || store.chat?.isMain == true)
    }
    private var showsProject: Bool { wholeProject || scope == .project }

    var body: some View {
        let list = (showsProject ? store.artifacts : mine).filter(matches)
            .sorted { $0.updated > $1.updated }
        VStack(spacing: 0) {
            DockHeader(title: "Artifacts", detail: detail) {
                DockIconButton(label: "Search and delete (⇧⌘F)", symbol: "magnifyingglass") { store.showArtifactsBrowser = true }
                DockIconButton(label: "Reload", symbol: "arrow.clockwise") { Task { await reload() } }
            }
            if !wholeProject {
                Picker("Scope", selection: $scope) {
                    ForEach(Scope.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented).labelsHidden().padding(.horizontal, 14).padding(.bottom, 6)
            }
            TextField("Filter by title", text: $query)
                .textFieldStyle(.roundedBorder).padding(.horizontal, 14).padding(.bottom, 6)
            if !error.isEmpty {
                Text(error).font(.caption).foregroundStyle(.sbRed).padding(.horizontal, 14)
            }
            if list.isEmpty {
                if !query.isEmpty {
                    DockEmpty(symbol: "magnifyingglass", title: "Nothing found")
                } else if showsProject {
                    DockEmpty(symbol: "square.stack.3d.up", title: "No artifacts yet",
                              detail: "Plans, documents and designs the agents write show here, newest first.")
                } else {
                    DockEmpty(symbol: "square.stack.3d.up", title: "None made in this chat yet")
                }
                Spacer()
            } else {
                List(list) { a in
                    Button { store.openArtifact(a.id) } label: { DockArtifactRow(a: a) }
                        .buttonStyle(.plain)
                        .contextMenu {
                            Button("Open") { store.openArtifact(a.id) }
                            if let t = store.threads[a.threadID] {
                                Button("Open \(store.chatLabel(t))") { store.openChat(t.id) }
                            }
                        }
                }
                .listStyle(.inset)
            }
        }
        .task { await reload() }
        .onChange(of: store.artifacts) { _, _ in Task { await reload() } }
    }

    private var detail: String {
        if showsProject {
            let n = projectTotal ?? store.artifacts.count
            return n == 1 ? "1 in the project" : "\(n) in the project"
        }
        let n = mineTotal ?? mine.count
        return n == 0 ? "none made in this chat yet" : (n == 1 ? "1 made in this chat" : "\(n) made in this chat")
    }

    private func matches(_ a: ArtifactSummary) -> Bool {
        let q = query.trimmingCharacters(in: .whitespaces)
        return q.isEmpty || a.title.localizedCaseInsensitiveContains(q) || a.kind.localizedCaseInsensitiveContains(q)
    }

    private func reload() async {
        guard let c = store.client, let pid = store.currentProjectID else { return }
        seq += 1
        let mineSeq = seq  // a newer reload supersedes this one's answers
        do {
            let (j, resp) = try await c.callFull("GET", "/projects/\(pid)/artifacts", query: ["limit": "1"])
            _ = j
            guard mineSeq == seq else { return }
            projectTotal = (resp.value(forHTTPHeaderField: "X-Total-Count")).flatMap(Int.init)
        } catch {}
        guard !wholeProject, let tid = thread?.id else { return }
        do {
            let (j, resp) = try await c.callFull("GET", "/projects/\(pid)/artifacts", query: ["limit": "1000", "chat": tid])
            guard mineSeq == seq else { return }
            // Kept to this chat's: a server that doesn't know `chat` can't show the project's as the chat's.
            mine = j.array.map(ArtifactSummary.init).filter { $0.threadID == tid }
            let total = (resp.value(forHTTPHeaderField: "X-Total-Count")).flatMap(Int.init)
            mineTotal = mine.count < j.array.count ? mine.count : (total ?? mine.count)
            error = ""
        } catch {
            if mineSeq == seq { self.error = error.localizedDescription }
        }
    }
}

struct DockArtifactRow: View {
    let a: ArtifactSummary
    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: ArtifactKind.symbol(a.kind)).foregroundStyle(.tint).frame(width: 22)
            VStack(alignment: .leading, spacing: 2) {
                Text(a.title.isEmpty ? "Untitled" : a.title).lineLimit(1)
                Text(meta).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 3)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }

    private var meta: String {
        let age = Steps.ago(a.updated)
        return "\(a.kind) · version \(a.version)" + (age.isEmpty ? " · updated just now" : " · updated \(age) ago")
    }
}
