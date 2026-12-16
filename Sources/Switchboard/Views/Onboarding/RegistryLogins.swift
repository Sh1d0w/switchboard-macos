import SwiftUI

/// Project settings → Environment → Registry logins (RES-016): the logins the machines' image
/// cache uses to pull the project's private images. A server without them sends no
/// `registry_logins` with the project: nothing shows. Each is stored at once (PUT / DELETE
/// /projects/{id}/registry-logins/{host}) and the project is read again (no event says so). A
/// password never comes back; what is typed goes when the section goes. Under the logins, a line
/// for each machine the project's chats may run on whose agent is too old to use them.
struct RegistryLoginsSection: View {
    @Environment(AppStore.self) private var store
    let projectID: String
    let details: JSON   // GET /projects/{id}
    let reload: () async -> Void
    let failed: (String) -> Void

    @State private var host = ""
    @State private var user = ""
    @State private var password = ""
    @State private var busy = false
    @State private var confirming: String? = nil
    @State private var machines: [JSON] = []

    static let docs = URL(string: "https://github.com/Sh1d0w/switchboard-core/blob/main/docs/site/how-to/docker-for-agents.md#registry-logins")!

    var logins: [JSON] { details["registry_logins"].array }

    /// The machines its chats may run on whose agent can't use the logins: a VM tier without
    /// `registry_logins` (Docker without a VM is sent none, whatever it says).
    static func older(_ machines: [JSON]) -> [JSON] {
        machines.filter { m in
            let d = m["capability"]["docker"]
            return d["tier"].string == "vm" && d["registry_logins"].boolOrNil != true
        }
    }

    var ready: Bool {
        !host.trimmingCharacters(in: .whitespaces).isEmpty && !user.trimmingCharacters(in: .whitespaces).isEmpty && !password.isEmpty
    }

    var body: some View {
        if details["registry_logins"].exists {
            Section {
                if logins.isEmpty {
                    Text("No registry logins yet. Public images need none.").foregroundStyle(.secondary)
                }
                ForEach(logins, id: \.self) { l in
                    let h = l["host"].string
                    HStack(spacing: 10) {
                        IconTile(symbol: "shippingbox.and.arrow.backward", color: .sbAccent, size: 24)
                        Text(h).font(.body.monospaced())
                        Text("·").foregroundStyle(.tertiary)
                        Text(l["username"].string).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Button(confirming == h ? "Click again" : "Remove") {
                            if confirming == h { remove(h) } else { confirming = h }
                        }
                        .foregroundStyle(confirming == h ? Color.sbRed : .primary)
                        .accessibilityIdentifier("registryRemove")
                    }
                }
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        TextField("Registry", text: $host, prompt: Text(verbatim: "gcr.io"))
                            .labelsHidden().font(.body.monospaced()).frame(width: 200)
                            .accessibilityIdentifier("registryHost")
                        TextField("Username", text: $user, prompt: Text("Username")).labelsHidden()
                            .accessibilityIdentifier("registryUser")
                    }
                    // multi-line: a service account's JSON key is pasted whole
                    ZStack(alignment: .topLeading) {
                        // (behind the editor: a click or a reader reaches the field, never the hint)
                        if password.isEmpty {
                            Text("Password or token (paste a service account's JSON key whole)")
                                .font(.callout).foregroundStyle(.tertiary)
                                .padding(.leading, 5).accessibilityHidden(true)
                        }
                        TextEditor(text: $password)
                            .font(.callout.monospaced())
                            .scrollContentBackground(.hidden)
                            .frame(minHeight: 54, maxHeight: 140)
                            .accessibilityLabel("Password or token")
                            .accessibilityIdentifier("registryPassword")
                    }
                    .padding(6)
                    .background(.background, in: RoundedRectangle(cornerRadius: 6))
                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.quaternary))
                    HStack {
                        Spacer()
                        if busy { ProgressView().controlSize(.small) }
                        Button { add() } label: { Label(replacing ? "Replace" : "Add", systemImage: "plus") }
                            .disabled(busy || !ready)
                            .accessibilityIdentifier("registryAdd")
                    }
                }
                ForEach(logins.isEmpty ? [] : Self.older(machines), id: \.self) { m in
                    Label("\(m["machine"].string.isEmpty ? m["machine_id"].string : m["machine"].string) runs an older Switchboard: update this machine to cache this project's private images there.",
                          systemImage: "exclamationmark.triangle.fill")
                        .font(.callout).foregroundStyle(.sbYellow)
                }
            } header: {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Registry logins")
                    Text("Logins to container registries, for this project's private images.")
                        .font(.caption).foregroundStyle(.secondary).textCase(nil)
                }
            } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    Text("The image cache uses these to pull this project's private images once per machine; agents never see them. Use read-only credentials: a token with read:packages (ghcr.io), a read-only access token (Docker Hub), a service account with read access and username _json_key (gcr.io, Artifact Registry).")
                        .font(.caption).foregroundStyle(.secondary)
                    Link(destination: Self.docs) { Label("Learn more", systemImage: "book") }.font(.caption)
                }
            }
            .task(id: logins.isEmpty) { await readMachines() }
            .onDisappear { password = ""; confirming = nil }
        }
    }

    /// The typed registry already has a login: adding replaces it.
    var replacing: Bool {
        let h = host.trimmingCharacters(in: .whitespaces).lowercased()
        return !h.isEmpty && logins.contains { $0["host"].string == h }
    }

    func readMachines() async {
        guard !logins.isEmpty, let c = store.client else { machines = []; return }
        if let r = try? await c.get("/projects/\(projectID)/resources") { machines = r["machines"].array }
    }

    func add() {
        guard let c = store.client else { return }
        let h = host.trimmingCharacters(in: .whitespaces), u = user, p = password
        busy = true
        Task {
            defer { busy = false }
            do {
                let enc = h.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(CharacterSet(charactersIn: "/"))) ?? h
                try await c.call("PUT", "/projects/\(projectID)/registry-logins/\(enc)", body: ["username": .string(u), "password": .string(p)])
                host = ""; user = ""; password = ""
                await reload()
            } catch {
                failed(error.localizedDescription)
            }
        }
    }

    func remove(_ h: String) {
        guard let c = store.client else { return }
        confirming = nil
        Task {
            do {
                try await c.call("DELETE", "/projects/\(projectID)/registry-logins/\(h)")
                await reload()
            } catch {
                failed(error.localizedDescription)
            }
        }
    }
}
