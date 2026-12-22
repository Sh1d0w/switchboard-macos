import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// The restore's vault key (SRV-016): backups made after the server's vault key existed ask for
/// it — the exported .sbvk file, or the key typed. The server refuses a missing or mismatched key
/// before it swaps anything in.
struct VaultKeyField: View {
    @Binding var typed: String
    @Binding var fileName: String
    @Binding var fileText: String
    @State private var err = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Vault key").font(.caption.weight(.medium)).foregroundStyle(.secondary)
            if fileName.isEmpty {
                SecureField("Vault key", text: $typed, prompt: Text("only for backups made after the vault key existed"))
                    .textFieldStyle(.roundedBorder).font(.body.monospaced()).labelsHidden()
            }
            HStack(spacing: 8) {
                Button("Load .sbvk File…", systemImage: "folder") { load() }
                if !fileName.isEmpty {
                    Text("Loaded: \(fileName)").font(.caption).foregroundStyle(.sbGreen).lineLimit(1).truncationMode(.middle)
                    Button { fileName = ""; fileText = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.borderless).help("Forget the loaded file").accessibilityLabel("Forget the loaded file")
                }
            }
            if !err.isEmpty { Text(err).font(.caption).foregroundStyle(.sbRed) }
            Text("Backups made after the server's vault key existed ask for it: load the .sbvk file you exported (Settings → Security), or type the key. The server refuses a missing or mismatched key before swapping anything in.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func load() {
        err = ""
        let p = NSOpenPanel()
        p.title = "Load the vault key"
        p.allowedContentTypes = [UTType(filenameExtension: "sbvk") ?? .data, .data]
        p.allowsOtherFileTypes = true
        guard p.runModal() == .OK, let u = p.url else { return }
        // a key file is small: anything past 1 MB isn't one
        guard let d = try? Data(contentsOf: u), d.count < 1 << 20, let s = String(data: d, encoding: .utf8) else {
            err = "That file could not be read."; return
        }
        fileName = u.lastPathComponent
        fileText = s
        typed = ""
    }

    /// What the restore sends as `vault_key` (nil: nothing given).
    static func value(typed: String, fileText: String) -> String? {
        let v = fileText.isEmpty ? typed.trimmingCharacters(in: .whitespacesAndNewlines) : fileText
        return v.isEmpty ? nil : v
    }

    /// The server's refusal is about the vault key.
    static func isMismatch(_ text: String) -> Bool { text.range(of: "vault key", options: .caseInsensitive) != nil }
}

/// The restore stopped because the vault key doesn't open the archive.
struct VaultMismatchView: View {
    let detail: String
    let changeKey: () -> Void
    let withoutCredentials: () -> Void
    @State private var ask = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("That vault key doesn't open this backup", systemImage: "key.slash").font(.headline).foregroundStyle(.sbRed)
            Text("The restore stopped before changing anything. Check which .sbvk file belongs to this server.")
            Text(detail).font(.callout.monospaced()).foregroundStyle(.secondary).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            Text("Pick the file exported after the last vault key rotation, or download it again from the old server. If that key is lost, you can restore without credentials: chats, projects and settings come back, but provider keys, Git tokens, MCP sign-ins and project secrets are blanked and must be entered again.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Change the Vault Key…") { changeKey() }
                Spacer()
                Button("Restore Without Credentials…", role: .destructive) { ask = true }
            }
        }
        .padding(16)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 12))
        .confirmationDialog("Blank the stored keys?", isPresented: $ask) {
            Button("Restore Without Credentials", role: .destructive) { withoutCredentials() }
        } message: {
            Text("Provider keys, Git tokens, MCP sign-ins and project secrets come back empty: enter them again after the restore.")
        }
    }
}

