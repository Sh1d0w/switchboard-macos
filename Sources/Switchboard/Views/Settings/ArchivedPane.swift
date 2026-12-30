import SwiftUI

/// Settings → Archived chats (LIFE-004..006): every project's, for clearing out old ones, with the
/// automatic clean-up on top. What each still holds comes from the server; those that hold work are
/// listed apart, and Select all never takes them. The runs of one automation are one row.
struct ArchivedPane: View {
    @Environment(AppStore.self) private var store
    @State private var query = ""
    @State private var days = 90
    @State private var open: Set<String> = []
    @State private var going: [ArchivedChat] = []
    @State private var asking = false

    private var model: ArchiveModel { store.archive }
    private var supported: Bool { store.whoami["archived"].bool }

    var body: some View {
        @Bindable var model = store.archive
        let s = ArchiveLogic.shown(model.chats, project: model.project, query: query, days: days, now: model.now, supported: supported)
        let picked = s.chats.filter { model.picked.contains($0.id) }  // (never one a filter hides)
        VStack(spacing: 0) {
            Form {
                RetentionSection()
                if !model.readErr.isEmpty { ErrorLine(text: $model.readErr) }
            }
            .formStyle(.grouped).scrollDisabled(true).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                TextField("Search", text: $query, prompt: Text("Search titles and roles")).textFieldStyle(.roundedBorder).labelsHidden()
                Picker("Project", selection: $model.project) {
                    Text("All projects").tag("")
                    ForEach(store.projects.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }) { Text($0.name).tag($0.id) }
                }
                .labelsHidden().frame(width: 160)
                Picker("How old", selection: $days) {
                    Text("Any age").tag(0)
                    Text("Older than 7 days").tag(7)
                    Text("Older than 30 days").tag(30)
                    Text("Older than 90 days").tag(90)
                }
                .labelsHidden().frame(width: 170)
                .disabled(!query.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .padding(.horizontal, 20).padding(.bottom, 8)
            list(s)
            if !picked.isEmpty { bar(picked) }
        }
        // (without a height of its own the pane grew past the window, and pushed the whole of Settings up)
        .frame(minHeight: 0, idealHeight: 500, maxHeight: .infinity, alignment: .top)
        .background { ArchiveWatch(supported: supported) }
        .onDisappear { model.picked = []; model.project = "" }
        .alert(ArchiveLogic.confirmTitle(going), isPresented: $asking) {
            Button("Cancel", role: .cancel) {}.keyboardShortcut(.defaultAction)
            Button("Delete", role: .destructive) { delete(going) }
        } message: { Text(ArchiveLogic.confirmText(going)) }
    }

    // MARK: The list

