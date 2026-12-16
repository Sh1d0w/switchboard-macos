import SwiftUI

/// A machine's resources (RES-004, RES-011, RES-012, RES-017), in its usage sheet: what it can
/// run (or why not, with Check again, the command that fixes it and the how-to), Docker without a
/// VM where it's offered, what runs there with Stop all, and what it keeps for every chat (the VM
/// image, the image cache, the browser's root) with Remove or Empty. A server without chat
/// resources (no `capability` on its machines) shows none of it.
struct MachineResourcesSection: View {
    @Environment(AppStore.self) private var store
    let machine: Machine
    @State private var loaded = false
    @State private var err = ""
    @State private var checking = false
    @State private var stoppingAll = false
    @State private var removing = ""

    private var live: Machine { store.machines.first { $0.id == machine.id } ?? machine }
    private var cap: JSON { Res.capOf(live.raw["capability"]) }
    private var acap: JSON { Res.capOf(live.raw["capability"], "android") }
    private var bcap: JSON { Res.capOf(live.raw["capability"], "browser") }
    private var cant: Bool { [cap, acap, bcap].contains { $0["tier"].string == "none" } }

    static func canRunLine(_ c: JSON) -> String {
        let cap = Res.capOf(c), acap = Res.capOf(c, "android"), bcap = Res.capOf(c, "browser")
        var can: [String] = [], not: [String] = []
        func reason(_ x: JSON) -> String { x["reason"].string.isEmpty ? "not supported" : x["reason"].string }
        switch cap["tier"].string {
        case "vm": can.append("Docker (VM)")
        case "compose": can.append("Docker (no VM)")
        case "none": not.append("Docker can't run here: \(reason(cap))")
        default: break
        }
        switch acap["tier"].string {
        case "device": can.append(acap["limit"].int > 0 ? "Android devices, \(acap["limit"].int) at once" : "Android devices")
        case "none": not.append("Android devices can't run here: \(reason(acap))")
        default: break
        }
        switch bcap["tier"].string {
        case "browser": can.append(bcap["limit"].int > 0 ? "browsers, \(bcap["limit"].int) at once" : "browsers")
        case "none": not.append("A browser can't run here: \(reason(bcap))")
        default: break
        }
        return ((can.isEmpty ? [] : ["Can run: " + can.joined(separator: " · ")]) + not).joined(separator: "\n")
    }

