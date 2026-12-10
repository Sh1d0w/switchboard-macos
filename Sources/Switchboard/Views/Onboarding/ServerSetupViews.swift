import SwiftUI

/// "Set one up over SSH": the form, then the setup's checklist as swbctl reports it, the
/// answers it waits for (sudo password, Tailscale sign-in, Tailnet Lock), and the result.
struct RemoteSetupView: View {
    @Environment(AppStore.self) private var store
    @Bindable var setup: RemoteSetup
    let connect: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if setup.started { progress } else { form }
        }
        .padding(18)
        .cardSurface()
    }

    // MARK: Form

    private var form: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Switchboard installs itself there with your SSH key: Docker, git and the network if they're missing, then the server as a service that starts with the computer. It may ask for that computer's sudo password.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            row("SSH address") {
                TextField("SSH address", text: $setup.target, prompt: Text("me@box or box"))
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { setup.start() }
            }
            row("Its network") {
                Picker("Its network", selection: $setup.network) {
                    ForEach(RemoteSetup.Network.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }
            switch setup.network {
            case .tailscale:
                note("Tailscale is installed if needed. If the computer isn't signed in yet, you'll get a sign-in link here.", "network")
            case .headscale:
                row("Headscale server") {
                    TextField("Headscale server", text: $setup.loginServer, prompt: Text("https://hs.example.com"))
                        .textFieldStyle(.roundedBorder)
                }
            case .mesh:
                row("Mesh interface") {
                    TextField("Mesh interface", text: $setup.iface, prompt: Text("wg0")).textFieldStyle(.roundedBorder).frame(width: 120)
                }
                note("A WireGuard (or similar) mesh you run yourself. The server listens only on that interface, over plain http that the mesh encrypts.", "lock.shield")
            }
            if !setup.formProblem.isEmpty {
                Label(setup.formProblem, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.sbOrange).font(.callout)
            }
            HStack {
                note("Needs: a Linux computer with systemd (64-bit Intel/AMD or ARM) that accepts your SSH key.", "info.circle")
                Spacer()
                Button { setup.start() } label: { Label("Set Up Server", systemImage: "wand.and.stars").padding(.horizontal, 4) }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!setup.canStart)
            }
        }
    }

    /// A labelled row: the label keeps one fixed column (so it never wraps, and the rows line
    /// up), the control takes the rest.
    private func row<C: View>(_ label: String, @ViewBuilder control: () -> C) -> some View {
        HStack(spacing: 10) {
            Text(label).lineLimit(1).frame(width: 130, alignment: .leading)
            control().frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func note(_ text: String, _ symbol: String) -> some View {
        Label(text, systemImage: symbol).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    // MARK: Progress

    private var progress: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                IconTile(symbol: setup.run.finished ? "checkmark" : setup.problem.isEmpty && setup.run.error.isEmpty ? "terminal.fill" : "exclamationmark",
                         color: setup.run.finished ? .sbGreen : setup.problem.isEmpty && setup.run.error.isEmpty ? .sbPurple : .sbRed, size: 30)
                VStack(alignment: .leading, spacing: 1) {
                    Text(setup.run.finished ? "Your server is ready" : "Setting up \(setup.target)").font(.headline)
                    Text(setup.run.version.isEmpty ? "Switchboard \(SwbctlRelease.version)" : "swbctl \(setup.run.version)")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if setup.running {
                    Button("Stop", role: .cancel) { setup.cancel() }
                } else if !setup.run.finished {
                    Button("Back") { setup.reset() }
                }
            }
            VStack(alignment: .leading, spacing: 0) {
                ForEach(setup.local) { s in StepRow(title: s.title, state: s.state, text: s.text, warnings: []) }
                ForEach(setup.run.steps) { s in StepRow(title: s.title, state: s.state, text: s.text, warnings: s.warnings) }
            }
            .animation(.smooth(duration: 0.2), value: setup.run.steps)

            if setup.sudoAsked { SudoPrompt(target: setup.target) { setup.sendSudo($0) } }
            if let url = setup.run.authURL {
                callout(.sbBlue, "person.badge.key.fill", "Sign this computer in to your network",
                        "Open the link, sign in and approve the computer; the setup carries on by itself.") {
                    Button { store.openLink(url) } label: { Label("Open Sign-in Link", systemImage: "arrow.up.right.square") }
                        .buttonStyle(.borderedProminent)
                }
            }
            if let sign = setup.run.sign {
                callout(.sbOrange, "lock.shield.fill", "Tailnet Lock: sign the new computer",
                        "Run this on one of your signing devices\(sign.peer.isEmpty ? "" : " for \(sign.peer)"); the setup waits up to 30 minutes.") {
                    VStack(alignment: .leading, spacing: 8) {
                        WelcomeCommand(text: sign.command)
                        if sign.canSignHere && !sign.peer.isEmpty {
                            Button("Sign from This Computer") { setup.signHere() }
                        }
                    }
                }
            }
            if !setup.run.resultURL.isEmpty {
                callout(.sbGreen, "checkmark.seal.fill", "Ready at \(setup.run.resultURL)",
                        setup.run.network.isEmpty ? "" : "Reached over \(setup.run.network).") {
                    VStack(alignment: .leading, spacing: 8) {
                        Button { connect(setup.run.resultURL) } label: { Label("Connect", systemImage: "arrow.right.circle.fill").padding(.horizontal, 6) }
                            .buttonStyle(.borderedProminent).controlSize(.large)
                            .keyboardShortcut(.defaultAction)
                        ForEach(Array(setup.run.next.enumerated()), id: \.offset) { _, n in
                            VStack(alignment: .leading, spacing: 4) {
                                Text(n.title).font(.callout)
                                if !n.command.isEmpty { WelcomeCommand(text: n.command) }
                            }
                        }
                    }
                }
            }
            let problem = setup.run.error.isEmpty ? setup.problem : setup.run.error
            if !problem.isEmpty {
                callout(.sbRed, "exclamationmark.triangle.fill", "The setup stopped", problem) {
                    HStack {
                        Button { setup.start() } label: { Label(setup.run.resumable ? "Continue" : "Try Again", systemImage: "arrow.clockwise") }
                        Button("Change Settings") { setup.reset() }
                    }
                }
            }
        }
    }

    private func callout<A: View>(_ tint: Color, _ symbol: String, _ title: String, _ text: String, @ViewBuilder actions: () -> A) -> some View {
        HStack(alignment: .top, spacing: 12) {
            SoftIcon(symbol: symbol, color: tint, size: 32)
            VStack(alignment: .leading, spacing: 6) {
                Text(title).font(.headline)
                if !text.isEmpty {
                    Text(text).foregroundStyle(.secondary).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                }
                actions()
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .cardSurface(radius: 12, tint: tint, stroke: tint.opacity(0.35))
        .transition(.opacity.combined(with: .scale(scale: 0.98)))
    }
}

/// One line of the checklist.
private struct StepRow: View {
    let title: String
    let state: String
    let text: String
    let warnings: [String]

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Group {
                switch state {
                case "run": ProgressView().controlSize(.small)
                case "ok": Image(systemName: "checkmark.circle.fill").foregroundStyle(.white, .sbGreen)
                case "skip": Image(systemName: "minus.circle.fill").foregroundStyle(.white, .gray)
                case "fail": Image(systemName: "xmark.circle.fill").foregroundStyle(.white, .sbRed)
                default: Image(systemName: "circle.dashed").foregroundStyle(.tertiary)
                }
            }
            .font(.system(size: 15))
            .frame(width: 18, height: 18)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).fontWeight(state == "run" ? .semibold : .regular)
                    .foregroundStyle(state == "wait" ? .secondary : .primary)
                if !text.isEmpty {
                    Text(text).font(.caption).foregroundStyle(.secondary).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                }
                ForEach(warnings, id: \.self) { w in
                    Label(w, systemImage: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(.sbOrange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 6)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(title), \(state == "run" ? "in progress" : state == "ok" ? "done" : state == "fail" ? "failed" : state == "skip" ? "skipped" : "waiting")")
    }
}

/// The computer's sudo password: sent once on the SSH session's stdin and never kept.
private struct SudoPrompt: View {
    let target: String
    let send: (String) -> Void
    @State private var password = ""

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            SoftIcon(symbol: "key.fill", color: .sbOrange, size: 32)
            VStack(alignment: .leading, spacing: 8) {
                Text("\(target) needs its sudo password").font(.headline)
                Text("To install what's missing. It goes to that computer over SSH and isn't stored.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                HStack {
                    SecureField("Password", text: $password).textFieldStyle(.roundedBorder).frame(maxWidth: 260)
                        .onSubmit(submit)
                    Button("Continue", action: submit).buttonStyle(.borderedProminent).disabled(password.isEmpty)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .cardSurface(radius: 12, tint: .sbOrange, stroke: Color.sbOrange.opacity(0.35))
    }

    private func submit() {
        guard !password.isEmpty else { return }
        send(password)
        password = ""
    }
}

/// "Set it up by hand": where swbctl comes from, how to check it, and the command to run.
struct ManualSetupView: View {
    @Environment(AppStore.self) private var store
    let goConnect: () -> Void
    @State private var arch = "amd64"
    @State private var network: RemoteSetup.Network = .tailscale

    var body: some View {
        let file = SwbctlRelease.assetName(arch)
        let sha = SwbctlRelease.assets[arch]?.sha256 ?? ""
        VStack(alignment: .leading, spacing: 18) {
            Text("The server runs on Linux with systemd: a home server, a VM or a cloud box. Run these on that computer, in a terminal or over SSH.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Text("Its processor").font(.callout)
                Picker("Its processor", selection: $arch) {
                    Text("Intel / AMD (x86_64)").tag("amd64")
                    Text("ARM (aarch64)").tag("arm64")
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
                Spacer()
                Text("uname -m tells you").font(.caption).foregroundStyle(.secondary)
            }
            step(1, "Download swbctl \(SwbctlRelease.version)",
                 "Switchboard's one tool: the server, the machines' service and the command line. From the release on GitHub:") {
                WelcomeCommand(text: "curl -fLO \(SwbctlRelease.url(arch).absoluteString)")
                Button { store.openLink(SwbctlRelease.releasePage) } label: { Label("Open the release page", systemImage: "arrow.up.right.square") }
                    .buttonStyle(.link).font(.callout)
            }
            step(2, "Check it and make it runnable", "The checksum must say OK; if it doesn't, delete the file and download it again.") {
                WelcomeCommand(text: "echo \"\(sha)  \(file)\" | sha256sum -c - && chmod +x \(file)")
            }
            step(3, "Set the server up", "It installs what's missing (Docker, git, the network), starts the server as a service and prints its address. It may ask for your sudo password.") {
                Picker("Network", selection: $network) {
                    ForEach(RemoteSetup.Network.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
                WelcomeCommand(text: command(file))
                Button { store.openLink(WelcomeView.networksGuide) } label: { Label("Which network should I choose?", systemImage: "network") }
                    .buttonStyle(.link).font(.callout)
            }
            step(4, "Connect", "Enter the address it printed (https://…ts.net on Tailscale).") {
                Button("Connect to My Server…", action: goConnect)
            }
            Button { store.openLink(WelcomeView.installGuide) } label: { Label("The full install guide", systemImage: "book") }
                .buttonStyle(.link)
        }
        .padding(18)
        .cardSurface()
    }

    private func command(_ file: String) -> String {
        switch network {
        case .tailscale: return "./\(file) setup server --here --network tailscale"
        case .headscale: return "./\(file) setup server --here --network headscale --login-server https://hs.example.com"
        case .mesh: return "./\(file) setup server --here --network mesh --iface wg0"
        }
    }

    private func step<C: View>(_ n: Int, _ title: String, _ text: String, @ViewBuilder content: () -> C) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text("\(n)")
                .font(.system(.callout, design: .rounded).weight(.bold))
                .foregroundStyle(.white)
                .frame(width: 24, height: 24)
                .background(Color.sbOrange.gradient, in: Circle())
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 6) {
                Text(title).font(.headline)
                Text(text).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                content()
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Step \(n): \(title)")
    }
}