    @ViewBuilder private func list(_ s: ArchiveLogic.Shown) -> some View {
        if !model.loaded {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if model.got && s.chats.isEmpty {
            nothing(s.inScope.count)
        } else {
            List {
                if !s.held.isEmpty {
                    Section(header: Text("Still holding work  \(s.held.count)")) { ForEach(s.held) { chatRow($0) } }
                }
                if !s.checking.isEmpty {
                    Section(header: Text("Being checked  \(s.checking.count)")) { ForEach(s.checking) { chatRow($0) } }
                }
                if !s.clear.isEmpty {
                    let all = s.clear.allSatisfy { model.picked.contains($0.id) }
                    Section {
                        ForEach(ArchiveLogic.folded(s.clear)) { r in
                            switch r {
                            case .chat(let c): chatRow(c)
                            case .runs(let a, let l):
                                runsRow(a, l)
                                if open.contains(a) { ForEach(l) { chatRow($0).padding(.leading, 28) } }
                            }
                        }
                    } header: {
                        HStack {
                            Text((supported ? "Nothing left to merge or save" : "Archived chats") + "  \(s.clear.count)")
                            Spacer()
                            Button(all ? "Clear Selection" : "Select All") { model.pick(s.clear.map(\.id), !all) }
                                .buttonStyle(.link).accessibilityIdentifier("archiveSelectAll")
                        }
                    }
                }
            }
            .listStyle(.inset)
        }
    }

    @ViewBuilder private func nothing(_ newer: Int) -> some View {
        let searching = !query.trimmingCharacters(in: .whitespaces).isEmpty
        ContentUnavailableView {
            Label(searching ? "Nothing matches" : newer > 0 ? "Nothing older than \(days) days" : "No archived chats", systemImage: "archivebox")
        } description: {
            Text(searching ? "No archived chat has these words in its title or role."
                 : newer > 0 ? (newer == 1 ? "1 archived chat is newer." : "\(newer) archived chats are newer.")
                 : "Agents are archived when their work is done. Archive one yourself from the sidebar.")
        } actions: {
            if !searching && newer > 0 { Button("Show Every Age") { days = 0 } }
        }
        .frame(maxHeight: .infinity)
    }

    private func chatRow(_ c: ArchivedChat) -> some View {
        let warning = ArchiveLogic.warning(c)
        return row([c.id], c.name, warning: warning, bad: c.holds.state != "checking", line: ArchiveLogic.about(c, project: store.project(c.projectID)?.name ?? ""),
                   age: ArchiveLogic.age(c.updated, now: model.now), chevron: nil, look: { read(c) }) {
            Button("Open to Read", systemImage: "bubble.left") { read(c) }
            if !c.fixed { Button("Restore", systemImage: "tray.and.arrow.up") { restore([c]) } }
            Divider()
            Button("Delete…", systemImage: "trash", role: .destructive) { ask([c]) }
        }
    }

    private func runsRow(_ id: String, _ l: [ArchivedChat]) -> some View {
        let name = store.automations.first { $0.id == id }?.name ?? l[0].name
        let project = store.project(l[0].projectID)?.name ?? ""
        return row(l.map(\.id), name, warning: "", bad: false, line: (project.isEmpty ? "" : project + " · ") + "\(l.count) runs of an automation",
                   age: ArchiveLogic.ageRange(l, now: model.now), chevron: open.contains(id),
                   look: { if open.contains(id) { open.remove(id) } else { open.insert(id) } }) {
            Button("Delete These Runs…", systemImage: "trash", role: .destructive) { ask(l) }
        }
    }

    private func row<M: View>(_ ids: [String], _ title: String, warning: String, bad: Bool, line: String, age: String, chevron: Bool?,
                              look: @escaping () -> Void, @ViewBuilder menu: @escaping () -> M) -> some View {
        HStack(spacing: 10) {
            Toggle(sources: ids.map(pick), isOn: \.self) { Text("Select \(title)") }.toggleStyle(.checkbox).labelsHidden()
            Button(action: look) {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 5) {
                            Text(title).fontWeight(.medium).lineLimit(1)
                            if let chevron {
                                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary).rotationEffect(.degrees(chevron ? 90 : 0))
                            }
                        }
                        (Text(warning).foregroundStyle(bad ? Color.sbRed : .secondary) + Text(warning.isEmpty || line.isEmpty ? "" : " · ") + Text(line))
                            .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
                            .help(warning.isEmpty ? line : "\(warning) · \(line)")
                    }
                    Spacer(minLength: 8)
                    Text(age).font(.caption).foregroundStyle(.secondary).monospacedDigit()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint(chevron == nil ? "Opens the chat" : chevron == true ? "Hides its runs" : "Shows its runs")
            Menu { menu() } label: { Image(systemName: "ellipsis.circle") }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .accessibilityLabel("More for \(title)").help("More")
        }
        .padding(.vertical, 3)
        .contextMenu { menu() }
    }

    private func pick(_ id: String) -> Binding<Bool> {
        Binding(get: { model.picked.contains(id) }, set: { model.pick([id], $0) })
    }

    // MARK: What goes, or comes back

    private func bar(_ picked: [ArchivedChat]) -> some View {
        let held = picked.filter(\.holds.mayHold).count
        return VStack(spacing: 0) {
            Divider()
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(ArchiveLogic.picked(picked)).fontWeight(.medium)
                    Text(held == 0 ? "Their transcripts and branches go for good. Merged work and pull requests stay."
                         : picked.count == 1 && picked[0].agents == 0 ? "It may hold work that's nowhere else." : "\(held) of them may hold work that's nowhere else.")
                        .font(.caption).foregroundStyle(held == 0 ? Color.secondary : .sbRed)
                }
                Spacer()
                Button("Restore") { restore(picked) }.disabled(picked.allSatisfy(\.fixed))
                Button("Delete \(ArchiveLogic.count(picked.count))…", role: .destructive) { ask(picked) }
            }
            .padding(.horizontal, 20).padding(.vertical, 12)
        }
    }

    private func ask(_ l: [ArchivedChat]) { going = l; asking = true }

    private func read(_ c: ArchivedChat) {
        guard store.threads[c.id] != nil else { store.toast("That chat is gone", error: true); return }
        store.openChat(c.id)
        // (the chat is in the main window)
        NSApp.windows.first { $0.identifier?.rawValue == "main" || $0.title == "Switchboard" }?.makeKeyAndOrderFront(nil)
    }

    private func restore(_ l: [ArchivedChat]) {
        model.pick(l.map(\.id), false)
        for c in l where !c.fixed { store.setArchived(c.id, false) }  // (the list is read again as each comes back)
    }

    private func delete(_ l: [ArchivedChat]) {
        guard let c = store.client else { return }
        let store = store
        Task {  // (it goes on when the page closes)
            await store.archive.delete(l, ask: { m, p, b in try await c.call(m, p, body: b) }, say: { store.toast($0, error: $1) })
        }
    }
}

