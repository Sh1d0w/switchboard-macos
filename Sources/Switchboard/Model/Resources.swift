import Foundation

/// Chat resources' words (switchboard-core: docs/site/reference/client-contract.md, "Chat
/// resources", "Android devices", "Agents' browser"): what runs beside the chats, a chat's Docker,
/// Android device or browser. Every list, the chip, the card and the settings say a resource the
/// same way through these, as the desktop's Res.qml and Android's ResourceWords.kt do. A resource
/// is the server's object as it came (`JSON`): a later kind shows with a generic icon and its kind.
enum Res {
    // ---- the kind ----
    static func kindRank(_ kind: String) -> Int { kind == "docker" ? 0 : kind == "android" ? 1 : kind == "browser" ? 2 : 3 }
    static func kindName(_ kind: String) -> String {
        kind == "docker" ? "Docker" : kind == "android" ? "Android device" : kind == "browser" ? "Browser" : kind
    }
    static func kindWord(_ kind: String) -> String {
        kind == "docker" ? "Docker" : kind == "android" ? "Device" : kind == "browser" ? "Browser" : kind
    }
    /// SF Symbols for Lucide's container, smartphone, app-window and box.
    static func kindIcon(_ kind: String) -> String {
        kind == "docker" ? "shippingbox" : kind == "android" ? "iphone" : kind == "browser" ? "macwindow" : "cube"
    }
    /// The kinds with a live screen (Watch on a running one).
    static func watchable(_ kind: String) -> Bool { kind == "android" || kind == "browser" }
    /// The distinct kinds of a list, in kind order.
    static func kinds(_ list: [JSON]) -> [String] {
        var out: [String] = []
        for r in list where !out.contains(r["kind"].string) { out.append(r["kind"].string) }
        return out.sorted { kindRank($0) != kindRank($1) ? kindRank($0) < kindRank($1) : $0 < $1 }
    }
    /// "Docker", "Docker + device", "Docker + 2" (three kinds: the first and how many more).
    static func kindsWord(_ ks: [String]) -> String {
        if ks.isEmpty { return "" }
        if ks.count == 1 { return kindWord(ks[0]) }
        if ks.count > 2 { return "\(kindWord(ks[0])) + \(ks.count - 1)" }
        return "\(kindWord(ks[0])) + \(kindWord(ks[1]).lowercased())"
    }

    // ---- states ----
    static let shownStates: Set<String> = ["preparing", "starting", "running", "stopping", "failed"]
    /// The chip's rule: anything but stopped.
    static func shown(_ r: JSON) -> Bool { shownStates.contains(r["state"].string) }
    /// What Stop applies to (a start still preparing ends at once).
    static func live(_ r: JSON) -> Bool { ["running", "starting", "preparing"].contains(r["state"].string) }
    static func busy(_ r: JSON) -> Bool { ["preparing", "starting"].contains(r["state"].string) }
    static func stateRank(_ s: String) -> Int {
        ["failed": 0, "preparing": 1, "starting": 2, "running": 3, "stopping": 4, "stopped": 5][s] ?? 6
    }
    /// The worst first (failed, preparing, starting, running, stopping, stopped), then the most memory.
    static func byWorst(_ a: JSON, _ b: JSON) -> Bool {
        let sa = stateRank(a["state"].string), sb = stateRank(b["state"].string)
        if sa != sb { return sa < sb }
        if memUsed(a) != memUsed(b) { return memUsed(a) > memUsed(b) }
        if a["stopped_at"].int64 != b["stopped_at"].int64 { return a["stopped_at"].int64 > b["stopped_at"].int64 }
        return a["id"].string < b["id"].string
    }
    static func memUsed(_ r: JSON) -> Int64 { r["memory"].exists && live(r) ? r["memory"]["used"].int64 : 0 }

