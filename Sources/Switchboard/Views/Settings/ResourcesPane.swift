import SwiftUI

/// Settings → Docker & devices (RES-005, RES-013, RES-017): set up what agents run beside their
/// chats before they need it, per machine. The Browser for agents (the default of every project
/// that hasn't set its own; the pinned Chrome, memory, disk and idle minutes; each machine's state
/// with Set up / Check again, its Browsers at once and its root with Remove), Android devices (the
/// licence, the versions kept ready, idle minutes, each machine's state) and Docker (New machines
/// set it up, each machine's VM image and image cache). Shown on a server with chat resources.
struct ResourcesPane: View {
    @Environment(AppStore.self) private var store
    @State private var setup: JSON = .null      // GET /resources/setup
    @State private var settings: JSON = .null   // GET /settings/resources
    @State private var err = ""
    @State private var busy: Set<String> = []
    @State private var again = 0

    var body: some View {
        Form {
            Text("Set up what agents run beside their chats, before they need it. Nothing here turns anything on for a project, and nothing is downloaded or built until you set it up or an agent first uses it.")
                .font(.callout).foregroundStyle(.secondary)
            if !err.isEmpty { Text(err).foregroundStyle(.sbRed) }
            if setup["browser"].exists { browserSection }
            if setup["android"].exists { androidSection }
            dockerSection
        }
        .formStyle(.grouped)
        .task(id: again) { await load() }
        .onChange(of: store.res.shared.count) { again += 1 }
        .onChange(of: store.machines.map(\.online)) { again += 1 }
    }

    // MARK: - Browser

