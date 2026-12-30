import SwiftUI

/// Settings → Connections, in three parts: Git hosts (GitHub, GitLab), connected tools (remote
/// MCP servers) and repositories (what a project's repository address may name).
struct ConnectionsPane: View {
    @Environment(AppStore.self) private var store
    @State private var part = "git"

    var body: some View {
        VStack(spacing: 0) {
            Picker("", selection: $part) {
                Text("Git hosts").tag("git")
                Text("Connected tools").tag("tools")
                Text("Repositories").tag("repos")
            }
            .pickerStyle(.segmented).labelsHidden().frame(maxWidth: 420).padding(.top, 12)
            switch part {
            case "tools": McpServersSection()
            case "repos": RepoPolicySection()
            default: GitHostsSection()
            }
        }
        .task { await store.loadConnections(); await store.loadMcpServers() }
        .onAppear { if store.inbox.contains(where: { $0.kind == "mcp_auth" }) { part = "tools" } }
    }
}

// MARK: - Git hosts

private struct GitHostsSection: View {
    @Environment(AppStore.self) private var store
    @State private var repoCounts: [String: Int] = [:]
    @State private var err = ""
    @State private var renaming: GitConnection? = nil
    @State private var replacing: GitConnection? = nil
    @State private var addingGitHub = false
    @State private var addingGitLab = false

    var githubs: [GitConnection] { store.gitConnections.filter { $0.kind == "github" } }
    var gitlabs: [GitConnection] { store.gitConnections.filter { $0.kind == "gitlab" } }

