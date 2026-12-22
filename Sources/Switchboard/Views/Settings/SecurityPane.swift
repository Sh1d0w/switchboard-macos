import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Settings → Security (SRV-016): the server's mode, this device, and for an Owner the devices,
/// pairing codes, recent confirmations, machine tokens, the vault key and the audit log.
struct SecurityPane: View {
    @Environment(AppStore.self) private var store
    @State private var err = ""
    @State private var codeScope = "device"
    @State private var codeApprove = false
    @State private var busy = false
    @State private var askSignOut = false
    @State private var signOutNetwork = ""
    @State private var askEnforce = false
    @State private var rotated: (machine: String, token: String)? = nil
    @State private var vaultNote = ""
    @State private var renaming: String? = nil
    @State private var newName = ""

    private var sec: SecurityModel { store.sec }

    var body: some View {
        Form {
            if !err.isEmpty { Section { ErrorLine(text: $err) } }
            modeSection
            thisDeviceSection
            if sec.isOwner {
                devicesSection
                addDeviceSection
                confirmationsSection
                machinesSection
                vaultSection
                auditSection
            } else if sec.state.checks {
                Section {
                    Text("Only an Owner device can manage devices, confirmations, machine tokens, the vault key and the audit log. Pair this device with an Owner code, or manage them on an Owner device.")
                        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .formStyle(.grouped)
        .task {
            await store.checkWhoami()
            await sec.loadOwnerData()
        }
        .confirmationDialog(sec.isOwner && sec.devices.filter({ $0["scope"].string == "owner" && $0["revoked_at"].int64 == 0 }).count <= 1
                            ? "Sign out? This may be the server's only Owner device — the server keeps it until another Owner is paired."
                            : "Sign out? The server revokes this device's token.", isPresented: $askSignOut) {
            Button("Sign Out", role: .destructive) { signOut() }
        }
        .confirmationDialog("End the grace now?", isPresented: $askEnforce) {
            Button("Enforce Now", role: .destructive) { Task { await sec.enforce(); await sec.loadOwnerData() } }
        } message: {
            Text("Every request must come from a paired device.")
        }
        .alert("The server couldn't be reached", isPresented: Binding(get: { !signOutNetwork.isEmpty }, set: { if !$0 { signOutNetwork = "" } })) {
            Button("Forget on This Device Only", role: .destructive) { sec.forgetHere() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The server still honours this device's token. Forgetting it here signs this app out, but an Owner device has to revoke the token on the server. (\(signOutNetwork))")
        }
    }

    // MARK: Mode

    private var modeSection: some View {
        let s = sec.state
        let days = s.graceUntil > 0 ? max(0, Int((Double(s.graceUntil - store.serverNow) / 86_400_000).rounded(.up))) : 0
        return Section {
            LabeledContent("This server") {
                switch s.mode {
                case "enforced": Label("Enforced", systemImage: "lock.shield.fill").foregroundStyle(.sbGreen)
                case "grace": Label(s.graceExpired ? "Grace period — past its planned end, not enforced yet" : "Grace period — \(days) day\(days == 1 ? "" : "s") left",
                                    systemImage: "shield.lefthalf.filled").foregroundStyle(.sbOrange)
                case "optional": Label("Optional — not claimed yet", systemImage: "shield").foregroundStyle(.sbOrange)
                case "locked": Label("Locked — no device yet", systemImage: "lock.fill")
                default: Label("No device auth", systemImage: "shield.slash").foregroundStyle(.secondary)
                }
            }
            Text(Self.modeText(s, until: s.graceUntil > 0 ? Fmt.when(s.graceUntil) : ""))
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if s.checks {
                Text("The riskiest changes wait for a confirmation: the bootstrap secret, or a card another Owner device answers. A card pops up on the other Owner devices at once; this device never answers its own.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if sec.isOwner && (s.mode == "grace" || s.mode == "optional") {
                LabeledContent("End the grace") { Button("Enforce Now") { askEnforce = true } }
            }
        } header: { Text("Security") }
    }

    static func modeText(_ s: SecurityState, until: String) -> String {
        switch s.mode {
        case "enforced": return "Every device that talks to this server is paired; the routes that hand over the server or its secrets need an Owner, and the riskiest a confirmation."
        case "grace": return "Devices that haven't paired are still served. The planned end is \(until.isEmpty ? "not set" : until) — the grace ends only when an Owner enforces it, not by the date passing."
        case "optional": return "Unpaired requests are served and logged, until the server is claimed — then a 14-day grace starts."
        case "locked": return "The server answers nothing until its first device claims it with the bootstrap secret."
        default: return "This server doesn't check devices — update it to use device security."
        }
    }

    // MARK: This device

    @ViewBuilder private var thisDeviceSection: some View {
        if sec.state.checks {
            Section("This device") {
                if let d = sec.device {
                    LabeledContent("This app: \(d.name.isEmpty ? SecurityModel.deviceName : d.name)") {
                        Tag(text: sec.isOwner ? "Owner" : "Device", color: sec.isOwner ? .sbIndigo : .secondary)
                    }
                    if d.caps.contains("approve") { Text("Can answer approvals").font(.caption).foregroundStyle(.secondary) }
                    LabeledContent("Sign out") {
                        Button("Sign Out…", role: .destructive) { askSignOut = true }
                    }
                } else {
                    Text(sec.state.claimAvailable
                         ? "This app becomes the first device — the Owner. Enter the bootstrap secret the server printed at its first start (0600 in its data directory)."
                         : "This app isn't paired with this server. Pair it with a code from an Owner device.")
                        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    LabeledContent(sec.state.claimAvailable ? "Claim this server" : "Pair this app") {
                        Button(sec.state.claimAvailable ? "Claim…" : "Pair…") {
                            sec.gate = sec.state.claimAvailable ? .claim("") : .pair("")
                        }
                    }
                }
            }
        }
    }

    private func signOut() {
        Task {
            let r = await sec.signOut()
            guard let r else { return }
            if r.hasPrefix("network:") { signOutNetwork = String(r.dropFirst(8)) } else { err = r }
        }
    }

    // MARK: Devices

    private var devicesSection: some View {
        Section {
            if sec.devices.isEmpty {
                Text(sec.loaded ? "No devices yet — the server refuses everything until its first device claims it." : "Loading…").foregroundStyle(.secondary)
            }
            ForEach(sec.devices, id: \.self) { d in deviceRow(d) }
        } header: { Text("Devices") } footer: {
            Text("Every app and machine that talks to this server, and the access it holds. Revoking signs it out at once: its stream closes, the confirmations it issued end.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private func deviceRow(_ d: JSON) -> some View {
        let id = d["id"].string
        let mine = id == sec.myDeviceID
        let owner = d["scope"].string == "owner"
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: Self.kindSymbol(d["kind"].string)).frame(width: 20).foregroundStyle(.secondary).padding(.top, 2)
            VStack(alignment: .leading, spacing: 2) {
                if renaming == id {
                    TextField("Name", text: $newName).textFieldStyle(.roundedBorder).frame(maxWidth: 260)
                        .onSubmit { Task { await patch(id, ["name": .string(Fmt.cleanName(newName))]); renaming = nil } }
                        .onExitCommand { renaming = nil }
                } else {
                    HStack(spacing: 6) {
                        Text(d["name"].string.isEmpty ? id : d["name"].string).fontWeight(.medium)
                        Tag(text: owner ? "Owner" : "Device", color: owner ? .sbIndigo : .secondary)
                        if mine { Tag(text: "this device", color: .sbGreen) }
                        if d["caps"].strings.contains("approve") { Tag(text: "can answer approvals", color: .sbTeal) }
                    }
                }
                Text("Paired \(Fmt.when(d["created"].int64)) · last seen \(d["last_seen"].int64 > 0 ? Fmt.ago(d["last_seen"].int64) : "never")")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Menu {
                Button("Rename…") { newName = d["name"].string; renaming = id }
                if owner {
                    Button("Make a Device") { Task { await patch(id, ["scope": "device"]) } }
                } else {
                    Button("Make an Owner") { Task { await patch(id, ["scope": "owner"]) } }
                    if d["caps"].strings.contains("approve") {
                        Button("Stop Answering Approvals") { Task { await patch(id, ["caps": .array(d["caps"].strings.filter { $0 != "approve" }.map { .string($0) })]) } }
                    } else {
                        Button("Let It Answer Approvals") { Task { await patch(id, ["caps": .array((d["caps"].strings + ["approve"]).map { .string($0) })]) } }
                    }
                }
                if !mine {
                    Divider()
                    Button("Revoke \(d["name"].string)", role: .destructive) { Task { await revoke(id) } }
                }
            } label: { Image(systemName: "ellipsis.circle") }
                .menuStyle(.borderlessButton).fixedSize().accessibilityLabel("Actions for \(d["name"].string)")
        }
    }

    static func kindSymbol(_ k: String) -> String {
        switch k {
        case "android", "phone": return "iphone"
        case "mac": return "laptopcomputer"
        case "desktop": return "desktopcomputer"
        case "cli", "swbctl": return "terminal"
        default: return "display"
        }
    }

    private func patch(_ id: String, _ body: [String: JSON]) async {
        guard let c = store.client else { return }
        err = ""
        do {
            _ = try await c.confirmed("PATCH", "/auth/devices/\(id)", body: .object(body), purpose: "Change a device's access")
            await store.checkWhoami()
        } catch let e as AppError where e.status == 409 && e.body["error"].string != "last_owner" {
            err = (e.body["detail"].stringOrNil ?? e.localizedDescription) + " Read the devices again and retry."
        } catch {
            err = (error as? AppError)?.body["detail"].stringOrNil ?? error.localizedDescription
        }
        await sec.loadOwnerData()
    }

    private func revoke(_ id: String) async {
        guard let c = store.client else { return }
        err = ""
        do {
            _ = try await c.confirmed("POST", "/auth/devices/\(id)/revoke", purpose: "Revoke a device")
        } catch {
            err = (error as? AppError)?.body["detail"].stringOrNil ?? error.localizedDescription
        }
        await sec.loadOwnerData()
    }

    // MARK: Add a device

    private var addDeviceSection: some View {
        Section {
            if sec.pairCode.exists, sec.pairCode["expires_at"].int64 > store.serverNow {
                let p = sec.pairCode
                VStack(alignment: .leading, spacing: 6) {
                    Text(Self.spaced(p["code"].string)).font(.system(size: 28, weight: .semibold, design: .monospaced)).textSelection(.enabled)
                    Text("\(p["scope"].string == "owner" ? "Owner" : "Device") access\(p["caps"].strings.contains("approve") ? " · can answer approvals" : "") · expires \(Fmt.when(p["expires_at"].int64)). Shown here only until it expires or is spent.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Button("Done") { sec.pairCode = .null }
            } else {
                Picker("Access", selection: $codeScope) {
                    Text("Device").tag("device")
                    Text("Owner").tag("owner")
                }
                .pickerStyle(.segmented)
                if codeScope == "device" {
                    Toggle(isOn: $codeApprove) {
                        Text("Can answer approvals")
                        Text("Answering approvals lets the paired device approve the server's asks — push and pull-request grants. Off unless you need it.")
                    }
                }
                LabeledContent {
                    Button("Create Code") { Task { await makeCode() } }.disabled(busy)
                } label: {
                    Text("Add a device")
                    Text("A single-use code, valid for ten minutes. The device pairs itself with the access chosen here — it can't ask for more.")
                }
            }
        } header: { Text("Add a device") }
    }

    static func spaced(_ code: String) -> String {
        code.count == 8 ? String(code.prefix(4)) + "-" + String(code.suffix(4)) : code
    }

    private func makeCode() async {
        guard let c = store.client else { return }
        busy = true; err = ""
        defer { busy = false }
        var body: [String: JSON] = ["scope": .string(codeScope), "minutes": 10]
        body["caps"] = codeScope == "device" && codeApprove ? ["approve"] : .array([])
        do {
            sec.pairCode = try await c.confirmed("POST", "/auth/pair/code", body: .object(body),
                                                 purpose: codeScope == "owner" ? "Create an Owner pairing code" : "Create a pairing code")
        } catch {
            err = error.localizedDescription
        }
    }

    // MARK: Confirmations

    private var confirmationsSection: some View {
        Section("Recent confirmations") {
            if sec.confirmations.isEmpty {
                Text("No confirmations yet — they show here, newest first.").foregroundStyle(.secondary)
            }
            ForEach(Array(sec.confirmations.prefix(20)), id: \.self) { c in
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(c["method"].string) \(c["path"].string)").font(.callout.monospaced()).lineLimit(1).truncationMode(.middle)
                        if !c["purpose"].string.isEmpty {
                            Text("The requesting device says: \(c["purpose"].string)").font(.caption).foregroundStyle(.secondary)
                        }
                        Text("Raised by \(sec.name(of: c["device_id"].string)) · \(Fmt.ago(c["created"].int64))")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Tag(text: Self.cardStatus(c["status"].string), color: Self.cardColor(c["status"].string))
                    if c["status"].string == "pending" && c["device_id"].string != sec.myDeviceID {
                        Button("Review") { Task { await sec.loadApprovals() } }
                    }
                }
            }
        }
    }

    static func cardStatus(_ s: String) -> String {
        ["pending": "waiting", "issued": "issued", "approved": "approved", "denied": "denied",
         "expired": "expired", "used": "used", "cancelled": "cancelled"][s] ?? s
    }
    static func cardColor(_ s: String) -> Color {
        switch s {
        case "pending": return .sbOrange
        case "approved", "used": return .sbGreen
        case "denied": return .sbRed
        default: return .secondary
        }
    }

    // MARK: Machine tokens

    private var machinesSection: some View {
        Section {
            let ms = store.machines
            if ms.isEmpty { Text("No machines yet.").foregroundStyle(.secondary) }
            ForEach(ms) { m in
                let issued = m.raw["token_issued"].int64
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(m.displayName).fontWeight(.medium)
                        Text(issued > 0 ? "Token issued \(Fmt.when(issued))" : "Token age unknown — rotating starts its 90 days")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    ArmedButton(title: "Rotate", armed: "Rotate? Its token ends at once") { Task { await rotate(m) } }
                        .help("The old token ends at once — the machine waits with its work until it has the new one")
                }
            }
            if let r = rotated {
                VStack(alignment: .leading, spacing: 6) {
                    CopyRow(label: "New token", value: r.token)
                    Text("Shown once — the old token ended when you rotated. On \(r.machine), put this one in SB_TOKEN in the env file of the user its service runs as: ~/.config/switchboard-machine/env (or $XDG_CONFIG_HOME/switchboard-machine/env), or in the file its SB_TOKEN_FILE names, then restart its service.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Button("Done") { rotated = nil }
                }
            }
        } header: { Text("Machine tokens") } footer: {
            Text("A machine's token lives 90 days. Rotating ends the old one at once: the new one has to be put on the machine by hand (its token file), or the machine re-enrolled. Until then the machine waits with its work intact.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func rotate(_ m: Machine) async {
        guard let c = store.client else { return }
        err = ""
        do {
            let j = try await c.confirmed("POST", "/machines/\(m.id)/rotate", purpose: "Rotate a machine's token")
            rotated = (m.displayName, j["token"].string)
            await store.loadMachines()
        } catch {
            err = error.localizedDescription
        }
    }

    // MARK: Vault key

    private var vaultSection: some View {
        let v = sec.vault
        return Section {
            if !sec.vaultError.isEmpty {
                Text(sec.vaultError).foregroundStyle(.sbRed).font(.callout)
            } else if !v.exists {
                Text("No vault key yet").foregroundStyle(.secondary)
            } else {
                LabeledContent("Key \(String(v["key_id"].string.prefix(16)))") {
                    if v["rotating"].bool { Tag(text: "rotating", color: .sbOrange) }
                }
                Text(v["exported_at"].int64 > 0
                     ? "Exported \(Fmt.when(v["exported_at"].int64)) · \(v["old_keys"].int) old key\(v["old_keys"].int == 1 ? "" : "s") kept"
                     : "Never exported. Export it and keep the file apart from your backups.")
                    .font(.callout).foregroundStyle(v["exported_at"].int64 > 0 && !v["exported_stale"].bool ? Color.secondary : Color.sbOrange)
                if v["exported_stale"].bool {
                    Text("The last export was under a key rotated away since: it can't restore later backups. Export again.")
                        .font(.caption).foregroundStyle(.sbOrange)
                }
                if !vaultNote.isEmpty { Text(vaultNote).font(.callout).foregroundStyle(.sbGreen) }
                LabeledContent {
                    Button("Export Key File…") { Task { await exportVault() } }.disabled(busy)
                } label: {
                    Text("Export the vault key")
                    Text("A .sbvk file with the key in use and the retired ones. Keep it offline, apart from the backups: a restore asks for it.")
                }
                LabeledContent {
                    ArmedButton(title: "Rotate Key…", armed: "Rotate? Old backups need the old keys.") { Task { await rotateVault() } }
                } label: {
                    Text("Rotate the vault key")
                    Text("When a key may have leaked. Everything sealed is sealed again under the new key; the old keys stay for the old backups.")
                }
            }
        } header: { Text("Vault key") } footer: {
            Text("The server's vault key, kept apart from backups: exports and restores are gated on it. Rotate it when a key may have leaked; old keys stay for decrypting old backups.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func exportVault() async {
        guard let c = store.client else { return }
        busy = true; err = ""; vaultNote = ""
        defer { busy = false }
        do {
            if let name = try await VaultExport.run(c, sec: sec) { vaultNote = "Vault key saved to \(name)" }
        } catch {
            err = (error as? AppError)?.body["detail"].stringOrNil ?? error.localizedDescription
        }
    }

    private func rotateVault() async {
        guard let c = store.client else { return }
        busy = true; err = ""; vaultNote = ""
        defer { busy = false }
        do {
            let j = try await c.confirmed("POST", "/vault/rotate", body: .object([:]), purpose: "Rotate the vault key")
            vaultNote = "Rotated to \(String(j["key_id"].string.prefix(16))) — export the key file now to keep the new key."
            await sec.loadOwnerData()
        } catch {
            err = error.localizedDescription
        }
    }

    // MARK: Audit

    private var auditSection: some View {
        Section {
            if sec.audit.isEmpty { Text("Nothing logged yet.").foregroundStyle(.secondary) }
            ForEach(Array(sec.audit.prefix(60).enumerated()), id: \.offset) { _, a in
                HStack(alignment: .firstTextBaseline) {
                    Text(Fmt.ago(a["ts"].int64 > 0 ? a["ts"].int64 : a["created"].int64)).font(.caption).foregroundStyle(.secondary).frame(width: 96, alignment: .leading)
                    Text(Self.auditLine(a, name: sec.name(of:))).font(.callout).frame(maxWidth: .infinity, alignment: .leading)
                    Text(a["device_id"].string.isEmpty ? "the server" : sec.name(of: a["device_id"].string)).font(.caption).foregroundStyle(.secondary)
                    let o = a["outcome"].string
                    Tag(text: Self.outcome(o), color: o.hasPrefix("denied") || o.hasPrefix("refused") ? .sbRed : (o == "ok" || o == "served") ? .sbGreen : .secondary)
                }
            }
        } header: { Text("Audit log") } footer: {
            Text("Every pairing, revocation, confirmation and unpaired request, newest first.").font(.caption).foregroundStyle(.secondary)
        }
    }

    static func auditLine(_ a: JSON, name: (String) -> String) -> String {
        let act = a["action"].string
        let map = ["claim": "claimed the server", "pair": "paired", "revoke": "revoked a device", "confirm_issue": "confirmed a change",
                   "confirm_answer": "answered a confirmation", "confirm_cancel": "cancelled a confirmation", "auth": "changed the security mode",
                   "pair_code": "generated a pairing code", "device_update": "renamed or rescoped a device", "machine": "rotated a machine token",
                   "vault": "changed the vault key", "unpaired_optional": "unpaired request (optional mode)", "unpaired_grace": "unpaired request (grace)"]
        var s = map[act] ?? act
        let t = a["target"].string
        if !t.isEmpty {
            if act == "device_update" { s += " · " + name(t) }
            else if act.hasPrefix("confirm") || ["revoke", "auth", "pair_code", "machine", "vault"].contains(act) { s += " · " + t }
        }
        return s
    }

    static func outcome(_ o: String) -> String {
        if let w = ["ok": "done", "denied": "denied", "approved": "approved", "served": "served", "minted": "new secret minted", "rotated": "rotated"][o] { return w }
        if o.hasPrefix("refused") {
            let rest = o.dropFirst("refused".count).drop { $0 == " " || $0 == "(" }
            return "refused: \(rest)"
        }
        return o
    }
}
