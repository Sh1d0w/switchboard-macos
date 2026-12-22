import AppKit
import SwiftUI

/// S3-compatible storage: where backups go (a backup destination).
struct StorageForm: Equatable {
    var endpoint = ""
    var region = ""
    var bucket = ""
    var prefix = ""
    var access = ""
    var secret = ""
    var pathStyle = false
    var secretSaved = false

    var complete: Bool {
        !endpoint.trimmingCharacters(in: .whitespaces).isEmpty && !bucket.trimmingCharacters(in: .whitespaces).isEmpty
            && !access.trimmingCharacters(in: .whitespaces).isEmpty && (!secret.isEmpty || secretSaved)
    }
    var json: [String: JSON] {
        ["endpoint": .string(endpoint.trimmingCharacters(in: .whitespaces)), "region": .string(region.trimmingCharacters(in: .whitespaces)),
         "bucket": .string(bucket.trimmingCharacters(in: .whitespaces)), "prefix": .string(prefix.trimmingCharacters(in: .whitespaces)),
         "access_key": .string(access.trimmingCharacters(in: .whitespaces)), "secret_key": .string(secret), "path_style": .bool(pathStyle)]
    }
    mutating func load(_ s: JSON) {
        endpoint = s["endpoint"].string
        region = s["region"].string == "us-east-1" ? "" : s["region"].string
        bucket = s["bucket"].string; prefix = s["prefix"].string; access = s["access_key"].string
        pathStyle = s["path_style"].bool; secret = ""; secretSaved = s["configured"].bool
    }
}

struct StorageFields: View {
    @Binding var form: StorageForm
    var body: some View {
        TextField("Endpoint", text: $form.endpoint, prompt: Text("https://s3.eu-central-1.amazonaws.com"))
        TextField("Region", text: $form.region, prompt: Text("us-east-1 (auto for R2)"))
        TextField("Bucket", text: $form.bucket, prompt: Text("my-switchboard-backups"))
        TextField("Folder (optional)", text: $form.prefix)
        TextField("Access key", text: $form.access, prompt: Text("Access key ID"))
        SecureField("Secret", text: $form.secret, prompt: Text(form.secretSaved ? "(unchanged)" : "Secret key"))
        Toggle(isOn: $form.pathStyle) {
            Text("Path-style addresses")
            Text("On for MinIO and most self-hosted storage; off for AWS, R2, B2 and Wasabi.")
        }
    }
}

/// Settings → Backups.
struct BackupsPane: View {
    @Environment(AppStore.self) private var store
    @State private var v: JSON = .null        // GET /backup
    @State private var list: [JSON] = []
    @State private var mode = ""              // "", setup, change, restore
    @State private var form = StorageForm()
    @State private var currentKey = ""
    @State private var testResult = ""
    @State private var newKey = ""
    @State private var newKeyID = ""
    @State private var keySaved = false
    @State private var busy = false
    @State private var err = ""
    @State private var confirmForget = false
    @State private var forgetKey = ""
    @State private var verified: [String: JSON] = [:]
    // the vault key step (SRV-016): backups no longer carry the server's vault key
    @State private var vaultStep = false
    @State private var vaultSaved = false
    @State private var vaultErr = ""
    @State private var vaultAsking = false
    @State private var vaultBusy = false

    var s: JSON { v["settings"] }
    var st: JSON { v["status"] }
    var job: JSON { v["job"] }
    var running: Bool { job.exists && !["done", "failed"].contains(job["phase"].string) }

