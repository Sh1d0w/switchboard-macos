import SwiftUI

/// Settings → Web search: off, the built-in SearXNG, or your own; its status, a proxy, and a
/// test search.
struct WebSearchPane: View {
    @Environment(AppStore.self) private var store
    @State private var st: JSON = .null
    @State private var url = ""
    @State private var authKind = "none"
    @State private var authUser = ""
    @State private var secret = ""
    @State private var proxy = ""
    @State private var err = ""
    @State private var acting = false
    @State private var query = ""
    @State private var category = "general"
    @State private var found: JSON = .null
    @State private var searching = false

    var mode: String { st["mode"].string }
    var builtin: Bool { mode == "builtin" }

    var body: some View {
        Form {
            Section {
                Picker(selection: Binding(get: { mode }, set: { pick($0) })) {
                    Label("Off", systemImage: "power").tag("off")
                    Label("Built-in SearXNG", systemImage: "server.rack").tag("builtin")
                    Label("My own SearXNG", systemImage: "globe").tag("custom")
                } label: {
                    Text("Search with")
                    Text(mode == "off" ? "No web search for any agent." : builtin ? "Recommended. Runs on this server, reachable only by it." : "An instance you run, with JSON results on.")
                }
                .disabled(!st.exists || acting)
                Text("Results reach agents marked as untrusted. Projects with no network don't get web search. Agents search, then read what they find with webfetch. Only the search words leave this server: pages are opened under each project's network policy.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if mode == "custom" {
                Section {
                    TextField("Address", text: $url, prompt: Text("https://search.example.org"))
                    Picker("Sign-in", selection: $authKind) {
                        Text("None").tag("none")
                        Text("Basic (user, password)").tag("basic")
                        Text("Header token").tag("header")
                    }
                    if authKind != "none" {
                        TextField(authKind == "basic" ? "User name" : "Header", text: $authUser, prompt: Text(authKind == "basic" ? "User name" : "Header, e.g. X-Api-Key"))
                        SecureField(authKind == "basic" ? "Password" : "Token", text: $secret,
                                    prompt: Text(st["has_secret"].bool ? "Saved: type to replace" : authKind == "basic" ? "Password" : "Token"))
                        Text("The password or token is kept encrypted on the server and never shown again.").font(.caption).foregroundStyle(.secondary)
                    }
                    HStack { Spacer(); Button("Save") { save("custom") }.disabled(url.trimmingCharacters(in: .whitespaces).isEmpty || acting) }
                } header: { Text("Your instance") } footer: {
                    Text("It needs JSON results on (search: formats: [html, json] in its settings.yml).").font(.caption).foregroundStyle(.secondary)
                }
            }
            if mode != "off" && st.exists { statusSection }
            if builtin {
                Section {
                    TextField("Proxy", text: $proxy, prompt: Text("e.g. socks5h://127.0.0.1:9050; several separated by commas"))
                    HStack { Spacer(); Button("Save") { save("builtin") }.disabled(proxy == st["proxy"].string || acting) }
                } header: { Text("Proxy") } footer: {
                    Text("Optional: send the search engines' requests through a proxy, such as Tor.").font(.caption).foregroundStyle(.secondary)
                }
            }
            if mode != "off" && st.exists {
                Section {
                    HStack {
                        TextField("", text: $query, prompt: Text("e.g. golang context cancellation")).labelsHidden().onSubmit(search)
                        Picker("", selection: $category) {
                            Text("General").tag("general"); Text("Code").tag("it"); Text("Science").tag("science"); Text("News").tag("news")
                        }
                        .labelsHidden().fixedSize()
                        Button("Search", action: search).disabled(query.trimmingCharacters(in: .whitespaces).isEmpty || searching)
                        if searching { ProgressView().controlSize(.small) }
                    }
                    if found.exists {
                        let n = found["results"].array.count
                        Text("\(n) result\(n == 1 ? "" : "s") in \(String(format: "%.1f", Double(found["took_ms"].int) / 1000)) s"
                             + (found["unresponsive"].strings.isEmpty ? "" : "  ·  didn't answer: \(found["unresponsive"].strings.joined(separator: ", "))"))
                            .font(.caption).foregroundStyle(.secondary)
                        ForEach(Array(found["results"].array.enumerated()), id: \.offset) { _, r in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(r["title"].string).fontWeight(.medium)
                                Text(r["url"].string).font(.caption.monospaced()).foregroundStyle(.tint).lineLimit(1)
                                if !r["snippet"].string.isEmpty { Text(r["snippet"].string).font(.caption).foregroundStyle(.secondary).lineLimit(3) }
                            }
                        }
                    }
                } header: { Text("Try it") } footer: {
                    Text("A search as agents make it. The first one starts the built-in instance.").font(.caption).foregroundStyle(.secondary)
                }
            }
            ErrorLine(text: $err)
        }
        .formStyle(.grouped)
        .task { await load(fill: true) }
        .task(id: st["state"].string) {
            // follow a start under way
            while ["starting", "not_started"].contains(st["state"].string) && builtin && !Task.isCancelled {
                try? await Task.sleep(for: .seconds(3))
                await load(fill: false)
            }
        }
    }