/// Reads the list as the page opens, and again a moment after a chat was archived, brought back or
/// deleted. A view of its own: every chat's change makes it look, not the whole page.
private struct ArchiveWatch: View {
    @Environment(AppStore.self) private var store
    let supported: Bool
    var body: some View {
        let ids = Set(store.threads.values.filter(\.archived).map(\.id))
        Color.clear
            .task(id: "\(store.serverURL ?? "")|\(supported)|\(store.connected)") { read() }
            .task(id: ids) {
                try? await Task.sleep(for: .milliseconds(400))
                if !Task.isCancelled, store.archive.loaded { read() }
            }
    }

    private func read() {
        guard let c = store.client else { return }
        let store = store, supported = supported
        Task { await store.archive.read(supported: supported, own: Array(store.threads.values)) { m, p, b in try await c.call(m, p, body: b) } }
    }
}

/// "Delete archived chats after" (LIFE-005): the server's own clean-up; 0 is never.
struct RetentionSection: View {
    @Environment(AppStore.self) private var store
    @State private var days: Int? = nil
    @State private var choice = 0       // 0 never, 7, 14, 30, 90, -1 custom
    @State private var custom = ""
    @State private var err = ""

    static let presets = [0, 7, 14, 30, 90]

    var body: some View {
        Section {
            Picker(selection: $choice) {
                ForEach(Self.presets, id: \.self) { Text($0 == 0 ? "Never" : "\($0) days").tag($0) }
                Text("Custom…").tag(-1)
            } label: {
                Text("Delete archived chats after")
                Text("Never one with work that isn't merged or saved.")
            }
            .disabled(days == nil)
            .help("Its agents, transcript, branch, files and artifacts go too. Merged work, pull requests and project memory stay.")
            .onChange(of: choice) {
                if choice >= 0, choice != days { save(choice) }
                if choice == -1, custom.isEmpty { custom = days.map { $0 > 0 ? String($0) : "" } ?? "" }
            }
            if choice == -1 {
                LabeledContent("Days (1 to 365)") {
                    HStack {
                        TextField("days", text: $custom).labelsHidden().frame(width: 80).onSubmit(saveCustom)
                        Button("Set", action: saveCustom).disabled(!(1...365).contains(Int(custom) ?? 0) || Int(custom) == days)
                    }
                }
            }
            ErrorLine(text: $err)
        }
        .task(id: store.serverURL) { await load() }
    }

    private func show(_ d: Int) {
        days = d
        choice = Self.presets.contains(d) ? d : -1
        custom = choice == -1 ? String(d) : ""
    }

    private func load() async {
        guard let c = store.client else { return }
        do { show(try await c.get("/settings/retention")["days"].int) } catch { if !Task.isCancelled { err = error.localizedDescription } }
    }

    private func saveCustom() {
        guard let d = Int(custom), (1...365).contains(d) else { return }
        save(d)
    }

    private func save(_ d: Int) {
        guard let c = store.client else { return }
        Task {
            do {
                _ = try await c.call("PUT", "/settings/retention", body: ["days": .num(d)])
                err = ""
                show(d)
                store.toast(d == 0 ? "Archived chats stay until you delete them" : "Archived chats are deleted after \(d) day\(d == 1 ? "" : "s")")
            } catch {
                if (error as? ConfirmRefused)?.reason != ConfirmRefused.cancelled.reason { err = error.localizedDescription }
                if let d = days { show(d) }  // (back to what's saved)
            }
        }
    }
}
