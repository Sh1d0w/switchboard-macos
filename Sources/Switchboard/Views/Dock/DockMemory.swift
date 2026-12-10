import SwiftUI

/// The Memory panel (client contract, "The Changes and Memory panels"): the project's markdown
/// files, searched, read as markdown, edited, saved (⌘S), deleted; New note.
struct DockMemory: View {
    @Environment(AppStore.self) private var store
    @State private var files: [String] = []
    @State private var error = ""
    @State private var query = ""
    @State private var hits: [JSON] = []
    @State private var searched = false
    @State private var searchGen = 0
    @State private var open: MemoryFileRef? = nil

    var body: some View {
        Group {
            if let ref = open {
                DockMemoryFile(ref: ref, onClose: { open = nil }, onChanged: { Task { await load() } })
            } else {
                list
            }
        }
        .task { await load() }
        .onReceive(NotificationCenter.default.publisher(for: .dockEvent)) { n in
            guard let e = (n.object as? DockEventBox)?.event, e.type == "memory_write",
                  e.projectID.isEmpty || e.projectID == store.currentProjectID else { return }
            Task { await load(); if !query.isEmpty { await search() } }
        }
    }

    private var list: some View {
        VStack(spacing: 0) {
            DockHeader(title: "Memory") {
                Button { open = MemoryFileRef(path: "", isNew: true) } label: { Label("New note", systemImage: "plus") }
                    .controlSize(.small)
                DockIconButton(label: "Reload", symbol: "arrow.clockwise") { Task { await load() } }
            }
            Text("Every agent follows RULES.md. Facts, notes and past work come up when a message is about them. Ask an agent to “remember …” or edit here.")
                .font(.caption).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 14).padding(.bottom, 6)
            TextField("Search memory", text: $query)
                .textFieldStyle(.roundedBorder).padding(.horizontal, 14).padding(.bottom, 6)
                .task(id: query) {
                    try? await Task.sleep(for: .milliseconds(250))
                    if !Task.isCancelled { await search() }
                }
            if !error.isEmpty {
                Text(error).font(.caption).foregroundStyle(.sbRed).padding(.horizontal, 14).textSelection(.enabled)
            }
            List {
                if !query.trimmingCharacters(in: .whitespaces).isEmpty {
                    Section("Search") {
                        if hits.isEmpty && searched {
                            Text("Nothing found").foregroundStyle(.secondary)
                        }
                        ForEach(Array(hits.enumerated()), id: \.offset) { _, h in
                            Button { open = MemoryFileRef(path: h["path"].string, isNew: false) } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(h["path"].string + (h["heading"].string.isEmpty ? "" : " · " + h["heading"].string))
                                        .font(.callout.weight(.medium)).lineLimit(1)
                                    Text(h["text"].string).font(.caption).foregroundStyle(.secondary).lineLimit(3)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                Section("Files") {
                    ForEach(files, id: \.self) { p in
                        Button { open = MemoryFileRef(path: p, isNew: false) } label: {
                            Label {
                                Text(p).lineLimit(1).truncationMode(.middle)
                            } icon: {
                                Image(systemName: DockRules.memoryIcon(p))
                                    .foregroundStyle(p == "RULES.md" ? Color.sbAccent : Color.secondary)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .listStyle(.inset)
        }
    }

    private func load() async {
        guard let c = store.client, let pid = store.currentProjectID else { return }
        do {
            files = DockRules.memoryOrder(try await c.get("/projects/\(pid)/memory").strings)
            error = ""
        } catch {
            files = []
            self.error = error.localizedDescription
        }
    }

    private func search() async {
        let q = query.trimmingCharacters(in: .whitespaces)
        searchGen += 1
        let g = searchGen
        guard !q.isEmpty else { hits = []; searched = false; return }
        guard let c = store.client, let pid = store.currentProjectID else { return }
        let r = try? await c.get("/projects/\(pid)/memory-search", query: ["q": q])
        guard g == searchGen else { return }
        hits = r?.array ?? []
        searched = true
    }
}

struct MemoryFileRef: Hashable {
    var path: String
    var isNew: Bool
}

/// One memory file: read as markdown, Edit / Save (⌘S), Delete (two steps; not RULES.md or
/// MEMORY.md). A new note asks for its file name first.
struct DockMemoryFile: View {
    @Environment(AppStore.self) private var store
    let ref: MemoryFileRef
    let onClose: () -> Void
    let onChanged: () -> Void
    @State private var path = ""
    @State private var content = ""
    @State private var text = ""
    @State private var name = "notes/"
    @State private var editing = false
    @State private var loading = false
    @State private var loaded = false
    @State private var saving = false
    @State private var error = ""

    private var isNew: Bool { path.isEmpty }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                DockIconButton(label: editing ? "Save or cancel the edit first." : "Back to the memory list", symbol: "chevron.left") { onClose() }
                    .disabled(editing)
                Image(systemName: DockRules.memoryIcon(isNew ? name : path)).foregroundStyle(.secondary)
                Text(isNew ? "New note" : path).font(.headline).lineLimit(1).truncationMode(.middle)
                Spacer()
                if editing {
                    Button("Cancel") { cancel() }.help("Discard the edit")
                    Button("Save") { Task { await save() } }
                        .keyboardShortcut("s", modifiers: .command)
                        .buttonStyle(.borderedProminent)
                        .disabled(saving)
                        .help("Save (⌘S)")
                } else if !isNew {
                    // only over a file that loaded: editing an empty stand-in would save it empty
                    Button("Edit") { text = content; editing = true }.disabled(!loaded || loading)
                    if !DockRules.memoryKept(path) {
                        DockArmedButton(title: "Delete", symbol: "trash") { Task { await remove() } }
                            .labelStyle(.iconOnly)
                            .help("Delete")
                    }
                }
            }
            .controlSize(.small)
            .padding(.horizontal, 12).padding(.vertical, 8)
            Divider()
            if !error.isEmpty {
                Text(error).font(.caption).foregroundStyle(.sbRed).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 14).padding(.top, 6)
            }
            if editing {
                if isNew {
                    TextField("File name", text: $name)
                        .textFieldStyle(.roundedBorder).font(.body.monospaced())
                        .padding(.horizontal, 12).padding(.top, 8)
                }
                TextEditor(text: $text)
                    .font(.body.monospaced())
                    .scrollContentBackground(.hidden)
                    .padding(8)
                    .background(.background.secondary, in: RoundedRectangle(cornerRadius: 8))
                    .padding(12)
            } else if loading {
                ProgressView().padding(30)
                Spacer()
            } else {
                ScrollView {
                    MarkdownView(text: content)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(14)
                }
            }
        }
        .onChange(of: editing) { _, now in DockStore.shared.editHolds = now ? .memory : nil }
        .onDisappear { if DockStore.shared.editHolds == .memory { DockStore.shared.editHolds = nil } }
        // an agent wrote to this file: show it, unless it's being edited
        .onReceive(NotificationCenter.default.publisher(for: .dockEvent)) { n in
            guard let e = (n.object as? DockEventBox)?.event, e.type == "memory_write", !editing, !isNew,
                  e.payload["path"].string == path else { return }
            Task { await load() }
        }
        .task {
            path = ref.isNew ? "" : ref.path
            if ref.isNew { text = "# \n"; editing = true; DockStore.shared.editHolds = .memory } else { await load() }
        }
    }

    private func url(_ p: String) -> String {
        "/projects/\(store.currentProjectID ?? "")/memory/" + DockRules.path(p)
    }

    private func load() async {
        guard let c = store.client else { return }
        loading = true
        defer { loading = false }
        do {
            content = try await c.get(url(path))["content"].string
            loaded = true
            error = ""
        } catch { self.error = error.localizedDescription }
    }

    private func cancel() {
        editing = false; error = ""
        if isNew { onClose() }
    }

    private func save() async {
        guard let c = store.client, !saving else { return }
        let p = isNew ? name.trimmingCharacters(in: .whitespaces) : path
        if isNew && !DockRules.validNoteName(p) {
            error = "Use a name like notes/testing.md"
            return
        }
        saving = true
        defer { saving = false }
        do {
            try await c.call("PUT", url(p), body: ["content": .string(text)])
            path = p; content = text; editing = false; error = ""
            onChanged()
        } catch { self.error = error.localizedDescription }
    }

    private func remove() async {
        guard let c = store.client else { return }
        do {
            try await c.call("DELETE", url(path))
            onChanged()
            onClose()
        } catch { self.error = error.localizedDescription }
    }
}