    var body: some View {
        Form {
            Section {
                Text("Connect a Git host to pick repositories for your projects from a list. Switchboard clones them on the server and hands each chat its own copy.")
                    .font(.callout).foregroundStyle(.secondary)
                Text("Credentials stay on the server. Agents never see them: their containers get only the repository files, and Switchboard pushes their branches.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section {
                ForEach(githubs) { c in row(c) }
                Button("Add GitHub account", systemImage: "plus") { addingGitHub = true }
            } header: {
                HStack { Text("GitHub"); Spacer(); Text(status(githubs)).font(.caption).foregroundStyle(.secondary) }
            }
            Section {
                ForEach(gitlabs) { c in row(c) }
                Button("Connect GitLab", systemImage: "plus") { addingGitLab = true }
            } header: {
                HStack { Text("GitLab"); Spacer(); Text(gitlabs.isEmpty ? "Not connected" : "Connected · \(gitlabs.map(\.account).joined(separator: ", "))").font(.caption).foregroundStyle(.secondary) }
            }
            ErrorLine(text: $err)
        }
        .formStyle(.grouped)
        .task(id: store.gitConnections.map(\.id)) { await countRepos() }
        .sheet(item: $renaming) { c in RenameConnectionSheet(conn: c) }
        .sheet(item: $replacing) { c in ReplaceTokenSheet(conn: c) }
        .sheet(isPresented: $addingGitHub) { AddGitHubSheet() }
        .sheet(isPresented: $addingGitLab) { AddGitLabSheet() }
    }

    private func status(_ list: [GitConnection]) -> String {
        if list.isEmpty { return "Not connected" }
        let broken = list.filter { !$0.raw["ready"].bool || $0.raw["expiry"].string == "expired" }
        if broken.isEmpty { return "Connected · " + list.map { $0.name.isEmpty ? $0.account : $0.name }.joined(separator: ", ") }
        return "Needs attention · " + broken.map { $0.name.isEmpty ? $0.account : $0.name }.joined(separator: ", ")
    }

    private func expiryText(_ c: GitConnection) -> (String, Color)? {
        if !c.raw["ready"].bool && c.raw["auth"].string == "pat" { return ("Token not accepted", .sbRed) }
        switch c.raw["expiry"].string {
        case "expired": return ("Token expired", .sbRed)
        case "soon":
            let days = Int(((Double(c.expires ?? 0) - Date().timeIntervalSince1970) / 86400).rounded(.up))
            return (days <= 1 ? "Expires within a day" : "Expires in \(days) days", .sbYellow)
        default: return nil
        }
    }

    private func row(_ c: GitConnection) -> some View {
        let pat = c.kind == "github" && c.raw["auth"].string == "pat"
        let ready = c.raw["ready"].bool
        let repos = repoCounts[c.id]
        return HStack(spacing: 10) {
            Image(systemName: ready ? "checkmark.circle.fill" : "exclamationmark.circle.fill").foregroundStyle(ready ? .sbGreen : .sbYellow)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text(c.name.isEmpty ? c.account : c.name).fontWeight(.medium)
                    if !c.account.isEmpty && c.name != c.account { Text("@\(c.account)").foregroundStyle(.secondary) }
                }
                Text([c.kind == "gitlab" ? c.baseURL : (pat ? "Fine-grained token" : "GitHub App"),
                      !ready ? (c.raw["error"].string.isEmpty ? "Finish setup: choose repositories" : c.raw["error"].string)
                        : repos.map { $0 == 1 ? "1 repository" : "\($0) repositories" } ?? ""].filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.caption).foregroundStyle(ready ? Color.secondary : Color.sbYellow).lineLimit(2)
            }
            Spacer()
            if let (t, col) = expiryText(c) {
                Tag(text: t, color: col).help("Create a new fine-grained token on GitHub, then choose Replace token on this account. Its projects keep working.")
            }
            Menu {
                if c.kind == "github" {
                    Button("Rename…", systemImage: "pencil") { renaming = c }
                    if pat { Button("Replace token…", systemImage: "key") { replacing = c } }
                    if pat {
                        Button("Token settings on GitHub", systemImage: "arrow.up.forward.square") { store.openExternal("https://github.com/settings/personal-access-tokens") }
                    } else {
                        Button("Choose repositories on GitHub", systemImage: "arrow.up.forward.square") { store.openExternal(c.raw["detail"].string) }
                        Button("Set its icon on GitHub", systemImage: "app.badge") { openIconPage(c) }
                    }
                } else {
                    Button("Replace token…", systemImage: "key") { replacing = c }
                }
                Button("Check connection", systemImage: "arrow.clockwise") { Task { await count(c, report: true) } }
            } label: { Image(systemName: "ellipsis.circle") }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .accessibilityLabel("More for \(c.name)").help("More")
            ArmedButton(title: "Disconnect", armed: "Click again") { disconnect(c) }.controlSize(.small)
        }
    }

    private func openIconPage(_ c: GitConnection) {
        guard let base = store.serverURL, var u = URLComponents(string: base) else { return }
        u.path = "/connect/github/icon"
        u.queryItems = [URLQueryItem(name: "connection", value: c.id)]
        if let url = u.url { NSWorkspace.shared.open(url) }
    }

    private func countRepos() async {
        for c in store.gitConnections where c.raw["ready"].bool { await count(c, report: false) }
    }

    private func count(_ c: GitConnection, report: Bool) async {
        guard let cl = store.client else { return }
        do {
            let r = try await cl.get("/connections/\(c.id)/repos")
            repoCounts[c.id] = r.array.count
            if report { store.toast("\(c.name.isEmpty ? c.account : c.name) works: \(r.array.count == 1 ? "1 repository" : "\(r.array.count) repositories")") }
        } catch {
            repoCounts[c.id] = nil
            if report { err = error.localizedDescription }
        }
        await store.loadConnections()
    }

    private func disconnect(_ c: GitConnection) {
        guard let cl = store.client else { return }
        let appPage = c.kind == "github" && c.raw["auth"].string == "app" ? c.raw["settings"].string : ""
        Task {
            do {
                _ = try await cl.call("DELETE", "/connections/\(c.id)")
                err = ""
                if !appPage.isEmpty { store.openExternal(appPage) }  // the app itself is deleted on GitHub
            } catch { err = error.localizedDescription }
            await store.loadConnections()
        }
    }
}

private struct RenameConnectionSheet: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let conn: GitConnection
    @State private var name = ""
    @State private var err = ""
    var problem: String { Fmt.nameProblem(name, taken: store.gitConnections.filter { $0.id != conn.id }.map(\.name), what: "connection") }

    var body: some View {
        Form {
            Section("Rename \(conn.name)") {
                TextField("Name", text: $name, prompt: Text("Name, e.g. Work")).onSubmit(save)
                if !problem.isEmpty && !name.isEmpty { Text(problem).font(.caption).foregroundStyle(.sbYellow) }
            }
            ErrorLine(text: $err)
        }
        .formStyle(.grouped).frame(width: 400)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) { Button("Save", action: save).disabled(!problem.isEmpty) }
        }
        .onAppear { name = conn.name }
    }

    private func save() {
        guard problem.isEmpty, let c = store.client else { return }
        Task {
            do { _ = try await c.call("PATCH", "/connections/\(conn.id)", body: ["name": .string(Fmt.cleanName(name))]); await store.loadConnections(); dismiss() } catch { err = error.localizedDescription }
        }
    }
}

