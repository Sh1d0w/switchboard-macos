import AppKit
import SwiftUI

// MARK: - The gate: claim or pair (SRV-016)

/// Shown in place of everything else while the server refuses this app: claim a server with no
/// device yet with its bootstrap secret, or pair with a code from an Owner device.
struct SecurityGateView: View {
    @Environment(AppStore.self) private var store
    let gate: SecurityGate
    @State private var secret = ""
    @State private var code = ""
    @State private var useSecret = false

    private var claiming: Bool {
        if case .claim = gate { return true }
        return useSecret
    }
    private var signedOut: Bool { gate.note == SecurityGate.signedOut }
    private var host: String { store.client?.displayHost ?? store.serverURL ?? "the server" }

    var body: some View {
        let sec = store.sec
        VStack(spacing: 0) {
            Spacer()
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 12) {
                    IconTile(symbol: claiming ? "key.fill" : "lock.shield", color: .sbIndigo, size: 36)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(claiming ? "Claim this server" : signedOut ? "This device was signed out" : "Pair this app")
                            .font(.title2.weight(.semibold))
                        Text(host).font(.callout.monospaced()).foregroundStyle(.secondary)
                    }
                }
                Text(claiming
                     ? "This server has no device yet. This app becomes its first device — the Owner: it manages the server, its other devices and the confirmations."
                     : signedOut ? SecurityGate.signedOut
                     : "Enter the code an Owner device gave you: Settings → Security → Add a device on that device. A code works once, for ten minutes.")
                    .fixedSize(horizontal: false, vertical: true)
                    .foregroundStyle(.secondary)

                if claiming {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Bootstrap secret").font(.headline)
                        SecureField("SBO-XXXX-XXXX-XXXX-XXXX", text: $secret)
                            .textFieldStyle(.roundedBorder).font(.body.monospaced())
                            .onSubmit { go() }
                            .accessibilityLabel("Bootstrap secret")
                        Text("The server prints it at its first start and keeps it 0600 in its data directory (bootstrap-secret). It never appears in the log again. Sent to \(host).")
                            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                } else {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Pairing code").font(.headline)
                        TextField("XXXX-XXXX", text: $code)
                            .textFieldStyle(.roundedBorder).font(.title3.monospaced())
                            .onSubmit { go() }
                            .accessibilityLabel("Pairing code")
                    }
                }

                if !sec.gateError.isEmpty {
                    Label(sec.gateError, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.sbRed).font(.callout).textSelection(.enabled)
                }

                HStack {
                    if case .pair = gate, store.sec.state.claimAvailable {
                        Button(useSecret ? "Have a pairing code instead?" : "Use the bootstrap secret instead") {
                            useSecret.toggle(); sec.gateError = ""
                        }
                        .buttonStyle(.link)
                    }
                    Spacer()
                    Button("Change Server") { store.changeServer() }
                    Button(claiming ? "Claim and Continue" : "Pair") { go() }
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.defaultAction)
                        .disabled(sec.busy || (claiming ? secret.trimmingCharacters(in: .whitespaces).isEmpty : code.filter(\.isLetter).count + code.filter(\.isNumber).count < 8))
                }
                if sec.busy { ProgressView().controlSize(.small) }
                Text("This Mac pairs as “\(SecurityModel.deviceName)”. Its token is kept on this Mac, readable by you alone.")
                    .font(.caption).foregroundStyle(.tertiary)
            }
            .padding(28)
            .frame(maxWidth: 520)
            .background(.background.secondary, in: .rect(cornerRadius: 14))
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding()
    }

    private func go() {
        let s = store.sec
        Task {
            if claiming { await s.claim(secret: secret); if s.gate == nil { secret = "" } }
            else { await s.pair(code: code); if s.gate == nil { code = "" } }
        }
    }
}

// MARK: - Floating panels: the confirm dialog and approval requests

/// A small window over every other of the app's (Settings included), for the confirm dialog and
/// an approval request: they must be seen wherever the change was asked from.
@MainActor
final class FloatingPanels {
    static let shared = FloatingPanels()
    private var panels: [String: NSPanel] = [:]

