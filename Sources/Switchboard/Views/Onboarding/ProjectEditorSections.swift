import SwiftUI

// The project editor's sections (desktop: ProjectDialog.qml), each a group of Form sections.

extension ProjectEditor {

    // MARK: - General

    @ViewBuilder
    var generalSection: some View {
        Section {
            TextField(text: $draft.name, prompt: Text("Project name")) {
                Text("Name")
                Text("How it shows in the sidebar.")
            }
            .focused($nameFocused)
            .onSubmit { if !editing { save() } }
        }
        Section {
            if draft.repos.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "folder.badge.plus").font(.largeTitle).foregroundStyle(.secondary)
                    Text("No repositories").font(.headline)
                    Text("Chats start with a fresh, empty repository. Add one from GitHub, GitLab or any git URL.")
                        .foregroundStyle(.secondary).multilineTextAlignment(.center)
                    Button { repoPicker = true } label: { Label("Add repository", systemImage: "plus") }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
            } else {
                ForEach(Array(draft.repos.indices), id: \.self) { i in
                    repoRow(i)
                }
            }
        } header: {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Repositories")
                    Text("Each chat gets its own copy under /work/<name>, on its own branch.")
                        .font(.caption).foregroundStyle(.secondary).textCase(nil)
                }
                Spacer()
                if !draft.repos.isEmpty {
                    Button { repoPicker = true } label: { Label("Add repository", systemImage: "plus") }
                        .controlSize(.small)
                }
            }
        } footer: {
            Text("Leave the list empty for a fresh repository. A repository comes from a connected GitHub or GitLab account, or any git URL the server's repository policy allows (Settings → Connections → Repositories). Removing one here takes effect when you save.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func repoRow(_ i: Int) -> some View {
        let repo = draft.repos[i]
        let conn = store.gitConnections.first { $0.id == repo.conn }
        let problem = editing ? details["repo_problems"][repo.name].string : ""
        // the server's shared copy of it (nothing to resync before it's saved, or on a server without Resync)
        let saved = editing && details["project"].exists && details["repo_mirrors"].exists && (live?.repos.contains { $0.name == repo.name } ?? false)
        let mirror = saved ? details["repo_mirrors"][repo.name] : .null
        let broken = ["missing", "damaged"].contains(mirror["state"].string)
        let answer = saved ? RepoResync.shared.answers["\(projectID)/\(repo.name)"] : nil
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: problem.isEmpty ? (conn != nil ? "folder" : "arrow.triangle.branch") : "exclamationmark.triangle.fill")
                    .foregroundStyle(problem.isEmpty ? (conn?.kind == "gitlab" ? Color.sbOrange : Color.secondary) : Color.sbYellow)
                    .frame(width: 22)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(repo.name).font(.body.weight(.medium))
                        OnbChip(text: conn.map { c in c.name.isEmpty ? (c.account.isEmpty ? c.kind : c.account) : c.name } ?? "Git URL")
                            .help(conn == nil ? "Repository by URL" : conn?.kind == "github" ? "From GitHub" : conn?.kind == "gitlab" ? "From GitLab" : "From a connection")
                        if broken {
                            Tag(text: mirror["state"].string == "missing" ? "Server copy missing" : "Server copy damaged", color: .sbYellow, symbol: "exclamationmark.triangle")
                                .help(RepoResync.capital(mirror["message"].string))
                        }
                    }
                    Text(repo.url).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        .textSelection(.enabled)
                }
                Spacer()
                TextField("Branch", text: Binding(get: { i < draft.repos.count ? draft.repos[i].branch : "" },
                                                  set: { if i < draft.repos.count { draft.repos[i].branch = $0 } }), prompt: Text("default branch"))
                    .labelsHidden()
                    .frame(width: 140)
                    .help("The branch chats start from (empty: the repository's default)")
                if saved {
                    Button { resync(repo.name) } label: { Image(systemName: "arrow.clockwise") }
                        .buttonStyle(.borderless).disabled(answer?.busy == true)
                        .accessibilityLabel("Resync").help("Check the server's copy and repair it")
                }
                Button {
                    if i < draft.repos.count { draft.repos.remove(at: i) }
                } label: { Image(systemName: "trash") }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Remove")
                    .help("Remove")
            }
            if !problem.isEmpty {
                Label(problem, systemImage: "exclamationmark.triangle")
                    .font(.callout).foregroundStyle(.sbYellow)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let answer {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    if answer.busy { ProgressView().controlSize(.mini) } else {
                        Image(systemName: answer.ok && answer.problems.isEmpty ? "checkmark.circle" : "exclamationmark.triangle")
                            .foregroundStyle(!answer.ok ? Color.sbRed : answer.problems.isEmpty ? .sbGreen : .sbYellow)
                    }
                    Text(answer.text).foregroundStyle(answer.busy || answer.ok ? Color.secondary : .sbRed).textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .font(.caption).padding(.leading, 32)
            }
        }
        .padding(.vertical, 2)
    }

    private func resync(_ name: String) {
        guard let c = store.client else { return }
        let pid = projectID
        Task {
            await RepoResync.shared.run(pid, name) { try await c.call("POST", $0, body: [:], timeout: 1500) }
            await reloadDetails()
        }
    }

    // MARK: - Image

    @ViewBuilder
    var imageSection: some View {
        if editing {
            let st = live?.buildStatus.isEmpty == false ? live!.buildStatus : "none"
            Section {
                HStack(spacing: 10) {
                    Group {
                        if st == "building" {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: st == "failed" ? "xmark.circle.fill" : "shippingbox.fill")
                                .foregroundStyle(st == "ready" ? Color.sbGreen : st == "failed" ? .sbRed : .secondary)
                        }
                    }
                    .frame(width: 22)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(st == "ready" ? "Image ready" : st == "building" ? Self.buildingWords(live?.raw ?? .null)
                             : st == "failed" ? "Last build failed" : "Not built yet")
                        if st == "ready", let img = live?.image, !img.isEmpty {
                            Text(img).font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                        }
                        if st == "ready", let built = Self.builtOn(live?.raw ?? .null) {
                            Text(built).font(.caption).foregroundStyle(.secondary)
                        } else if st == "none", live?.raw["build_reason"].string == "no_machine" {
                            Text("No machine is online. It's built as soon as one is.").font(.caption).foregroundStyle(.secondary)
                        } else if st == "failed" {
                            Text("The log says what went wrong.").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    if st == "ready" {
                        let hash = (live?.raw["image_hash"].string).flatMap { $0.isEmpty ? nil : $0 } ?? "base image"
                        OnbChip(text: hash)
                    }
                    Spacer()
                    if showLog {
                        Button { logOpen.toggle() } label: {
                            Label(logOpen ? "Hide log" : "Show log", systemImage: "apple.terminal")
                        }
                    }
                    Button { rebuild() } label: { Label("Rebuild", systemImage: "arrow.clockwise") }
                }
                if logOpen && showLog {
                    ScrollViewReader { proxy in
                        ScrollView {
                            Text(store.buildLog)
                                .font(.caption.monospaced())
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(8)
                            Color.clear.frame(height: 1).id("end")
                        }
                        .frame(height: 200)
                        .background(.background, in: RoundedRectangle(cornerRadius: 8))
                        .onAppear { proxy.scrollTo("end", anchor: .bottom) }
                        .onChange(of: store.buildLog) { proxy.scrollTo("end", anchor: .bottom) }
                    }
                }
            } header: {
                Text("Build")
            } footer: {
                Text("Every chat reuses the image until the script changes. Saving a new script starts a rebuild in the background; running chats keep their container. Rebuild builds it again now, with the saved script.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        Section {
            if editing && !(live?.repos.isEmpty ?? true) {
                HStack(spacing: 10) {
                    Image(systemName: "wand.and.sparkles").font(.title3).foregroundStyle(.tint)
                    Text("Let an agent write it: it reads the repositories (docs, CI, version pins, build files), writes a pinned, checked script and verifies what it can. You approve it from a card in the chat, and it's saved here.")
                        .font(.callout).fixedSize(horizontal: false, vertical: true)
                    Button { askAgent() } label: { Label("Ask the agent", systemImage: "sparkles") }
                }
            }
            OnbCodeEditor(text: $draft.bootstrap,
                          placeholder: "# install the tools this project needs, as root\napt-get update\napt-get install -y <packages>",
                          minHeight: 280)
        } header: {
            VStack(alignment: .leading, spacing: 2) {
                Text("Bootstrap script")
                Text("Runs once, as root, to build this project's image. The image is reused by every chat until this script changes.")
                    .font(.caption).foregroundStyle(.secondary).textCase(nil)
            }
        } footer: {
            Text("It runs with set -euo pipefail on top of Switchboard's base image. Build secrets (Environment → Secrets) reach it as BuildKit secret mounts. Leave it empty to use the base image as it is.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    /// Where the image was built and how long it took (PROJ-003): "Built on GMKtec M3 · 2 min";
    /// nil from a server that doesn't say.
    static func builtOn(_ p: JSON) -> String? {
        let m = p["build_machine"].string, name = p["build_machine_name"].string
        guard !m.isEmpty || !name.isEmpty else { return nil }
        let place = m == "local" ? "the server" : (name.isEmpty ? m : name)
        let secs = p["build_seconds"].int
        return secs > 0 ? "Built on \(place) · \(duration(secs))" : "Built on \(place)"
    }

    static func buildingWords(_ p: JSON) -> String {
        let m = p["build_machine"].string, name = p["build_machine_name"].string
        if m == "local" { return "Building on the server…" }
        return name.isEmpty ? "Building…" : "Building on \(name)…"
    }

    static func duration(_ s: Int) -> String {
        if s < 60 { return "\(s) s" }
        if s < 3600 { return "\((s + 30) / 60) min" }
        let h = s / 3600, m = (s % 3600 + 30) / 60
        return m == 0 ? "\(h) h" : "\(h) h \(m) min"
    }

    /// The build log follows the open project only (the store keeps one log).
    var showLog: Bool { projectID == store.currentProjectID && !store.buildLog.isEmpty }

    func rebuild() {
        guard let c = store.client else { return }
        logOpen = true
        Task {
            do {
                let r = try await c.call("POST", "/projects/\(projectID)/build", query: ["force": "1"])
                if r["status"].string == "ready" { store.toast("The image is up to date") }
                if r["status"].string == "none", r["reason"].string == "no_machine" {
                    logOpen = false
                    store.toast("No machine is online: the image is built as soon as one is")
                }
                await store.loadProjects()
            } catch {
                err = error.localizedDescription
            }
        }
    }

    /// The built-in bootstrap skill, started in the project's main chat (the composer gets "/bootstrap ").
    func askAgent() {
        let pid = projectID
        dismiss()
        if store.currentProjectID != pid { store.openProject(pid) }
        if let main = store.mainChat(of: pid) {
            store.openChat(main.id)
            store.chat?.draft = "/bootstrap "
        }
    }

    // MARK: - Environment

    @ViewBuilder
    var environmentSection: some View {
        Section {
            OnbCodeEditor(text: $draft.startHook,
                          placeholder: "# quick steps for each chat before the agent starts,\n# such as fetching dependencies",
                          minHeight: 110)
        } header: {
            VStack(alignment: .leading, spacing: 2) {
                Text("Start hook")
                Text("Quick steps for each chat before the agent starts, such as fetching dependencies. Optional.")
                    .font(.caption).foregroundStyle(.secondary).textCase(nil)
            }
        } footer: {
            Text("Runs in /work with start secrets as variables, and a home of its own: files for the agent go in $SB_HOME.")
                .font(.caption).foregroundStyle(.secondary)
        }
        Section {
            OnbCodeEditor(text: $draft.envText, placeholder: "NAME=value", minHeight: 90)
            if !draft.envProblem.isEmpty {
                Label("Not NAME=value: \(draft.envProblem)", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.sbYellow)
            }
        } header: {
            VStack(alignment: .leading, spacing: 2) {
                Text("Variables")
                Text("Set in every chat's container: one NAME=value a line. Lines starting with # are skipped.")
                    .font(.caption).foregroundStyle(.secondary).textCase(nil)
            }
        }
        secretsSection
        if editing {
            RegistryLoginsSection(projectID: projectID, details: details,
                                  reload: { await reloadDetails() }, failed: { err = $0 })
        }
    }

    static let scopeWords = [
        "chat": "Readable by the agent",
        "start": "Only the start hook; wiped before the agent runs",
        "build": "Only the bootstrap script",
    ]

    var secretNameValid: Bool {
        secretName.range(of: #"^[A-Za-z_][A-Za-z0-9_]*$"#, options: .regularExpression) != nil
    }

    @ViewBuilder
    var secretsSection: some View {
        Section {
            if !editing {
                VStack(alignment: .leading, spacing: 4) {
                    Label("Available once it's created", systemImage: "key")
                    Text("Secrets are saved one at a time, straight to the project, so they come after it exists.")
                        .font(.callout).foregroundStyle(.secondary)
                }
            } else {
                let secrets = details["secrets"].array
                if secrets.isEmpty {
                    Text("No secrets yet. Add tokens and keys here instead of in the variables.")
                        .foregroundStyle(.secondary)
                }
                ForEach(secrets, id: \.self) { s in
                    HStack(spacing: 10) {
                        IconTile(symbol: "key.fill", color: .sbYellow, size: 24)
                        VStack(alignment: .leading, spacing: 1) {
                            HStack(spacing: 6) {
                                Text(s["name"].string).font(.body.monospaced())
                                OnbChip(text: s["scope"].string, tint: .sbAccent)
                            }
                            Text(Self.scopeWords[s["scope"].string] ?? "").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(verbatim: "•••••••").foregroundStyle(.secondary)
                        Button { deleteSecret(s["name"].string) } label: { Image(systemName: "trash") }
                            .buttonStyle(.borderless)
                            .accessibilityLabel("Delete secret")
                            .help("Delete secret")
                    }
                }
                HStack(spacing: 8) {
                    TextField("Name", text: $secretName, prompt: Text(verbatim: "NAME"))
                        .labelsHidden().font(.body.monospaced()).frame(width: 150)
                    SecureField("Value", text: $secretValue, prompt: Text("value")).labelsHidden()
                    Picker("Scope", selection: $secretScope) {
                        Text("Chat").tag("chat")
                        Text("Start").tag("start")
                        Text("Build").tag("build")
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .fixedSize()
                    .help(Self.scopeWords[secretScope] ?? "")
                    Button { addSecret() } label: { Label("Add", systemImage: "plus") }
                        .disabled(!secretNameValid || secretValue.isEmpty)
                }
            }
        } header: {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Secrets")
                    Text("Write-only, and masked in every transcript.").font(.caption).foregroundStyle(.secondary).textCase(nil)
                }
                Spacer()
                if editing { OnbChip(text: "Applies at once", symbol: "bolt.fill") }
            }
        } footer: {
            Text("Values are write-only and masked in every transcript. Chat: readable by the agent. Start: only the start hook, wiped before the agent runs. Build: only the bootstrap.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .onDisappear { secretValue = "" }  // (a typed secret doesn't stay behind)
    }

    func addSecret() {
        guard let c = store.client else { return }
        let name = secretName, value = secretValue, scope = secretScope
        Task {
            do {
                try await c.call("PUT", "/projects/\(projectID)/secrets/\(name)", body: ["value": .string(value), "scope": .string(scope)])
                secretName = ""; secretValue = ""; err = ""
                await reloadDetails()
            } catch {
                err = error.localizedDescription
            }
        }
    }

    func deleteSecret(_ name: String) {
        guard let c = store.client else { return }
        Task {
            do {
                try await c.call("DELETE", "/projects/\(projectID)/secrets/\(name)")
                await reloadDetails()
            } catch {
                err = error.localizedDescription
            }
        }
    }

    // MARK: - Models

    var agentModels: [LLMModel] {
        store.models.filter { $0.caps.tools != false && $0.name.range(of: "embed", options: .caseInsensitive) == nil }
    }

    static let stageRows: [(key: String, name: String, text: String)] = [
        ("planner", "Planner", "Plans a feature or fix once the agent has researched it, before it implements."),
        ("advisor", "Advisor", "Gives a second opinion when an agent is stuck or unsure."),
        ("tester", "Tester", "Builds, runs and exercises the finished work, and passes or fails it."),
        ("reviewer", "Reviewer", "Code-reviews the work once the tester passes."),
    ]

    private func model(_ id: String) -> LLMModel? { store.models.first { $0.id == id } }

    private func modelRow(_ title: String, _ text: String, models: [LLMModel], choices: [ModelList.Choice] = [], value: String,
                          effort: String = "", phrase: String = "%@", efforts: Bool = true,
                          onEffort: @escaping (String) -> Void = { _ in }, onPicked: @escaping (String) -> Void) -> some View {
        LabeledContent {
            HStack {
                if efforts { EffortField(model: model(value), value: effort, label: title + " effort", onPicked: onEffort) }
                ModelField(models: models, choices: choices, value: value, phrase: phrase, label: title, onPicked: onPicked)
            }
        } label: {
            Text(title)
            Text(text)
        }
    }

    @ViewBuilder
    var modelsSection: some View {
        Section {
            modelRow("Default model", "New chats use it, at this effort, unless you pick another.", models: store.models,
                     value: draft.defaultModel, effort: draft.effort, onEffort: { draft.effort = $0 }) { id in
                draft.effort = ModelNames.keptEffort(draft.effort, for: model(id))
                draft.defaultModel = id
            }
            .help("A chat can pick its own from its model chip. The effort applies where a model has that level. More effort is slower and costs more.")
            modelRow("Agent model", "Agents run on it, unless you name a model in your message.", models: agentModels,
                     choices: [.init(id: "", name: "Same as the chat that starts them")], value: draft.agentModel,
                     effort: draft.agentEffort, efforts: draft.agentEfforts, onEffort: { draft.agentEffort = $0 }) { id in
                draft.agentEffort = ModelNames.keptEffort(draft.agentEffort, for: model(id))
                draft.agentModel = id
            }
            .help("A model you name in a message (in words or with @) wins. Same as the chat: agents run on the model of the chat that starts them.")
            modelRow("When rate-limited", "When its provider keeps limiting requests.", models: store.models,
                     choices: [.init(id: "", name: "Wait and retry")], value: draft.fallbackModel, phrase: "Switch to %@", efforts: false) {
                draft.fallbackModel = $0
            }
            .help("A wait of a minute or more, or rate limits in three separate 20-second spells within two minutes. The chat then switches to this model and carries on, or waits and retries.")
            if !draft.staged {
                modelRow("Advisor", "A model its agents and plain chats consult for a second opinion.", models: store.models,
                         choices: [.init(id: "", name: "Server default", note: serverAdvisor.isEmpty ? "none set" : store.modelLabel(serverAdvisor)),
                                   .init(id: "off", name: "Off for this project")], value: draft.advisor, efforts: false) { draft.advisor = $0 }
                    .help("They ask it about their plan or when stuck. The coordinator only delegates and has none. Each consultation shows in the chat and counts in Usage.")
            }
        }
        if draft.staged {
            Section {
                ForEach(Self.stageRows, id: \.key) { s in
                    let chosen = draft.stages[s.key] ?? ProjectDraft.Stage()
                    modelRow(s.name, s.text, models: s.key == "advisor" ? store.models : agentModels, choices: [.init(id: "", name: "None")],
                             value: chosen.model, effort: chosen.effort, onEffort: { draft.stages[s.key] = .init(model: chosen.model, effort: $0) }) { id in
                        draft.stages[s.key] = .init(model: id, effort: ModelNames.keptEffort(chosen.effort, for: model(id)))
                    }
                }
            } header: {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Stage agents")
                    Text("Models that plan, advise on, test and review its agents' work. Each is off until you pick one, and adds its own time and cost.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            } footer: {
                Text("Default effort is the default model's, set above, when the stage's model has that level, else its model's own.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    // MARK: - Permissions

    @ViewBuilder
    var permissionsSection: some View {
        Section {
            HStack(alignment: .top, spacing: 12) {
                OnbChoiceCard(symbol: "bolt.fill", title: "Run freely",
                              text: "Agents run commands and edit files without asking: each chat's container is its sandbox, and pushes still need your permission.",
                              on: draft.permission == "auto") { draft.permission = "auto" }
                OnbChoiceCard(symbol: "checkmark.shield", title: "Ask me first",
                              text: "Every command and file edit waits for your approval in the chat (and the inbox). Unanswered requests are denied after 30 minutes.",
                              on: draft.permission == "ask") { draft.permission = "ask" }
            }
            .fixedSize(horizontal: false, vertical: true)
        } header: {
            VStack(alignment: .leading, spacing: 2) {
                Text("Commands and edits")
                Text("Running chats switch after their current turn.").font(.caption).foregroundStyle(.secondary).textCase(nil)
            }
        }
    }

    // MARK: - Network & tools

    @ViewBuilder
    var networkSection: some View {
        Section {
            HStack(alignment: .top, spacing: 12) {
                OnbChoiceCard(symbol: "globe", title: "Full internet", text: "Any public host.",
                              on: draft.network == "open") { draft.network = "open" }
                OnbChoiceCard(symbol: "line.3.horizontal.decrease.circle", title: "Allowlist",
                              text: "Only these hosts (and the presets you pick). Wildcards like *.example.com work.",
                              on: draft.network == "restricted") { draft.network = "restricted" }
                OnbChoiceCard(symbol: "wifi.slash", title: "No network",
                              text: "No access at all. The model still works; it uses a separate channel.",
                              on: draft.network == "none") { draft.network = "none" }
            }
            .fixedSize(horizontal: false, vertical: true)
            let reach = details["mcp_reach"].array
            if editing && draft.network != "none" && !reach.isEmpty {
                Label("Also reachable through Switchboard: \(reach.map { "\($0["host"].string) (\($0["name"].string))" }.joined(separator: ", "))",
                      systemImage: "powerplug")
                    .font(.callout).foregroundStyle(.secondary)
            }
        } header: {
            VStack(alignment: .leading, spacing: 2) {
                Text("Network")
                Text("What chat containers can reach. Your LAN and mesh (the server's network) are always blocked, whichever you pick.")
                    .font(.caption).foregroundStyle(.secondary).textCase(nil)
            }
        }
        if draft.network == "restricted" {
            Section {
                let names = presets.keys.sorted()
                if names.isEmpty {
                    Text("The server's presets couldn't be loaded.").foregroundStyle(.secondary)
                } else {
                    OnbFlowLayout(spacing: 6) {
                        ForEach(names, id: \.self) { n in
                            let on = draft.allowPresets.contains(n)
                            Button {
                                if on { draft.allowPresets.removeAll { $0 == n } } else { draft.allowPresets.append(n) }
                            } label: {
                                OnbChip(text: String(n.dropFirst()), symbol: on ? "checkmark" : "plus",
                                        tint: on ? .sbAccent : .secondary, filled: on)
                            }
                            .buttonStyle(.plain)
                            .help((presets[n] ?? []).joined(separator: ", "))
                            .accessibilityAddTraits(on ? .isSelected : [])
                        }
                    }
                }
                TextField(text: $draft.allowHosts, prompt: Text(verbatim: "api.example.com, *.internal-mirror.io")) {
                    Text("Other hosts")
                }
            } header: {
                let n = draft.allowPresets.count
                HStack {
                    Text("Presets")
                    Spacer()
                    Text(n == 0 ? "None picked" : n == 1 ? "1 picked" : "\(n) picked").textCase(nil)
                }
            } footer: {
                Text("Common registries and hosts, kept up to date by the server. Hover one for the hosts it allows.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        connectedToolsSection
    }

    @ViewBuilder
    var connectedToolsSection: some View {
        Section {
            if !editing {
                VStack(alignment: .leading, spacing: 4) {
                    Label("Available once it's created", systemImage: "powerplug")
                    Text("Once the project exists, choose here which connected tools its agents may use, and add its own.")
                        .font(.callout).foregroundStyle(.secondary)
                }
            } else if draft.network == "none" || projectMcp["network"].string == "none" {
                Text("Turned off: this project has no network access.").foregroundStyle(.secondary)
            } else {
                let servers = projectMcp["servers"].array
                if servers.isEmpty {
                    Text("No connected tools are on for this project: nothing is added to its agents' instructions.")
                        .foregroundStyle(.secondary)
                }
                ForEach(servers, id: \.self) { s in
                    let on = s["enabled"].bool
                    HStack(spacing: 10) {
                        IconTile(symbol: "powerplug.fill", color: on ? .sbGreen : .gray, size: 24)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(s["name"].string)
                            Text(mcpSubtitle(s)).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if mcpBusy == s["id"].string { ProgressView().controlSize(.small) }
                        Toggle("", isOn: Binding(get: { on }, set: { setMcp(s["id"].string, $0) }))
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .help(on ? "This project's agents may use it" : "Let this project's agents use it")
                            .accessibilityLabel(s["name"].string)
                    }
                }
            }
        } header: {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Connected tools")
                    Text("Outside services its agents may use, with your sign-in.").font(.caption).foregroundStyle(.secondary).textCase(nil)
                }
                Spacer()
                Button { store.settingsPane = "connections"; openSettings() } label: {
                    Label("Open Settings", systemImage: "arrow.right")
                }
                .controlSize(.small)
            }
        } footer: {
            Text("Servers for every project are added in Settings → Connections. Switchboard calls them itself, so the network policy above doesn't apply to them. Switches apply at once.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    func mcpSubtitle(_ s: JSON) -> String {
        if s["enabled"].bool { return "\(s["allowed"].int) allowed · \(s["asked"].int) ask · \(s["off"].int) off" }
        if s["choice"].string == "off" { return "Switched off here, even if on everywhere" }
        if !s["project_id"].string.isEmpty || s["global_on"].bool { return "Switched off for this project" }
        return "Off everywhere"
    }

    func setMcp(_ id: String, _ on: Bool) {
        guard let c = store.client else { return }
        mcpBusy = id
        Task {
            defer { mcpBusy = nil }
            do {
                try await c.call("PUT", "/projects/\(projectID)/mcp/\(id)", body: ["enabled": .bool(on)])
            } catch {
                err = error.localizedDescription
            }
            await reloadDetails()
        }
    }

    // MARK: - Machines

    @ViewBuilder
    var machinesSection: some View {
        let want = ProjectForm.labels(draft.labelsText)
        let fits = store.machines.filter { m in want.allSatisfy { m.labels.contains($0) } }
        Section {
            TextField(text: $draft.labelsText, prompt: Text("Any machine")) {
                Text("Runs on")
                Text("Only machines with all of these labels run its chats. Empty: any machine.")
            }
        }
        Section {
            if fits.isEmpty {
                Label("No machine has these labels yet: chats won't start until one does (Settings → Machines).",
                      systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.sbYellow)
            }
            ForEach(store.machines) { m in
                let ok = want.allSatisfy { m.labels.contains($0) }
                HStack(spacing: 10) {
                    Image(systemName: m.id == "local" ? "server.rack" : "desktopcomputer")
                        .foregroundStyle(ok ? Color.sbAccent : Color.secondary)
                        .frame(width: 22)
                        .overlay(alignment: .bottomTrailing) {
                            Circle().fill(m.online ? Color.sbGreen : .sbRed).frame(width: 6, height: 6)
                                .accessibilityLabel(m.online ? "online" : "offline")
                        }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(m.name)
                        let sub = machineSubtitle(m)
                        if !sub.isEmpty { Text(sub).font(.caption).foregroundStyle(.secondary) }
                    }
                    ForEach(m.labels, id: \.self) { l in
                        OnbChip(text: l, tint: want.contains(l) ? .sbAccent : .secondary, filled: want.contains(l))
                    }
                    Spacer()
                    OnbChip(text: ok ? "Runs its chats" : "Lacks a label", symbol: ok ? "checkmark" : "minus",
                            tint: ok ? .sbGreen : .secondary)
                }
            }
        } header: {
            VStack(alignment: .leading, spacing: 2) {
                Text("Machines")
                if !fits.isEmpty {
                    Text("Chats go to the least busy of: \(fits.map(\.name).joined(separator: ", ")).")
                        .font(.caption).foregroundStyle(.secondary).textCase(nil)
                }
            }
        } footer: {
            Text("Labels are set on each machine in Settings → Machines. Among the machines that fit, a new chat goes to the least busy one, and stays there.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    func machineSubtitle(_ m: Machine) -> String {
        var parts: [String] = []
        if m.id == "local" { parts.append("the server itself") } else if !m.info["hostname"].string.isEmpty { parts.append(m.info["hostname"].string) }
        let cpus = m.info["cpus"].int
        if cpus > 0 { parts.append(cpus == 1 ? "1 CPU" : "\(cpus) CPUs") }
        let mem = m.info["memory_mb"].int
        if mem > 0 { parts.append("\(Int((Double(mem) / 1024).rounded())) GB") }
        return parts.joined(separator: " · ")
    }

    // MARK: - Automations

    @ViewBuilder
    var automationsSection: some View {
        let mine = store.automations.filter { $0.projectID == projectID }
        let on = mine.filter(\.enabled)
        let nextAt: Int64 = on.compactMap { $0.raw["next"].array.first?.int64 }.filter { $0 > 0 }.min() ?? 0
        let now = Timetable.nowMs()
        Section {
            if mine.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "calendar.badge.clock").font(.largeTitle).foregroundStyle(.secondary)
                    Text("No automations yet").font(.headline)
                    Text("Have an agent run on a timetable: nightly dependency updates, a weekly report, a check each morning.")
                        .foregroundStyle(.secondary).multilineTextAlignment(.center)
                    Button { openAutomations(nil) } label: { Label("Open Automations", systemImage: "calendar.badge.clock") }
                }
                .frame(maxWidth: .infinity).padding(.vertical, 12)
            }
            ForEach(mine) { a in
                HStack(spacing: 10) {
                    IconTile(symbol: "calendar.badge.clock", color: a.enabled ? .sbOrange : .gray, size: 24)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(a.name)
                            if !a.enabled { OnbChip(text: "paused") }
                        }
                        Text(a.raw["once_at"].int64 > 0 || !a.raw["cron"].string.isEmpty
                             ? Timetable.describe(a.raw["cron"].string, onceAt: a.raw["once_at"].int64, tz: a.raw["tz"].string)
                             : a.raw["describe"].string)
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if a.enabled, let n = a.raw["next"].array.first?.int64 {
                        Text(Timetable.nextText(n, now: now)).font(.caption).foregroundStyle(.secondary)
                    }
                    Button { openAutomations(a.id) } label: { Image(systemName: "chevron.right") }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Open in Automations")
                        .help("Open in Automations")
                }
            }
        } header: {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("This project's automations")
                    Text(mine.isEmpty ? "None yet: recurring work on a timetable"
                         : (on.count == 1 ? "1 active" : "\(on.count) active") + (nextAt > 0 ? "  ·  " + Timetable.nextText(nextAt, now: now) : ""))
                        .font(.caption).foregroundStyle(.secondary).textCase(nil)
                }
                Spacer()
                if !mine.isEmpty {
                    Button { openAutomations(nil) } label: { Label("Open Automations", systemImage: "chevron.right") }
                        .controlSize(.small)
                }
            }
        } footer: {
            Text("An automation starts an agent with your instructions on a timetable, under the main chat or as a chat of its own. They're made and changed in Automations (⇧⌘T).")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    func openAutomations(_ id: String?) {
        OnbAutomationsFocus.shared.selectID = id
        OnbAutomationsFocus.shared.projectFilter = projectID
        dismiss()
        Task {
            try? await Task.sleep(for: .milliseconds(350))  // (one sheet at a time)
            store.showAutomations = true
        }
    }

    // MARK: - Danger zone

    @ViewBuilder
    var dangerSection: some View {
        Section {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Delete project").font(.headline)
                    Text("Its chats, repositories, memory, secrets and image go too, here and on every machine. This can't be undone.")
                        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                Button("Delete Project…", systemImage: "trash", role: .destructive) { deleting = true }
                    .buttonStyle(.bordered)
                    .alert("Delete “\(store.project(projectID)?.name ?? "this project")”?", isPresented: $deleting) {
                        // (Return and Esc are Cancel)
                        Button("Delete Project", role: .destructive) {
                            guard store.client != nil else { return }
                            store.deleteProject(projectID)
                            dismiss()
                        }
                        Button("Cancel", role: .cancel) {}.keyboardShortcut(.defaultAction)
                    } message: {
                        Text("Its chats, repositories, memory, secrets and image go too, here and on every machine. This can't be undone.")
                    }
            }
            .padding(.vertical, 4)
        }
        .listRowBackground(Color.sbRed.opacity(0.06))
    }
}
