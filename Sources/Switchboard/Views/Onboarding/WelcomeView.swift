import AppKit
import SwiftUI

/// First launch: where the control plane runs. Everything (projects, chats, keys, memory) lives
/// there; this app only connects to it, so nothing else shows until it's connected (SRV-001).
/// Three ways in: set one up on a Linux computer over SSH (the pinned swbctl release, run
/// there), connect to one already running, or set it up by hand from the instructions here.
struct WelcomeView: View {
    @Environment(AppStore.self) private var store
    @State private var address = ""
    @State private var busy = false
    @State private var error = ""
    @State private var restoring = false
    @State private var way: Way = .ssh
    @State private var setup = RemoteSetup()
    @FocusState private var focused: Bool

    enum Way: Hashable { case ssh, connect, manual }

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
            .frame(maxWidth: 640)
            .padding(.horizontal, 32)
            .padding(.vertical, 44)
            .frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
        .accentBackdrop(height: 420)
        .background(.background)
        .animation(.smooth(duration: 0.3), value: restoring)
        .animation(.smooth(duration: 0.25), value: way)
    }

    private var choose: some View {
        VStack(alignment: .leading, spacing: 22) {
            hero
            HStack(alignment: .top, spacing: 10) {
                OnbChoiceCard(symbol: "terminal.fill", title: "Set one up over SSH",
                              text: "On a Linux computer you can reach with your SSH key. Recommended.",
                              on: way == .ssh, tint: .sbPurple) { way = .ssh }
                OnbChoiceCard(symbol: "server.rack", title: "Connect to my server",
                              text: "One already running on your mesh.",
                              on: way == .connect, tint: .sbBlue) { way = .connect }
                OnbChoiceCard(symbol: "book.pages.fill", title: "Set it up by hand",
                              text: "Download swbctl and run it on the server yourself.",
                              on: way == .manual, tint: .sbOrange) { way = .manual }
            }
            .fixedSize(horizontal: false, vertical: true)

            Group {
                switch way {
                case .ssh: RemoteSetupView(setup: setup) { url in address = url; way = .connect; connect() }
                case .connect: connectCard
                case .manual: ManualSetupView { way = .connect }
                }
            }
            .transition(.opacity.combined(with: .move(edge: .bottom)))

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
                .disabled(busy || setup.running)
            }
        }
    }

    private var hero: some View {
        VStack(alignment: .leading, spacing: 10) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 84, height: 84)
                .shadow(color: .sbAccent.opacity(0.35), radius: 18, y: 6)
                .accessibilityHidden(true)
            Text("Welcome to Switchboard")
                .font(.system(size: 34, weight: .bold, design: .rounded))
            Text("Run a team of AI agents on your own machines. First, where should its control plane run? It keeps your projects, chats, keys and memory, and runs the agents; this app, your phone and other computers all connect to it.")
                .font(.title3)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var connectCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Connect to a Switchboard on another machine on your mesh (Tailscale, Headscale, WireGuard…). Nothing runs here but this app.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                TextField("Server address", text: $address,
                          prompt: Text("e.g. box.your-tailnet.ts.net or http://10.8.0.1:7777"))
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
                    .foregroundStyle(.sbRed)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(18)
        .cardSurface()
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
        HStack(alignment: .top, spacing: 8) {
            Text(text)
                .font(.system(.callout, design: .monospaced))
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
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
        .padding(.horizontal, 12).padding(.vertical, 9)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}