    func show<V: View>(_ id: String, title: String, width: CGFloat = 480, @ViewBuilder content: () -> V) {
        let host = NSHostingController(rootView: content().environment(AppStore.shared).frame(width: width))
        if let p = panels[id] {
            p.contentViewController = host
            p.makeKeyAndOrderFront(nil)
            return
        }
        let p = NSPanel(contentRect: NSRect(x: 0, y: 0, width: width, height: 260),
                        styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
        p.title = title
        p.titlebarAppearsTransparent = true
        p.isFloatingPanel = true
        p.level = .modalPanel
        p.hidesOnDeactivate = false
        p.isReleasedWhenClosed = false
        p.contentViewController = host
        p.center()
        panels[id] = p
        NSApp.activate()
        p.makeKeyAndOrderFront(nil)
    }

    func close(_ id: String) {
        panels[id]?.close()
        panels[id] = nil
    }

    func isShown(_ id: String) -> Bool { panels[id]?.isVisible == true }
}

/// The confirm dialog: a guarded change waits here for the bootstrap secret or another Owner
/// device's approval. It never answers its own change.
struct ConfirmDialog: View {
    @Environment(AppStore.self) private var store
    @State private var secret = ""
    @State private var now = Date()
    private let tick = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        let sec = store.sec
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                IconTile(symbol: "checkmark.shield", color: .sbOrange, size: 28)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Confirm this change").font(.headline)
                    Text(sec.hold?.purpose ?? "").foregroundStyle(.secondary)
                }
            }
            if let h = sec.hold {
                HStack(spacing: 6) {
                    Text(h.method).font(.caption.monospaced().weight(.semibold))
                        .padding(.horizontal, 5).padding(.vertical, 1)
                        .background(.quaternary, in: .rect(cornerRadius: 4))
                    Text(h.path).font(.caption.monospaced()).lineLimit(2).truncationMode(.middle).textSelection(.enabled)
                }
            }
            if sec.cardID.isEmpty {
                Text("Enter the bootstrap secret to confirm with it, or ask another Owner device — the request pops up there at once. This device cannot confirm its own change.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                SecureField("Bootstrap secret", text: $secret)
                    .textFieldStyle(.roundedBorder).font(.body.monospaced())
                    .onSubmit { confirm() }
                Text("Sent to \(sec.holdHost).").font(.caption).foregroundStyle(.tertiary)
            } else {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Waiting for another Owner device to approve…").font(.callout.weight(.medium))
                }
                let left = sec.cardExpires > 0 ? max(0, Double(sec.cardExpires - store.serverNow) / 1000) : 0
                Text(left > 0 ? "It pops up on your other Owner devices. \(Self.fmt(left)) left: until one of them answers, or you cancel, this change waits."
                     : "It pops up on your other Owner devices. Until one of them answers, or you cancel, this change waits.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    .id(now)
                if sec.approversOnline == 0 {
                    Label("No other Owner device is online to see it now. Open Switchboard on one, or cancel and use the bootstrap secret.",
                          systemImage: "exclamationmark.triangle.fill")
                        .font(.callout).foregroundStyle(.sbOrange).fixedSize(horizontal: false, vertical: true)
                }
            }
            if !sec.confirmError.isEmpty {
                Label(sec.confirmError, systemImage: "xmark.octagon.fill").font(.callout).foregroundStyle(.sbRed)
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }
            HStack {
                Button("Cancel") { sec.cancelConfirm() }.keyboardShortcut(.cancelAction)
                Spacer()
                if sec.cardID.isEmpty {
                    Button("Ask Another Device") { Task { await sec.askAnotherDevice() } }
                        .disabled(sec.raising || sec.confirmBusy)
                    Button("Confirm") { confirm() }
                        .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                        .disabled(secret.trimmingCharacters(in: .whitespaces).isEmpty || sec.confirmBusy)
                }
            }
        }
        .padding(20)
        .onReceive(tick) { now = $0 }
    }

    private func confirm() {
        let s = secret
        guard !s.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        Task { await store.sec.confirmWithSecret(s); if store.sec.hold == nil { secret = "" } }
    }

    static func fmt(_ s: Double) -> String {
        let t = Int(s.rounded(.up))
        return t >= 60 ? "\(t / 60) min \(t % 60) s" : "\(t) s"
    }
}