/// Another server's way in, for the Welcome restore: claim a new server with its bootstrap
/// secret, or pair with a code. The token is kept for that server, as the app's own.
struct ServerAccessStep: View {
    let client: APIClient
    let claim: Bool
    var note = ""
    let done: () -> Void
    @State private var text = ""
    @State private var busy = false
    @State private var err = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(note.isEmpty ? (claim
                 ? "This server has no device yet. Claim it with its bootstrap secret: this app becomes its first device, the Owner, and the backup is restored into it."
                 : "This server already has devices. Pair this app with a one-time code from an Owner device — Settings → Security → Add a device there — then the backup is restored into it.") : note)
                .fixedSize(horizontal: false, vertical: true)
            Text(claim ? "Bootstrap secret" : "Pairing code").font(.caption.weight(.medium)).foregroundStyle(.secondary)
            if claim {
                SecureField("Bootstrap secret", text: $text, prompt: Text(verbatim: "SBO-XXXX-XXXX-XXXX-XXXX"))
                    .textFieldStyle(.roundedBorder).font(.body.monospaced()).onSubmit { go() }
                Text("The server prints it at its first start and keeps it 0600 in its data directory (bootstrap-secret). It never appears in the log again.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else {
                TextField("Pairing code", text: $text, prompt: Text(verbatim: "XXXX-XXXX"))
                    .textFieldStyle(.roundedBorder).font(.title3.monospaced()).onSubmit { go() }
                Text("The code works once and expires after ten minutes. Make a fresh one on the Owner device if this one has lapsed.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if !err.isEmpty { Label(err, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.sbRed).font(.callout) }
            HStack {
                Spacer()
                Button(claim ? "Claim and Continue" : "Pair and Continue") { go() }
                    .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                    .disabled(busy || text.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(16)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 12))
    }

    private func go() {
        busy = true; err = ""
        Task {
            defer { busy = false }
            var body: [String: JSON] = ["name": .string(SecurityModel.deviceName), "kind": "mac"]
            if claim { body["secret"] = .string(text.trimmingCharacters(in: .whitespacesAndNewlines)) }
            else { body["code"] = .string(text.uppercased().filter { !$0.isWhitespace && $0 != "-" }) }
            do {
                let j = try await client.call("POST", claim ? "/auth/claim" : "/auth/pair", body: .object(body))
                let d = j["device"]
                let r = DeviceRecord(token: j["token"].string, id: d["id"].string, name: d["name"].string, scope: d["scope"].string, caps: d["caps"].strings)
                guard r.valid else { err = "The server answered without a device token."; return }
                DeviceTokenStore.save(r, for: client.base)
                client.device = r
                text = ""
                done()
            } catch {
                err = error.localizedDescription
            }
        }
    }
}

/// Exporting the vault key to a .sbvk file: where first, then the export (a guarded change), the
/// file written 0600 and synced, and only then the server told it's kept (ack).
enum VaultExport {
    struct WriteFailed: LocalizedError { var errorDescription: String? { "The file could not be written." } }

    /// The file's name, or nil when the save panel or the confirmation was cancelled.
    @MainActor static func run(_ c: APIClient, sec: SecurityModel) async throws -> String? {
        let panel = NSSavePanel()
        panel.title = "Export the vault key"
        panel.allowedContentTypes = [UTType(filenameExtension: "sbvk") ?? .data]
        let id = sec.vault["key_id"].string
        panel.nameFieldStringValue = id.isEmpty ? "switchboard-vault-key.sbvk" : "switchboard-vault-key-\(id).sbvk"
        panel.directoryURL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        let j: JSON
        do { j = try await c.confirmed("POST", "/vault/export", body: .object([:]), purpose: "Export the vault key") }
        catch is ConfirmRefused { return nil }
        try write(j.data(pretty: true), to: url)
        sec.vault = try await c.call("POST", "/vault/export/ack", body: ["key_id": .string(j["key_id"].string), "created": j["created"]])
        return url.lastPathComponent
    }

    static func write(_ data: Data, to url: URL) throws {
        let fm = FileManager.default
        try? fm.removeItem(at: url)
        guard fm.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600]),
              let h = try? FileHandle(forWritingTo: url) else { throw WriteFailed() }
        do { try h.write(contentsOf: data); try h.synchronize(); try h.close() } catch { throw WriteFailed() }
    }
}