    // ---- numbers ----
    /// "1.4 GB", "512 MB" (1024s; one decimal under 10).
    static func bytes(_ n: Int64) -> String {
        var v = Double(max(0, n))
        let units = ["B", "KB", "MB", "GB", "TB", "PB"]
        var i = 0
        while v >= 1024 && i < units.count - 1 { v /= 1024; i += 1 }
        let digits = i == 0 || v >= 10 ? 0 : 1
        return String(format: "%.\(digits)f", v) + " " + units[i]
    }
    /// "2.1 of 12 GB" (one unit when both share it), else "512 MB of 12 GB".
    static func bytesOf(_ used: Int64, _ limit: Int64) -> String {
        let u = bytes(used), l = bytes(limit)
        let uu = u.split(separator: " "), lu = l.split(separator: " ")
        return uu.last == lu.last ? "\(uu.first ?? "") of \(l)" : "\(u) of \(l)"
    }
    static func ago(_ ms: Int64) -> String {
        let s = max(0, ms / 1000)
        if s < 60 { return "just now" }
        if s < 3600 { return "\(s / 60) min ago" }
        if s < 86400 { return "\(s / 3600) h ago" }
        return "\(s / 86400) d ago"
    }
    /// "4:07", "1:02:09".
    static func clock(_ ms: Int64) -> String {
        let t = max(0, ms / 1000), h = t / 3600, m = t % 3600 / 60, s = t % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }
    static func cap(_ t: String) -> String { t.isEmpty ? "" : t.prefix(1).uppercased() + t.dropFirst() }