    private var statusSection: some View {
        Section("Status") {
            HStack(alignment: .top) {
                Image(systemName: "circle.fill").font(.caption2).foregroundStyle(stateColor).padding(.top, 4)
                VStack(alignment: .leading, spacing: 2) {
                    Text(acting ? "Restarting…" : stateTitle).fontWeight(.medium)
                    let notes = stateNotes
                    if !notes.isEmpty { Text(notes).font(.caption).foregroundStyle(.secondary).textSelection(.enabled) }
                    if !st["last_error"].string.isEmpty { Text(st["last_error"].string).font(.caption).foregroundStyle(.sbRed).textSelection(.enabled) }
                }
                Spacer()
                if builtin && st.exists && !st["up_to_date"].bool && !st["version"].string.isEmpty {
                    Tag(text: "update available", color: .sbAccent)
                    Button("Update") { restart(update: true) }.disabled(acting)
                        .help("Restart it on the pinned version (\(st["pinned_version"].string))")
                }
                Button { if builtin { restart(update: false) } else { Task { await load(fill: false) } } } label: { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(.borderless).disabled(acting)
                    .accessibilityLabel(builtin ? "Restart" : "Check again")
                    .help(builtin ? "Restart (and apply changed settings)" : "Check again")
            }
            if builtin {
                Text("Private: no port is published. At most 512 MB of memory and one CPU. The server reaches it over a private socket.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var stateColor: Color {
        switch st["state"].string {
        case "running", "external": return st["healthy"].bool ? .sbGreen : .sbYellow
        case "error", "unhealthy": return .sbRed
        default: return .secondary
        }
    }

    private var stateTitle: String {
        switch st["state"].string {
        case "running": return st["healthy"].bool ? "Running" : "Running, not answering yet"
        case "starting": return "Starting…"
        case "not_started": return "Not started yet"
        case "stopped": return "Stopped"
        case "unhealthy": return "Not answering"
        case "error": return "Couldn't start"
        case "external": return st["healthy"].bool ? "Reachable" : "Not reachable"
        default: return "Checking…"
        }
    }

    private var stateNotes: String {
        let s = st["state"].string
        let when = s == "not_started" ? "Starts with the first search" : s == "stopped" ? "Starts again with the next search" : ""
        let parts = builtin
            ? [st["version"].string.isEmpty ? (st["pinned_version"].string.isEmpty ? "" : "SearXNG \(st["pinned_version"].string) (pinned)") : "SearXNG \(st["version"].string)", st["container"].string]
            : [st["url"].string, st["version"].string.isEmpty ? "" : "SearXNG \(st["version"].string)"]
        return ([when] + parts).filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private func fill() {
        url = st["url"].string; authKind = st["auth_kind"].stringOrNil ?? "none"
        if authKind.isEmpty { authKind = "none" }
        authUser = st["auth_user"].string; proxy = st["proxy"].string; secret = ""
    }

    private func load(fill doFill: Bool) async {
        guard let c = store.client else { return }
        do { st = try await c.get("/websearch"); if doFill { fill() } } catch { err = error.localizedDescription }
    }

    private func pick(_ m: String) {
        if m == mode { return }
        if m == "custom" {
            var j = st.object; j["mode"] = "custom"; st = .object(j)  // (the fields first; Save switches)
            return
        }
        save(m)
    }

    private func save(_ m: String) {
        guard let c = store.client else { return }
        acting = true
        let body: JSON = ["mode": .string(m), "url": .string(m == "custom" ? url.trimmingCharacters(in: .whitespaces) : st["url"].string),
                          "auth_kind": .string(m == "custom" ? authKind : st["auth_kind"].string),
                          "auth_user": .string(m == "custom" ? authUser : st["auth_user"].string),
                          "auth_secret": .string(m == "custom" ? secret : ""), "proxy": .string(proxy)]
        Task {
            do {
                st = try await c.call("PUT", "/websearch", body: body, timeout: 120)
                fill(); err = ""
                store.toast(m == "off" ? "Web search is off" : m == "custom" ? "Agents search with your SearXNG" : "Agents search with the built-in SearXNG")
            } catch {
                err = error.localizedDescription
                await load(fill: false)
            }
            acting = false
        }
    }

    private func restart(update: Bool) {
        guard let c = store.client else { return }
        acting = true
        Task {
            do {
                st = try await c.call("POST", "/websearch/restart", body: ["update": .bool(update)], timeout: 600)
                err = ""
                store.toast(update ? "SearXNG \(st["pinned_version"].string) is running" : "SearXNG restarted")
            } catch { err = error.localizedDescription; await load(fill: false) }
            acting = false
        }
    }

    private func search() {
        guard let c = store.client, !query.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        searching = true
        Task {
            do {
                found = try await c.call("POST", "/websearch/test", body: ["query": .string(query), "category": .string(category), "limit": 6], timeout: 180)
                err = ""
            } catch { err = error.localizedDescription; found = .null }
            searching = false
            await load(fill: false)
        }
    }
}
