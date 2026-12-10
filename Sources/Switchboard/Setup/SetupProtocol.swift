import Foundation

/// `swbctl setup --json --schema 1`: the NDJSON it writes, read into one state an app shows
/// (switchboard-core docs/site/reference/setup-protocol.md). Unknown types and fields are
/// ignored, as the protocol asks of readers.
struct SetupRun: Equatable {
    struct Step: Equatable, Identifiable {
        var id: String
        var title: String
        var state = "wait"  // wait, run, ok, skip, fail
        var text = ""
        var warnings: [String] = []
    }
    struct Need: Equatable {
        var what = "", flag = "", kind = "", title = "", help = ""
    }
    struct Sign: Equatable {
        var nodekey = "", tlpub = "", peer = ""
        var canSignHere = false
        var command: String { (["tailscale", "lock", "sign", nodekey] + (tlpub.isEmpty ? [] : [tlpub])).joined(separator: " ") }
    }
    struct Next: Equatable { var title = "", command = "" }

    var schema = 0
    var version = ""
    var steps: [Step] = []
    var need: Need? = nil
    var authURL: URL? = nil
    var sign: Sign? = nil
    var progress: (done: Int64, total: Int64)? = nil
    var resultURL = ""
    var network = ""
    var next: [Next] = []
    var finished = false
    var error = ""
    var errorStep = ""
    var resumable = false
    var exitCode: Int? = nil

    static func == (a: SetupRun, b: SetupRun) -> Bool {
        a.schema == b.schema && a.version == b.version && a.steps == b.steps && a.need == b.need && a.authURL == b.authURL
            && a.sign == b.sign && a.progress?.done == b.progress?.done && a.progress?.total == b.progress?.total
            && a.resultURL == b.resultURL && a.network == b.network && a.next == b.next && a.finished == b.finished
            && a.error == b.error && a.errorStep == b.errorStep && a.resumable == b.resumable && a.exitCode == b.exitCode
    }

    var failed: Bool { !error.isEmpty }
    var done: Bool { finished || failed }

    /// Reads one line of stdout. Lines that aren't JSON objects are ignored (stderr is free
    /// text and never comes here, but a stray line mustn't break the run).
    mutating func apply(line: String) {
        guard let data = line.data(using: .utf8), let j = try? JSON(data: data), j["type"].exists else { return }
        switch j["type"].string {
        case "hello":
            schema = j["schema"].int; version = j["swbctl"].string
        case "plan":
            steps = j["steps"].array.map { Step(id: $0["id"].string, title: Self.title(id: $0["id"].string, fallback: $0["title"].string)) }
        case "step":
            let id = j["id"].string
            var s = steps.first { $0.id == id } ?? Step(id: id, title: Self.title(id: id, fallback: id))
            s.state = j["state"].string
            if !j["text"].string.isEmpty { s.text = j["text"].string }
            let w = j["warnings"].array.map(\.string).filter { !$0.isEmpty }
            if !w.isEmpty { s.warnings = w }
            if let i = steps.firstIndex(where: { $0.id == id }) { steps[i] = s } else { steps.append(s) }
            if s.state != "run" { need = nil }
            if id == "copy" && s.state != "run" { progress = nil }
        case "need":
            need = Need(what: j["what"].string, flag: j["flag"].string, kind: j["kind"].string,
                        title: j["title"].string, help: j["help"].string)
        case "auth":
            // Only Tailscale's sign-in links (or the --login-server given) ever come here; an
            // empty one means the computer signed in.
            let u = j["url"].string
            authURL = u.isEmpty ? nil : URL(string: u).flatMap { $0.scheme == "https" ? $0 : nil }
        case "sign":
            let key = j["nodekey"].string
            sign = key.isEmpty ? nil : Sign(nodekey: key, tlpub: j["tlpub"].string, peer: j["peer"].string,
                                            canSignHere: j["can_sign_here"].bool)
        case "progress":
            progress = (j["done"].int64, j["total"].int64)
        case "result":
            resultURL = j["url"].string; network = j["network"].string
            next = j["next"].array.map { Next(title: $0["title"].string, command: $0["command"].string) }
        case "done":
            finished = true; need = nil; authURL = nil; sign = nil
        case "error":
            error = j["message"].string.isEmpty ? "The setup stopped." : j["message"].string
            errorStep = j["step"].string
            resumable = j["resumable"].bool
            if j["code"].exists { exitCode = j["code"].int }
            need = nil
            if let i = steps.firstIndex(where: { $0.id == errorStep }) { steps[i].state = "fail" }
        default:
            break
        }
    }

    /// Our own titles for the documented step ids; swbctl's English title otherwise.
    static func title(id: String, fallback: String) -> String {
        switch id {
        case "connect": return "Connect over SSH"
        case "copy": return "Copy Switchboard's tools"
        case "os": return "Check the system"
        case "git": return "Install git"
        case "docker": return "Install Docker"
        case "docker-access": return "Let your user run Docker"
        case "tailscale": return "Join the network"
        case "linger": return "Keep it running after you log out"
        case "install": return "Install the server"
        case "start": return "Start the server"
        case "check": return "Check it answers"
        case "publish": return "Make it reachable on your network"
        case "agent": return "Join the server"
        case "tailscale-autoupdate": return "Keep Tailscale up to date"
        default: return fallback.isEmpty ? id : fallback
        }
    }

    /// What the exit code says, when the stream ended without an `error` line.
    static func exitMessage(_ code: Int32) -> String {
        switch code {
        case 0: return ""
        case 2: return "swbctl refused the command (exit 2)."
        case 10: return "The computer needs the sudo password."
        case 130, 131: return "The setup was stopped."
        case 255: return "SSH couldn't connect. Check the address, and that your SSH key is allowed there (ssh-copy-id)."
        default: return "The setup stopped (exit \(code))."
        }
    }
}