/// Another Owner device's request, as a modal with a countdown (and a notification).
struct ApprovalRequestView: View {
    @Environment(AppStore.self) private var store
    @State private var now = Date()
    private let tick = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        let sec = store.sec
        if let card = sec.shownApprovals.first {
            let id = card["id"].string
            let ended = sec.approvalEnded[id]
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    IconTile(symbol: "person.badge.shield.checkmark", color: .sbIndigo, size: 28)
                    Text("Approve a change from \(card["device_name"].string)?").font(.headline)
                    Spacer()
                    if sec.shownApprovals.count > 1 { Text("1 of \(sec.shownApprovals.count)").font(.caption).foregroundStyle(.secondary) }
                }
                Text("The server runs it only once an Owner device approves.").font(.callout).foregroundStyle(.secondary)
                HStack(spacing: 6) {
                    Text(card["method"].string).font(.callout.monospaced().weight(.semibold))
                        .padding(.horizontal, 5).padding(.vertical, 1)
                        .background(.quaternary, in: .rect(cornerRadius: 4))
                    Text(card["path"].string).font(.callout.monospaced()).lineLimit(3).textSelection(.enabled)
                }
                if !card["purpose"].string.isEmpty {
                    Text("The requesting device says: “\(card["purpose"].string)”")
                        .font(.callout).italic().fixedSize(horizontal: false, vertical: true)
                }
                if let ended {
                    Label(ended, systemImage: "info.circle").font(.callout.weight(.medium))
                } else {
                    let left = max(0, Double(card["expires_at"].int64 - store.serverNow) / 1000)
                    Text("\(ConfirmDialog.fmt(left)) left to answer").font(.caption).foregroundStyle(.secondary).monospacedDigit().id(now)
                }
                HStack {
                    if ended != nil {
                        Spacer()
                        Button("Close") { sec.dismissApproval(id) }.keyboardShortcut(.defaultAction)
                    } else {
                        Button("Later") { sec.deferApproval(id) }.keyboardShortcut(.cancelAction)
                            .help("Put it off: it waits in the Dashboard's Needs you")
                        Spacer()
                        Button("Deny", role: .destructive) { Task { await sec.answer(id, approve: false) } }.disabled(sec.approvalBusy)
                        Button("Approve") { Task { await sec.answer(id, approve: true) } }
                            .buttonStyle(.borderedProminent).disabled(sec.approvalBusy)
                    }
                }
            }
            .padding(20)
            .onReceive(tick) { now = $0 }
        }
    }
}

/// Opens and closes the floating panels as the model's state moves.
struct SecurityPanelsDriver: View {
    @Environment(AppStore.self) private var store
    var body: some View {
        Color.clear
            .onChange(of: store.sec.hold != nil, initial: true) { _, shown in
                if shown { FloatingPanels.shared.show("confirm", title: "Confirm") { ConfirmDialog() } }
                else { FloatingPanels.shared.close("confirm") }
            }
            .onChange(of: store.sec.shownApprovals.first?["id"].string, initial: true) { _, id in
                if id != nil { FloatingPanels.shared.show("approval", title: "Approval request", width: 500) { ApprovalRequestView() } }
                else { FloatingPanels.shared.close("approval") }
            }
    }
}

// MARK: - The grace banner

/// While an upgraded server serves unpaired devices (`grace`): how long until its planned end,
/// with Open Security and (for an Owner) Enforce now.
struct GraceBanner: View {
    @Environment(AppStore.self) private var store
    @State private var askEnforce = false

    var body: some View {
        let s = store.sec.state
        if s.mode == "grace" && !s.graceExpired && store.sec.gate == nil {
            let days = s.graceUntil > 0 ? max(0, Int((Double(s.graceUntil - store.serverNow) / 86_400_000).rounded(.up))) : 0
            HStack(spacing: 10) {
                Image(systemName: "shield.lefthalf.filled").foregroundStyle(.sbOrange)
                Text(days > 0
                     ? "This server is in its grace period: devices that haven't paired are still served. \(days) day\(days == 1 ? "" : "s") until the planned end — the grace ends only when an Owner enforces it."
                     : "This server is in its grace period: devices that haven't paired are still served. Its planned end is today — the grace ends only when an Owner enforces it.")
                    .font(.callout).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                Button("Open Security") { store.settingsPane = "security"; SettingsOpener.open() }
                if store.sec.isOwner {
                    Button("Enforce Now") { askEnforce = true }
                }
            }
            .padding(.horizontal, 14).padding(.vertical, 8)
            .background(Color.sbOrange.opacity(0.12))
            .confirmationDialog("End the grace now?", isPresented: $askEnforce) {
                Button("Enforce Now", role: .destructive) { Task { await store.sec.enforce() } }
            } message: {
                Text("Every request must come from a paired device. Unpaired apps and scripts are refused from their next request on.")
            }
        }
    }
}

extension SecurityModel {
    func enforce() async {
        guard let c = store?.client else { return }
        do {
            _ = try await c.call("POST", "/auth/enforce")
            await store?.checkWhoami()
            store?.toast("Enforced: every request must come from a paired device.")
        } catch {
            store?.toast(error.localizedDescription, error: true)
        }
    }
}
