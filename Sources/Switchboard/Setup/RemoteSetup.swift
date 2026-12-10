import Foundation
import Observation

/// Sets a server up on another computer over SSH, without a swbctl on this Mac: the pinned
/// Linux release is downloaded and checked here, copied there over the SSH session, and run
/// there as `swbctl setup server --here … --json --schema 1`, whose events drive the checklist.
@MainActor @Observable
final class RemoteSetup {
    enum Network: String, CaseIterable, Identifiable {
        case tailscale, headscale, mesh
        var id: String { rawValue }
        var title: String {
            switch self {
            case .tailscale: return "Tailscale"
            case .headscale: return "Headscale"
            case .mesh: return "My own mesh (WireGuard…)"
            }
        }
    }

    /// The steps that happen before swbctl starts, shown above its own.
    struct LocalStep: Identifiable, Equatable {
        var id: String
        var title: String
        var state = "wait"
        var text = ""
    }

    var target = ""
    var network: Network = .tailscale
    var loginServer = ""
    var iface = "wg0"

    var running = false
    var local: [LocalStep] = []
    var run = SetupRun()
    var problem = ""
    var sudoAsked = false
    private var session: RemoteShell.Session?
    private var task: Task<Void, Never>?

    var started: Bool { !local.isEmpty }
    var finished: Bool { run.finished }

    /// What stops the form from starting, or "".
    var formProblem: String {
        if let p = RemoteShell.targetProblem(target) { return target.isEmpty ? "" : p }
        switch network {
        case .headscale where !RemoteShell.loginServerOK(loginServer):
            return loginServer.isEmpty ? "" : "The Headscale server is its https:// address, e.g. https://hs.example.com."
        case .mesh where !RemoteShell.ifaceOK(iface):
            return "The mesh interface is its name, e.g. wg0."
        default: return ""
        }
    }

    var canStart: Bool {
        RemoteShell.targetProblem(target) == nil && formProblem.isEmpty && !running
            && (network != .headscale || !loginServer.isEmpty)
    }

    /// The command that runs there: only checked values reach it.
    func remoteCommand(binary: String) -> String {
        var parts = [binary, "setup", "server", "--here", "--network", network.rawValue]
        switch network {
        case .headscale: parts += ["--login-server", loginServer]
        case .mesh: parts += ["--iface", iface]
        case .tailscale: break
        }
        return (parts + ["--yes", "--json", "--schema", "1"]).joined(separator: " ")
    }

    static let remoteDir = "~/.cache/switchboard"
    static var remoteBinary: String { "\(remoteDir)/swbctl-\(SwbctlRelease.version)" }

    func start() {
        guard canStart else { return }
        target = target.trimmingCharacters(in: .whitespaces)
        problem = ""; run = SetupRun(); sudoAsked = false
        local = [LocalStep(id: "probe", title: "Connect to \(target)"),
                 LocalStep(id: "download", title: "Download Switchboard \(SwbctlRelease.version)"),
                 LocalStep(id: "upload", title: "Copy it to \(target)")]
        running = true
        task = Task { await go() }
    }

    func cancel() {
        task?.cancel()
        session?.stop()
        running = false
        if !run.done && problem.isEmpty { problem = "Stopped." }
    }

    /// Clears the run, back to the form (the fields stay).
    func reset() {
        cancel()
        local = []; run = SetupRun(); problem = ""
    }

    func sendSudo(_ password: String) {
        session?.send(["type": "sudo", "password": password])
        sudoAsked = false
        run.need = nil
    }

    func signHere() { session?.send(["type": "sign"]) }

    private func set(_ id: String, _ state: String, _ text: String = "") {
        guard let i = local.firstIndex(where: { $0.id == id }) else { return }
        local[i].state = state
        if !text.isEmpty || state == "ok" { local[i].text = text }
    }

    private func fail(_ id: String, _ message: String) {
        set(id, "fail")
        problem = message
        running = false
    }

