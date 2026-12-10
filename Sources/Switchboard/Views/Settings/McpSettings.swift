import SwiftUI

/// Settings → Connections → Connected tools: remote MCP servers for every project (global), and
/// a list of the projects' own (managed in each project's settings).
struct McpServersSection: View {
    @Environment(AppStore.self) private var store
    @Environment(\.openWindow) private var openWindow
    @State private var err = ""
    @State private var adding = false
    @State private var signingIn: McpServer? = nil
    @State private var editing: McpServer? = nil
    @State private var rekey: McpServer? = nil

    var globals: [McpServer] { store.mcpServers.filter { $0.projectID.isEmpty } }
    var owned: [McpServer] { store.mcpServers.filter { !$0.projectID.isEmpty } }

    var body: some View {
        Form {
            Section {
                if globals.isEmpty {
                    ContentUnavailableView {
                        Label(owned.isEmpty ? "No tools connected yet" : "No tools for every project yet", systemImage: "powerplug")
                    } description: {
                        Text("Add Google, Jira, Linear, GitHub or any MCP server on the public internet, for every project or only those that switch it on. A tool only one project uses is added in that project's settings.")
                    } actions: {
                        Button("Add a tool server") { adding = true }
                    }
                }
                ForEach(globals) { s in row(s) }
                if !globals.isEmpty {
                    let on = globals.filter(\.globalOn)
                    Text(on.isEmpty ? "None is on everywhere: only projects that switch one on carry its tools in their agents' instructions."
                         : "On everywhere: \(on.map(\.name).joined(separator: ", ")). Every project's agents carry up to 40 tool names from them in their instructions; switch off what most projects don't need, and switch it on in those that do.")
                        .font(.caption).foregroundStyle(.secondary)
                    Button("Add a tool server", systemImage: "plus") { adding = true }
                }
            } header: { Text("Connected tools") } footer: {
                Text("Outside services agents can use, such as Jira. Sign-ins stay on the Switchboard machine; agents never see them. Anyone who can reach this server can use them. A server on everywhere reaches every project; one that's off reaches only the projects that switch it on. Each project picks which of its tools its agents may use, and can add servers of its own in its settings.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if !owned.isEmpty {
                Section {
                    ForEach(Dictionary(grouping: owned, by: \.projectID).sorted(by: { $0.key < $1.key }), id: \.key) { pid, list in
                        HStack {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(store.project(pid)?.name ?? pid).fontWeight(.medium)
                                Text(list.map { "\($0.name) (\($0.status == "connected" ? "\($0.raw["tool_count"].int) tools" : $0.status))" }.joined(separator: ", "))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if let p = store.project(pid) {
                                Button("Open its settings") { openWindow(id: "main"); store.projectSettingsFor = p }
                            }
                        }
                    }
                } header: { Text("Projects' own tools") } footer: {
                    Text("Added in a project's settings: only that project's agents can use them. Sign in, choose tools and remove them there.").font(.caption).foregroundStyle(.secondary)
                }
            }
            ErrorLine(text: $err)
        }
        .formStyle(.grouped)
        .sheet(isPresented: $adding) { McpConnectSheet(signIn: nil) }
        .sheet(item: $signingIn) { s in McpConnectSheet(signIn: s) }
        .sheet(item: $editing) { s in McpEditSheet(server: s) }
        .sheet(item: $rekey) { s in McpKeySheet(server: s) }
    }

    private func detail(_ s: McpServer) -> String {
        var parts = [s.raw["auth"].string == "oauth" ? (s.status == "connected" ? "Signed in" : "Browser sign-in")
                     : s.raw["auth"].string == "header" ? "With a key" : "No sign-in"]
        if !s.raw["account"].string.isEmpty { parts.append(s.raw["account"].string) }
        if s.status == "connected" { parts.append("\(s.raw["tool_count"].int) tools") }
        let n = s.raw["projects"].array.count, off = s.raw["off_in"].array.count
        parts.append(n > 0 ? "used by \(n) project\(n == 1 ? "" : "s")" : "not used by a project yet")
        if s.globalOn && off > 0 { parts.append("switched off in \(off) project\(off == 1 ? "" : "s")") }
        return parts.joined(separator: " · ")
    }

    private func row(_ s: McpServer) -> some View {
        let auth = s.raw["auth"].string
        let color: Color = s.status == "connected" ? .sbGreen : s.status == "error" ? .sbRed : .sbYellow
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 10) {
                Image(systemName: "circle.fill").font(.caption2).foregroundStyle(color)
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 6) {
                        Text(s.name).fontWeight(.medium)
                        Text(s.slug).font(.caption.monospaced()).foregroundStyle(.secondary)
                    }
                    Text(s.raw["host"].string.isEmpty ? s.url : s.raw["host"].string).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1)
                    Text(detail(s)).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Toggle("Everywhere", isOn: Binding(get: { s.globalOn }, set: { setEverywhere(s, $0) }))
                    .toggleStyle(.switch).controlSize(.small)
                    .help(s.globalOn ? "On for every project; a project can switch it off for itself" : "Only the projects that switch it on get it. Switch on for every project")
                if auth == "oauth" && s.status != "connected" {
                    Button(s.status == "needs_auth" ? "Sign in again" : "Sign in") { signingIn = s }.controlSize(.small)
                }
                if auth == "header" && s.status == "needs_auth" {
                    Button("Replace key") { rekey = s }.controlSize(.small)
                }
                Button { refresh(s) } label: { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(.borderless)
                    .accessibilityLabel(s.status == "error" ? "Retry" : "Read its tools again")
                    .help(s.status == "error" ? "Retry" : "Read its tools again")
                Menu {
                    Button("Edit…", systemImage: "pencil") { editing = s }
                    if auth == "header" { Button("Replace key…", systemImage: "key") { rekey = s } }
                    if auth == "oauth" { Button(s.status == "connected" ? "Sign in again…" : "Sign in…", systemImage: "person.badge.key") { signingIn = s } }
                    if s.status == "connected" || s.hasKey {
                        Button(auth == "header" ? "Forget key" : "Disconnect", systemImage: "bolt.slash") { disconnect(s) }
                    }
                } label: { Image(systemName: "ellipsis.circle") }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    .accessibilityLabel("More for \(s.name)").help("More")
                ArmedButton(title: "Remove", armed: "Click again to remove") { remove(s) }.controlSize(.small)
            }
            if !s.raw["status_detail"].string.isEmpty && s.status != "connected" {
                Text(s.raw["status_detail"].string).font(.caption).foregroundStyle(color).padding(.leading, 22)
            } else if auth == "oauth" && s.status == "new" {
                Text("Sign in to let agents use it.").font(.caption).foregroundStyle(.secondary).padding(.leading, 22)
            }
        }
    }

    private func call(_ method: String, _ path: String, _ body: JSON? = nil, ok: ((JSON) -> Void)? = nil) {
        guard let c = store.client else { return }
        Task {
            do { let r = try await c.call(method, path, body: body, timeout: 120); err = ""; ok?(r) } catch { err = error.localizedDescription }
            await store.loadMcpServers()
        }
    }

    private func setEverywhere(_ s: McpServer, _ on: Bool) { call("PATCH", "/mcp/servers/\(s.id)", ["global_on": .bool(on)]) }
    private func remove(_ s: McpServer) { call("DELETE", "/mcp/servers/\(s.id)") }
    private func disconnect(_ s: McpServer) { call("POST", "/mcp/servers/\(s.id)/disconnect") }
    private func refresh(_ s: McpServer) {
        call("POST", "/mcp/servers/\(s.id)/refresh-tools") { r in
            let a = r["added"].array.count, rm = r["removed"].array.count, ch = r["changed"].array.count
            store.toast(a + rm + ch == 0 ? "\(s.name): no changes" : "\(s.name): \(a) added, \(rm) removed, \(ch) changed")
        }
    }
}

