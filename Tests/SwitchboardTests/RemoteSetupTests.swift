import Foundation
import Testing
@testable import Switchboard

@Suite struct SetupProtocolTests {
    @Test func aWholeServerSetup() {
        var r = SetupRun()
        for l in [
            #"{"type":"hello","schema":1,"swbctl":"1.0.0-rc.4","command":"setup server"}"#,
            #"{"type":"plan","steps":[{"id":"os","title":"System"},{"id":"docker","title":"Docker"},{"id":"tailscale","title":"Tailscale","network":"tailscale"},{"id":"install","title":"Install"},{"id":"zz-new","title":"Something new"}]}"#,
            #"{"type":"step","id":"os","state":"run","text":"Arch Linux"}"#,
            #"{"type":"step","id":"os","state":"ok"}"#,
            #"{"type":"need","what":"sudo","flag":"--sudo-stdin","kind":"secret","title":"Sudo password"}"#,
            #"{"type":"step","id":"docker","state":"ok","warnings":["Docker isn't installed"]}"#,
            #"{"type":"auth","url":"https://login.tailscale.com/a/123"}"#,
            #"{"type":"auth","url":""}"#,
            #"not json at all"#,
            #"{"type":"future-thing","x":1}"#,
            #"{"type":"result","url":"https://box.tail1.ts.net","network":"tailscale","next":[{"title":"Add a provider","command":"swbctl provider add x"}]}"#,
            #"{"type":"done"}"#,
        ] { r.apply(line: l) }
        #expect(r.schema == 1 && r.version == "1.0.0-rc.4")
        #expect(r.steps.map(\.id) == ["os", "docker", "tailscale", "install", "zz-new"])
        #expect(r.steps[0].title == "Check the system")  // our title for a known id
        #expect(r.steps[4].title == "Something new")  // swbctl's for one we don't know
        #expect(r.steps[0].state == "ok" && r.steps[0].text == "Arch Linux")
        #expect(r.steps[1].warnings == ["Docker isn't installed"])
        #expect(r.need == nil)  // a finished step clears it
        #expect(r.authURL == nil)  // the empty one hid it
        #expect(r.resultURL == "https://box.tail1.ts.net" && r.next.first?.command == "swbctl provider add x")
        #expect(r.finished && !r.failed)
    }

    /// What a real swbctl wrote, set up in a container without systemd.
    @Test func realOutput() {
        var r = SetupRun()
        for l in [
            #"{"type":"hello","schema":1,"swbctl":"dev","command":"setup server"}"#,
            #"{"type":"plan","steps":[{"id":"install","title":"Installing Switchboard"},{"id":"start","title":"Starting it"},{"id":"check","title":"Checking this computer"}]}"#,
            #"{"type":"step","id":"install","state":"run","text":""}"#,
            #"{"type":"step","id":"install","state":"ok","text":"swbctl dev in ~/.local/bin"}"#,
            #"{"type":"step","id":"start","state":"run","text":""}"#,
            #"{"type":"step","id":"start","state":"fail","text":""}"#,
            #"{"type":"error","message":"systemctl --user daemon-reload failed: exec: \"systemctl\": executable file not found in $PATH","step":"start","resumable":true,"command":"swbctl setup server --here","code":1}"#,
        ] { r.apply(line: l) }
        #expect(r.steps.map(\.state) == ["ok", "fail", "wait"])
        #expect(r.steps[0].text == "swbctl dev in ~/.local/bin")
        #expect(r.failed && r.resumable && r.error.hasPrefix("systemctl --user daemon-reload failed"))
    }