    // ---- a row's lines (serverNow: the server's clock now, ms) ----
    /// Line 1, the state words: "Running · 12:41".
    static func stateWords(_ r: JSON, serverNow: Int64, kept: Bool = false) -> String {
        var w: String
        let started = r["started_at"].int64
        switch r["state"].string {
        case "preparing": w = "Getting ready"
        case "starting": w = started > 0 ? "Starting · \(clock(serverNow - started))" : "Starting"
        case "running": w = started > 0 ? "Running · \(clock(serverNow - started))" : "Running"
        case "stopping": w = "Stopping"
        case "stopped":
            // (the user's own Stop of a browser holds: the agent's next request doesn't start it)
            let word = r["kind"].string == "browser" && r["detail"]["held"].bool ? "Stopped by you" : "Stopped"
            let own = r["disk"]["own"].int64
            w = kept && own > 0 ? "\(word) · \(bytes(own)) kept" : word
        case "failed": w = "Couldn't start"
        default: w = r["state"].string
        }
        return r["stale"].bool ? "\(w) · not reporting" : w
    }
    /// Line 2, what it is and holds: [(text, warn)] joined " · " (none when it doesn't run).
    static func holdParts(_ r: JSON) -> [(text: String, warn: Bool)] {
        guard ["running", "starting", "stopping"].contains(r["state"].string) else { return [] }
        var out: [(text: String, warn: Bool)] = []
        let d = r["detail"]
        switch r["kind"].string {
        case "docker":
            let n = d["containers"].int
            out.append((n == 0 ? "no containers" : n == 1 ? "1 container" : "\(n) containers", false))
            let ports = portsWord(d["ports"].array.map(\.int))
            if !ports.isEmpty { out.append((ports, false)) }
            if d["tier"].string == "compose" { out.insert(("Docker (no VM)", false), at: 0); return out } // (a rootless engine: no VM, no limit of its own)
        case "android":
            let what = deviceWhat(d)
            if !what.isEmpty { out.append((what, false)) }
        case "browser":
            let what = browserWhat(d)
            if !what.isEmpty { out.append((what, false)) }
        default: break
        }
        let limit = r["memory"]["limit"].int64
        if limit > 0 {
            let used = r["memory"]["used"].int64
            let full = Double(used) > 0.9 * Double(limit)
            out.append((bytesOf(used, limit) + (full ? " · nearly full" : ""), full))
        }
        let cpus = r["cpus"].int
        if cpus > 0 { out.append((cpus == 1 ? "1 CPU" : "\(cpus) CPUs", false)) }
        return out
    }
    static func holdLine(_ r: JSON) -> String { holdParts(r).map(\.text).joined(separator: " · ") }
    /// The ports its containers publish, reachable in the chat at localhost: "Ports 8080, 5432" (4 at most, then "+N").
    static func portsWord(_ ports: [Int]) -> String {
        let p = ports.filter { $0 > 0 }
        if p.isEmpty { return "" }
        return "Ports " + p.prefix(4).map(String.init).joined(separator: ", ") + (p.count > 4 ? " +\(p.count - 4)" : "")
    }
    /// Line 3, its disk: "Disk 1.4 GB · shares 3.2 GB".
    static func diskLine(_ r: JSON) -> String {
        if r["state"].string == "preparing" || !r["disk"].exists { return "" }
        let own = r["disk"]["own"].int64, shared = r["disk"]["shared"].int64
        if own <= 0 && shared <= 0 { return "" }
        return shared > 0 ? "Disk \(bytes(own)) · shares \(bytes(shared))" : "Disk \(bytes(own))"
    }
    static func diskTip(_ r: JSON) -> String {
        guard r["disk"].exists else { return "" }
        let own = "\(bytes(r["disk"]["own"].int64)) is this chat's own and is freed with it."
        let shared = r["disk"]["shared"].int64
        let m = r["machine"].string.isEmpty ? "its machine" : r["machine"].string
        return shared > 0 ? own + " \(bytes(shared)) is shared with other chats on \(m), counted once." : own
    }
    /// Line 4, when it stops, or why it stopped or failed.
    static func stopLine(_ r: JSON, serverNow: Int64) -> String {
        switch r["state"].string {
        case "running", "starting":
            let s = r["stops"], text = s["text"].string
            if text.isEmpty { return "" }
            let at = s["at"].int64
            if at > 0 && at - serverNow < 600_000 {
                let left = clock(max(0, at - serverNow))
                if let m = text.range(of: #"^after \d+ min(utes)? "#, options: .regularExpression) {
                    return "Stops in \(left) \(text[m.upperBound...])"
                }
                return "Stops in \(left)"
            }
            return "Stops \(text)"
        case "stopped":
            let reason = r["reason"].string
            let why = !reason.isEmpty ? reason : [
                "idle": "not used for a while", "user": "you stopped it", "agent": "the agent stopped it",
                "chat": "the chat stopped", "machine": "the machine stopped it", "error": "an error",
            ][r["by"].string] ?? ""
            let at = r["stopped_at"].int64
            var t = at > 0 ? "Stopped \(ago(serverNow - at))" : "Stopped"
            if !why.isEmpty { t = "\(t): \(why)" }
            let own = r["disk"]["own"].int64
            if own > 0 { t = "\(t). Disk kept: \(bytes(own))" }
            return t
        case "failed":
            let reason = r["reason"].string
            return cap(reason.isEmpty ? "it couldn't start" : reason)
        default: return ""
        }
    }
    /// A preparing row's line: "Building the VM image · 1.1 of 1.7 GB · 0:48" (`since`: when this
    /// app saw it start preparing, local ms; 0 unknown).
    static func prepLine(_ r: JSON, since: Int64, localNow: Int64) -> String {
        let p = r["progress"]
        var t = p["text"].string.isEmpty ? "Getting ready" : p["text"].string
        if p["unit"].string == "bytes" && p["total"].int64 > 0 { t += " · " + bytesOf(p["done"].int64, p["total"].int64) }
        if since > 0 { t += " · " + clock(localNow - since) }
        return t
    }
    /// Its share done, or nil while unknown (an indeterminate bar).
    static func prepShare(_ r: JSON) -> Double? {
        let p = r["progress"], total = p["total"].double
        return total > 0 ? min(1, p["done"].double / total) : nil
    }