private struct ReplaceTokenSheet: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let conn: GitConnection
    @State private var token = ""
    @State private var err = ""
    @State private var busy = false

    var body: some View {
        Form {
            Section {
                SecureField("Token", text: $token)
            } header: { Text("Replace token") } footer: {
                Text("Paste a new token for @\(conn.account). The account keeps its name, and its projects keep working.").font(.caption).foregroundStyle(.secondary)
            }
            ErrorLine(text: $err)
        }
        .formStyle(.grouped).frame(width: 440)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) { Button("Replace", action: save).disabled(token.trimmingCharacters(in: .whitespaces).isEmpty || busy) }
        }
    }

    private func save() {
        guard let c = store.client else { return }
        busy = true
        Task {
            do { _ = try await c.call("PATCH", "/connections/\(conn.id)", body: ["token": .string(token.trimmingCharacters(in: .whitespaces))]); await store.loadConnections(); dismiss() } catch { err = error.localizedDescription }
            busy = false
        }
    }
}

private struct PermissionList: View {
    let rows: [(String, String)]
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(rows, id: \.0) { r in
                HStack(alignment: .firstTextBaseline) {
                    Image(systemName: "checkmark").foregroundStyle(.sbGreen).font(.caption)
                    Text(r.0).fontWeight(.medium)
                    Text(r.1).foregroundStyle(.secondary)
                }
                .font(.callout)
            }
        }
    }
}

