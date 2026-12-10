import SwiftUI

/// Search and manage a project's artifacts (⇧⌘F; client contract §4, "The Artifacts browser"):
/// search titles and content, filter by kind (with counts), sort, open one, select several and
/// delete them for good.
struct ArtifactsBrowser: View {
    @Environment(AppStore.self) private var store
    @State private var m = ArtifactsBrowserModel()
    @State private var selection = Set<String>()
    @State private var deleteArmed = false
    @State private var now = Date()
    @FocusState private var searchFocused: Bool

    var body: some View {
        @Bindable var m = m
        VStack(spacing: 0) {
            header
            Divider()
            filters.padding(.horizontal, 16).padding(.vertical, 10)
            Divider()
            content
            Divider()
            footer
        }
        .frame(minWidth: 1000, idealWidth: 1080, minHeight: 540, idealHeight: 680)
        .onAppear {
            m.projectID = store.currentProjectID ?? store.projects.first?.id ?? ""
            searchFocused = true
        }
        .task(id: m.loadKey) {
            if !m.query.isEmpty { try? await Task.sleep(for: .milliseconds(160)) }
            guard !Task.isCancelled else { return }
            await m.reload()
            selection = selection.intersection(m.rows.map(\.id))
        }
        .task(id: m.projectID) { await m.loadCounts() }
        .onChange(of: store.artifacts) {  // created, updated or deleted anywhere
            guard m.projectID == store.currentProjectID else { return }
            Task { await m.reload(); await m.loadCounts() }
        }
        .onChange(of: selection) { deleteArmed = false }
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(30))
                now = Date()
            }
        }
    }

    private var project: Project? { store.project(m.projectID) }

    private var header: some View {
        @Bindable var m = m
        return HStack(alignment: .firstTextBaseline, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Artifacts").font(.title2.weight(.semibold))
                Text((project?.name ?? "") + " · " + (m.allCount == 1 ? "1 artifact" : "\(m.allCount) artifacts"))
                    .font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            if store.projects.count > 1 {
                Picker("Project", selection: $m.projectID) {
                    ForEach(store.projects) { p in Text(p.name).tag(p.id) }
                }
                .pickerStyle(.menu)
                .fixedSize()
            }
        }
        .padding(.horizontal, 16).padding(.top, 16).padding(.bottom, 12)
    }

    private var filters: some View {
        @Bindable var m = m
        return HStack(spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Search titles and content", text: $m.query)
                    .textFieldStyle(.plain)
                    .focused($searchFocused)
                if !m.query.isEmpty {
                    Button { m.query = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.borderless).foregroundStyle(.secondary)
                        .help("Clear search").accessibilityLabel("Clear search")
                }
            }
            .padding(.horizontal, 8).padding(.vertical, 5)
            .background(.background, in: RoundedRectangle(cornerRadius: 7))
            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(.quaternary))
            .frame(minWidth: 200, maxWidth: 320)

            Picker("Kind", selection: $m.kind) {
                Text("All  \(m.allCount)").tag("")
                ForEach(ArtifactText.kinds, id: \.key) { k in
                    Text("\(k.label)  \(m.counts[k.key] ?? 0)").tag(k.key)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()

            Spacer()

            Menu {
                Picker("Sort by", selection: $m.sort) {
                    ForEach(ArtifactText.sorts, id: \.key) { s in Text(s.label).tag(s.key) }
                }
                .pickerStyle(.inline)
                Divider()
                Picker("Order", selection: $m.ascending) {
                    Text(orderLabel(ascending: true)).tag(true)
                    Text(orderLabel(ascending: false)).tag(false)
                }
                .pickerStyle(.inline)
            } label: {
                Label(ArtifactText.sorts.first { $0.key == m.sort }?.label ?? "Sort", systemImage: "arrow.up.arrow.down")
            }
            .fixedSize()
            .help("Sort: " + orderLabel(ascending: m.ascending))
        }
    }

    private func orderLabel(ascending: Bool) -> String {
        switch m.sort {
        case "title": return ascending ? "A to Z" : "Z to A"
        case "size": return ascending ? "Smallest first" : "Largest first"
        default: return ascending ? "Oldest first" : "Newest first"
        }
    }

    @ViewBuilder private var content: some View {
        if !m.loaded && m.loading {
            VStack(spacing: 10) { ProgressView(); Text("Loading artifacts…").foregroundStyle(.secondary) }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if !m.error.isEmpty && m.rows.isEmpty {
            ContentUnavailableView {
                Label("Couldn't load the artifacts", systemImage: "exclamationmark.triangle")
            } description: { Text(m.error) } actions: {
                Button("Try Again") { Task { await m.reload() } }
            }
            .frame(maxHeight: .infinity)
        } else if m.rows.isEmpty {
            if m.query.isEmpty && m.kind.isEmpty {
                ContentUnavailableView("No artifacts yet", systemImage: "doc.richtext",
                                       description: Text("Agents create them for plans, specs, reports and diagrams. Ask for one in the chat, e.g. “write the plan as an artifact”."))
                    .frame(maxHeight: .infinity)
            } else {
                ContentUnavailableView {
                    Label(m.query.isEmpty ? "No artifacts of this kind" : "Nothing matches “\(m.query)”", systemImage: "magnifyingglass")
                } description: {
                    Text("Search looks in titles and in the text of each artifact's latest version.")
                } actions: {
                    Button("Clear Search and Filters") { m.query = ""; m.kind = "" }
                }
                .frame(maxHeight: .infinity)
            }
        } else {
            table
        }
    }

    private var table: some View {
        Table(m.rows, selection: $selection) {
            TableColumn("Title") { a in
                HStack(spacing: 8) {
                    Image(systemName: ArtifactKind.symbol(a.kind)).foregroundStyle(.tint).frame(width: 18)
                        .accessibilityLabel(a.kind)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(highlighted(a.title.isEmpty ? "Untitled" : a.title)).lineLimit(1)
                        if !a.snippet.isEmpty {
                            Text(highlighted(ArtifactText.plainSnippet(a.snippet))).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                }
                .padding(.vertical, 2)
            }
            .width(min: 240, ideal: 380)
            TableColumn("Chat") { a in
                VStack(alignment: .leading, spacing: 1) {
                    Text(chatName(a.threadID)).lineLimit(1)
                    if !a.author.isEmpty && a.author != a.threadID {
                        Text("edited by " + (a.author == "user" ? "you" : chatName(a.author))).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
            }
            .width(min: 110, ideal: 160)
            TableColumn("Version") { a in
                Text("v\(a.version)").monospacedDigit()
                    .help(a.versions == 1 ? "1 version" : "\(a.versions) versions")
            }
            .width(60)
            TableColumn("Updated") { a in Text(ArtifactText.ago(a.updated, now: now)).foregroundStyle(.secondary) }
                .width(min: 80, ideal: 100)
            TableColumn("Size") { a in Text(ArtifactText.size(a.size)).foregroundStyle(.secondary).monospacedDigit() }
                .width(70)
        }
        .contextMenu(forSelectionType: String.self) { ids in
            if ids.count == 1, let id = ids.first {
                Button("Open") { open(id) }
            }
            if !ids.isEmpty {
                Divider()
                Button(ids.count == 1 ? "Delete for Good" : "Delete \(ids.count) for Good", role: .destructive) { delete(ids) }
            }
        } primaryAction: { ids in
            if let id = ids.first { open(id) }
        }
        .onDeleteCommand { if !selection.isEmpty { armOrDelete() } }
    }

    private var footer: some View {
        HStack(spacing: 10) {
            if !selection.isEmpty {
                Text(selection.count == 1 ? "1 selected" : "\(selection.count) selected").foregroundStyle(.secondary)
                Button(selection.count < m.rows.count ? "Select All \(m.rows.count)" : "Clear") {
                    selection = selection.count < m.rows.count ? Set(m.rows.map(\.id)) : []
                }
                .buttonStyle(.link)
                Spacer()
                Button("Cancel") { selection = [] }
                Button(role: .destructive) { armOrDelete() } label: {
                    if m.deleting { ProgressView().controlSize(.small) } else { Text(deleteArmed ? "Delete for good? Click again" : "Delete") }
                }
                .buttonStyle(.borderedProminent)
                .tint(deleteArmed ? .sbRed : .sbAccent)
                .disabled(m.deleting)
            } else {
                Text(m.rows.count >= ArtifactsBrowserModel.pageSize
                     ? "Showing the first \(ArtifactsBrowserModel.pageSize); search to narrow it down."
                     : "Double-click to open  ·  ⌘ or ⇧-click to select  ·  Delete removes the selection, for good")
                    .font(.callout).foregroundStyle(.secondary).lineLimit(1)
                Spacer()
                if !m.query.isEmpty || !m.kind.isEmpty {
                    Text(m.rows.count == 1 ? "1 match" : "\(m.rows.count) matches").foregroundStyle(.secondary)
                }
            }
            Button("Done") { store.showArtifactsBrowser = false }
                .keyboardShortcut(.cancelAction)
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
    }

    // MARK: - Actions

    private func open(_ id: String) {
        let viewer = ArtifactViewerModel.shared
        if viewer.holds && viewer.doc?.id != id {
            store.toast("Save or cancel the edit (or send the comment) first.", error: true); return
        }
        store.showArtifactsBrowser = false
        store.openArtifact(id)
    }

    private func armOrDelete() {
        if deleteArmed { delete(selection) } else {
            deleteArmed = true
            Task { try? await Task.sleep(for: .seconds(3.5)); deleteArmed = false }
        }
    }

    private func delete(_ ids: Set<String>) {
        let viewer = ArtifactViewerModel.shared
        if viewer.holds, let open = viewer.doc?.id, ids.contains(open) {
            store.toast("Save or cancel the edit (or send the comment) first.", error: true); return
        }
        deleteArmed = false
        Task {
            let n = await m.delete(Array(ids))
            if n > 0 {
                selection.subtract(ids)
                store.toast(n == 1 ? "Deleted 1 artifact" : "Deleted \(n) artifacts")
            }
        }
    }

    // MARK: - Text

    /// A chat by its own name (every row is this project's); the main chat is "Main chat".
    private func chatName(_ id: String) -> String {
        guard let t = store.threads[id] else { return "" }
        let label = store.chatLabel(t), name = project?.name ?? ""
        if !name.isEmpty && label == name { return "Main chat" }
        if !name.isEmpty && label.hasSuffix(", " + name) { return String(label.dropLast(name.count + 2)) }
        return label
    }

    /// The search's words in the accent colour (plain text: never markup).
    private func highlighted(_ s: String) -> AttributedString {
        var a = AttributedString(s)
        for r in ArtifactText.highlights(s, query: m.query) {
            guard let lo = AttributedString.Index(r.lowerBound, within: a), let hi = AttributedString.Index(r.upperBound, within: a) else { continue }
            a[lo..<hi].foregroundColor = .sbAccent
            a[lo..<hi].inlinePresentationIntent = .stronglyEmphasized
        }
        return a
    }
}

@MainActor @Observable final class ArtifactsBrowserModel {
    static let pageSize = 500
    var projectID = ""
    var query = ""
    var kind = ""
    var sort = "updated"
    var ascending = false
    var rows: [ArtifactDoc] = []
    var counts: [String: Int] = [:]
    var allCount = 0
    var loading = false
    var loaded = false
    var error = ""
    var deleting = false
    @ObservationIgnored private var seq = 0

    var loadKey: String { [projectID, query.trimmingCharacters(in: .whitespaces), kind, sort, String(ascending)].joined(separator: "\u{1}") }

    private var client: APIClient? { AppStore.shared.client }

    func reload() async {
        guard let c = client, !projectID.isEmpty else { return }
        seq += 1
        let s = seq, pid = projectID
        loading = true
        var q = ["limit": String(Self.pageSize), "sort": sort, "order": ascending ? "asc" : "desc"]
        let text = query.trimmingCharacters(in: .whitespaces)
        if !text.isEmpty { q["q"] = text }
        if !kind.isEmpty { q["kind"] = kind }
        do {
            let j = try await c.get("/projects/\(pid)/artifacts", query: q)
            guard s == seq, pid == projectID else { return }
            rows = j.array.map(ArtifactDoc.init)
            for r in rows { ArtifactViewerModel.shared.seen(r.id, r.version) }
            error = ""
            loaded = true
        } catch {
            guard s == seq else { return }
            self.error = error.localizedDescription
        }
        if s == seq { loading = false }
    }

    /// The kind filters' counts, from the project's list (its newest 1,000).
    func loadCounts() async {
        guard let c = client, !projectID.isEmpty else { return }
        let pid = projectID
        guard let (j, resp) = try? await c.callFull("GET", "/projects/\(pid)/artifacts", query: ["limit": "1000"]), pid == projectID else { return }
        var n: [String: Int] = [:]
        for a in j.array { n[a["kind"].string, default: 0] += 1 }
        counts = n
        allCount = Int(resp.value(forHTTPHeaderField: "X-Total-Count") ?? "") ?? j.array.count
    }

    /// All or nothing; the number deleted (0 on an error, which is toasted).
    func delete(_ ids: [String]) async -> Int {
        guard let c = client, !ids.isEmpty else { return 0 }
        deleting = true
        defer { deleting = false }
        do {
            let j = try await c.call("POST", "/projects/\(projectID)/artifacts/delete", body: ["ids": .array(ids.map { .string($0) })])
            await reload()
            await loadCounts()
            if projectID == AppStore.shared.currentProjectID { await AppStore.shared.loadArtifacts() }
            return j["deleted"].array.count
        } catch {
            AppStore.shared.toast("Couldn't delete: " + error.localizedDescription, error: true)
            return 0
        }
    }
}