    // ---- the buttons' words ----
    static func stopConfirm(_ r: JSON) -> String {
        if r["state"].string == "preparing" { return "Stop? It won't start" } // (the machine's image build goes on for the others)
        switch r["kind"].string {
        case "docker": return "Stop? Its containers stop"
        case "android": return "Stop? The app's state stays"
        case "browser": return "Stop? Its profile stays"
        default: return "Stop?"
        }
    }
    static func stopTip(_ r: JSON) -> String {
        switch r["kind"].string {
        case "docker": return "Docker starts again if the agent uses it."
        case "android": return "The device starts again only when the agent asks for it."
        case "browser": return "It stays stopped until the agent starts it on purpose, or you start it here."
        default: return ""
        }
    }
    static func freeConfirm(_ r: JSON) -> String {
        let own = r["disk"]["own"].int64
        if own <= 0 { return "Free disk?" }
        switch r["kind"].string {
        case "docker": return "Free \(bytes(own))? Images download again"
        case "android": return "Free \(bytes(own))? Installed apps go"
        case "browser": return "Free \(bytes(own))? Sign-ins and downloads go"
        default: return "Free \(bytes(own))?"
        }
    }

    // ---- shared items ----
    static func sharedName(_ kind: String, api: Int = 0) -> String {
        switch kind {
        case "docker-image": return "VM image"
        case "docker-cache": return "Image cache"
        case "android-emulator": return "Android emulator"
        case "android-system": return api > 0 ? versionName(api) : "Android system image"
        case "browser-root": return "Browser root"
        default: return kind
        }
    }
    /// Remove on a machine's shared item asks with what goes with it.
    static func sharedRemoveConfirm(_ it: JSON) -> String {
        if it["kind"].string == "android-emulator" { return "Remove? Every version and its devices go too" }
        let d = it["disks"].int
        if d == 1 { return "Remove? 1 chat's device goes too" }
        if d > 1 { return "Remove? \(d) chats' devices go too" }
        let disk = it["disk"].int64
        return disk > 0 ? "Remove \(bytes(disk))? Downloaded again if needed" : "Remove? Downloaded again if needed"
    }

    // ---- the browser ----
    /// "Chrome 159": the major version of its Chrome ("Chrome" before one is known).
    static func chromeWord(_ v: String) -> String {
        let major = v.split(separator: ".").first.map(String.init) ?? ""
        return !major.isEmpty && major.allSatisfy(\.isNumber) ? "Chrome \(major)" : "Chrome"
    }
    static func shapeName(_ id: String) -> String {
        id == "desktop" ? "Desktop" : id == "laptop" ? "Laptop" : id == "tablet" ? "Tablet" : ""
    }
    /// "Desktop · 1280×800 · WebGL", plus "in control" while a viewer holds it.
    static func browserWhat(_ d: JSON) -> String {
        var parts: [String] = []
        let name = shapeName(d["shape"].string)
        if !name.isEmpty { parts.append(name) }
        if d["width"].int > 0 && d["height"].int > 0 { parts.append("\(d["width"].int)×\(d["height"].int)") }
        if d["webgl"].bool { parts.append("WebGL") }
        if d["control"].string == "user" { parts.append("in control") }
        return parts.joined(separator: " · ")
    }
    static func browserStep(_ step: String) -> String {
        switch step {
        case "root": return "Browser root (once per machine)"
        case "chrome": return "Chrome download"
        case "start": return "Starting the browser"
        default: return step
        }
    }
    static let browserDocs = "https://github.com/Sh1d0w/switchboard-core/blob/main/docs/site/how-to/browser-for-agents.md#what-a-machine-needs"
    static let apparmorNote = "Set up adds an AppArmor profile, switchboard-browser, which lets Switchboard's browser units (and any local program that asks for it by name) use user namespaces, as Ubuntu's own profiles for browsers do."
    static let browserUpdateLine = "Update this machine to give its agents a browser"

