import SwiftUI

/// Create or edit a project (PROJ-001…006), as a panel like Settings: its sections on the left,
/// the open one on the right. It's one form saved at once (Save, ⌘S): what's typed in one
/// section stays while another is open, and the sections with unsaved changes carry a dot.
/// Secrets, connected tools, Rebuild and Delete act at once, and say so.
struct ProjectEditor: View {
    let project: Project?

    @Environment(AppStore.self) var store
    @Environment(\.dismiss) var dismiss
    @Environment(\.openSettings) var openSettings

    @State var section: ProjectDraft.Section = .general
    @State var draft = ProjectDraft()
    @State var base = ProjectDraft()
    @State var loaded = false
    @State var deleting = false
    @State var err = ""
    @State var saving = false
    @State var details: JSON = .null  // GET /projects/{id}: secrets, repo_problems, mcp_reach
    @State var presets: [String: [String]] = [:]
    @State var serverAdvisor = ""
    @State var projectMcp: JSON = .null  // GET /projects/{id}/mcp
    @State var mcpBusy: String? = nil
    @State var logOpen = false
    @State var repoPicker = false
    @State var secretName = ""
    @State var secretValue = ""
    @State var secretScope = "chat"
    @FocusState var nameFocused: Bool

    var editing: Bool { project != nil }
    var projectID: String { project?.id ?? "" }
    /// The project as it is now (build status follows the `project` and `build` events).
    var live: Project? { project.flatMap { store.project($0.id) ?? $0 } }
    var changed: Set<ProjectDraft.Section> { editing ? draft.changedSections(from: base) : [] }
    var dirty: Bool { !changed.isEmpty }
    var canSave: Bool { !draft.name.trimmingCharacters(in: .whitespaces).isEmpty && !saving }

