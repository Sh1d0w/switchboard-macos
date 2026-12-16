import SwiftUI

/// Project settings → Docker & devices (RES-003, RES-013, RES-017): what the project's agents may
/// run (the Docker switch; Android devices, with their version and shape; the browser, with its
/// shape and WebGL), each machine's readiness with Prepare now and Check again, and what runs now
/// with Stop all. Each switch applies at once (PATCH /projects/{id}); readiness follows the
/// machines' `resource_shared` events, the read's word until one comes.
struct ProjectResourcesSection: View {
    @Environment(AppStore.self) private var store
    @Environment(\.openSettings) private var openSettings
    let projectID: String
    let reload: () async -> Void
    /// The project as the list and its events have it: docker, android, browser and their
    /// options (GET /projects/{id} doesn't carry them).
    var details: JSON { store.project(projectID)?.raw ?? .null }

    @State private var detail: JSON = .null   // GET /projects/{id}/resources
    @State private var setup: JSON = .null    // GET /resources/setup (android, browser)
    @State private var err = ""
    @State private var switching = false
    @State private var preparing: Set<String> = []  // "docker", "android", "browser", "browser:<machine>", "android:<machine>"
    @State private var stoppingAll = false
    @State private var loadAgain = 0

    // ---- the project's switches ----
    var dockerOn: Bool { details["docker"].string != "off" }          // ("" from an older server: on)
    var dockerDefault: Bool { dockerOn && details["docker_default"].bool }
    var dockerSet: Bool { details["docker_default"].boolOrNil == false }
    var androidSupported: Bool { ResourceStore.kindSupported(store.machines, "android") }
    var androidOn: Bool { details["android"].string == "on" }
    var browserSupported: Bool { ResourceStore.kindSupported(store.machines, "browser") }
    var browserOn: Bool { details["browser"].string == "on" }
    var browserSet: Bool { details["browser_default"].boolOrNil == false }
    var serverBrowserOn: Bool { setup["browser"]["on"].boolOrNil != false }
    var shapes: [JSON] {
        let s = setup["browser"]["shapes"].array
        return !s.isEmpty ? s : [["id": "desktop", "width": 1280, "height": 800], ["id": "laptop", "width": 1440, "height": 900], ["id": "tablet", "width": 820, "height": 1180]]
    }
    var browserShape: String { details["browser_shape"].string.isEmpty ? (shapes.first?["id"].string ?? "desktop") : details["browser_shape"].string }
    var versions: [JSON] { setup["android"]["versions"].array }
    var profiles: [JSON] { setup["android"]["profiles"].array }
    var defaultApi: Int { versions.first { $0["default"].bool }?["api"].int ?? 0 }
    var androidApi: Int { details["android_api"].int > 0 ? details["android_api"].int : defaultApi }
    var androidProfile: String { details["android_profile"].string.isEmpty ? "phone" : details["android_profile"].string }
    var licenseAccepted: Bool { setup["android"]["license_accepted"].bool }
    var machinesRead: [JSON] { detail["machines"].array }

    // ---- readiness, live from resource_shared ----
    func sharedItem(_ machineID: String, _ match: (JSON) -> Bool) -> JSON? {
        store.res.sharedOn(machineID).first { match($0) && $0["state"].string != "removed" }
    }
    func dockerReadiness(_ m: JSON) -> (state: String, item: JSON?) {
        let it = sharedItem(m["machine_id"].string) { $0["kind"].string == "docker-image" }
        if let it { return (["ready", "preparing", "failed"].contains(it["state"].string) ? it["state"].string : "missing", it) }
        return (m["prepared"]["docker"].string, nil)
    }
    func browserReadiness(_ m: JSON) -> (state: String, item: JSON?) {
        let it = sharedItem(m["machine_id"].string) { $0["kind"].string == "browser-root" }
        if let it { return (["ready", "preparing", "failed"].contains(it["state"].string) ? it["state"].string : "missing", it) }
        return (m["prepared"]["browser"].string, nil)
    }
    func androidReadiness(_ m: JSON) -> (state: String, item: JSON?) {
        let it = sharedItem(m["machine_id"].string) { $0["kind"].string == "android-system" && $0["api"].int == androidApi }
        if let it {
            let st = it["state"].string
            if st == "preparing" || st == "failed" { return (st, it) }
            return (st == "ready" && it["profiles"].strings.contains(androidProfile) ? "ready" : "missing", it)
        }
        return (m["prepared"]["android"].string, nil)
    }