    var body: some View {
        let rows = store.res.machine(machine.id).sorted(by: Res.byWorst)
        let liveRows = rows.filter { Res.live($0) && !$0["stale"].bool }
        let on = rows.filter { $0["state"].string != "stopped" }
        let mem = on.reduce(Int64(0)) { $0 + Res.memUsed($1) }
        let memTotal = Int64(live.info["memory_mb"].int) * 1_048_576
        let image = store.res.sharedOn(machine.id).first { $0["kind"].string == "docker-image" }
        Section {
            let line = Self.canRunLine(live.raw["capability"])
            if !line.isEmpty {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: cant ? "exclamationmark.triangle.fill" : "shippingbox")
                        .foregroundStyle(cant ? Color.orange : Color.secondary)
                    Text(line).font(.callout).fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("machineCanRun")
                    Spacer()
                    if cant && live.online {
                        Button(checking ? "Checking…" : "Check again", systemImage: "arrow.clockwise") { checkAgain(nil) }
                            .disabled(checking).controlSize(.small)
                    }
                }
                fixHelp(command: cap["tier"].string == "none" ? cap["command"].string : "", docs: cap["tier"].string == "none" ? cap["docs"].string : "")
                if cap["offer"].string == "compose" || live.raw["docker_no_vm"].bool { NoVmSwitch(machine: live) }
                if cap["tier"].string == "vm", let image, image["state"].string == "failed" {
                    HStack(alignment: .top) {
                        Label(image["reason"].string.isEmpty ? "The VM image couldn't be built" : "The VM image couldn't be built: \(image["reason"].string)",
                              systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange).font(.callout)
                        Spacer()
                        Button("Set up again") { checkAgain(["docker"]) }.disabled(checking).controlSize(.small)
                    }
                }
                if acap["tier"].string == "none" {
                    let pk = acap["fix"].string == "packages" ? acap["packages"].strings : []
                    fixHelp(command: !acap["command"].string.isEmpty ? acap["command"].string : pk.isEmpty ? "" : "sudo apt install --no-install-recommends " + pk.joined(separator: " "),
                            docs: acap["docs"].string.isEmpty ? "https://github.com/Sh1d0w/switchboard-core/blob/main/docs/site/how-to/android-devices.md#what-a-machine-needs" : acap["docs"].string)
                }
                if bcap["tier"].string == "none" {
                    if bcap["fix"].string == "apparmor" {
                        Text(Res.apparmorNote).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    fixHelp(command: bcap["command"].string, docs: bcap["docs"].string.isEmpty ? Res.browserDocs : bcap["docs"].string)
                }
            }
            if rows.isEmpty {
                Text(!err.isEmpty ? err : !loaded ? "Reading…" : "Nothing extra runs on this machine now.").foregroundStyle(.secondary)
            } else {
                TimelineView(.periodic(from: .now, by: 1)) { ctx in
                    VStack(spacing: 0) {
                        ForEach(Array(rows.enumerated()), id: \.element["id"].string) { i, r in
                            if i > 0 { Divider() }
                            ResourceRow(r: r, localNow: Int64(ctx.date.timeIntervalSince1970 * 1000),
                                        chatTitle: (store.threads[r["thread_id"].string]?.title ?? "") + " · " + Res.rowTitle(r), keptInState: true)
                        }
                    }
                }
            }
        } header: {
            HStack {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Resources")
                    Text([on.isEmpty ? "Nothing running" : Res.countsLine(on),
                          mem <= 0 ? "" : memTotal > 0 ? "\(Res.bytesOf(mem, memTotal)) memory" : "\(Res.bytes(mem)) memory"]
                        .filter { !$0.isEmpty }.joined(separator: " · "))
                        .font(.caption).foregroundStyle(.secondary).textCase(nil)
                }
                Spacer()
                if !liveRows.isEmpty {
                    ArmedButton(title: "Stop all", armed: "Stop all \(liveRows.count)?") {
                        stoppingAll = true
                        Task {
                            do { _ = try await store.api().call("POST", "/machines/\(machine.id)/resources/stop", body: [:]) }
                            catch { store.toast(error.localizedDescription, error: true) }
                            stoppingAll = false
                        }
                    }
                    .disabled(stoppingAll).controlSize(.small).textCase(nil)
                }
            }
        }
        sharedSection
        .task { await load() }
    }

    /// What the machine keeps for every chat: its shared items.
    @ViewBuilder private var sharedSection: some View {
        let items = store.res.sharedOn(machine.id)
        if !items.isEmpty || live.raw["docker_cache_max"].exists {
            Section {
                ForEach(items, id: \.["id"].string) { it in
                    let kind = it["kind"].string, id = it["id"].string
                    HStack(alignment: .top) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(Res.sharedName(kind, api: it["api"].int))
                            Text(sharedLine(it)).font(.caption).foregroundStyle(it["state"].string == "failed" ? Color.orange : Color.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer()
                        let isCache = kind == "docker-cache"
                        ArmedButton(title: isCache ? "Empty" : "Remove",
                                    armed: isCache ? "Empty? Images download again" : Res.sharedRemoveConfirm(it)) { removeShared(id) }
                            .disabled(removing == id || it["state"].string == "preparing" || (!isCache && it["used_by"].int > 0))
                            .help(!isCache && it["used_by"].int > 0 ? "In use by a running chat: stop it first." : "")
                            .controlSize(.small)
                            .accessibilityIdentifier("sharedRemove-\(id)")
                    }
                }
                if live.raw["docker_cache_max"].exists { CacheSizeField(machine: live) }
            } header: { Text("Kept for every chat") } footer: {
                Text("Removed items are built or downloaded again the next time a chat needs them.").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func sharedLine(_ it: JSON) -> String {
        switch it["state"].string {
        case "preparing":
            let p = it["progress"]
            let t = p["text"].string.isEmpty ? "Getting ready" : p["text"].string
            return p["unit"].string == "bytes" && p["total"].int64 > 0 ? "\(t) · \(Res.bytesOf(p["done"].int64, p["total"].int64))" : t
        case "failed": return it["reason"].string.isEmpty ? "Couldn't be prepared" : "Couldn't be prepared: \(it["reason"].string)"
        default:
            var parts = [Res.bytes(it["disk"].int64)]
            if !it["chrome"].string.isEmpty { parts.insert(Res.chromeWord(it["chrome"].string), at: 0) }
            let n = it["used_by"].int
            if n > 0 { parts.append(n == 1 ? "used by 1 running" : "used by \(n) running") }
            return parts.joined(separator: " · ")
        }
    }

    @ViewBuilder private func fixHelp(command: String, docs: String) -> some View {
        if !command.isEmpty { CopyRow(label: "Fix", value: command) }
        if let u = URL(string: docs), !docs.isEmpty { Link("How to fix", destination: u).font(.caption) }
    }

    private func load() async {
        guard let c = store.client, ResourceStore.supported(store.machines) else { return }
        let asked = store.res.ask()
        do {
            let d = try await c.get("/machines/\(machine.id)/resources")
            store.res.merge(d, scope: .machine(machine.id), asked: asked)
            err = ""
        } catch { err = error.localizedDescription }
        loaded = true
    }

    /// Check again (each kind it can't run, or those named) / Set up again.
    private func checkAgain(_ only: [String]?) {
        let kinds = only ?? [cap["tier"].string == "none" ? "docker" : "", acap["tier"].string == "none" ? "android" : "",
                             bcap["tier"].string == "none" ? "browser" : ""].filter { !$0.isEmpty }
        guard !kinds.isEmpty else { return }
        checking = true
        Task {
            for k in kinds {
                do { _ = try await store.api().call("POST", "/machines/\(machine.id)/resources/setup", body: ["kind": .string(k)]) }
                catch { store.toast(error.localizedDescription, error: true) }
            }
            await store.loadMachines()
            checking = false
        }
    }

    private func removeShared(_ id: String) {
        removing = id
        Task {
            do { _ = try await store.api().call("DELETE", "/machines/\(machine.id)/resources/shared/\(id)") }
            catch { store.toast(error.localizedDescription, error: true) }
            removing = ""
            await load()
        }
    }
}

/// Docker without a VM (RES-012): a machine without KVM can run each chat's Docker as a rootless
/// engine; off by default, the owner's choice. Shown where it's offered, or on (to turn it off).
struct NoVmSwitch: View {
    @Environment(AppStore.self) private var store
    let machine: Machine
    @State private var busy = false
    static let docs = "https://github.com/Sh1d0w/switchboard-core/blob/main/docs/site/how-to/docker-for-agents.md#docker-without-a-vm"

    var body: some View {
        let on = machine.raw["docker_no_vm"].bool
        VStack(alignment: .leading, spacing: 4) {
            Toggle(isOn: Binding(get: { on }, set: { v in set(v) })) {
                Text("Docker without a VM (weaker isolation)")
                Text("Each chat's Docker runs as a rootless engine on this machine's own kernel, without a VM: a container can't get root here, but a kernel bug would reach the machine, and containers' own memory limits aren't applied.")
            }
            .disabled(busy)
            .accessibilityIdentifier("machineNoVm")
            let d = machine.raw["capability"]["docker"]["docs"].string
            if let u = URL(string: d.isEmpty ? Self.docs : d) { Link("Learn more", destination: u).font(.caption) }
        }
    }

    private func set(_ v: Bool) {
        busy = true
        Task {
            do { _ = try await store.api().call("PATCH", "/machines/\(machine.id)", body: ["docker_no_vm": .bool(v)]) }
            catch { store.toast(error.localizedDescription, error: true) }
            await store.loadMachines()
            busy = false
        }
    }
}

/// "Image cache: keep up to [20] GB" (RES-011): the machine's `docker_cache_max`, a whole number of
/// GB; empty or 20 is the default (0).
struct CacheSizeField: View {
    @Environment(AppStore.self) private var store
    let machine: Machine
    @State private var text = ""
    @State private var busy = false
    static let gib: Int64 = 1_073_741_824

    static func shown(_ max: Int64) -> String { max <= 0 ? "" : "\(max / gib)" }
    /// The bytes to send for what's typed, or nil when it isn't a size (1 to 65536 GB).
    static func bytes(_ t: String) -> Int64? {
        let s = t.trimmingCharacters(in: .whitespaces)
        if s.isEmpty { return 0 }
        guard let n = Int64(s), n >= 1, n <= 65536 else { return nil }
        return n == 20 ? 0 : n * gib
    }

    var body: some View {
        let max = machine.raw["docker_cache_max"].int64
        let bad = Self.bytes(text) == nil
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Image cache: keep up to")
                TextField("", text: $text, prompt: Text("20")).frame(width: 60).multilineTextAlignment(.trailing)
                    .onSubmit(save)
                    .accessibilityIdentifier("machineCacheMax")
                Text("GB")
                Spacer()
                Button("Save", action: save).disabled(bad || busy || Self.bytes(text) == max).controlSize(.small)
            }
            if bad { Text("A whole number of GB, 1 or more.").font(.caption).foregroundStyle(.sbRed) }
            Text("Images the machine's chats pull, kept for the next chat. The least recently used go first; it shrinks by itself when the disk runs low.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .onAppear { text = Self.shown(max) }
    }

    private func save() {
        guard let b = Self.bytes(text) else { return }
        busy = true
        Task {
            do {
                _ = try await store.api().call("PATCH", "/machines/\(machine.id)", body: ["docker_cache_max": .number(Double(b))])
                store.toast("The image cache keeps up to \(b == 0 ? 20 : b / Self.gib) GB")
            } catch { store.toast(error.localizedDescription, error: true) }
            await store.loadMachines()
            busy = false
        }
    }
}

/// "Browsers at once" (RES-017) / "Android devices at once" (RES-013): the machine's limit, 0 to 64 (0: no limit).
struct BrowserLimitField: View {
    @Environment(AppStore.self) private var store
    let machine: Machine
    var kind = "browser"
    @State private var limit = 0
    @State private var busy = false

    private var browser: Bool { kind == "browser" }

    var body: some View {
        let bc = Res.capOf(machine.raw["capability"], kind)
        let ok = bc["tier"].string == (browser ? "browser" : "device")
        let why = bc["reason"].string.isEmpty ? "not supported" : bc["reason"].string
        VStack(alignment: .leading, spacing: 2) {
            Text(ok ? (browser ? "Can run agents' browsers." : "Can run Android devices.")
                    : (browser ? "Can't run a browser: " : "Can't run Android devices: ") + why)
                .font(.caption).foregroundStyle(ok ? Color.secondary : Color.orange)
            if ok {
                Stepper(value: $limit, in: 0...64) {
                    Text((browser ? "Browsers at once: " : "Android devices at once: ") + (limit == 0 ? "no limit" : "\(limit)"))
                }
                .help("How many \(browser ? "agents' browsers" : "Android devices") may run here at once; 0: no limit. An agent asking for one more is told which chats hold them.")
                .task(id: limit) {
                    // (one request once the stepping stops)
                    try? await Task.sleep(for: .milliseconds(700))
                    if !Task.isCancelled, limit != bc["limit"].int { save(limit) }
                }
            }
        }
        .onAppear { limit = bc["limit"].int }
    }

    private func save(_ n: Int) {
        busy = true
        Task {
            do { _ = try await store.api().call("PUT", "/machines/\(machine.id)/resources/\(browser ? "browser" : "android")-limit", body: ["limit": .number(Double(n))]) }
            catch { store.toast(error.localizedDescription, error: true) }
            await store.loadMachines()
            busy = false
        }
    }
}