struct AddGitHubSheet: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var step = 1
    @State private var name = ""
    @State private var auth = "app"
    @State private var token = ""
    @State private var err = ""
    @State private var busy = false
    var problem: String { Fmt.nameProblem(name, taken: store.gitConnections.map(\.name), what: "connection") }

    /// What the server's GitHub App manifest asks for, and what a token needs (GIT-001).
    static func permissions(_ auth: String) -> [(String, String)] {
        let workflows = "push changes to GitHub Actions workflows, which GitHub may run with the secrets the repository can use"
        return auth == "pat" ? [
            ("Contents · read & write", "clone and push the agents' branches"),
            ("Pull requests · read & write", "open pull requests for finished work"),
            ("Issues · read & write", "read and comment on issues"),
            ("Workflows · read & write", "optional: " + workflows),
            ("Commit statuses · read", "see results that CI reports as statuses"),
            ("Metadata · read", "list those repositories (GitHub adds it by itself)"),
        ] : [
            ("Contents · read & write", "clone the repositories you allow and push the agents' branches"),
            ("Pull requests · read & write", "open pull requests for finished work"),
            ("Issues · read & write", "read and comment on issues"),
            ("Workflows · read & write", workflows),
            ("Checks, Commit statuses · read", "show whether a pull request's checks pass"),
            ("Metadata · read", "list those repositories"),
        ]
    }

    var body: some View {
        Form {
            if step == 1 {
                Section {
                    TextField("Name", text: $name, prompt: Text("Name, e.g. Work"))
                    if !problem.isEmpty && !name.isEmpty { Text(problem).font(.caption).foregroundStyle(.sbYellow) }
                    Picker("How it signs in", selection: $auth) {
                        Text("GitHub App (recommended)").tag("app")
                        Text("Fine-grained token").tag("pat")
                    }
                    .pickerStyle(.radioGroup)
                    Text(auth == "pat" ? "Paste a token you create on GitHub. Quicker to set up; pull requests and pushes show as you. Tokens expire: Switchboard warns you a week before."
                         : "A private app on your account with short-lived tokens; pull requests and pushes show as the app.")
                        .font(.caption).foregroundStyle(.secondary)
                } header: { Text("Name this account") } footer: {
                    Text("The name tells your GitHub accounts apart when you pick repositories, e.g. “Work” or “Personal”.").font(.caption).foregroundStyle(.secondary)
                }
            } else if step == 2 {
                Section(auth == "pat" ? "Create a fine-grained token" : "Create your private Switchboard app") {
                    Text(auth == "pat" ? "On GitHub, create a fine-grained token, pick the repositories Switchboard may use, and give it these repository permissions:"
                         : "Your browser opens GitHub with a ready-made app. Confirm its name, then install it on your account or an organisation and pick the repositories. The app belongs to your account, is private, has no webhooks, and asks only for:")
                    PermissionList(rows: Self.permissions(auth))
                    if auth == "pat" {
                        Text("GitHub has no Checks permission for fine-grained tokens, so results from check runs (GitHub Actions, for one) show as unknown. A GitHub App can read them.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            } else {
                Section {
                    SecureField("Token", text: $token).onSubmit(connectToken)
                } header: { Text("Paste it here") } footer: {
                    Text("GitHub shows the token once. Switchboard checks it right away and shows which account it belongs to and when it expires.").font(.caption).foregroundStyle(.secondary)
                }
            }
            ErrorLine(text: $err)
        }
        .formStyle(.grouped)
        .frame(width: 560)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.disabled(busy) }
            if step > 1 { ToolbarItem(placement: .navigation) { Button("Back") { step -= 1 }.disabled(busy) } }
            ToolbarItem(placement: .confirmationAction) {
                switch step {
                case 1: Button("Continue") { step = 2 }.disabled(!problem.isEmpty)
                case 2:
                    if auth == "pat" {
                        HStack {
                            Button("Open GitHub token page") { store.openExternal("https://github.com/settings/personal-access-tokens/new") }
                            Button("I have a token") { step = 3 }
                        }
                    } else {
                        Button("Create app on GitHub", action: createApp).disabled(busy)
                    }
                default: Button("Connect", action: connectToken).disabled(token.trimmingCharacters(in: .whitespaces).isEmpty || busy)
                }
            }
        }
    }

    private func createApp() {
        guard let c = store.client else { return }
        busy = true
        Task {
            do {
                let r = try await c.call("POST", "/connections/github", body: ["name": .string(Fmt.cleanName(name))])
                if let u = URL(string: r["url"].string), u.scheme == "https" || u.host() == c.base.host() {
                    NSWorkspace.shared.open(u)
                }
                store.toast("Finish in your browser: create the app, then pick repositories.")
                await store.loadConnections()
                dismiss()
            } catch { err = error.localizedDescription }
            busy = false
        }
    }

    private func connectToken() {
        guard let c = store.client, !token.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        busy = true
        Task {
            do {
                let r = try await c.call("POST", "/connections/github/token", body: ["name": .string(Fmt.cleanName(name)), "token": .string(token.trimmingCharacters(in: .whitespaces))])
                store.toast("Connected @\(r["account"].string)")
                await store.loadConnections()
                dismiss()
            } catch { err = error.localizedDescription }
            busy = false
        }
    }
}

private struct AddGitLabSheet: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var selfHosted = false
    @State private var url = ""
    @State private var token = ""
    @State private var err = ""
    @State private var busy = false

    var base: String { selfHosted ? url.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: #"/+$"#, with: "", options: .regularExpression) : "https://gitlab.com" }

    var body: some View {
        Form {
            Section("Where is your GitLab?") {
                Picker("", selection: $selfHosted) {
                    Text("gitlab.com").tag(false)
                    Text("Self-hosted").tag(true)
                }
                .pickerStyle(.segmented).labelsHidden()
                if selfHosted { TextField("Address", text: $url, prompt: Text("https://gitlab.example.com")) }
            }
            Section("Create an access token") {
                Text("The button opens GitLab's token page with everything filled in. Check it and press Create:")
                PermissionList(rows: [("Name", "Switchboard"), ("Expiration", "up to a year; Switchboard tells you when it stops working"),
                                      ("api", "list your projects and open merge requests"), ("read_repository", "clone repositories"),
                                      ("write_repository", "push the agents' branches")])
                Button("Open GitLab token page", systemImage: "arrow.up.forward.square") {
                    store.openExternal(base + "/-/user_settings/personal_access_tokens?name=Switchboard&scopes=api,read_repository,write_repository")
                }
                .disabled(selfHosted && !base.hasPrefix("https://"))
            }
            Section {
                SecureField("Token", text: $token).onSubmit(connect)
            } header: { Text("Paste it here") } footer: {
                Text("GitLab shows the token once. Switchboard checks it right away and shows which account it belongs to.").font(.caption).foregroundStyle(.secondary)
            }
            ErrorLine(text: $err)
        }
        .formStyle(.grouped)
        .frame(width: 540)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) { Button("Connect", action: connect).disabled(token.trimmingCharacters(in: .whitespaces).isEmpty || busy) }
        }
    }

    private func connect() {
        guard let c = store.client else { return }
        busy = true
        Task {
            do {
                let r = try await c.call("POST", "/connections/gitlab", body: ["base_url": .string(base), "token": .string(token.trimmingCharacters(in: .whitespaces))])
                store.toast("Connected @\(r["account"].string)")
                await store.loadConnections()
                dismiss()
            } catch { err = error.localizedDescription }
            busy = false
        }
    }
}