    var body: some View {
        let rows = store.res.project(projectID).sorted(by: Res.byWorst)
        let live = rows.filter { Res.live($0) && !$0["stale"].bool }
        Section {
            dockerSwitch
            if androidSupported { androidSwitch }
            if browserSupported { browserSwitch }
        } header: {
            Text("What agents may run")
        } footer: {
            Text("Applies at once. Off: the project's agents lose it at their next turn and what runs stops; their disks are kept until their chats are done.")
                .font(.caption).foregroundStyle(.secondary)
        }
        machinesBlock
        Section {
            if rows.isEmpty {
                Text("Nothing extra is running, and no disk is kept.").foregroundStyle(.secondary)
            } else {
                TimelineView(.periodic(from: .now, by: 1)) { ctx in
                    VStack(spacing: 0) {
                        ForEach(Array(rows.enumerated()), id: \.element["id"].string) { i, r in
                            if i > 0 { Divider() }
                            ResourceRow(r: r, localNow: Int64(ctx.date.timeIntervalSince1970 * 1000),
                                        chatTitle: (store.threads[r["thread_id"].string]?.title ?? "") + (r["machine"].string.isEmpty ? "" : " · " + r["machine"].string),
                                        keptInState: true)
                        }
                    }
                }
            }
        } header: {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Running now")
                    let t = totals(rows)
                    if !t.isEmpty { Text(t).font(.caption).foregroundStyle(.secondary).textCase(nil) }
                }
                Spacer()
                if !live.isEmpty {
                    ArmedButton(title: "Stop all", armed: "Stop all \(live.count)?") {
                        stoppingAll = true
                        Task {
                            do { _ = try await store.api().call("POST", "/projects/\(projectID)/resources/stop", body: [:]) }
                            catch { store.toast(error.localizedDescription, error: true) }
                            stoppingAll = false
                        }
                    }
                    .disabled(stoppingAll).controlSize(.small).textCase(nil)
                }
            }
        }
        .task(id: "\(projectID)/\(loadAgain)") { await load() }
        .onChange(of: store.res.shared.count) { loadAgain += 1 }
        .onChange(of: store.machines.map(\.online)) { loadAgain += 1 }
    }

    func totals(_ rows: [JSON]) -> String {
        let ids = Set(machinesRead.map { $0["machine_id"].string })
        let sharedBytes = store.res.shared.values.filter { ids.contains($0["machine_id"].string) }.reduce(Int64(0)) { $0 + $1["disk"].int64 }
        var parts: [String] = []
        let counts = Res.countsLine(rows)
        if !counts.isEmpty { parts.append(counts) }
        let mem = rows.reduce(Int64(0)) { $0 + Res.memUsed($1) }, disk = rows.reduce(Int64(0)) { $0 + $1["disk"]["own"].int64 }
        if mem > 0 { parts.append("\(Res.bytes(mem)) memory") }
        if disk > 0 { parts.append("\(Res.bytes(disk)) disk") }
        var t = parts.joined(separator: " · ")
        if sharedBytes > 0 { t += (t.isEmpty ? "" : " ") + "+ \(Res.bytes(sharedBytes)) shared" }
        return t
    }

    // MARK: - The switches

    @ViewBuilder var dockerSwitch: some View {
        Toggle(isOn: Binding(get: { dockerOn }, set: { patch(["docker": .string($0 ? "on" : "off")]) })) {
            Text("Docker for agents")
            Text("Agents run containers and compose stacks in a small VM of their own. Started on first use, stopped with the chat."
                 + (dockerDefault ? "\nOn (default)." : ""))
        }
        .disabled(switching)
        .accessibilityIdentifier("projectDocker")
        if dockerSet {
            Button("Use the default (on)") { patch(["docker": ""]) }.buttonStyle(.link).disabled(switching)
        }
    }

    @ViewBuilder var androidSwitch: some View {
        Toggle(isOn: Binding(get: { androidOn }, set: { patch(["android": .string($0 ? "on" : "")]) })) {
            Text("Android devices")
            Text("Agents start an Android emulator beside their chat to install, test, screenshot and record the app. You can watch its screen. Off by default.")
        }
        .disabled(switching)
        if androidOn {
            if !versions.isEmpty {
                Picker("Android version", selection: Binding(get: { androidApi }, set: { patch(["android_api": .number(Double($0))]) })) {
                    ForEach(versions, id: \.["api"].int) { v in
                        let n = Res.versionName(v["api"].int, v["name"].string)
                        Text(v["default"].bool ? "\(n) (default)" : n).tag(v["api"].int)
                    }
                }
                .disabled(switching)
            }
            if !profiles.isEmpty {
                Picker("Device", selection: Binding(get: { androidProfile }, set: { patch(["android_profile": .string($0)]) })) {
                    ForEach(profiles, id: \.["id"].string) { p in
                        Text("\(Res.profileName(p["id"].string)) · \(p["width"].int)×\(p["height"].int)").tag(p["id"].string)
                    }
                }
                .disabled(switching)
            }
            if setup["android"].exists && !licenseAccepted {
                HStack {
                    Label("Android isn't set up on this server yet: devices can't start until it is. Set it up in Settings → Docker & devices, where its licence is.",
                          systemImage: "exclamationmark.triangle.fill").foregroundStyle(.sbYellow)
                    Spacer()
                    Button("Open Settings") { store.settingsPane = "resources"; openSettings() }
                }
            }
            HStack {
                Text("Prepare now sets this version and device up on the project's machines, so an agent's first device starts in under a minute.")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Prepare now") { prepare("android") }
                    .disabled(!licenseAccepted || preparing.contains("android"))
                    .help(licenseAccepted ? "" : "Set Android up in Settings first.")
            }
        }
    }

    @ViewBuilder var browserSwitch: some View {
        let ready = machinesRead.filter { Res.capOf($0["capability"], "browser")["tier"].string == "browser" }
        let readyCount = ready.filter { browserReadiness($0).state == "ready" }.count
        Toggle(isOn: Binding(get: { browserOn }, set: { patch(["browser": .string($0 ? "on" : "off")]) })) {
            Text("Browser")
            Text("Agents get a Chrome of their own beside their chat to open and test web pages, and you can watch it."
                 + (browserSet ? "" : "\n" + (serverBrowserOn ? "On (default)." : "Off (default)."))
                 + (browserOn && !ready.isEmpty ? " Ready on \(readyCount) of \(ready.count) machines." : ""))
        }
        .disabled(switching)
        .accessibilityIdentifier("projectBrowser")
        if browserSet {
            Button(serverBrowserOn ? "Use the default (on)" : "Use the default (off)") { patch(["browser": ""]) }
                .buttonStyle(.link).disabled(switching)
        }
        if browserOn {
            Picker("Shape", selection: Binding(get: { browserShape }, set: { patch(["browser_shape": .string($0)]) })) {
                ForEach(Array(shapes.enumerated()), id: \.element["id"].string) { i, p in
                    let n = Res.shapeName(p["id"].string).isEmpty ? p["id"].string : Res.shapeName(p["id"].string)
                    let t = "\(n) · \(p["width"].int)×\(p["height"].int)"
                    Text(i == 0 ? "\(t) (default)" : t).tag(p["id"].string)
                }
            }
            .disabled(switching)
            .accessibilityIdentifier("projectBrowserShape")
            Toggle(isOn: Binding(get: { details["browser_webgl"].bool }, set: { patch(["browser_webgl": .bool($0)]) })) {
                Text("WebGL (software)")
                Text("For pages that need a WebGL context (three.js, canvas games). Slower and uses more CPU; from each browser's next start.")
            }
            .disabled(switching)
            HStack {
                Text("Prepare now builds the browser's root (Chrome included, about 1 GB) on the project's machines, so an agent's first page opens in about a second.")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Prepare now") { prepare("browser") }
                    .disabled(preparing.contains("browser") || !ready.contains { $0["online"].bool && !["ready", "preparing"].contains(browserReadiness($0).state) })
            }
        }
    }

    // MARK: - The machines

    @ViewBuilder var machinesBlock: some View {
        let anyToPrepare = machinesRead.contains { m in
            m["online"].bool && !["none", "compose"].contains(Res.capOf(m["capability"])["tier"].string) && dockerReadiness(m).state != "ready"
        }
        Section {
            if !err.isEmpty {
                Text(err).foregroundStyle(.sbRed)
            } else if detail.isNull {
                Text("Reading…").foregroundStyle(.secondary)
            }
            ForEach(machinesRead, id: \.["machine_id"].string) { m in machineRow(m) }
        } header: {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("On this project's machines")
                    Text(androidOn ? "Prepared machines start Docker in seconds and devices in under a minute. Others get what they need the first time an agent uses it (a few minutes, once)."
                         : !dockerOn && browserOn ? "Prepared machines start a browser in about a second. Others build what they need the first time an agent uses it (a few minutes, once)."
                         : "Prepared machines start Docker in seconds. Others build what they need the first time an agent uses it (a few minutes, once).")
                        .font(.caption).foregroundStyle(.secondary).textCase(nil)
                }
                Spacer()
                if dockerOn {
                    Button(androidOn ? "Prepare Docker" : "Prepare now") { prepare("docker") }
                        .disabled(preparing.contains("docker") || !anyToPrepare).controlSize(.small).textCase(nil)
                }
            }
        }
    }

    @ViewBuilder func machineRow(_ m: JSON) -> some View {
        let mid = m["machine_id"].string, name = m["machine"].string
        let online = m["online"].bool
        let cap = Res.capOf(m["capability"])
        let ac = Res.capOf(m["capability"], "android")
        let bc = Res.capOf(m["capability"], "browser")
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Image(systemName: mid == "local" ? "server.rack" : "desktopcomputer")
                    .overlay(alignment: .bottomTrailing) {
                        Circle().fill(online ? Color.sbGreen : .sbRed).frame(width: 6, height: 6)
                    }
                Text(name).fontWeight(.medium)
            }
            if dockerOn {
                let rd = dockerReadiness(m)
                HStack(alignment: .firstTextBaseline) {
                    Text(dockerLine(online: online, cap: cap, rd: rd)).font(.caption)
                        .foregroundStyle(rd.state == "failed" || (online && cap["tier"].string == "none") ? Color.orange : Color.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if rd.state == "preparing", let p = rd.item.flatMap({ Res.prepShare($0) }) { ProgressView(value: p).frame(width: 80).controlSize(.small) }
                    Spacer()
                    if online && (cap["tier"].string == "none" || rd.state == "failed") {
                        Button(cap["tier"].string == "none" ? "Check again" : "Try again") {
                            machineAct(mid, kind: "docker", ok: cap["tier"].string == "none" ? "Checked \(name) again" : "")
                        }
                        .controlSize(.small)
                    }
                }
                if online, !cap["command"].string.isEmpty {
                    CopyRow(label: "Fix", value: cap["command"].string)
                }
            }
            if androidSupported && androidOn {
                let rd = androidReadiness(m)
                HStack(alignment: .firstTextBaseline) {
                    Text(androidLine(online: online, cap: ac, rd: rd)).font(.caption)
                        .foregroundStyle(rd.state == "failed" || (online && ac["tier"].string != "device") ? Color.orange : Color.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    if online && (ac["tier"].string == "none" || rd.state == "failed") {
                        Button(ac["tier"].string == "none" ? "Check again" : "Try again") {
                            if ac["tier"].string == "none" { machineAct(mid, kind: "android", ok: "Checked \(name) again") }
                            else { prepare("android", machine: mid) }
                        }
                        .controlSize(.small)
                    }
                }
            }
            if browserSupported && browserOn {
                let rd = browserReadiness(m)
                let has = m["capability"]["browser"].exists
                HStack(alignment: .firstTextBaseline) {
                    Text(browserLine(online: online, has: has, cap: bc, rd: rd)).font(.caption)
                        .foregroundStyle(rd.state == "failed" || (online && has && bc["tier"].string != "browser") ? Color.orange : Color.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("projectBrowserLine")
                    Spacer()
                    if online && has && (bc["tier"].string == "none" || rd.state == "failed") {
                        Button(bc["tier"].string != "none" ? "Try again" : bc["fix"].string == "apparmor" ? "Set up" : "Check again") {
                            if bc["tier"].string == "none" { machineAct(mid, kind: "browser", ok: "Checked \(name) again") }
                            else { prepare("browser", machine: mid) }
                        }
                        .disabled(preparing.contains("browser:" + mid))
                        .controlSize(.small)
                    }
                }
                if online && bc["fix"].string == "apparmor" {
                    Text(Res.apparmorNote).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(.vertical, 2)
    }

    func dockerLine(online: Bool, cap: JSON, rd: (state: String, item: JSON?)) -> String {
        if !online { return "Docker: offline" }
        if cap["tier"].string == "none" { return "Docker can't run here: " + (cap["reason"].string.isEmpty ? "not supported" : cap["reason"].string) }
        if cap["tier"].string == "compose" { return "Docker (no VM): no KVM on this machine" }
        switch rd.state {
        case "ready":
            let d = rd.item?["disk"].int64 ?? 0
            return d > 0 ? "Docker ready · VM image \(Res.bytes(d))" : "Docker ready"
        case "preparing":
            let t = rd.item?["progress"]["text"].string ?? ""
            return "Docker: " + (t.isEmpty ? "building the VM image" : t)
        case "failed":
            let r = rd.item?["reason"].string ?? ""
            return r.isEmpty ? "Docker couldn't be prepared here" : "Docker couldn't be prepared here: \(r)"
        default: return "Docker: not prepared (the first agent to use it prepares it)"
        }
    }

    func androidLine(online: Bool, cap: JSON, rd: (state: String, item: JSON?)) -> String {
        if !online { return "Android devices: offline" }
        if cap["tier"].string != "device" {
            var t = cap["reason"].string.isEmpty ? "not supported" : cap["reason"].string
            let pk = cap["packages"].strings
            if let f = pk.first, !t.contains(f) { t += " (missing: \(pk.joined(separator: ", ")))" }
            return "Android devices can't run here: \(t)"
        }
        let vname = Res.versionName(androidApi, versions.first { $0["api"].int == androidApi }?["name"].string ?? "")
        switch rd.state {
        case "ready":
            let d = rd.item?["disk"].int64 ?? 0
            return d > 0 ? "\(vname) ready · \(Res.bytes(d))" : "\(vname) ready"
        case "preparing":
            let p = rd.item?["progress"] ?? .null
            let t = p["text"].string.isEmpty ? "preparing" : p["text"].string
            return p["unit"].string == "bytes" && p["total"].int64 > 0 ? "\(vname): \(t) · \(Res.bytesOf(p["done"].int64, p["total"].int64))" : "\(vname): \(t)"
        case "failed":
            let r = rd.item?["reason"].string ?? ""
            return r.isEmpty ? "\(vname) couldn't be prepared here" : "\(vname) couldn't be prepared here: \(r)"
        default: return "\(vname): not prepared (the first agent to ask for a device here prepares it)"
        }
    }

    func browserLine(online: Bool, has: Bool, cap: JSON, rd: (state: String, item: JSON?)) -> String {
        if !online { return "Browser: offline" }
        if !has { return "Browser: " + Res.browserUpdateLine }
        if cap["tier"].string != "browser" { return "A browser can't run here: " + (cap["reason"].string.isEmpty ? "not supported" : cap["reason"].string) }
        switch rd.state {
        case "ready":
            let it = rd.item ?? .null
            return ["Browser ready", it["chrome"].string.isEmpty ? "" : Res.chromeWord(it["chrome"].string), it["disk"].int64 > 0 ? Res.bytes(it["disk"].int64) : ""]
                .filter { !$0.isEmpty }.joined(separator: " · ")
        case "preparing":
            let p = rd.item?["progress"] ?? .null
            let t = p["text"].string.isEmpty ? "building its root" : p["text"].string
            return p["unit"].string == "bytes" && p["total"].int64 > 0 ? "Browser: \(t) · \(Res.bytesOf(p["done"].int64, p["total"].int64))" : "Browser: \(t)"
        case "failed":
            let r = rd.item?["reason"].string ?? ""
            return r.isEmpty ? "The browser couldn't be prepared here" : "The browser couldn't be prepared here: \(r)"
        default: return "Browser: not prepared (the first agent to open a page here prepares it)"
        }
    }

    // MARK: - Calls

    func load() async {
        guard let c = store.client, ResourceStore.supported(store.machines) else { return }
        if androidSupported || browserSupported, let s = try? await c.get("/resources/setup") { setup = s }
        let asked = store.res.ask()
        do {
            let d = try await c.get("/projects/\(projectID)/resources")
            err = ""; detail = d
            store.res.merge(d, scope: .project(projectID), asked: asked)
        } catch {
            err = error.localizedDescription
        }
    }

    func patch(_ body: [String: JSON]) {
        guard !switching else { return } // (its answer first)
        switching = true
        Task {
            do { _ = try await store.api().call("PATCH", "/projects/\(projectID)", body: .object(body)) }
            catch { store.toast(error.localizedDescription, error: true) }
            await store.loadProjects()
            await reload()
            switching = false
            loadAgain += 1
        }
    }

    func prepare(_ kind: String, machine: String? = nil) {
        let key = machine.map { "\(kind):\($0)" } ?? kind
        guard !preparing.contains(key) else { return }
        preparing.insert(key)
        Task {
            do {
                let r = try await store.api().call("POST", "/projects/\(projectID)/resources/\(kind)/prepare",
                                                   body: machine.map { ["machines": [.string($0)]] } ?? [:])
                if machine == nil && r["machines"].array.isEmpty {
                    let what = kind == "docker" ? "Docker" : kind == "android" ? "Android devices" : "a browser"
                    store.toast("No machine to prepare: they're ready, offline or can't run \(what)")
                }
            } catch {
                store.toast(error.localizedDescription, error: true)
            }
            preparing.remove(key)
            loadAgain += 1
        }
    }

    func machineAct(_ id: String, kind: String, ok: String) {
        Task {
            do {
                _ = try await store.api().call("POST", "/machines/\(id)/resources/setup", body: ["kind": .string(kind)])
                if !ok.isEmpty { store.toast(ok) }
            } catch {
                store.toast(error.localizedDescription, error: true)
            }
            loadAgain += 1
        }
    }
}
