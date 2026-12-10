import SwiftUI

/// Settings → Server: the server this app works with, its version and update, its network
/// (read-only), and changing server.
struct ServerPane: View {
    @Environment(AppStore.self) private var store
    @State private var updater = ServerUpdater.shared
    @State private var confirmChange = false

    private var remote: Bool {
        guard let h = store.client?.displayHost else { return false }
        return !(h == "127.0.0.1" || h == "localhost" || h == "::1")
    }

    var body: some View {
        let offer = ServerUpdate.offer(store)
        Form {
            Section {
                LabeledContent {
                    Label(store.connected ? "Online" : "Not reachable", systemImage: store.connected ? "checkmark.circle.fill" : "wifi.slash")
                        .foregroundStyle(store.connected ? .sbGreen : .sbRed)
                } label: {
                    Text(remote ? "Connected to a server" : "Connected to this computer's server")
                }
                CopyRow(label: "Address", value: store.serverURL ?? "")
                LabeledContent("Server version") {
                    Text(store.whoami["version"].stringOrNil ?? "—").font(.body.monospaced()).textSelection(.enabled)
                }
                LabeledContent("This app") {
                    Text(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev").font(.body.monospaced())
                }
                LabeledContent("Installs") { Text("Switchboard \(ReleasePin.version)") }
                LabeledContent("API level") {
                    Text("app \(APIClient.clientApi) · server \(store.whoami["api"].int) (serves \(store.whoami["api_min"].int)–\(store.whoami["api"].int))")
                        .foregroundStyle(.secondary)
                }
                if offer == .appOlder {
                    Text("The server is newer than this app: everything works, and an app update brings what's new.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                if !store.connectionError.isEmpty && !store.connected {
                    Text(store.connectionError).font(.callout).foregroundStyle(.sbRed)
                }
            }

            if [.update, .package, .byHand, .tooOld].contains(offer) || updater.running || !updater.error.isEmpty || !updater.done.isEmpty {
                updateSection(offer)
            }

            networkSection

            Section {
                if remote {
                    CopyRow(label: "Add another device", value: store.serverURL ?? "")
                    Text("Enter this server's address in Switchboard on another computer or a phone.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                LabeledContent {
                    Button("Change server") { confirmChange = true }
                } label: {
                    Text("Change server")
                    Text("Connect this app to a different Switchboard server.")
                }
            } header: { Text("Devices") } footer: {
                Text(remote ? "Projects, chats, memory and settings live on the server: every app connected to it shows the same, and you continue where you left off."
                     : "Projects, chats, memory and settings live on this computer. Change server to move to one on your mesh.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .confirmationDialog("Change server?", isPresented: $confirmChange) {
            Button("Change server") { store.changeServer() }
        } message: {
            Text("This app disconnects from \(store.serverURL ?? "this server"). Nothing on the server changes.")
        }
        .task { await store.checkWhoami() }
    }

    @ViewBuilder private func updateSection(_ offer: ServerUpdate.Offer) -> some View {
        let pin = ReleasePin.version
        let canUpdate = ServerUpdate.canUpdate(store)
        Section("Update") {
            if updater.running {
                HStack {
                    ProgressView().controlSize(.small)
                    Text(updater.progress)
                    Spacer()
                    if updater.canStop { Button("Stop") { updater.stop() } }
                }
            } else {
                let text: String = switch offer {
                case .update: "The server runs an older version. Update it to Switchboard \(pin): chats keep running, and machines follow on their own."
                case .package: "The server runs an older version, installed there by a package: update the package on the server."
                case .byHand: "The server runs a build from before Switchboard's releases. Update it once on its computer (run swbctl setup server there again); after that, this app updates it."
                case .tooOld:
                    store.compat == .appTooOld ? "This app is too old for this server: update the app."
                        : canUpdate ? "The server is too old for this app. Update it to Switchboard \(pin): chats keep running."
                        : "The server is too old for this app, and it can't update itself: update it on its computer."
                default: ""
                }
                if !text.isEmpty {
                    HStack(alignment: .top) {
                        Image(systemName: offer == .tooOld ? "exclamationmark.triangle.fill" : "arrow.up.circle.fill")
                            .foregroundStyle(offer == .tooOld ? .sbRed : .sbAccent)
                        Text(text).fixedSize(horizontal: false, vertical: true)
                    }
                }
                if offer == .package && store.whoami["restartable"].bool {
                    HStack {
                        Text("After updating the package there, restart the server into it.").font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Button("Restart server") { updater.restart(store) }
                    }
                }
                if canUpdate {
                    HStack {
                        Text("Downloads Switchboard \(pin) for the server's CPU from its GitHub release, checks it against the release's signed manifest and the file this app pins, then uploads it.")
                            .font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Button("Update server") { updater.start(store) }.buttonStyle(.borderedProminent)
                    }
                }
            }
            if !updater.error.isEmpty { Text(updater.error).foregroundStyle(.sbRed).textSelection(.enabled) }
            if !updater.done.isEmpty { Label(updater.done, systemImage: "checkmark.circle.fill").foregroundStyle(.sbGreen) }
        }
    }

    @ViewBuilder private var networkSection: some View {
        let net = store.whoami["network"]
        if net.exists {
            Section {
                LabeledContent {
                    Tag(text: net["kind"].string == "local" ? "No network" : "Mesh only", color: .secondary)
                } label: {
                    Text(net["kind"].string.capitalized)
                    Text(Self.kindText(net["kind"].string))
                }
                if !net["urls"].strings.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Addresses").font(.headline)
                        Text("What other devices and machines use; the first one is the main one.").font(.caption).foregroundStyle(.secondary)
                        ForEach(net["urls"].strings, id: \.self) { u in
                            Text(u).font(.body.monospaced()).textSelection(.enabled)
                        }
                    }
                }
                VStack(alignment: .leading, spacing: 6) {
                    Text("Listeners").font(.headline)
                    Text("Where the server takes connections. A mesh listener accepts only its interface's own networks.").font(.caption).foregroundStyle(.secondary)
                    ForEach(Array(net["listeners"].array.enumerated()), id: \.offset) { _, l in
                        HStack(alignment: .top) {
                            Image(systemName: l["up"].bool ? "circle.fill" : "circle").foregroundStyle(l["up"].bool ? .sbGreen : .sbRed).font(.caption2).padding(.top, 4)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(l["kind"].string == "loopback" ? "Loopback (this computer)" : "Interface \(l["interface"].string)")
                                if !l["addresses"].strings.isEmpty {
                                    Text(l["addresses"].strings.joined(separator: ", ")).font(.caption.monospaced()).foregroundStyle(.secondary)
                                }
                                if !l["sources"].strings.isEmpty {
                                    Text("From \(l["sources"].strings.joined(separator: ", ")) only").font(.caption).foregroundStyle(.secondary)
                                }
                                if !l["error"].string.isEmpty { Text(l["error"].string).font(.caption).foregroundStyle(.sbRed) }
                            }
                        }
                    }
                }
            } header: { Text("Network") } footer: {
                Text("Every device that reaches the server can use and manage it, so it's reachable on this network only. It changes only on the server: run the setup again, or change the service's flags (see the docs: Networks).")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    static func kindText(_ k: String) -> String {
        switch k {
        case "local": return "Listens on the server's 127.0.0.1 only: this computer, or an SSH tunnel to it."
        case "tailscale": return "Published on your tailnet with tailscale serve (HTTPS)."
        case "headscale": return "On your Headscale network."
        case "proxy": return "Behind a reverse proxy that is itself bound to your mesh (HTTPS)."
        default: return "Listens on the mesh's interface, open to every device on that mesh."
        }
    }
}
