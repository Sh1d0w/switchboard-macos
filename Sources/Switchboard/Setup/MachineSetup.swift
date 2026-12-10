import Foundation
import Observation

/// Adds a machine to the pool over SSH: the server's own install command (from POST
/// /machines), run there as a script on the SSH session's stdin with the one-time token in its
/// environment, so neither reaches a command line. The installer checks Docker, Docker access
/// and systemd itself; what it can't fix (installing Docker, joining the network) it says, and
/// that's shown here with the commands to run.
@MainActor @Observable
final class MachineSetup {
    var target = ""
    var running = false
    var log: [String] = []
    var exitCode: Int32? = nil
    private var session: RemoteShell.Session?

    var succeeded: Bool { exitCode == 0 }
    var failed: Bool { exitCode.map { $0 != 0 } ?? false }

    /// The script `sh -s` reads there. `install` comes from our own server; the token is a
    /// shell-quoted value.
    static func script(install: String, token: String) -> String {
        "SB_TOKEN=\(shellQuote(token)); export SB_TOKEN\n\(install)\n"
    }

    static func shellQuote(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }

    func start(install: String, token: String) {
        guard RemoteShell.targetProblem(target) == nil, !install.isEmpty, !token.isEmpty else { return }
        log = []; exitCode = nil; running = true
        let s = RemoteShell.Session(target.trimmingCharacters(in: .whitespaces), "sh -s")
        session = s
        do {
            try s.start(line: { [weak self] l in self?.log.append(l) },
                        ended: { [weak self] code in self?.ended(code) })
            s.sendScript(Self.script(install: install, token: token))
        } catch {
            log.append("Couldn't run ssh: \(error.localizedDescription)")
            running = false; exitCode = -1
        }
    }

    func cancel() { session?.stop() }

    private func ended(_ code: Int32) {
        // stderr carries the installer's reasons ("Docker is required: …")
        let err = (session?.stderr ?? "").split(separator: "\n").map(String.init).filter { !$0.isEmpty }
        log.append(contentsOf: err.suffix(12))
        if code == 255 { log.append("SSH couldn't connect to \(target). Check the address, and that your SSH key is allowed there (ssh-copy-id \(target)).") }
        exitCode = code
        running = false
        session = nil
    }

    /// What to do about a failure, from what the installer said.
    var advice: [(text: String, command: String)] {
        let all = log.joined(separator: "\n")
        var out: [(String, String)] = []
        if all.contains("Docker is required") {
            out.append(("Install Docker there, then try again:", "curl -fsSL https://get.docker.com | sudo sh"))
        }
        if all.contains("can't use Docker") {
            out.append(("Let your user run Docker, then log in again and try again:", "sudo usermod -aG docker $USER"))
        }
        if all.contains("systemd is required") {
            out.append(("The machine needs systemd: most Linux distributions have it; containers and WSL usually don't.", ""))
        }
        if all.contains("enable-linger") {
            out.append(("To keep it running while you're logged out:", "sudo loginctl enable-linger $USER"))
        }
        return out
    }
}