    var body: some View {
        HStack(spacing: 0) {
            sidebar
                .frame(width: 220)
                .background(.background.secondary)
            Divider()
            VStack(spacing: 0) {
                header
                Form { sectionContent }
                    .formStyle(.grouped)
                    .id(section)
                if !err.isEmpty {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.sbRed)
                        Text(err).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                        Button { err = "" } label: { Image(systemName: "xmark") }
                            .buttonStyle(.borderless)
                            .accessibilityLabel("Dismiss")
                            .help("Dismiss")
                    }
                    .padding(10)
                    .background(.sbRed.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
                    .padding(.horizontal, 16).padding(.bottom, 8)
                }
                Divider()
                footer
            }
        }
        .frame(width: 960, height: 700)
        .onAppear(perform: load)
        .onChange(of: store.models) { fillDefaultModel() }
        .onChange(of: live?.buildStatus) { _, s in if s == "failed" || s == "building" { logOpen = true } }
        .sheet(isPresented: $repoPicker) {
            ProjectRepoPicker(added: draft.repos.map { ProjectForm.normURL($0.url) }) { name, url, conn in
                addRepo(name: name, url: url, conn: conn)
            }
        }
    }

    // MARK: - Sections

    struct Item: Identifiable {
        let section: ProjectDraft.Section
        let name: String
        let symbol: String
        var id: String { section.rawValue }
    }

    var groups: [(String, [Item])] {
        var out: [(String, [Item])] = [
            ("Project", [
                Item(section: .general, name: "General", symbol: "folder"),
                Item(section: .image, name: "Image", symbol: "shippingbox"),
                Item(section: .environment, name: "Environment", symbol: "terminal"),
            ]),
            ("Agents", [
                Item(section: .models, name: "Models", symbol: "cpu"),
                Item(section: .permissions, name: "Permissions", symbol: "checkmark.shield"),
                Item(section: .network, name: "Network & tools", symbol: "globe"),
            ]),
            ("Running", [Item(section: .machines, name: "Machines", symbol: "desktopcomputer")]
                + (editing && ResourceStore.supported(store.machines) ? [Item(section: .resources, name: "Docker & devices", symbol: "shippingbox.and.arrow.backward")] : [])
                + (editing ? [Item(section: .automations, name: "Automations", symbol: "calendar.badge.clock")] : [])),
        ]
        if editing { out.append(("", [Item(section: .danger, name: "Danger zone", symbol: "trash")])) }
        return out
    }

    var blurb: String {
        switch section {
        case .general:
            return editing ? "Its name, and the repositories every chat works on."
                : "Everything a chat container needs. Each chat gets its own container from this project's image and its own branch in every repository."
        case .image: return "The container image every chat starts from, built by the bootstrap script."
        case .environment: return "What each chat's container starts with: a start hook, variables and secrets."
        case .models: return store.stagesSupported ? "The models its chats and agents use, and those that plan, advise on, test and review the work."
            : "The model its chats and agents use, what happens when its provider is busy, and the advisor."
        case .permissions: return "What agents may do without asking you first."
        case .network: return "What chat containers can reach, and the outside tools its agents may use."
        case .machines: return "Which machines run its chats."
        case .resources: return "What its agents may run beside their chats: Docker, Android devices and a browser."
        case .automations: return "Recurring work for this project, on a timetable."
        case .danger: return "What can't be undone."
        }
    }

    static func tileColor(_ s: ProjectDraft.Section) -> Color {
        switch s {
        case .general: return .sbBlue
        case .image: return .sbBrown
        case .environment: return .gray
        case .models: return .sbPurple
        case .permissions: return .sbGreen
        case .network: return .sbCyan
        case .machines: return .sbIndigo
        case .resources: return .sbTeal
        case .automations: return .sbOrange
        case .danger: return .sbRed
        }
    }

    var title: String { groups.flatMap(\.1).first { $0.section == section }?.name ?? "" }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Group {
                    if editing, let name = live?.name, !name.isEmpty {
                        Monogram(name: name, size: 32)
                    } else {
                        IconTile(symbol: "plus", color: .sbAccent, size: 32)
                    }
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text(draft.name.trimmingCharacters(in: .whitespaces).isEmpty ? (editing ? (live?.name ?? "") : "New project") : draft.name)
                        .font(.headline).lineLimit(1)
                    if editing || !draft.name.trimmingCharacters(in: .whitespaces).isEmpty {
                        Text(editing ? "Project settings" : "New project").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .padding(14)
            List(selection: Binding(get: { section }, set: { if let s = $0 { section = s } })) {
                ForEach(groups, id: \.0) { g in
                    Section(g.0) {
                        ForEach(g.1) { it in
                            HStack {
                                Label { Text(it.name) } icon: { IconTile(symbol: it.symbol, color: Self.tileColor(it.section), size: 20) }
                                    .foregroundStyle(it.section == .danger ? AnyShapeStyle(.sbRed) : AnyShapeStyle(.primary))
                                Spacer()
                                if changed.contains(it.section) {
                                    Circle().fill(.tint).frame(width: 7, height: 7)
                                        .accessibilityLabel("Unsaved changes")
                                }
                            }
                            .tag(it.section)
                        }
                    }
                }
            }
            .listStyle(.sidebar)
            .scrollContentBackground(.hidden)
        }
    }

    private var header: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.title2.weight(.semibold))
                Text(blurb).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
        }
        .padding(.horizontal, 24).padding(.top, 20).padding(.bottom, 2)
    }

    @ViewBuilder
    private var sectionContent: some View {
        switch section {
        case .general: generalSection
        case .image: imageSection
        case .environment: environmentSection
        case .models: modelsSection
        case .permissions: permissionsSection
        case .network: networkSection
        case .machines: machinesSection
        case .resources: ProjectResourcesSection(projectID: projectID, reload: { await reloadDetails() })
        case .automations: automationsSection
        case .danger: dangerSection
        }
    }

    private var footer: some View {
        HStack {
            if editing && dirty {
                HStack(spacing: 6) {
                    Circle().fill(.tint).frame(width: 8, height: 8)
                    Text("Unsaved changes")
                }
            } else {
                Text(editing ? "No unsaved changes" : "Only a name is needed; the rest can wait.")
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("Cancel") { dismiss() }
                .keyboardShortcut(.cancelAction)
            Button {
                save()
            } label: {
                if saving { ProgressView().controlSize(.small) } else { Text(editing ? "Save" : "Create project") }
            }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut("s", modifiers: .command)
            .disabled(!canSave)
            .help("⌘S")
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
    }

    // MARK: - Loading and saving

    func load() {
        guard !loaded else { return }
        loaded = true
        if let p = live {
            draft = ProjectDraft(p)
            logOpen = p.buildStatus == "failed" || p.buildStatus == "building"
        } else {
            draft = ProjectDraft()
            nameFocused = true
        }
        draft.staged = store.stagesSupported
        draft.agentEfforts = store.agentEffortSupported
        base = draft
        fillDefaultModel()
        Task {
            guard let c = store.client else { return }
            if let r = try? await c.get("/presets") {
                presets = r.object.mapValues { $0.strings }
            }
            if let r = try? await c.get("/settings/advisor") { serverAdvisor = r["model"].string }
            await reloadDetails()
        }
        Task { await store.loadModels(fresh: true) }
        Task { await store.loadAutomations() }
        Task { await store.loadMachines() }
        Task { await store.loadConnections() }
    }

    func reloadDetails() async {
        guard editing, let c = store.client else { return }
        if let r = try? await c.get("/projects/\(projectID)") { details = r }
        if let r = try? await c.get("/projects/\(projectID)/mcp") { projectMcp = r }
    }

    /// No default model set: the first model that can use tools, as the desktop shows it, and
    /// not counted as a change.
    func fillDefaultModel() {
        guard draft.defaultModel.isEmpty, let m = store.models.first(where: { $0.caps.tools != false }) else { return }
        let untouched = base.defaultModel == draft.defaultModel
        draft.defaultModel = m.id
        if untouched { base.defaultModel = m.id }
    }

    func save() {
        guard canSave else { return }
        let b: JSON
        do { b = try editing ? draft.patch(from: base) : draft.body() } catch {
            err = error.localizedDescription; section = .environment; return
        }
        guard store.client != nil else { err = "Not connected to the server."; return }
        if editing && b.object.isEmpty { dismiss(); return }  // nothing changed
        saving = true
        err = ""
        Task {
            defer { saving = false }
            do {
                if editing {
                    try await store.updateProject(projectID, b)
                } else {
                    _ = try await store.createProject(b)
                }
                dismiss()
            } catch {
                err = error.localizedDescription
            }
        }
    }

    func addRepo(name: String, url: String, conn: String) {
        let u = url.trimmingCharacters(in: .whitespaces)
        guard !u.isEmpty else { return }
        let nu = ProjectForm.normURL(u)
        if let dup = draft.repos.firstIndex(where: { ProjectForm.normURL($0.url) == nu }) {
            // a row of a connection is a toggle; the plain-URL form only adds
            if !conn.isEmpty { draft.repos.remove(at: dup) }
            return
        }
        let n = ProjectForm.uniqueName(name.isEmpty ? ProjectForm.repoName(u) : name, taken: draft.repos.map(\.name))
        draft.repos.append(Repo(name: n, url: u, branch: "", conn: conn))
    }
}