/// Rename a server, change its address or timeout, or its client id.
private struct McpEditSheet: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let server: McpServer
    @State private var name = ""
    @State private var url = ""
    @State private var timeout = 60
    @State private var clientID = ""
    @State private var clientSecret = ""
    @State private var err = ""

    var body: some View {
        Form {
            Section("Edit \(server.name)") {
                TextField("Name", text: $name)
                TextField("Address", text: $url)
                if url != server.url {
                    Text("A new address drops the sign-in, the client registration, the tool list and every project's tool choices for it.")
                        .font(.caption).foregroundStyle(.sbYellow)
                }
                Stepper("Tool call timeout: \(timeout) s", value: $timeout, in: 10...300, step: 10)
                if server.raw["auth"].string == "oauth" {
                    TextField("Client ID", text: $clientID, prompt: Text("Client ID (only if the service asks for one)"))
                    SecureField("Secret (if any)", text: $clientSecret)
                }
            }
            ErrorLine(text: $err)
        }
        .formStyle(.grouped).frame(width: 480)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) { Button("Save", action: save) }
        }
        .onAppear {
            name = server.name; url = server.url
            timeout = server.raw["timeout_s"].int > 0 ? server.raw["timeout_s"].int : 60
            clientID = server.raw["client_id"].string
        }
    }

    private func save() {
        guard let c = store.client else { return }
        var o: [String: JSON] = [:]
        if name != server.name { o["name"] = .string(name.trimmingCharacters(in: .whitespaces)) }
        if url != server.url { o["url"] = .string(url.trimmingCharacters(in: .whitespaces)) }
        if timeout != server.raw["timeout_s"].int { o["timeout_s"] = .num(timeout) }
        if server.raw["auth"].string == "oauth" && (clientID != server.raw["client_id"].string || !clientSecret.isEmpty) {
            o["client"] = ["id": .string(clientID.trimmingCharacters(in: .whitespaces)), "secret": .string(clientSecret)]
        }
        if o.isEmpty { dismiss(); return }
        Task {
            do { _ = try await c.call("PATCH", "/mcp/servers/\(server.id)", body: .object(o), timeout: 120); await store.loadMcpServers(); dismiss() } catch { err = error.localizedDescription }
        }
    }
}