    @Test func onlyHttpsSignInLinks() {
        var r = SetupRun()
        r.apply(line: #"{"type":"auth","url":"http://evil.example/x"}"#)
        #expect(r.authURL == nil)
        r.apply(line: #"{"type":"auth","url":"https://login.tailscale.com/a/1"}"#)
        #expect(r.authURL?.host == "login.tailscale.com")
    }

    @Test func anErrorMarksItsStep() {
        var r = SetupRun()
        r.apply(line: #"{"type":"plan","steps":[{"id":"docker","title":"Docker"}]}"#)
        r.apply(line: #"{"type":"step","id":"docker","state":"run"}"#)
        r.apply(line: #"{"type":"error","message":"apt failed","step":"docker","resumable":true,"command":"swbctl setup server --here","code":1}"#)
        #expect(r.failed && r.error == "apt failed" && r.resumable && r.exitCode == 1)
        #expect(r.steps[0].state == "fail")
    }

    @Test func tailnetLockCommand() {
        var r = SetupRun()
        r.apply(line: #"{"type":"sign","nodekey":"nodekey:abc","tlpub":"tlpub:def","peer":"box (100.64.0.7)","can_sign_here":true}"#)
        #expect(r.sign?.command == "tailscale lock sign nodekey:abc tlpub:def")
        #expect(r.sign?.canSignHere == true)
        r.apply(line: #"{"type":"sign","nodekey":""}"#)
        #expect(r.sign == nil)
    }
}

@Suite struct RemoteShellChecksTests {
    @Test func targets() {
        #expect(RemoteShell.targetProblem("me@box") == nil)
        #expect(RemoteShell.targetProblem("box.tail1.ts.net") == nil)
        #expect(RemoteShell.targetProblem("root@10.0.0.5") == nil)
        #expect(RemoteShell.targetProblem("") != nil)
        #expect(RemoteShell.targetProblem("-oProxyCommand=x") != nil)
        #expect(RemoteShell.targetProblem("me@box; rm -rf ~") != nil)
        #expect(RemoteShell.targetProblem("me@box$(id)") != nil)
        #expect(RemoteShell.targetProblem("a@b@c") != nil)
    }

    @Test func networkValues() {
        #expect(RemoteShell.ifaceOK("wg0") && RemoteShell.ifaceOK("tailscale0"))
        #expect(!RemoteShell.ifaceOK("wg0;id") && !RemoteShell.ifaceOK(""))
        #expect(RemoteShell.loginServerOK("https://hs.example.com") && RemoteShell.loginServerOK("https://hs.example.com:8443/"))
        #expect(!RemoteShell.loginServerOK("http://hs.example.com") && !RemoteShell.loginServerOK("https://x.com/$(id)"))
    }

    @Test func arch() {
        #expect(SwbctlRelease.arch(uname: "x86_64\n") == "amd64")
        #expect(SwbctlRelease.arch(uname: "aarch64") == "arm64")
        #expect(SwbctlRelease.arch(uname: "armv7l") == nil)
        #expect(SwbctlRelease.url("arm64").absoluteString
            == "https://github.com/Sh1d0w/switchboard-core/releases/download/v\(ReleasePin.version)/swbctl-linux-arm64")
    }

    @MainActor @Test func commandLines() {
        let s = RemoteSetup()
        s.target = "me@box"
        #expect(s.remoteCommand(binary: "B") == "B setup server --here --network tailscale --yes --json --schema 1")
        s.network = .headscale; s.loginServer = "https://hs.example.com"
        #expect(s.remoteCommand(binary: "B") == "B setup server --here --network headscale --login-server https://hs.example.com --yes --json --schema 1")
        s.network = .mesh; s.iface = "wg0"
        #expect(s.remoteCommand(binary: "B").contains("--network mesh --iface wg0"))
        s.iface = "wg0 --plain-ok"
        #expect(!s.canStart)
    }
}

/// The SSH plumbing, with a stand-in `ssh` that runs the command here.
@Suite(.serialized) struct RemoteShellSessionTests {
    static func fakeSSH() throws -> String {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("fake-ssh-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let f = dir.appendingPathComponent("ssh")
        // skips the options up to "--", then the target, and runs the command with sh
        try "#!/bin/sh\nwhile [ \"$1\" != \"--\" ]; do shift; done\nshift; shift\nexec /bin/sh -c \"$1\"\n"
            .write(to: f, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: f.path)
        return f.path
    }

    @Test func runCollectsOutputAndInput() async throws {
        let old = RemoteShell.sshPath
        RemoteShell.sshPath = try Self.fakeSSH()
        defer { RemoteShell.sshPath = old }
        let o = try await RemoteShell.run("me@box", "echo Linux x86_64; echo oops >&2; exit 3")
        #expect(o.out == "Linux x86_64\n" && o.err == "oops\n" && o.code == 3)
    }

    @MainActor @Test func sessionStreamsLinesAndTakesAnswers() async throws {
        let old = RemoteShell.sshPath
        RemoteShell.sshPath = try Self.fakeSSH()
        defer { RemoteShell.sshPath = old }
        // a stand-in setup: asks for sudo, reads the answer line, says what it got, finishes
        let script = #"echo '{"type":"need","what":"sudo"}'; read -r l; case "$l" in *'"password":"pw"'*) echo '{"type":"result","url":"https://ok"}';; esac; echo '{"type":"done"}'"#
        let s = RemoteShell.Session("me@box", script)
        var run = SetupRun()
        var code: Int32 = -1
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            do {
                try s.start(line: { l in
                    run.apply(line: l)
                    if run.need?.what == "sudo" { s.send(["type": "sudo", "password": "pw"]) }
                }, ended: { code = $0; c.resume() })
            } catch { c.resume(throwing: error) }
        }
        #expect(code == 0)
        #expect(run.resultURL == "https://ok" && run.finished)
    }

    /// Writing to a command that already ended (ssh refused, a script that quit) mustn't end the app.
    @MainActor @Test func writingToAnEndedCommandIsHarmless() async throws {
        let old = RemoteShell.sshPath
        RemoteShell.sshPath = try Self.fakeSSH()
        defer { RemoteShell.sshPath = old }
        let s = RemoteShell.Session("me@box", "exit 0")
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            do { try s.start(line: { _ in }, ended: { _ in c.resume() }) } catch { c.resume(throwing: error) }
        }
        s.send(["type": "sudo", "password": "pw"])
        s.sendScript(String(repeating: "echo hi\n", count: 20_000))
    }

    @MainActor @Test func machineInstallGetsTheTokenOnStdin() async throws {
        let old = RemoteShell.sshPath
        RemoteShell.sshPath = try Self.fakeSSH()
        defer { RemoteShell.sshPath = old }
        let m = MachineSetup()
        m.target = "me@box"
        m.start(install: #"echo "got $SB_TOKEN"; echo "Docker is required: https://docs.docker.com" >&2; exit 1"#, token: "sbm_it's")
        while m.running { try await Task.sleep(for: .milliseconds(20)) }
        #expect(m.log.contains("got sbm_it's"))
        #expect(m.exitCode == 1 && m.failed)
        #expect(m.advice.first?.command == "curl -fsSL https://get.docker.com | sudo sh")
    }
}