    var body: some View {
        Form {
            if !v.exists {
                ProgressView()
            } else if mode == "restore" {
                RestoreSection(onClose: { mode = ""; Task { await load() } })
            } else if !newKey.isEmpty && vaultStep {
                vaultSection
            } else if !newKey.isEmpty {
                keySection
            } else if mode == "setup" || mode == "change" {
                destinationSection
            } else if !s["configured"].bool || !s["key_saved"].bool {
                offSection
            } else {
                statusSection
                scheduleSection
                storedSection
            }
            if !v["warning"].string.isEmpty && mode.isEmpty {
                Section { Label(v["warning"].string, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.sbYellow) }
            }
            if v["empty"].bool && mode.isEmpty {
                Section {
                    LabeledContent {
                        Button("Restore", systemImage: "arrow.uturn.backward") { mode = "restore" }
                    } label: {
                        Text("Bring back a server from a backup")
                        Text("This server is new, so a backup can be restored into it: its projects, chats and settings take its place.")
                    }
                }
            }
            whatSection
            ErrorLine(text: $err)
        }
        .formStyle(.grouped)
        .task { await load() }
        .task { await store.sec.loadOwnerData() }
        .task(id: running) {
            while running && !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                await load()
            }
        }
        .alert("Forget the backup settings?", isPresented: $confirmForget) {
            SecureField("Current backup key", text: $forgetKey)
            Button("Forget", role: .destructive) { forget() }
            Button("Cancel", role: .cancel) { forgetKey = "" }
        } message: {
            Text("The destination and key are removed from this server. The backups already stored stay where they are.")
        }
    }

    // MARK: Sections

    private var offSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 8) {
                Text("Backups are off").font(.title3.weight(.semibold))
                Text("Back up everything on this server, encrypted with a key only you keep, to storage you own: AWS S3, Cloudflare R2, Backblaze B2, Wasabi or MinIO. If this server is ever lost, a new one picks up where it left off.")
                    .foregroundStyle(.secondary)
                HStack {
                    Button("Set up backups", systemImage: "icloud.and.arrow.up") { form = StorageForm(); form.load(s); mode = "setup"; err = ""; testResult = "" }
                        .buttonStyle(.borderedProminent)
                    Text("Nothing is uploaded until you set it up.").font(.caption).foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 4)
        }
    }

    private var destinationSection: some View {
        Section {
            StorageFields(form: $form)
            if mode == "change" && s["key_saved"].bool {
                SecureField("Current backup key", text: $currentKey)
                Text("Backups hold every secret on this server, so sending them somewhere else needs the key: anyone who can reach this server could otherwise redirect them.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if !testResult.isEmpty {
                Label(testResult == "ok" ? "Connected: it can write, list, read and delete there." : testResult,
                      systemImage: testResult == "ok" ? "checkmark.circle.fill" : "xmark.octagon.fill")
                    .foregroundStyle(testResult == "ok" ? .sbGreen : .sbRed)
            }
            HStack {
                Button("Test connection", systemImage: "powerplug") { test() }.disabled(!form.complete || busy)
                Spacer()
                Button("Cancel") { mode = ""; err = "" }
                Button(mode == "change" ? "Save" : "Continue") { saveDestination() }.buttonStyle(.borderedProminent).disabled(!form.complete || busy)
                if busy { ProgressView().controlSize(.small) }
            }
        } header: { Text(mode == "change" ? "Change where backups go" : "1. Where backups go") } footer: {
            Text("A bucket and an access key that can list, read, write and delete in it. Backups are encrypted here before they leave.").font(.caption).foregroundStyle(.secondary)
        }
    }

    private var keySection: some View {
        Section {
            CopyRow(label: "Backup key", value: newKey)
            Text("To restore you need this key and the storage's details, nothing else. Whoever has both this key and the backups has everything on this server: chats, model keys, Git tokens, secrets.")
                .font(.caption).foregroundStyle(.secondary)
            Toggle("I've saved the key somewhere safe", isOn: $keySaved).toggleStyle(.checkbox)
            HStack {
                Spacer()
                if vaultAsking { ProgressView().controlSize(.small) }
                Button("Continue", systemImage: "arrow.right") { Task { await toVault() } }.buttonStyle(.borderedProminent).disabled(!keySaved || busy || vaultAsking)
            }
            if !vaultErr.isEmpty {
                HStack {
                    Label(vaultErr, systemImage: "xmark.octagon.fill").foregroundStyle(.sbRed).font(.callout)
                    Spacer()
                    if needsOwner { Button("Open Security") { store.settingsPane = "security" } }
                }
            }
        } header: { Text("2. Save your backup key") } footer: {
            Text("Backups are encrypted with this key. Keep it in your password manager, away from this server. It is shown only now.").font(.caption).foregroundStyle(.secondary)
        }
    }

    private var vaultSection: some View {
        Section {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "key.horizontal.fill").font(.title2).foregroundStyle(.sbYellow).frame(width: 32)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Server vault key" + (store.sec.vault["key_id"].string.isEmpty ? "" : "  ·  key \(store.sec.vault["key_id"].string)")).fontWeight(.semibold)
                    Text("switchboard-vault-key-\(store.sec.vault["key_id"].string).sbvk · hidden until you confirm the export")
                        .font(.caption.monospaced()).foregroundStyle(.secondary)
                }
                Spacer()
                if vaultBusy { ProgressView().controlSize(.small) }
                Button("Download .sbvk", systemImage: "arrow.down.circle") { Task { await downloadVault() } }.disabled(vaultBusy)
            }
            if !vaultErr.isEmpty { Label(vaultErr, systemImage: "xmark.octagon.fill").foregroundStyle(.sbRed).font(.callout) }
            Label("Keep the file away from this server: anyone with the vault key and a copy of the database or a backup can read every secret. Store it in a password manager or print it. Rotating the key (Settings → Security) makes a new file necessary.", systemImage: "shield")
                .font(.callout)
            HStack {
                Toggle("I saved the vault key somewhere away from this server", isOn: $vaultSaved).toggleStyle(.checkbox)
                Spacer()
                Button("Turn on backups", systemImage: "checkmark.shield") { enable(true) }.buttonStyle(.borderedProminent).disabled(!vaultSaved || busy)
            }
        } header: { Text("3. Back up the server vault key") } footer: {
            Text("Backups no longer include the vault key. Without it, a restored database cannot open any stored API key, Git token, MCP sign-in or project secret.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    /// Only an Owner device reads and exports the vault key.
    private var needsOwner: Bool { store.sec.state.checks && store.sec.device?.isOwner != true }

    private func toVault() async {
        vaultErr = ""
        if !store.sec.vaultLoaded {
            vaultAsking = true
            await store.sec.loadOwnerData()
            vaultAsking = false
        }
        guard store.sec.vaultLoaded else {
            vaultErr = store.sec.vaultError.isEmpty ? "The server didn't answer about its vault key." : store.sec.vaultError
            return
        }
        if store.sec.vault["key_id"].string.isEmpty { enable(true) } else { vaultSaved = false; vaultStep = true }
    }

    private func downloadVault() async {
        guard let c = store.client else { return }
        vaultBusy = true; vaultErr = ""
        defer { vaultBusy = false }
        do {
            if let name = try await VaultExport.run(c, sec: store.sec) { vaultSaved = true; store.toast("Vault key saved to \(name)") }
        } catch {
            vaultSaved = false
            vaultErr = (error as? AppError)?.body["detail"].stringOrNil ?? error.localizedDescription
        }
    }

    private var statusSection: some View {
        Section {
            HStack(alignment: .top) {
                Image(systemName: !s["enabled"].bool ? "pause.circle" : st["last_failure"].exists && !st["last_success"].exists ? "xmark.octagon" : "checkmark.icloud")
                    .font(.title2).foregroundStyle(s["enabled"].bool ? .sbGreen : .secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(!s["enabled"].bool ? "Backups are off"
                         : running && job["kind"].string == "backup" ? "Backing up…"
                         : st["last_success"].exists ? "Last backup \(Fmt.ago(st["last_success"]["at"].int64))" : "No backup yet")
                        .fontWeight(.semibold)
                    Text(statusNote).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if s["enabled"].bool && !s["paused"].bool {
                    Button("Back up now", systemImage: "icloud.and.arrow.up") { run() }.disabled(running)
                }
                if s["paused"].bool { Button("Resume backups") { enable(true) } }
                if !s["enabled"].bool { Button("Turn on backups", systemImage: "checkmark.shield") { enable(true) }.buttonStyle(.borderedProminent) }
                if s["enabled"].bool { Button("Turn off") { enable(false) } }
            }
            if running { jobProgress }
            if st["last_failure"].exists && (st["last_failure"]["at"].int64 > st["last_success"]["at"].int64) {
                Text("Last failure \(Fmt.ago(st["last_failure"]["at"].int64)): \(st["last_failure"]["error"].string)").font(.caption).foregroundStyle(.sbRed).textSelection(.enabled)
            }
            if !st["last_success"]["skipped"].strings.isEmpty {
                Text("Not copied: \(st["last_success"]["skipped"].strings.joined(separator: ", "))").font(.caption).foregroundStyle(.sbYellow)
            }
        }
    }

    private var statusNote: String {
        if !s["enabled"].bool { return "The destination and key are kept, and so are the backups already stored. Nothing is uploaded until you turn them on again." }
        let ls = st["last_success"]
        var t = ""
        if ls.exists { t = "\(Fmt.bytes(ls["size"].int64)) · \(ls["files"].int) files · \(Fmt.when(ls["at"].int64))" }
        if v["next"].int64 > 0 { t += (t.isEmpty ? "" : "\n") + (ls.exists ? "Next: \(Fmt.when(v["next"].int64))" : "The first one starts within a minute.") }
        return t
    }

    private var jobProgress: some View {
        VStack(alignment: .leading, spacing: 2) {
            if job["total"].int64 > 0 {
                ProgressView(value: Double(job["done"].int64), total: Double(job["total"].int64))
            } else { ProgressView().progressViewStyle(.linear) }
            Text("\(job["kind"].string.capitalized) \(job["name"].string): \(job["phase"].string)\(job["total"].int64 > 0 ? " · \(Fmt.bytes(job["done"].int64)) of \(Fmt.bytes(job["total"].int64))" : "")")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private var scheduleSection: some View {
        Section("Schedule and storage") {
            Toggle(isOn: Binding(get: { s["daily"].bool }, set: { schedule(["daily": .bool($0)]) })) {
                Text("Back up every day")
                Text("At the hour you pick, in the server's time.")
            }
            if s["daily"].bool {
                Picker("Hour", selection: Binding(get: { s["hour"].int }, set: { schedule(["hour": .num($0)]) })) {
                    ForEach(0..<24, id: \.self) { h in Text(String(format: "%02d:00", h)).tag(h) }
                }
            }
            Picker(selection: Binding(get: { s["keep"].int }, set: { schedule(["keep": .num($0)]) })) {
                ForEach(Array(Set([3, 7, 14, 30, 60, 90, s["keep"].int])).sorted(), id: \.self) { n in Text("\(n) backups").tag(n) }
            } label: {
                Text("Keep the last")
                Text("Older backups are deleted from the storage.")
            }
            LabeledContent {
                HStack {
                    Button("Change") { form = StorageForm(); form.load(s); currentKey = ""; mode = "change"; err = ""; testResult = "" }
                    Button("Forget…", role: .destructive) { forgetKey = ""; confirmForget = true }
                }
            } label: {
                Text("Destination")
                Text("\(s["bucket"].string)/\(s["prefix"].string.replacingOccurrences(of: #"/$"#, with: "", options: .regularExpression)) at \(s["endpoint"].string.replacingOccurrences(of: #"^https?://"#, with: "", options: .regularExpression))"
                     + (s["key_id"].string.isEmpty ? "" : "  ·  key \(s["key_id"].string)"))
            }
        }
    }

    private var storedSection: some View {
        Section("Stored backups") {
            if list.isEmpty { Text("None yet.").foregroundStyle(.secondary) }
            ForEach(Array(list.enumerated()), id: \.offset) { i, b in
                let name = b["name"].string
                let checking = running && job["kind"].string == "verify" && job["name"].string == name
                let checked = verified[name]
                HStack {
                    VStack(alignment: .leading, spacing: 1) {
                        HStack {
                            Text(Fmt.when(b["created"].timeMs))
                            if i == 0 { Tag(text: "latest", color: .sbAccent) }
                        }
                        Text("\(Fmt.bytes(b["size"].int64)) · Switchboard \(b["build"].string)").font(.caption).foregroundStyle(.secondary)
                        if checking {
                            Text("Checking… \(job["total"].int64 > 0 ? Int(100 * job["done"].double / job["total"].double) : 0)%").font(.caption).foregroundStyle(.secondary)
                        } else if let r = checked {
                            Text(r["error"].string.isEmpty ? "All \(r["result"]["files"].int) files check out" : r["error"].string)
                                .font(.caption).foregroundStyle(r["error"].string.isEmpty ? .sbGreen : .sbRed)
                        }
                    }
                    Spacer()
                    Button("Verify") { verify(name) }.disabled(running)
                }
            }
        }
    }

    private var whatSection: some View {
        Section("What's in a backup") {
            Label("Projects, chats and their transcripts, memory with its history, artifacts, attachments, every chat's committed branch, settings, model keys, Git connections, automations, machines and usage.", systemImage: "checkmark")
            Label("Not in it: work a running chat hasn't committed yet, and project images (they rebuild from each project's bootstrap).", systemImage: "minus")
                .foregroundStyle(.secondary)
            Label("Encrypted (AES-256) on this server before upload. It holds all your secrets: keep the key safe.", systemImage: "lock")
                .foregroundStyle(.secondary)
            Text("To restore: set up a new Switchboard and choose Restore from a backup, or run swbctl restore on the server (switchboard-core: docs/disaster-recovery.md).")
                .font(.caption).foregroundStyle(.secondary)
        }
        .font(.callout)
    }

    // MARK: Calls

    private func load() async {
        guard let c = store.client else { return }
        do {
            let before = job
            v = try await c.get("/backup")
            // a check that just ended: keep its result for its row
            if before["kind"].string == "verify" && !running && job["kind"].string == "verify" { verified[job["name"].string] = job }
            if s["enabled"].bool || s["key_saved"].bool, let l = try? await c.get("/backup/list") { list = l.array }
        } catch { err = error.localizedDescription }
    }

    private func call(_ method: String, _ path: String, _ body: JSON?, purpose: String = "", then: ((JSON) -> Void)? = nil) {
        guard let c = store.client else { return }
        busy = true
        Task {
            do { let r = try await c.callFull(method, path, body: body, timeout: 180, purpose: purpose).0; err = ""; then?(r) }
            catch is ConfirmRefused { /* given up: the form stays, as it was */ }
            catch { err = error.localizedDescription }
            busy = false
            await load()
        }
    }

    private func test() {
        testResult = ""
        guard let c = store.client else { return }
        busy = true
        Task {
            do { _ = try await c.call("POST", "/backup/test", body: .object(form.json), timeout: 120); testResult = "ok" } catch { testResult = error.localizedDescription }
            busy = false
        }
    }

    private func saveDestination() {
        var body = form.json
        body["daily"] = .bool(s["daily"].bool); body["hour"] = .num(s["hour"].int); body["keep"] = .num(s["keep"].int)
        if mode == "change" && s["key_saved"].bool { body["current_key"] = .string(currentKey.trimmingCharacters(in: .whitespaces)) }
        call("PUT", "/backup/destination", .object(body), purpose: "Set the backup destination") { r in
            if !r["key"].string.isEmpty {
                newKey = r["key"].string; newKeyID = r["key_id"].string; keySaved = false
            } else {
                store.toast("Backups go to the new destination")
            }
            mode = ""
        }
    }

    private func enable(_ on: Bool) {
        var body: [String: JSON] = ["on": .bool(on)]
        if on && !newKeyID.isEmpty { body["key_id"] = .string(newKeyID) }
        call("POST", "/backup/enable", .object(body), purpose: on ? "Turn backups on" : "Turn backups off") { _ in
            newKey = ""; newKeyID = ""; keySaved = false; vaultStep = false; vaultSaved = false; vaultErr = ""
        }
    }

    private func schedule(_ body: [String: JSON]) {
        var b: [String: JSON] = ["daily": .bool(s["daily"].bool), "hour": .num(s["hour"].int), "keep": .num(s["keep"].int)]
        for (k, x) in body { b[k] = x }
        call("PUT", "/backup/schedule", .object(b))
    }

    private func run() { call("POST", "/backup/run", nil) { _ in store.toast("Backing up…") } }
    private func verify(_ name: String) { verified[name] = nil; call("POST", "/backup/verify", ["name": .string(name)]) }
    private func forget() {
        call("POST", "/backup/forget", ["current_key": .string(forgetKey.trimmingCharacters(in: .whitespaces))]) { _ in store.toast("Backup settings forgotten") }
        forgetKey = ""
    }
}

/// Restoring a backup into this (new, empty) server.
private struct RestoreSection: View {
    @Environment(AppStore.self) private var store
    var onClose: () -> Void
    @State private var form = StorageForm()
    @State private var key = ""
    @State private var step = "storage"   // storage, pick, progress, done
    @State private var backups: [JSON] = []
    @State private var picked = ""
    @State private var job: JSON = .null
    @State private var busy = false
    @State private var err = ""
    @State private var vaultTyped = ""
    @State private var vaultFile = ""
    @State private var vaultText = ""
    @State private var mismatch = ""

    var body: some View {
        Section {
            switch step {
            case "vaultMismatch":
                VaultMismatchView(detail: mismatch, changeKey: { step = "pick"; mismatch = "" }, withoutCredentials: { start(discard: true) })
            case "storage":
                StorageFields(form: $form)
                SecureField("Backup key", text: $key)
                Text("The key you saved when you turned backups on. Without it the backups can't be opened.").font(.caption).foregroundStyle(.secondary)
                VaultKeyField(typed: $vaultTyped, fileName: $vaultFile, fileText: $vaultText)
                HStack {
                    Button("Cancel", action: onClose)
                    Spacer()
                    if busy { ProgressView().controlSize(.small) }
                    Button("Find backups", systemImage: "magnifyingglass", action: find).buttonStyle(.borderedProminent).disabled(busy)
                }
            case "pick":
                Text(backups.count == 1 ? "One backup" : "\(backups.count) backups, newest first").font(.headline)
                Picker("", selection: $picked) {
                    ForEach(Array(backups.enumerated()), id: \.offset) { i, b in
                        let newer = (SemVer.compare(b["build"].string, store.whoami["version"].string) ?? 0) > 0
                        VStack(alignment: .leading) {
                            Text(Fmt.when(b["created"].timeMs) + (i == 0 ? "  (latest)" : ""))
                            Text(newer ? "Made by a newer Switchboard (\(b["build"].string)): update this server to restore it"
                                 : "\(Fmt.bytes(b["size"].int64)) · Switchboard \(b["build"].string)").font(.caption).foregroundStyle(newer ? .sbYellow : .secondary)
                        }
                        .tag(b["name"].string)
                    }
                }
                .pickerStyle(.radioGroup).labelsHidden()
                HStack {
                    Button("Back") { step = "storage"; err = "" }
                    Spacer()
                    Button("Restore this backup", systemImage: "arrow.uturn.backward") { start(discard: false) }.buttonStyle(.borderedProminent).disabled(picked.isEmpty || busy)
                }
            default:
                if step == "done" {
                    Label("Restored. Chats come back stopped and start again from their branches when you message them; project images rebuild on first use.", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.sbGreen)
                    HStack { Spacer(); Button("Done", action: onClose) }
                } else {
                    Text(job["phase"].string == "restarting" ? "Starting the server with the restored data" : "Downloading, decrypting and checking every file")
                    if job["total"].int64 > 0 {
                        ProgressView(value: Double(job["done"].int64), total: Double(job["total"].int64))
                        Text("\(Fmt.bytes(job["done"].int64)) of \(Fmt.bytes(job["total"].int64))").font(.caption).foregroundStyle(.secondary)
                    } else { ProgressView().progressViewStyle(.linear); Text("Starting…").font(.caption).foregroundStyle(.secondary) }
                }
            }
            ErrorLine(text: $err)
        } header: { Text("Restore from a backup") }
    }

    private func find() {
        guard let c = store.client else { return }
        if !form.complete || key.trimmingCharacters(in: .whitespaces).isEmpty { err = "Fill in the storage and your backup key."; return }
        busy = true
        Task {
            do {
                let b = try await c.get("/backup")
                if !b["empty"].bool { err = "That server is already in use: a backup is restored only into a new, empty Switchboard."; busy = false; return }
                backups = try await c.callFull("POST", "/restore/list", body: .object(form.json), timeout: 120, purpose: "List the backup archives").0.array
                if backups.isEmpty { err = "No backups there. Check the bucket and folder." } else {
                    picked = backups[0]["name"].string; step = "pick"; err = ""
                }
            } catch { err = error.localizedDescription }
            busy = false
        }
    }

    private func start(discard: Bool) {
        guard let c = store.client else { return }
        var body = form.json
        body["key"] = .string(key.trimmingCharacters(in: .whitespaces)); body["name"] = .string(picked)
        if discard { body["discard_credentials"] = true }
        else if let v = VaultKeyField.value(typed: vaultTyped, fileText: vaultText) { body["vault_key"] = .string(v) }
        busy = true; mismatch = ""
        Task {
            do {
                _ = try await c.callFull("POST", "/restore", body: .object(body), timeout: 120, purpose: "Restore from backup")
                step = "progress"; err = ""
                await follow(c)
            } catch is ConfirmRefused {
            } catch {
                if VaultKeyField.isMismatch(error.localizedDescription) { mismatch = error.localizedDescription; step = "vaultMismatch" }
                else { err = error.localizedDescription }
            }
            busy = false
        }
    }

    private func failed(_ e: String) {
        if VaultKeyField.isMismatch(e) { mismatch = e; step = "vaultMismatch" } else { err = e; step = "pick" }
    }

    /// Follows the restore until the server comes back from its restart holding the restored
    /// data (no longer empty, its backups paused until resumed).
    private func follow(_ c: APIClient) async {
        var restarting = false
        for _ in 0..<1800 {
            try? await Task.sleep(for: .seconds(2))
            do {
                if restarting {
                    let b = try await c.call("GET", "/backup", timeout: 5)
                    if !b["empty"].bool || b["settings"]["paused"].bool {
                        step = "done"
                        await store.loadAll()
                        return
                    }
                    let j = try await c.call("GET", "/restore", timeout: 5)["job"]
                    if j["phase"].string == "failed" { failed(j["error"].string); return }
                    continue
                }
                let j = try await c.call("GET", "/restore", timeout: 5)["job"]
                if j.exists { job = j }
                if j["phase"].string == "failed" { failed(j["error"].string); return }
                if j["phase"].string == "restarting" || j["phase"].string == "done" { restarting = true }
            } catch {
                // (the server is restarting into the restored data, or slow: ask again)
                if job["phase"].string == "restarting" || job["phase"].string == "finishing" { restarting = true }
            }
        }
        err = "The server didn't come back in time. On it: journalctl --user -u switchboard"
    }
}