    @ViewBuilder private var browserSection: some View {
        let b = setup["browser"]
        let lines = b["machines"].array
        let total = lines.reduce(Int64(0)) { $0 + $1["bytes"].int64 }
        let holding = lines.filter { $0["bytes"].int64 > 0 }.count
        Section {
            Toggle(isOn: Binding(get: { settings["browser_on"].boolOrNil ?? b["on"].boolOrNil ?? true },
                                 set: { putSettings(["browser_on": .bool($0)]) })) {
                Text("Browser for agents")
                Text("Every project's default, until it sets its own: agents get a sandboxed Chrome of their own beside their chat to open and test web pages, and you can watch it. Off stops the browsers of the projects that follow it.")
            }
            .accessibilityIdentifier("settingsBrowserOn")
            if !b["chrome"].string.isEmpty {
                LabeledContent("Chrome") { Text("Chrome \(b["chrome"].string) · pinned with this server").foregroundStyle(.secondary) }
            }
            numberRow("browser_memory_gb", "Memory per browser", unit: "GB", range: 1...8, hint: "Past it Chrome ends; the agent starts it again.")
            numberRow("browser_disk_gb", "Disk per browser", unit: "GB", range: 1...20, hint: "Its profile and downloads. Past this it stops until they are freed.")
            numberRow("browser_idle_quiet_min", "Stop when unused for", unit: "minutes", range: 0...20, hint: "While its chat isn't working. 0: only after 20 minutes without use.")
            ForEach(lines, id: \.["machine_id"].string) { l in browserMachine(l) }
        } header: {
            HStack {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Browser")
                    if total > 0 {
                        Text(holding == 1 ? "\(Res.bytes(total)) on 1 machine" : "\(Res.bytes(total)) on \(holding) machines")
                            .font(.caption).foregroundStyle(.secondary).textCase(nil)
                    }
                }
                Spacer()
                Button("Set up") { setUp("browser", machine: nil) }.disabled(busy.contains("browser")).controlSize(.small).textCase(nil)
            }
        }
    }

    @ViewBuilder private func browserMachine(_ l: JSON) -> some View {
        let mid = l["machine_id"].string
        let cap = Res.kindCap(l["capability"], "browser")
        let root = store.res.sharedOn(mid).first { $0["kind"].string == "browser-root" } ?? l["items"].array.first { $0["kind"].string == "browser-root" }
        let state = !l["online"].bool ? "offline" : !cap.exists ? "update" : Self.liveState(l["state"].string, root)
        let what = !l["online"].bool ? "" : state == "missing" ? "setup" : state == "failed" ? "again" : state == "cant" ? (cap["fix"].string == "apparmor" ? "apparmor" : "check") : ""
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .top) {
                machineName(l)
                Spacer()
                if !what.isEmpty {
                    Button(what == "setup" || what == "apparmor" ? "Set up" : what == "again" ? "Try again" : "Check again") {
                        if what == "setup" { setUp("browser", machine: mid) } else { machineSetup(mid, kind: "browser") }
                    }
                    .disabled(busy.contains("browser:" + mid)).controlSize(.small)
                }
            }
            Text(Self.browserLine(state: state, cap: cap, root: root, bytes: l["bytes"].int64, running: l["running"].int))
                .font(.caption).foregroundStyle(state == "failed" || state == "cant" ? Color.orange : Color.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if what == "apparmor" { Text(Res.apparmorNote).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            if let root, root["state"].string != "preparing" {
                HStack {
                    Text(Res.sharedName("browser-root") + (root["used_by"].int > 0 ? " · \(root["used_by"].int) running" : "")).font(.caption)
                    Spacer()
                    ArmedButton(title: "Remove", armed: "Remove? Built again on next use (minutes)") { removeShared(mid, "browser-root") }
                        .disabled(root["used_by"].int > 0).help(root["used_by"].int > 0 ? "A browser runs from it: stop it first." : "")
                        .controlSize(.small)
                }
            }
            if let m = store.machines.first(where: { $0.id == mid }), cap["tier"].string == "browser" { BrowserLimitField(machine: m) }
        }
    }

    static func liveState(_ read: String, _ item: JSON?) -> String {
        guard let item else { return read }
        let s = item["state"].string
        return ["ready", "preparing", "failed"].contains(s) ? s : read
    }

    static func browserLine(state: String, cap: JSON, root: JSON?, bytes: Int64, running: Int) -> String {
        switch state {
        case "offline": return "offline"
        case "update": return Res.browserUpdateLine
        case "cant": return "Can't run a browser: " + (cap["reason"].string.isEmpty ? "not supported" : cap["reason"].string)
        case "ready":
            return ["Ready", bytes > 0 ? Res.bytes(bytes) : "", root.map { $0["chrome"].string.isEmpty ? "" : Res.chromeWord($0["chrome"].string) } ?? "",
                    running > 0 ? "\(running) running" : ""].filter { !$0.isEmpty }.joined(separator: " · ")
        case "preparing":
            let p = root?["progress"] ?? .null
            let t = p["text"].string.isEmpty ? "Building the browser's root" : p["text"].string
            return p["unit"].string == "bytes" && p["total"].int64 > 0 ? "\(t) · \(Res.bytesOf(p["done"].int64, p["total"].int64))" : t
        case "failed":
            let r = root?["reason"].string ?? ""
            return r.isEmpty ? "Its root couldn't be built" : "Its root couldn't be built: \(r)"
        default: return "Not set up"
        }
    }

    // MARK: - Android

    @ViewBuilder private var androidSection: some View {
        let a = setup["android"]
        let keep = Set((settings["android_keep"].exists ? settings["android_keep"] : a["keep"]).array.map(\.int))
        let accepted = a["license_accepted"].bool
        Section {
            if !a["license"]["text"].string.isEmpty {
                Text(a["license"]["text"].string).font(.caption).foregroundStyle(.secondary).lineLimit(6)
            }
            HStack {
                if let u = URL(string: a["license"]["url"].string), !a["license"]["url"].string.isEmpty { Link("Read the licence", destination: u).font(.caption) }
                Text(accepted ? "Accepted for this server." : "Set up accepts it for this server.").font(.caption).foregroundStyle(.secondary)
            }
            ForEach(a["versions"].array, id: \.["api"].int) { v in
                let api = v["api"].int
                Toggle(isOn: Binding(get: { keep.contains(api) }, set: { on in
                    var k = keep; if on { k.insert(api) } else { k.remove(api) }
                    putSettings(["android_keep": .array(k.sorted().map { .number(Double($0)) })])
                })) {
                    Text(Res.versionName(api, v["name"].string) + (v["default"].bool ? ", the default" : ""))
                    Text("Keep ready · \(Res.bytes(v["download"].int64)) download")
                }
            }
            Text("Each machine that can run devices downloads the emulator once (about 350 MB) and each version kept ready, then boots a fresh device of it once (about a minute and a half). New machines set these up when they join.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            numberRow("android_idle_quiet_min", "Stop an idle device after", unit: "minutes", range: 0...120,
                      hint: "While its chat isn't working. 0 turns it off: a device then stops only after 20 minutes without adb use.")
            ForEach(a["machines"].array, id: \.["machine_id"].string) { l in
                let cap = Res.kindCap(l["capability"], "android")
                VStack(alignment: .leading, spacing: 2) {
                    machineName(l)
                    let st = l["versions"].object.values.map(\.string)
                    let line = !l["online"].bool ? "offline"
                        : cap["tier"].string != "device" ? "Can't run Android devices: " + (cap["reason"].string.isEmpty ? "not supported" : cap["reason"].string)
                        : st.contains("failed") ? "A version couldn't be set up" : st.contains("preparing") ? "Setting up"
                        : !st.isEmpty && st.allSatisfy({ $0 == "ready" }) ? "Ready · \(Res.bytes(l["bytes"].int64))" : "Not set up"
                    Text(line).font(.caption).foregroundStyle(.secondary)
                }
            }
        } header: {
            HStack {
                Text("Android devices")
                Spacer()
                Button("Set up") { setUp("android", machine: nil, accept: true) }
                    .disabled(busy.contains("android") || keep.isEmpty).controlSize(.small).textCase(nil)
                    .help("Setting up accepts the licence above.")
            }
        }
    }

    // MARK: - Docker

    @ViewBuilder private var dockerSection: some View {
        let d = setup["docker"]
        let lines = d["machines"].array
        let total = lines.reduce(Int64(0)) { $0 + $1["bytes"].int64 }
        let holding = lines.filter { $0["bytes"].int64 > 0 }.count
        Section {
            Toggle(isOn: Binding(get: { settings["docker_keep"].boolOrNil ?? d["keep"].bool }, set: { putSettings(["docker_keep": .bool($0)]) })) {
                Text("New machines set it up when they join")
                Text("Agents run containers in a small VM of their own. Setting up builds the VM's image on each machine, so an agent's first docker command starts in seconds.")
            }
            if setup.isNull && err.isEmpty { Text("Reading…").foregroundStyle(.secondary) }
            ForEach(lines, id: \.["machine_id"].string) { l in dockerMachine(l, keep: d["keep"].bool) }
        } header: {
            HStack {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Docker for agents")
                    if total > 0 {
                        Text(holding == 1 ? "\(Res.bytes(total)) on 1 machine" : "\(Res.bytes(total)) on \(holding) machines")
                            .font(.caption).foregroundStyle(.secondary).textCase(nil)
                    }
                }
                Spacer()
                Button("Set up") { setUp("docker", machine: nil) }.disabled(busy.contains("docker")).controlSize(.small).textCase(nil)
            }
        }
    }

    @ViewBuilder private func dockerMachine(_ l: JSON, keep: Bool) -> some View {
        let mid = l["machine_id"].string
        let cap = Res.kindCap(l["capability"], "docker")
        let items = store.res.sharedOn(mid).filter { $0["kind"].string.hasPrefix("docker") }
        let shownItems = items.isEmpty ? l["items"].array : items
        let image = shownItems.first { $0["kind"].string == "docker-image" }
        let state = !l["online"].bool ? "offline" : Self.liveState(l["state"].string, image)
        let what = state == "missing" && l["online"].bool ? "setup" : state == "failed" ? "again" : state == "cant" && cap["tier"].string == "none" && l["online"].bool ? "check" : ""
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .top) {
                machineName(l)
                Spacer()
                if !what.isEmpty {
                    Button(what == "setup" ? "Set up" : what == "again" ? "Try again" : "Check again") {
                        if what == "setup" { setUp("docker", machine: mid) } else { machineSetup(mid, kind: "docker") }
                    }
                    .disabled(busy.contains("docker:" + mid)).controlSize(.small)
                }
            }
            Text(Self.dockerLine(state: state, cap: cap, image: image, bytes: l["bytes"].int64, keep: keep))
                .font(.caption).foregroundStyle(state == "failed" || (state == "cant" && cap["tier"].string == "none") ? Color.orange : Color.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let m = store.machines.first(where: { $0.id == mid }),
               Res.capOf(m.raw["capability"])["offer"].string == "compose" || m.raw["docker_no_vm"].bool {
                NoVmSwitch(machine: m)
            }
            ForEach(shownItems, id: \.["id"].string) { it in
                let cache = it["kind"].string == "docker-cache"
                HStack {
                    Text(itemName(it) + (it["used_by"].int > 0 ? " · used by \(it["used_by"].int) running" : "")).font(.caption)
                    Spacer()
                    Text(it["state"].string == "preparing" ? "building" : it["state"].string == "failed" ? "failed" : Res.bytes(it["disk"].int64))
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    ArmedButton(title: cache ? "Empty" : "Remove", armed: cache ? "Empty? Images download again" : "Remove? Rebuilt on next use (minutes)") {
                        removeShared(mid, it["id"].string)
                    }
                    .disabled(!cache && it["used_by"].int > 0)
                    .help(!cache && it["used_by"].int > 0 ? "In use by a running chat: stop it first." : "")
                    .controlSize(.small)
                }
            }
        }
    }

    func itemName(_ it: JSON) -> String {
        let k = it["kind"].string
        if k == "docker-image" || k == "docker-cache" { return Res.sharedName(k) }
        let pid = it["project_id"].string
        if !pid.isEmpty { return "\(store.project(pid)?.name ?? pid)'s disk" }
        return k
    }

    static func dockerLine(state: String, cap: JSON, image: JSON?, bytes: Int64, keep: Bool) -> String {
        switch state {
        case "offline": return keep ? "offline · sets up when it's back" : "offline"
        case "cant":
            return cap["tier"].string == "compose" ? "Docker (no VM): no KVM on this machine, nothing to set up"
                : "Can't run Docker for agents: " + (cap["reason"].string.isEmpty ? "not supported" : cap["reason"].string)
        case "ready": return "Ready · \(Res.bytes(bytes))"
        case "preparing":
            let t = image?["progress"]["text"].string ?? ""
            return t.isEmpty ? "Building the VM image" : t
        case "failed":
            let r = image?["reason"].string ?? ""
            return r.isEmpty ? "The VM image couldn't be built" : "The VM image couldn't be built: \(r)"
        default: return "Not set up"
        }
    }

    // MARK: - Pieces

    private func machineName(_ l: JSON) -> some View {
        let online = l["online"].bool
        let name = l["machine_id"].string == "local" && l["machine"].string.isEmpty ? "this server" : (l["machine"].string.isEmpty ? l["machine_id"].string : l["machine"].string)
        return HStack(spacing: 6) {
            Circle().fill(online ? Color.sbGreen : .sbRed).frame(width: 6, height: 6).accessibilityLabel(online ? "online" : "offline")
            Text(name).fontWeight(.medium)
        }
    }

    /// A number setting of /settings/resources, kept as it's stepped (one request once it stops).
    private func numberRow(_ key: String, _ label: String, unit: String, range: ClosedRange<Int>, hint: String) -> some View {
        NumberSettingRow(label: label, unit: unit, range: range, hint: hint, value: settings[key].int, known: settings[key].exists) { n in
            putSettings([key: .number(Double(n))])
        }
    }

    // MARK: - Calls

    private func load() async {
        guard let c = store.client else { return }
        do {
            setup = try await c.get("/resources/setup")
            err = ""
        } catch { err = error.localizedDescription }
        if let s = try? await c.get("/settings/resources") { settings = s }
    }

    private func putSettings(_ body: [String: JSON]) {
        Task {
            do { settings = try await store.api().call("PUT", "/settings/resources", body: .object(body)) }
            catch { store.toast(error.localizedDescription, error: true) }
            again += 1
        }
    }

    private func setUp(_ kind: String, machine: String?, accept: Bool = false) {
        let key = machine.map { "\(kind):\($0)" } ?? kind
        busy.insert(key)
        var body: [String: JSON] = ["kind": .string(kind)]
        if let machine { body["machines"] = [.string(machine)] }
        if accept { body["accept_license"] = true }
        Task {
            do {
                let r = try await store.api().call("POST", "/resources/setup", body: .object(body))
                if machine == nil && r["machines"].array.isEmpty {
                    let what = kind == "browser" ? "a browser is ready, offline, or can't run one" : kind == "android" ? "devices is ready, offline, or can't run them"
                        : "it is ready, offline, or can't run it"
                    store.toast("Nothing to set up: every machine that can run \(what)")
                }
            } catch { store.toast(error.localizedDescription, error: true) }
            busy.remove(key)
            again += 1
        }
    }

    private func machineSetup(_ id: String, kind: String) {
        let key = "\(kind):\(id)"
        busy.insert(key)
        Task {
            do { _ = try await store.api().call("POST", "/machines/\(id)/resources/setup", body: ["kind": .string(kind)]) }
            catch { store.toast(error.localizedDescription, error: true) }
            busy.remove(key)
            await store.loadMachines()
            again += 1
        }
    }

    private func removeShared(_ machine: String, _ item: String) {
        Task {
            do { _ = try await store.api().call("DELETE", "/machines/\(machine)/resources/shared/\(item)") }
            catch { store.toast(error.localizedDescription, error: true) }
            again += 1
        }
    }
}

/// A whole-number setting with a stepper, sent once the stepping stops.
struct NumberSettingRow: View {
    let label: String
    let unit: String
    let range: ClosedRange<Int>
    let hint: String
    let value: Int
    let known: Bool
    let save: (Int) -> Void
    @State private var n = 0
    @State private var ready = false

    var body: some View {
        Stepper(value: $n, in: range) {
            Text("\(label): \(n) \(unit)")
            Text(hint)
        }
        .disabled(!known)
        .onAppear { n = value; ready = known }
        .onChange(of: value) { n = value; ready = known }
        .task(id: n) {
            try? await Task.sleep(for: .milliseconds(700))
            if !Task.isCancelled, ready, n != value { save(n) }
        }
    }
}