private struct McpKeySheet: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let server: McpServer
    @State private var key = ""
    @State private var err = ""
    @State private var busy = false

    var body: some View {
        Form {
            Section("Replace the key of \(server.name)") {
                SecureField("Key", text: $key, prompt: Text(server.raw["scheme"].string == "basic" ? "user:token" : "The new key or token"))
            }
            ErrorLine(text: $err)
        }
        .formStyle(.grouped).frame(width: 440)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) { Button("Save", action: save).disabled(key.isEmpty || busy) }
        }
    }

    private func save() {
        guard let c = store.client else { return }
        busy = true
        let h = server.raw["header"]
        let header: JSON = ["name": .string(h["name"].stringOrNil ?? (h.string.isEmpty ? "Authorization" : h.string)),
                            "scheme": .string(server.raw["scheme"].stringOrNil ?? "bearer"), "value": .string(key)]
        Task {
            do { _ = try await c.call("PATCH", "/mcp/servers/\(server.id)", body: ["header": header], timeout: 120); await store.loadMcpServers(); dismiss() } catch { err = error.localizedDescription }
            busy = false
        }
    }
}

/// Add a tool server (from a preset or any address), then sign in when it signs in in the
/// browser; or sign in to an existing one.
struct McpConnectSheet: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let signIn: McpServer?
    var projectID = ""

    @State private var catalog: [JSON] = []
    @State private var callbackPort: UInt16 = 33418
    @State private var preset = ""
    @State private var name = ""
    @State private var url = ""
    @State private var everywhere = false
    @State private var auth = "oauth"
    @State private var clientID = ""
    @State private var clientSecret = ""
    @State private var scheme = "bearer"
    @State private var headerName = "Authorization"
    @State private var key = ""
    @State private var err = ""
    @State private var busy = false
    // the sign-in
    @State private var serverID = ""
    @State private var step = ""   // "", starting, scopes, browser, finishing
    @State private var scopes: [String] = []
    @State private var signURL: URL? = nil
    @State private var state = ""
    @State private var listener: LoopbackAuth? = nil
    @State private var pasting = false
    @State private var pasted = ""

    var presetInfo: JSON { catalog.first { $0["id"].string == preset } ?? .null }

    var body: some View {
        Form {
            if signIn == nil && serverID.isEmpty { addForm } else { signInForm }
            ErrorLine(text: $err)
        }
        .formStyle(.grouped)
        .frame(width: 560)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button(step == "" ? "Cancel" : "Cancel sign-in") { cancel() } }
            if signIn == nil && serverID.isEmpty {
                ToolbarItem(placement: .confirmationAction) {
                    Button(auth == "oauth" ? "Continue" : "Add", action: create).disabled(name.trimmingCharacters(in: .whitespaces).isEmpty || url.isEmpty || busy || (auth == "header" && key.isEmpty))
                }
            }
        }
        .task {
            if let s = signIn { name = s.name; serverID = s.id; await loadCatalog(); startSignIn() } else { await loadCatalog() }
        }
        .onDisappear { listener?.cancel() }
    }

    @ViewBuilder private var addForm: some View {
        Section {
            Picker("Service", selection: $preset) {
                ForEach(catalog, id: \.self) { p in Text(p["name"].string).tag(p["id"].string) }
                Text("Other…").tag("")
            }
            .onChange(of: preset) {
                let p = presetInfo
                if p.exists {
                    name = p["name"].string; url = p["url"].string
                    auth = p["auth"].strings.first ?? "oauth"
                    if let s = p["scheme"].stringOrNil { scheme = s }
                    if let h = p["header"].stringOrNil { headerName = h }
                } else { name = ""; url = "" }
            }
            if !presetInfo["notes"].string.isEmpty { Text(presetInfo["notes"].string).font(.caption).foregroundStyle(.secondary) }
            TextField("Name", text: $name, prompt: Text("Jira"))
            TextField("Address", text: $url, prompt: Text("https://mcp.example.com/mcp"))
            if !presetInfo["alternatives"].array.isEmpty {
                Picker("Endpoint", selection: $url) {
                    ForEach(presetInfo["alternatives"].array, id: \.self) { a in
                        Text(a["note"].string.isEmpty ? a["url"].string : "\(a["note"].string) (\(a["url"].string))").tag(a["url"].string)
                    }
                }
            }
            if projectID.isEmpty {
                Toggle(isOn: $everywhere) {
                    Text("On for every project")
                    Text(everywhere ? "Every project's agents get it; a project can switch it off for itself. Its tool names go in every agent's instructions."
                         : "Only the projects that switch it on in their settings get it.")
                }
            }
        } header: {
            Text(projectID.isEmpty ? "Add a tool server" : "Add a tool server for this project")
        } footer: {
            Text("An outside service agents can use, such as Jira or Linear. The sign-in stays on the Switchboard machine.").font(.caption).foregroundStyle(.secondary)
        }
        Section("Sign in") {
            Picker("", selection: $auth) {
                Text("In the browser").tag("oauth")
                Text("With a key or token").tag("header")
                Text("None").tag("none")
            }
            .pickerStyle(.segmented).labelsHidden()
            if auth == "oauth" {
                TextField("Client ID", text: $clientID, prompt: Text(preset == "github" ? "Client ID (this service needs one)" : "Client ID (only if the service asks for one)"))
                if !clientID.isEmpty {
                    SecureField("Secret (if any)", text: $clientSecret)
                    CopyRow(label: "Register this address there:", value: "http://127.0.0.1:\(callbackPort)/callback")
                }
            } else if auth == "header" {
                Picker("Sent as", selection: $scheme) {
                    Text("Bearer token").tag("bearer")
                    Text("Basic (user:token)").tag("basic")
                    Text("Raw value").tag("raw")
                }
                TextField("Header", text: $headerName)
                SecureField("Key", text: $key, prompt: Text(scheme == "basic" ? "user:token" : "Paste the key or token"))
                if !presetInfo["key_help"].string.isEmpty {
                    Text("Where to make one: \(presetInfo["key_help"].string)").font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                }
            }
        }
    }

    @ViewBuilder private var signInForm: some View {
        Section("Sign in to \(name)") {
            switch step {
            case "starting": HStack { ProgressView().controlSize(.small); Text("Finding how to sign in…") }
            case "finishing": HStack { ProgressView().controlSize(.small); Text("Finishing the sign-in…") }
            case "scopes", "browser":
                Text(scopes.isEmpty ? "It asks for no particular access." : "It will ask for:")
                if !scopes.isEmpty {
                    Text(scopes.joined(separator: ", ")).font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                }
                Text("Sign in and approve Switchboard in the browser; this carries on by itself. On another device, or if the browser can't come back, paste the address it ended on.")
                    .font(.caption).foregroundStyle(.secondary)
                HStack {
                    Button(step == "browser" ? "Open the browser again" : "Continue in browser") {
                        step = "browser"
                        if let u = signURL { NSWorkspace.shared.open(u) }
                    }
                    .buttonStyle(.borderedProminent)
                    if step == "browser" { ProgressView().controlSize(.small); Text("Waiting for the browser…").foregroundStyle(.secondary) }
                    Spacer()
                    Button(pasting ? "Hide" : "Paste the address instead") { pasting.toggle() }.buttonStyle(.link)
                }
                if pasting {
                    HStack {
                        TextField("", text: $pasted, prompt: Text("http://127.0.0.1:\(callbackPort)/callback?code=…")).labelsHidden().onSubmit(paste)
                        Button("Finish", action: paste).disabled(pasted.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }
            default:
                if !err.isEmpty { Button("Try again") { err = ""; startSignIn() } }
            }
        }
    }

    private func loadCatalog() async {
        guard let c = store.client, let j = try? await c.get("/mcp/catalog") else { return }
        catalog = j["presets"].array
        if j["callback_port"].int > 0 { callbackPort = UInt16(j["callback_port"].int) }
    }

    private func create() {
        guard let c = store.client else { return }
        var o: [String: JSON] = ["name": .string(name.trimmingCharacters(in: .whitespaces)), "url": .string(url.trimmingCharacters(in: .whitespaces)),
                                 "auth": .string(auth)]
        if !preset.isEmpty { o["preset"] = .string(preset) }
        if projectID.isEmpty { o["global_on"] = .bool(everywhere) } else { o["scope"] = .string("project:\(projectID)") }
        if auth == "header" { o["header"] = ["name": .string(headerName), "scheme": .string(scheme), "value": .string(key)] }
        if auth == "oauth" && !clientID.isEmpty { o["client"] = ["id": .string(clientID.trimmingCharacters(in: .whitespaces)), "secret": .string(clientSecret)] }
        busy = true
        Task {
            do {
                let r = try await c.call("POST", "/mcp/servers", body: .object(o), timeout: 120)
                await store.loadMcpServers()
                err = ""
                if auth == "oauth" {
                    serverID = r["id"].string
                    startSignIn()
                } else {
                    store.toast("\(name) is connected")
                    dismiss()
                }
            } catch { err = error.localizedDescription }
            busy = false
        }
    }

    private func startSignIn() {
        guard let c = store.client, !serverID.isEmpty else { return }
        listener?.cancel()
        let a = LoopbackAuth()
        listener = a
        step = "starting"
        Task {
            // 33418 first (what a pre-registered client is registered with), else a free port
            let ok = await a.listen(preferred: callbackPort, timeoutSeconds: 600) { outcome in
                Task { @MainActor in
                    switch outcome {
                    case .failed(let why):
                        if why != "cancelled" { err = why; if !state.isEmpty { _ = try? await c.call("DELETE", "/mcp/auth/\(state)") } }
                        if listener === a { step = "" }
                    case .query(let q, let hasIss):
                        var body: [String: JSON] = ["state": .string(q["state"] ?? ""), "code": .string(q["code"] ?? ""), "error": .string(q["error"] ?? "")]
                        if hasIss { body["iss"] = .string(q["iss"] ?? "") }  // (present, even empty: the server tells them apart)
                        complete(.object(body))
                    }
                }
            }
            guard ok else { err = "Couldn't open a local port for the browser to come back to."; step = ""; return }
            do {
                let r = try await c.call("POST", "/mcp/servers/\(serverID)/auth", body: ["callback_url": .string(a.callbackURL)], timeout: 120)
                guard listener === a else { return }
                guard let page = URL(string: r["url"].string),
                      page.scheme == "https" || (page.scheme == "http" && (page.host() == "127.0.0.1" || page.host() == "localhost")),
                      !r["state"].string.isEmpty, r["callback_url"].string == a.callbackURL else {
                    err = "The server sent an unexpected sign-in address."; a.cancel(); step = ""; return
                }
                state = r["state"].string
                signURL = page
                scopes = r["scopes"].strings
                a.expect(path: "/callback", state: state)
                step = "scopes"
            } catch {
                err = error.localizedDescription
                a.cancel(); step = ""
            }
        }
    }

    private func paste() {
        let addr = pasted.trimmingCharacters(in: .whitespaces)
        guard !addr.isEmpty, !state.isEmpty else { return }
        listener?.expect(path: "")  // (no longer needed)
        complete(["state": .string(state), "redirect": .string(addr)])
    }

    private func complete(_ body: JSON) {
        guard let c = store.client else { return }
        step = "finishing"
        Task {
            do {
                let r = try await c.call("POST", "/mcp/auth/complete", body: body, timeout: 180)
                state = ""
                listener?.cancel()
                await store.loadMcpServers()
                store.toast("\(r["name"].stringOrNil ?? name) is connected: \(r["tool_count"].int) tools")
                dismiss()
            } catch {
                err = error.localizedDescription
                step = ""
            }
        }
    }

    private func cancel() {
        if !state.isEmpty, let c = store.client { let s = state; Task { _ = try? await c.call("DELETE", "/mcp/auth/\(s)") } }
        state = ""
        listener?.cancel()
        dismiss()
    }
}
