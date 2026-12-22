import SwiftUI

/// First launch → Restore from a backup (BACK-002): a new, empty Switchboard already running on
/// the mesh takes a backup's place, then this app connects to it. The server does the work (it
/// downloads, checks every file and swaps it in); this only asks and shows. (The desktop can
/// also start one on this computer first; that needs a local swbctl, which macOS hasn't.)
struct WelcomeRestoreView: View {
    @Environment(AppStore.self) private var store
    let back: () -> Void

    enum Step { case access, storage, pick, progress, done, vaultMismatch }

    @State private var address = ""
    @State private var target: APIClient? = nil
    @State private var targetURL = ""
    @State private var warn = ""  // plain http to a name: said once, Continue again goes on
    @State private var warned = ""
    @State private var step: Step = .storage
    @State private var busy = false
    @State private var err = ""

    // the storage (S3) and the backup key
    @State private var endpoint = ""
    @State private var region = ""
    @State private var bucket = ""
    @State private var prefix = ""
    @State private var accessKey = ""
    @State private var secretKey = ""
    @State private var pathStyle = false
    @State private var key = ""
    @State private var showKey = false

    @State private var backups: [JSON] = []
    @State private var picked = ""
    @State private var schema = 0
    @State private var job: JSON = .null
    @State private var poll: Task<Void, Never>? = nil
    // device auth on the server restored into (SRV-016)
    @State private var claim = false
    @State private var accessNote = ""
    @State private var vaultTyped = ""
    @State private var vaultFile = ""
    @State private var vaultText = ""
    @State private var mismatch = ""
    @State private var restarted = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if step != .progress && step != .done && step != .access {
                Button {
                    if target != nil { target = nil; targetURL = ""; reset() } else { back() }
                } label: {
                    Label(target != nil ? "Somewhere else" : "Back", systemImage: "chevron.backward")
                }
                .buttonStyle(.link)
            }
            Image(systemName: "clock.arrow.circlepath")
                .font(.system(size: 30, weight: .medium))
                .foregroundStyle(.tint)
                .frame(width: 56, height: 56)
                .background(.tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 14))
                .accessibilityHidden(true)
            Text("Restore from a backup").font(.largeTitle.weight(.semibold))
            Text("A new Switchboard takes the place of the one you lost: projects, chats, memory, artifacts, settings, model keys and Git connections come back as they were at the backup.")
                .font(.title3).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if target == nil {
                whereStep
            } else {
                Text("Restoring into \(targetURL).")
                switch step {
                case .access:
                    if let c = target {
                        ServerAccessStep(client: c, claim: claim, note: accessNote) { accessNote = ""; step = .storage }
                    }
                case .vaultMismatch:
                    VaultMismatchView(detail: mismatch, changeKey: { step = .pick; mismatch = "" }, withoutCredentials: { start(discard: true) })
                case .storage: storageStep
                case .pick: pickStep
                case .progress, .done: progressStep
                }
            }
            if !err.isEmpty {
                Label(err, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.sbRed).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .onDisappear { poll?.cancel() }
    }

    // MARK: - Where it runs

    private var whereStep: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("On a server already running").font(.headline)
            Text("A new, empty Switchboard on your mesh. No server yet? Set one up first (see No server yet? on the first screen), then restore here or from its Settings → Backups.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            TextField("Server address", text: $address, prompt: Text("Server address, e.g. box.your-tailnet.ts.net or http://10.8.0.1:7777"))
                .textFieldStyle(.roundedBorder)
                .controlSize(.large)
                .onSubmit { choose() }
                .onChange(of: address) { err = "" }
            if !warn.isEmpty {
                Label(warn, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.sbYellow)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button(warn.isEmpty ? "Continue" : "Connect Anyway") { choose() }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(busy || address.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(16)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 12))
    }

    @State private var targetConfirmed = false

    private func choose() {
        err = ""
        guard let s = ServerAddress.normalize(address), let url = URL(string: s) else {
            err = "Enter the server's address, e.g. box.your-tailnet.ts.net or http://10.8.0.1:7777"; return
        }
        let again = !warn.isEmpty && warned == s
        warn = ""
        busy = true
        Task {
            defer { busy = false }
            let c = APIClient(base: url)
            do {
                try await c.prepare(confirmedName: again)
            } catch let e as APIClient.NeedsMeshConfirmation {
                warn = e.errorDescription ?? ""; warned = s; return
            } catch {
                err = error.localizedDescription; return
            }
            // device auth: the token this app keeps for that server, and its way in
            c.device = DeviceTokenStore.load(c.base)
            c.confirmer = store.sec
            let base = c.base
            c.onRefused = { _, _ in
                Task { @MainActor in
                    DeviceTokenStore.remove(base)
                    c.device = nil
                    tokenStale()
                }
            }
            target = c
            targetURL = s
            targetConfirmed = again
            reset()
            await checkAccess(c)
        }
    }

    /// A server that checks devices and doesn't know this app yet: claim or pair first.
    private func checkAccess(_ c: APIClient) async {
        guard let w = try? await c.get("/whoami") else { return }
        let sec = SecurityState(w["security"])
        guard sec.checks, c.device == nil else { return }
        claim = sec.claimAvailable && !sec.claimed
        step = .access
    }

    private func tokenStale() {
        if step == .progress && restarted {
            // the restored server holds the backup's devices, not this app's token: it's done
            poll?.cancel(); step = .done; return
        }
        if step == .done { return }
        poll?.cancel()
        busy = false; err = ""
        claim = false
        accessNote = "The token this app held for that server is no longer valid — pair it with a fresh code."
        step = .access
    }

    private func reset() {
        poll?.cancel()
        step = .storage; err = ""; busy = false; job = .null; backups = []; picked = ""; mismatch = ""; restarted = false
    }

    // MARK: - The storage and the key

    private var storageComplete: Bool {
        !endpoint.trimmingCharacters(in: .whitespaces).isEmpty && !bucket.trimmingCharacters(in: .whitespaces).isEmpty
            && !accessKey.trimmingCharacters(in: .whitespaces).isEmpty && !secretKey.isEmpty
    }

    private var storageBody: [String: JSON] {
        [
            "endpoint": .string(endpoint.trimmingCharacters(in: .whitespaces)), "region": .string(region.trimmingCharacters(in: .whitespaces)),
            "bucket": .string(bucket.trimmingCharacters(in: .whitespaces)), "prefix": .string(prefix.trimmingCharacters(in: .whitespaces)),
            "access_key": .string(accessKey.trimmingCharacters(in: .whitespaces)), "secret_key": .string(secretKey),
            "path_style": .bool(pathStyle),
        ]
    }

    private var storageStep: some View {
        VStack(alignment: .leading, spacing: 12) {
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 8) {
                GridRow {
                    field("Endpoint") { TextField("Endpoint", text: $endpoint, prompt: Text(verbatim: "https://s3.eu-central-1.amazonaws.com")) }
                    field("Region") { TextField("Region", text: $region, prompt: Text(verbatim: "us-east-1")) }.frame(width: 150)
                }
                GridRow {
                    field("Bucket") { TextField("Bucket", text: $bucket, prompt: Text("my-switchboard-backups")) }
                    field("Folder (optional)") { TextField("Folder (optional)", text: $prefix) }.frame(width: 150)
                }
                GridRow {
                    field("Access key") { TextField("Access key", text: $accessKey, prompt: Text("Access key ID")) }
                    field("Secret") { SecureField("Secret", text: $secretKey, prompt: Text("Secret key")) }.frame(width: 150)
                }
            }
            Toggle(isOn: $pathStyle) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Path-style addresses")
                    Text("On for MinIO and most self-hosted storage; off for AWS, R2, B2 and Wasabi.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .toggleStyle(.switch)
            Divider()
            field("Backup key") {
                HStack {
                    if showKey {
                        TextField("Backup key", text: $key).font(.body.monospaced())
                    } else {
                        SecureField("Backup key", text: $key)
                    }
                    Button { showKey.toggle() } label: { Image(systemName: showKey ? "eye.slash" : "eye") }
                        .buttonStyle(.borderless)
                        .accessibilityLabel(showKey ? "Hide" : "Show")
                        .help(showKey ? "Hide" : "Show")
                }
            }
            Text("The key you saved when you turned backups on. Without it the backups can't be opened.")
                .font(.caption).foregroundStyle(.secondary)
            VaultKeyField(typed: $vaultTyped, fileName: $vaultFile, fileText: $vaultText)
            HStack {
                Spacer()
                Button { find() } label: {
                    if busy { ProgressView().controlSize(.small) } else { Label("Find backups", systemImage: "magnifyingglass") }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(busy)
            }
        }
        .textFieldStyle(.roundedBorder)
        .padding(16)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 12))
    }

    private func field<C: View>(_ label: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label).font(.caption.weight(.medium)).foregroundStyle(.secondary)
            content().labelsHidden()
        }
    }

    private func find() {
        guard let c = target else { return }
        if !storageComplete || key.trimmingCharacters(in: .whitespaces).isEmpty {
            err = "Fill in the storage and your backup key."; return
        }
        busy = true; err = ""
        Task {
            defer { busy = false }
            do {
                let r = try await c.get("/backup")
                if r["empty"].boolOrNil == false {
                    err = "That server is already in use: a backup is restored only into a new, empty Switchboard."; return
                }
                schema = r["schema"].int
                let list = try await c.callFull("POST", "/restore/list", body: .object(storageBody), timeout: 120, purpose: "List the backup archives").0.array
                backups = list
                picked = list.first(where: { schema == 0 || $0["schema"].int <= schema })?["name"].string ?? ""
                if list.isEmpty { err = "No backups there. Check the bucket and folder." } else { step = .pick }
            } catch {
                err = error.localizedDescription
            }
        }
    }

    // MARK: - Pick one

    private var pickStep: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(backups.count == 1 ? "One backup" : "\(backups.count) backups, newest first")
                .font(.headline)
            VStack(spacing: 0) {
                ForEach(Array(backups.enumerated()), id: \.offset) { i, b in
                    let newer = schema > 0 && b["schema"].int > schema
                    let name = b["name"].string
                    Button {
                        if !newer { picked = name }
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: picked == name ? "largecircle.fill.circle" : "circle")
                                .foregroundStyle(picked == name ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                            VStack(alignment: .leading, spacing: 2) {
                                Text(Timetable.date(b["created"].timeMs).formatted(date: .complete, time: .shortened))
                                Text(newer ? "Made by a newer Switchboard (\(b["build"].string)): update this server to restore it"
                                           : "\(Self.size(b["size"].int64)) · Switchboard \(b["build"].string)")
                                    .font(.caption).foregroundStyle(newer ? AnyShapeStyle(.sbYellow) : AnyShapeStyle(.secondary))
                            }
                            Spacer()
                            if i == 0 && !newer {
                                Text("latest").font(.caption.weight(.semibold))
                                    .padding(.horizontal, 6).padding(.vertical, 2)
                                    .background(.tint.opacity(0.15), in: Capsule())
                            }
                        }
                        .contentShape(Rectangle())
                        .padding(.horizontal, 12).padding(.vertical, 8)
                    }
                    .buttonStyle(.plain)
                    .opacity(newer ? 0.55 : 1)
                    .disabled(newer)
                    if i < backups.count - 1 { Divider() }
                }
            }
            .background(.background.secondary, in: RoundedRectangle(cornerRadius: 12))
            HStack {
                Button("Back") { step = .storage; err = "" }
                Spacer()
                Button { start(discard: false) } label: {
                    if busy { ProgressView().controlSize(.small) } else { Label("Restore this backup", systemImage: "clock.arrow.circlepath") }
                }
                .buttonStyle(.borderedProminent)
                .disabled(picked.isEmpty || busy)
            }
        }
    }

    static func size(_ n: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: n, countStyle: .file)
    }

    private func start(discard: Bool) {
        guard let c = target else { return }
        busy = true; err = ""; mismatch = ""
        Task {
            defer { busy = false }
            var b = storageBody
            b["key"] = .string(key.trimmingCharacters(in: .whitespaces))
            b["name"] = .string(picked)
            if discard { b["discard_credentials"] = true }
            else if let v = VaultKeyField.value(typed: vaultTyped, fileText: vaultText) { b["vault_key"] = .string(v) }
            do {
                _ = try await c.callFull("POST", "/restore", body: .object(b), purpose: "Restore from backup")
                job = ["phase": "downloading", "done": 0, "total": 0]
                step = .progress
                follow(c)
            } catch {
                if VaultKeyField.isMismatch(error.localizedDescription) { mismatch = error.localizedDescription; step = .vaultMismatch; return }
                err = error.localizedDescription
            }
        }
    }

    /// Follows the job every 0.6 s; the server restarts in the middle, so errors are expected.
    private func follow(_ c: APIClient) {
        poll?.cancel()
        poll = Task {
            var sawRestart = false
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(600))
                if Task.isCancelled { return }
                if let r = try? await c.get("/restore"), r["job"]["kind"].string == "restore", r["job"]["phase"].string != "done" {
                    let j = r["job"]
                    job = j
                    if j["phase"].string == "restarting" { sawRestart = true; restarted = true }
                    if j["phase"].string == "failed" {
                        if VaultKeyField.isMismatch(j["error"].string) { mismatch = j["error"].string; step = .vaultMismatch }
                        else { err = j["error"].string; step = .pick }
                        return
                    }
                    continue
                }
                if !sawRestart { continue }
                // restarted: it answers again, and holds the restored data
                if let b = try? await c.get("/backup"), b["empty"].boolOrNil == false {
                    // the restored server has the backup's devices: this token isn't one of them
                    DeviceTokenStore.remove(c.base)
                    c.device = nil
                    step = .done
                    return
                }
            }
        }
    }

    // MARK: - Progress

    private var progressStep: some View {
        let phase = job["phase"].string
        let phases: [(String, String)] = [
            ("downloading", "Downloading, decrypting and checking every file"),
            ("restarting", "Starting the server with the restored data"),
        ]
        return VStack(alignment: .leading, spacing: 12) {
            ForEach(Array(phases.enumerated()), id: \.offset) { i, p in
                let cur = phases.firstIndex { $0.0 == phase } ?? 0
                let done = step == .done || i < cur
                HStack(spacing: 10) {
                    if done {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(.sbGreen)
                    } else if i == cur {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: "circle").foregroundStyle(.tertiary)
                    }
                    Text(p.1)
                }
            }
            if step == .done {
                Text("Restored. Chats come back stopped and start again from their branches when you message them; project images rebuild on first use.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                HStack {
                    Spacer()
                    Button("Connect") {
                        target?.abortAll()
                        store.chooseServer(targetURL, meshConfirmed: targetConfirmed)
                    }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                }
            } else if job["total"].int64 > 0 {
                ProgressView(value: Double(job["done"].int64), total: Double(job["total"].int64))
                Text("\(Self.size(job["done"].int64)) of \(Self.size(job["total"].int64))")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                Text("Starting…").font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(16)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 12))
    }
}