    // ---- Android devices ----
    static func profileName(_ id: String) -> String {
        id == "phone" ? "Phone" : id == "phone_hd" ? "Phone HD" : id == "tablet" ? "Tablet" : id
    }
    static let versionNames = [34: "Android 14", 35: "Android 15", 36: "Android 16"]
    static func versionName(_ api: Int, _ name: String = "") -> String {
        let n = name.isEmpty ? (versionNames[api] ?? "") : name
        return n.isEmpty ? "Android API \(api)" : "\(n) (API \(api))"
    }
    static func deviceTitle(_ d: JSON) -> String {
        let api = d["api"].int
        let v = !d["name"].string.isEmpty ? d["name"].string : api > 0 ? (versionNames[api] ?? "API \(api)") : ""
        return [v, profileName(d["profile"].string)].filter { !$0.isEmpty }.joined(separator: " · ")
    }
    static func deviceWhat(_ d: JSON) -> String {
        var parts: [String] = []
        if d["api"].int > 0 { parts.append("API \(d["api"].int)") }
        if !d["profile"].string.isEmpty { parts.append(profileName(d["profile"].string)) }
        if d["width"].int > 0 && d["height"].int > 0 { parts.append("\(d["width"].int)×\(d["height"].int)") }
        return parts.joined(separator: " · ")
    }
    static func deviceStep(_ step: String, _ d: JSON) -> String {
        switch step {
        case "emulator": return "Android emulator"
        case "image": return d["api"].int > 0 ? versionName(d["api"].int, d["name"].string) : "Android system image"
        case "base": return "First boot (once)"
        case "start": return "Starting the device"
        default: return step
        }
    }
    static func watchingWord(_ n: Int) -> String { n <= 0 ? "" : "\(n) watching" }
    static func viewersOf(_ r: JSON) -> Int { watchable(r["kind"].string) ? r["detail"]["viewers"].int : 0 }

    // ---- a row's title ----
    static func rowTitle(_ r: JSON) -> String {
        if r["kind"].string == "android" {
            let t = deviceTitle(r["detail"])
            return t.isEmpty ? kindName("android") : t
        }
        return kindName(r["kind"].string)
    }
    /// The name's quiet second half: a browser's Chrome ("Chrome 159").
    static func titleDetail(_ r: JSON) -> String { r["kind"].string == "browser" ? chromeWord(r["detail"]["chrome"].string) : "" }