// MARK: - Repositories (the repository policy)

private struct RepoPolicySection: View {
    @Environment(AppStore.self) private var store
    @State private var folders: [String] = []
    @State private var hosts: [String] = []
    @State private var newFolder = ""
    @State private var newHost = ""
    @State private var err = ""
    @State private var loaded = false

    var body: some View {
        Form {
            Section {
                Text("What a project's repository address may name. Private repositories come through a Git connection.").font(.callout).foregroundStyle(.secondary)
                Text("Other https:// and ssh:// addresses must be on public hosts, and are cloned without the server's SSH keys or saved passwords.").font(.caption).foregroundStyle(.secondary)
            }
            listSection("Local repository folders", hint: "Where local repositories may live.",
                        empty: "None: projects can't use repositories on the server's disk. Add the folder that holds your code, such as /home/you/code.",
                        items: folders, new: $newFolder, prompt: "/home/you/code") { save(["local_folders": .array($0.map { .string($0) })]) }
            listSection("Private git hosts", hint: "Your own git servers, reachable without a connection.",
                        empty: "None: only public hosts.", items: hosts, new: $newHost, prompt: "git.example.lan or *.corp.example") {
                save(["private_hosts": .array($0.map { .string($0) })])
            }
            ErrorLine(text: $err)
        }
        .formStyle(.grouped)
        .task { await load() }
    }

    private func listSection(_ title: String, hint: String, empty: String, items: [String], new: Binding<String>, prompt: String,
                             save: @escaping ([String]) -> Void) -> some View {
        Section {
            if items.isEmpty && loaded { Text(empty).font(.callout).foregroundStyle(.secondary) }
            ForEach(Array(items.enumerated()), id: \.offset) { i, s in
                HStack {
                    Text(s).font(.body.monospaced()).textSelection(.enabled)
                    Spacer()
                    Button { var l = items; l.remove(at: i); save(l) } label: { Image(systemName: "minus.circle") }
                        .buttonStyle(.borderless).accessibilityLabel("Remove \(s)").help("Remove")
                }
            }
            HStack {
                TextField("", text: new, prompt: Text(prompt)).labelsHidden()
                    .onSubmit { add(new, items, save) }
                Button("Add", systemImage: "plus") { add(new, items, save) }.disabled(new.wrappedValue.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        } header: { Text(title) } footer: { Text(hint).font(.caption).foregroundStyle(.secondary) }
    }

    private func add(_ new: Binding<String>, _ items: [String], _ save: ([String]) -> Void) {
        let v = new.wrappedValue.trimmingCharacters(in: .whitespaces)
        guard !v.isEmpty, !items.contains(v) else { return }
        save(items + [v])
        new.wrappedValue = ""
    }

    private func show(_ j: JSON) {
        folders = j["local_folders"].strings
        hosts = j["private_hosts"].strings
        loaded = true
    }

    private func load() async {
        guard let c = store.client else { return }
        do { show(try await c.get("/settings/repositories")) } catch { err = error.localizedDescription }
    }

    private func save(_ change: JSON) {
        guard let c = store.client else { return }
        Task {
            do { show(try await c.call("PUT", "/settings/repositories", body: change)); err = "" } catch { err = error.localizedDescription }
            await store.loadProjects()  // (their repositories may pass now, or not)
        }
    }
}
