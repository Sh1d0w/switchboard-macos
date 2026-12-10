import AppKit
import SwiftUI

/// First launch: where the control plane runs. Everything (projects, chats, keys, memory) lives
/// there; this app only connects to it, so nothing else shows until it's connected (SRV-001).
/// The desktop's "On this computer" and "Set it up over SSH" run a local swbctl, which has no
/// macOS build: here the address of one already running is the way in, with how to run one.
struct WelcomeView: View {
    @Environment(AppStore.self) private var store
    @State private var address = ""
    @State private var busy = false
    @State private var error = ""
    @State private var restoring = false
    @FocusState private var focused: Bool

    static let installGuide = URL(string: "https://github.com/Sh1d0w/switchboard-core/blob/main/docs/site/getting-started/install.md")!
    static let networksGuide = URL(string: "https://github.com/Sh1d0w/switchboard-core/blob/main/docs/site/how-to/networks.md")!

    var body: some View {
        ScrollView {
            Group {
                if restoring {
                    WelcomeRestoreView { restoring = false }
                        .transition(.move(edge: .trailing).combined(with: .opacity))
                } else {
                    choose
                        .transition(.move(edge: .leading).combined(with: .opacity))
                }
            }
            .frame(maxWidth: 540)
            .padding(.horizontal, 32)
            .padding(.vertical, 48)
            .frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
        .background(.background)
        .animation(.smooth(duration: 0.3), value: restoring)
    }

    private var choose: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 10) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .frame(width: 72, height: 72)
                    .accessibilityHidden(true)
                Text("Where should Switchboard run?")
                    .font(.largeTitle.weight(.semibold))
                Text("Its control plane keeps your projects, chats, keys and memory, and runs the agents. This app shows it; phones and other computers can connect to the same one and pick up where you left off.")
                    .font(.title3)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            // ---- connect to one already running ----
            VStack(alignment: .leading, spacing: 12) {
                Label {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("I already have one running").font(.headline)
                        Text("Connect to a Switchboard on another machine on your mesh (Tailscale, Headscale, WireGuard…). Nothing runs here but this app.")
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                } icon: {
                    Image(systemName: "server.rack").foregroundStyle(.tint).font(.title2)
                }
                HStack(spacing: 8) {
                    TextField("Server address", text: $address,
                              prompt: Text("Server address, e.g. box.your-tailnet.ts.net or http://10.8.0.1:7777"))
                        .textFieldStyle(.roundedBorder)
                        .controlSize(.large)
                        .focused($focused)
                        .onSubmit { connect() }
                        .onChange(of: address) { error = "" }
                        .disabled(busy)
                    Button {
                        connect()
                    } label: {
                        if busy { ProgressView().controlSize(.small).frame(width: 60) } else { Text("Connect").frame(minWidth: 60) }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .keyboardShortcut(.defaultAction)
                    .disabled(busy || address.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                if !error.isEmpty {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(16)
            .background(.background.secondary, in: RoundedRectangle(cornerRadius: 12))

            // ---- no server yet: how to run one ----
            VStack(alignment: .leading, spacing: 10) {
                Label {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("No server yet?").font(.headline)
                        Text("The control plane runs on Linux with systemd and Docker: a server, a VM or a spare computer on your mesh. This Mac app connects to it; it doesn't run one itself.")
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                } icon: {
                    Image(systemName: "terminal").foregroundStyle(.secondary).font(.title2)
                }
                Text("Put a release's swbctl on the server and run its setup there. It installs what's missing, starts the service and makes it reachable on your network only:")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                WelcomeCommand(text: "./swbctl-linux-amd64 setup server --here --network tailscale")
                Text("Then connect above to the address it prints.")
                    .foregroundStyle(.secondary)
                HStack(spacing: 16) {
                    Button { store.openLink(Self.installGuide) } label: { Label("Install guide", systemImage: "book") }
                    Button { store.openLink(Self.networksGuide) } label: { Label("Choose the server's network", systemImage: "network") }
                }
                .buttonStyle(.link)
            }
            .padding(16)
            .background(.background.secondary, in: RoundedRectangle(cornerRadius: 12))

            HStack {
                Text("You can change this later in Settings → Server.")
                    .font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button {
                    restoring = true
                } label: {
                    Label("Restore from a backup", systemImage: "clock.arrow.circlepath")
                }
                .buttonStyle(.link)
                .disabled(busy)
            }
        }
        .onAppear { focused = true }
    }

    /// The address rules (SRV-009), then a look at /health before it's saved: plain http to a
    /// public address is refused; to a name, only when every address it resolves to is a mesh
    /// one, and then nothing is sent until the question in the main window is answered.
    private func connect() {
        guard !busy else { return }
        error = ""
        guard let s = ServerAddress.normalize(address), let url = URL(string: s) else {
            error = ServerAddress.invalidMessage; return
        }
        let host = url.host(percentEncoded: false) ?? s
        busy = true
        Task {
            defer { busy = false }
            switch ServerAddress.check(url) {
            case .refused:
                error = ServerAddress.refusedMessage(host)
            case .resolve:
                do {
                    let addrs = try await ServerAddress.resolve(host)
                    guard ServerAddress.allMesh(addrs) else { error = ServerAddress.refusedMessage(host); return }
                    store.chooseServer(s)  // (the main window asks "Connect anyway?" before anything is sent)
                } catch {
                    self.error = error.localizedDescription
                }
            case .fine:
                let c = APIClient(base: url)
                do {
                    try await c.prepare(confirmedName: false)
                    _ = try await c.call("GET", "/health", timeout: 10)
                    c.abortAll()
                    store.chooseServer(s)
                } catch let e as AppError where e.status == 401 {
                    error = "That server runs an older Switchboard: set it up again (swbctl setup server --here on the server)."
                } catch {
                    self.error = "Couldn't reach \(s): \(error.localizedDescription)"
                }
            }
        }
    }
}

/// A command to copy, in a monospaced well.
struct WelcomeCommand: View {
    let text: String
    @State private var copied = false

    var body: some View {
        HStack(spacing: 8) {
            Text(text)
                .font(.system(.callout, design: .monospaced))
                .textSelection(.enabled)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 4)
            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
                copied = true
                Task { try? await Task.sleep(for: .seconds(1.5)); copied = false }
            } label: {
                Image(systemName: copied ? "checkmark" : "doc.on.doc")
                    .contentTransition(.symbolEffect(.replace))
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Copy the command")
            .help("Copy the command")
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
    }
}