    // ---- several ----
    /// "Running beside this chat: Docker (3 containers, 2.1 GB)" (`title`: a chat's title, for a tree).
    static func chipTip(_ list: [JSON], tree: Bool, title: (String) -> String) -> String {
        let parts = list.map { r -> String in
            var what: String
            switch r["state"].string {
            case "failed": what = "couldn't start"
            case "preparing": what = "getting ready"
            case "starting": what = "starting"
            case "stopping": what = "stopping"
            default:
                var bits: [String] = []
                let d = r["detail"]
                switch r["kind"].string {
                case "docker" where d.exists:
                    let n = d["containers"].int
                    bits.append(n == 1 ? "1 container" : "\(n) containers")
                case "android" where d.exists:
                    let t = deviceTitle(d)
                    if !t.isEmpty { bits.append(t) }
                    let w = watchingWord(d["viewers"].int)
                    if !w.isEmpty { bits.append(w) }
                case "browser" where d.exists:
                    bits.append(chromeWord(d["chrome"].string))
                    let w = watchingWord(d["viewers"].int)
                    if !w.isEmpty { bits.append(w) }
                default: break
                }
                if r["memory"]["used"].int64 > 0 { bits.append(bytes(r["memory"]["used"].int64)) }
                what = bits.joined(separator: ", ")
            }
            let t = title(r["thread_id"].string)
            let name = tree ? "\(kindName(r["kind"].string)) for \(t.isEmpty ? "an agent" : t)" : kindName(r["kind"].string)
            return what.isEmpty ? name : "\(name) (\(what))"
        }
        return (tree ? "Running beside this chat's agents: " : "Running beside this chat: ") + parts.joined(separator: ", ")
    }
    /// "5.3 GB · 2.9 GB disk": the running ones' memory, and the own disks.
    static func totalsLine(_ list: [JSON]) -> String {
        var mem: Int64 = 0, disk: Int64 = 0
        for r in list { mem += memUsed(r); disk += r["disk"]["own"].int64 }
        var out: [String] = []
        if mem > 0 { out.append(bytes(mem)) }
        if disk > 0 { out.append("\(bytes(disk)) disk") }
        return out.joined(separator: " · ")
    }
    /// "2 Docker · 1 device": the not stopped, per kind.
    static func countsLine(_ list: [JSON]) -> String {
        let live = list.filter { $0["state"].string != "stopped" }
        var n: [String: Int] = [:]
        for r in live { n[r["kind"].string, default: 0] += 1 }
        return kinds(live).map { k -> String in
            let c = n[k] ?? 0
            switch k {
            case "docker": return "\(c) Docker"
            case "android": return c == 1 ? "1 device" : "\(c) devices"
            case "browser": return c == 1 ? "1 browser" : "\(c) browsers"
            default: return "\(c) \(k)"
            }
        }.joined(separator: " · ")
    }
    /// What runs on a machine, for its row: "2 Docker · 9.4 GB" ("" when nothing runs). `known`:
    /// the store's resources there (its events); else the machine's own totals.
    static func machineLine(totals t: JSON, known: [JSON]) -> String {
        let list = known.filter { $0["state"].string != "stopped" }
        if !list.isEmpty {
            let mem = list.reduce(Int64(0)) { $0 + memUsed($1) }
            return [countsLine(list), mem > 0 ? bytes(mem) : ""].filter { !$0.isEmpty }.joined(separator: " · ")
        }
        if !known.isEmpty { return "" }
        if t["running"].int > 0 {
            return ["\(t["running"].int) running", t["memory_used"].int64 > 0 ? bytes(t["memory_used"].int64) : ""]
                .filter { !$0.isEmpty }.joined(separator: " · ")
        }
        return ""
    }
    /// A chat's summary ([{kind, state}]) as words: "Runs Docker and Browser".
    static func summaryTip(_ sum: [JSON]) -> String {
        let names = kinds(sum).map(kindName)
        if names.isEmpty { return "" }
        return "Runs " + (names.count == 1 ? names[0] : names.dropLast().joined(separator: ", ") + " and " + names.last!)
    }

    // ---- capability ----
    static let tiers: [String: [String]] = ["docker": ["vm", "compose", "none"], "android": ["device", "none"], "browser": ["browser", "none"]]
    /// A kind's capability from a machine's (or a setup line's) `capability`, nested by kind; an
    /// unknown tier reads as none. `.null` when absent (an older machine).
    static func capOf(_ c: JSON, _ kind: String = "docker") -> JSON {
        let k = c[kind]
        guard case .object(var o) = k else { return .null }
        if !(tiers[kind] ?? ["none"]).contains(k["tier"].string) { o["tier"] = "none" }
        return .object(o)
    }
    /// A kind's capability whatever shape it comes in: nested by kind, or the kind's own.
    static func kindCap(_ c: JSON, _ kind: String) -> JSON {
        if c[kind].exists { return c[kind] }
        return c["tier"].exists ? c : .null
    }
    /// "VM", "Docker (no VM)" … : a machine's Docker capability as a label.
    static func dockerCapLabel(_ c: JSON) -> String {
        switch capOf(c)["tier"].string {
        case "vm": return "Docker (VM)"
        case "compose": return "Docker (no VM)"
        default: return "No Docker"
        }
    }
}
