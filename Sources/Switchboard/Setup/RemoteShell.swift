import Foundation

/// Runs commands on another computer with the system's `ssh`, using the person's own keys,
/// agent and ~/.ssh/config, with the same options swbctl uses (internal/setup/remote.go): no
/// password prompts, a host seen for the first time remembered, timeouts on a dead link.
/// Nothing from a person reaches a remote command line without passing the checks below.
enum RemoteShell {
    /// (a test points it at a stand-in)
    nonisolated(unsafe) static var sshPath = "/usr/bin/ssh"
    static let options = ["-o", "BatchMode=yes", "-o", "ConnectTimeout=15", "-o", "StrictHostKeyChecking=accept-new",
                          "-o", "ServerAliveInterval=15"]

    // MARK: Checks

    /// Why `s` can't be an SSH target (`user@host`, `host`, `host:port` is not ssh syntax), or
    /// nil when it can. It can't start with `-` (an option to ssh) and holds only the
    /// characters a user name, host name or address does.
    static func targetProblem(_ s: String) -> String? {
        let t = s.trimmingCharacters(in: .whitespaces)
        if t.isEmpty { return "Enter the computer's SSH address, e.g. me@box or box." }
        if t.hasPrefix("-") { return "An SSH address can't start with “-”." }
        if t.count > 255 || t.range(of: #"^[A-Za-z0-9._@\[\]:%-]+$"#, options: .regularExpression) == nil {
            return "Use user@host or host: letters, digits, “.”, “-”, “_” and “@” only."
        }
        if t.filter({ $0 == "@" }).count > 1 { return "Use user@host: one “@” only." }
        return nil
    }

    static func ifaceOK(_ s: String) -> Bool { s.range(of: #"^[A-Za-z0-9_.-]{1,15}$"#, options: .regularExpression) != nil }

    static func loginServerOK(_ s: String) -> Bool {
        guard s.range(of: #"^https://[A-Za-z0-9.-]+(:[0-9]{1,5})?(/[A-Za-z0-9._~/-]*)?$"#, options: .regularExpression) != nil else { return false }
        return URL(string: s)?.host?.isEmpty == false
    }

    // MARK: Running

    struct Output { var out: String; var err: String; var code: Int32 }

    /// Runs `command` there and waits; `input` goes to its stdin.
    static func run(_ target: String, _ command: String, input: FileHandle? = nil) async throws -> Output {
        ignoreBrokenPipes
        let p = Process()
        p.executableURL = URL(fileURLWithPath: sshPath)
        p.arguments = options + ["--", target, command]
        let out = Pipe(), err = Pipe()
        p.standardOutput = out; p.standardError = err
        p.standardInput = input ?? FileHandle.nullDevice
        // read both pipes while it runs, so a chatty command can't fill one and stall
        async let o = Task.detached { out.fileHandleForReading.readDataToEndOfFile() }.value
        async let e = Task.detached { err.fileHandleForReading.readDataToEndOfFile() }.value
        let code: Int32 = try await withCheckedThrowingContinuation { c in
            p.terminationHandler = { c.resume(returning: $0.terminationStatus) }
            do { try p.run() } catch { p.terminationHandler = nil; c.resume(throwing: error) }
        }
        return Output(out: String(decoding: await o, as: UTF8.self), err: String(decoding: await e, as: UTF8.self), code: code)
    }

    /// Writing to a command that has already ended (ssh refused, the script quit early) raises
    /// SIGPIPE, which would end the app: ignored, the write fails with EPIPE instead.
    static let ignoreBrokenPipes: Void = { signal(SIGPIPE, SIG_IGN) }()

    /// A long-running command: its stdout line by line, stdin to write answers to, stderr kept.
    final class Session: @unchecked Sendable {
        let process = Process()
        private let inPipe = Pipe(), outPipe = Pipe(), errPipe = Pipe()
        private let lock = NSLock()
        private var errText = ""

        init(_ target: String, _ command: String) {
            RemoteShell.ignoreBrokenPipes
            process.executableURL = URL(fileURLWithPath: RemoteShell.sshPath)
            process.arguments = RemoteShell.options + ["--", target, command]
            process.standardInput = inPipe; process.standardOutput = outPipe; process.standardError = errPipe
        }

        var stderr: String { lock.withLock { errText } }

        /// Starts it; `line` gets each stdout line on the main actor, then `ended` the exit code.
        func start(line: @escaping @MainActor (String) -> Void, ended: @escaping @MainActor (Int32) -> Void) throws {
            errPipe.fileHandleForReading.readabilityHandler = { [weak self] h in
                let d = h.availableData
                guard let self, !d.isEmpty else { return }
                self.lock.withLock { self.errText = String((self.errText + String(decoding: d, as: UTF8.self)).suffix(20_000)) }
            }
            let reader = outPipe.fileHandleForReading
            let proc = process
            try process.run()
            Task.detached {
                do {
                    for try await l in reader.bytes.lines { await line(l) }
                } catch {}
                proc.waitUntilExit()
                await ended(proc.terminationStatus)
            }
        }

        /// One NDJSON line to its stdin (the setup protocol's answers).
        func send(_ object: [String: Any]) {
            guard var data = try? JSONSerialization.data(withJSONObject: object) else { return }
            data.append(0x0A)
            try? inPipe.fileHandleForWriting.write(contentsOf: data)
            data.resetBytes(in: 0..<data.count)
        }

        /// Text to its stdin, then closes it (a script for `sh -s`). The bytes are wiped after.
        func sendScript(_ text: String) {
            var data = Data(text.utf8)
            try? inPipe.fileHandleForWriting.write(contentsOf: data)
            try? inPipe.fileHandleForWriting.close()
            data.resetBytes(in: 0..<data.count)
        }

        /// Stops it like Ctrl+C: ssh goes, and swbctl there stops when its output can't be written.
        func stop() {
            if process.isRunning { process.terminate() }
        }
    }
}