    private func go() async {
        // 1. what it is: Linux, and which processor
        set("probe", "run")
        let arch: String
        do {
            let o = try await RemoteShell.run(target, "uname -sm")
            if o.code != 0 {
                let why = o.err.trimmingCharacters(in: .whitespacesAndNewlines)
                return fail("probe", o.code == 255
                    ? "SSH couldn't connect to \(target)\(why.isEmpty ? "" : ": \(why.split(separator: "\n").last ?? "")"). Check the address, and that your SSH key is allowed there (ssh-copy-id \(target))."
                    : "uname failed there (exit \(o.code)).")
            }
            let words = o.out.split(whereSeparator: \.isWhitespace).map(String.init)
            guard words.first == "Linux" else {
                return fail("probe", "\(target) runs \(words.first ?? "an unknown system"): the server runs on Linux.")
            }
            guard let a = words.dropFirst().first.flatMap(SwbctlRelease.arch(uname:)) else {
                return fail("probe", "There's no Switchboard build for its processor (\(words.dropFirst().first ?? "?")).")
            }
            arch = a
            set("probe", "ok", "Linux, \(a == "amd64" ? "64-bit Intel/AMD" : "64-bit ARM")")
        } catch {
            return fail("probe", "Couldn't run ssh: \(error.localizedDescription)")
        }
        if Task.isCancelled { return }

        // 2. the release, checked here
        set("download", "run")
        let file: URL
        do {
            file = try await SwbctlRelease.fetch(arch) { done, total in
                Task { @MainActor [weak self] in
                    self?.set("download", "run", "\(ByteCountFormatter.string(fromByteCount: done, countStyle: .file)) of \(ByteCountFormatter.string(fromByteCount: total, countStyle: .file))")
                }
            }
            set("download", "ok", "Checked against the release's SHA-256")
        } catch {
            return fail("download", error.localizedDescription)
        }
        if Task.isCancelled { return }

        // 3. there, unless the same file is there already; checked again there
        set("upload", "run")
        let want = SwbctlRelease.assets[arch]!.sha256
        let bin = Self.remoteBinary
        do {
            let have = try await RemoteShell.run(target, "sha256sum \(bin) 2>/dev/null")
            if !have.out.hasPrefix(want) {
                guard let h = FileHandle(forReadingAtPath: file.path) else { return fail("upload", "Couldn't read the download.") }
                defer { try? h.close() }
                let up = try await RemoteShell.run(target,
                    "umask 077 && mkdir -p \(Self.remoteDir) && cat > \(bin).part && chmod 700 \(bin).part && mv -f \(bin).part \(bin) && sha256sum \(bin)",
                    input: h)
                guard up.code == 0 else { return fail("upload", "Copying failed there: \(up.err.trimmingCharacters(in: .whitespacesAndNewlines))") }
                guard up.out.hasPrefix(want) else { return fail("upload", "The copy there doesn't match the release's checksum.") }
            }
            set("upload", "ok", "\(bin)")
        } catch {
            return fail("upload", error.localizedDescription)
        }
        if Task.isCancelled { return }

        // 4. swbctl there, its events here
        let s = RemoteShell.Session(target, remoteCommand(binary: bin))
        session = s
        do {
            try s.start(line: { [weak self] l in self?.apply(l) },
                        ended: { [weak self] code in self?.ended(code) })
        } catch {
            problem = "Couldn't run ssh: \(error.localizedDescription)"
            running = false
        }
    }

    private func apply(_ line: String) {
        run.apply(line: line)
        if run.need?.what == "sudo" { sudoAsked = true }
        if run.done { running = false }
    }

    private func ended(_ code: Int32) {
        running = false
        let err = session?.stderr ?? ""
        session = nil
        if !run.done && problem.isEmpty {
            let tail = err.split(separator: "\n").last.map(String.init) ?? ""
            problem = [SetupRun.exitMessage(code), tail].filter { !$0.isEmpty }.joined(separator: " ")
            if problem.isEmpty { problem = "The setup ended without saying it was done." }
        }
    }
}
