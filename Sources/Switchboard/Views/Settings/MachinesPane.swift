import SwiftUI

/// Settings → Machines: the pool chats run on, each machine's settings, its live usage and
/// storage, and adding one: over SSH from here (the server's install command, run there), or
/// by hand with a command and a one-time token.
struct MachinesPane: View {
    @Environment(AppStore.self) private var store
    @State private var err = ""
    @State private var editing: Machine? = nil
    @State private var inspecting: Machine? = nil
    @State private var name = ""
    @State private var labels = ""
    @State private var added: JSON = .null
    @State private var busy = false
    @State private var ssh = MachineSetup()

    static let uninstallTip = "It leaves the pool and uninstalls itself: its chat containers, the images it pulled or built, its project copies and chat files, its token and its service go. Uncommitted work there is lost. Docker and Tailscale stay. To only pause it, turn Runs chats off."

    var body: some View {
        Form {
            Section {
                ForEach(store.machines) { m in row(m) }
            } header: { Text("Where chats run") } footer: {
                Text("A new chat goes to the one with the most room (CPU, memory, disk and chats) among those that run chats, are online and have the labels its project asks for, preferring one that already has its image, then the cheaper one; it stays there. Turn Runs chats off on the server itself to keep its CPU and memory for itself.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            addSection
            ErrorLine(text: $err)
        }
        .formStyle(.grouped)
        .task { await store.loadMachines() }
        .task(id: store.openMachineID) {
            // (a resource notice's Open: that machine's view)
            if let id = store.openMachineID, let m = store.machines.first(where: { $0.id == id }) { inspecting = m; store.openMachineID = nil }
        }
        .sheet(item: $editing) { m in MachineEditSheet(machine: m) }
        .sheet(item: $inspecting) { m in MachineInspectSheet(machine: m) }
    }

    static func detail(_ m: Machine) -> String {
        let i = m.info
        var parts: [String] = []
        if m.id == "local" { parts.append("the server itself") }
        if !i["hostname"].string.isEmpty, i["hostname"].string != m.name { parts.append(i["hostname"].string) }  // (the name says it when they match)
        if !i["os"].string.isEmpty { parts.append(i["os"].string) }
        if !i["arch"].string.isEmpty { parts.append(i["arch"].string) }
        if i["cpus"].int > 0 { parts.append(i["cpus"].int == 1 ? "1 CPU" : "\(i["cpus"].int) CPUs") }
        if i["memory_mb"].int > 0 { parts.append("\(Int((Double(i["memory_mb"].int) / 1024).rounded())) GB") }
        let d = m.raw["disk"]
        if d["total"].int64 > 0 {
            parts.append(d["low"].bool ? "low on disk: \(Fmt.bytes(d["free"].int64)) free" : "\(Fmt.bytes(d["free"].int64)) of \(Fmt.bytes(d["total"].int64)) disk free")
        }
        if !i["tailscale_version"].string.isEmpty { parts.append("Tailscale \(i["tailscale_version"].string)") }
        if !m.labels.isEmpty { parts.append(m.labels.joined(separator: ", ")) }
        if m.price > 0 { parts.append("\(m.price) an hour") }
        return parts.joined(separator: " · ")
    }

    /// A machine that runs another build than the server's: what it runs, whether it updates on its
    /// own, and the server's reason as it is when it can't, or not yet (MACH-001).
    static func outdatedText(_ o: JSON) -> String {
        let build = o["build"].string.isEmpty ? "?" : o["build"].string, reason = o["reason"].string
        if !o["self_update"].bool {
            let byHand = "runs \(build) on \(o["arch"].string.isEmpty ? "?" : o["arch"].string): update it by hand"
            return reason.isEmpty ? byHand : "\(byHand) (\(reason))"
        }
        return reason.isEmpty ? "runs \(build): updating itself to the server's" : "runs \(build), waiting for its update: \(reason)"
    }

    /// Its Docker as one line: "Docker 29.1.0 · Docker CE · live-restore on" ("" when it isn't known).
    static func dockerLine(_ d: JSON) -> String {
        guard !d["version"].string.isEmpty else { return "" }
        var parts = ["Docker \(d["version"].string)"]
        switch d["source"].string {
        case "ce": parts.append("Docker CE")
        case "distro": parts.append(d["package"].string.isEmpty ? "the distribution's" : "the distribution's (\(d["package"].string))")
        case "other": parts.append("its own install")
        default: break
        }
        parts.append(d["rootless"].bool ? "rootless" : d["live_restore"].bool ? "live-restore on" : "live-restore off")
        return parts.joined(separator: " · ")
    }

    struct Notice: Hashable { var text = "", command = "", docs = "" }
    /// What Set up again would fix in its Docker, the server's words as they are.
    static func dockerNotices(_ d: JSON) -> [Notice] {
        d["notices"].array.map { Notice(text: $0.stringOrNil ?? $0["text"].string, command: $0["command"].string, docs: $0["docs"].string) }
            .filter { !$0.text.isEmpty }
    }

    static func loadText(_ m: Machine) -> String {
        let n = m.raw["running"].int
        return m.capacity > 0 ? "\(n) of \(m.capacity)" : n == 1 ? "1 chat" : "\(n) chats"
    }

    static func stateTag(_ m: Machine) -> (String, Color)? {
        let o = m.raw["outdated"]
        if o.exists {
            return (o["self_update"].bool && o["reason"].string.isEmpty ? "updating itself" : "outdated", .sbYellow)
        }
        if !m.online { return ("offline", .sbRed) }
        if m.raw["removing"].bool { return ("removing when idle", .sbYellow) }
        if m.state == "draining" { return ("no new chats", .sbYellow) }
        return nil
    }

    private func row(_ m: Machine) -> some View {
        let o = m.raw["outdated"]
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 10) {
                IconTile(symbol: m.id == "local" ? "server.rack" : "desktopcomputer",
                         color: o.exists ? .sbYellow : !m.online ? .sbRed : m.state == "draining" ? .sbOrange : .sbGreen, size: 28)
                    .accessibilityLabel(o.exists ? "Outdated" : !m.online ? "Offline" : m.state == "draining" ? "Draining" : "Online")
                VStack(alignment: .leading, spacing: 1) {
                    Text(m.displayName).fontWeight(.medium)
                    if !Self.detail(m).isEmpty { Text(Self.detail(m)).font(.caption).foregroundStyle(.secondary).lineLimit(2) }
                    // what runs beside its chats: "2 Docker · 9.4 GB" (RES-004)
                    let runs = Res.machineLine(totals: m.raw["resources"], known: store.res.machine(m.id))
                    if !runs.isEmpty {
                        Label(runs, systemImage: "shippingbox").font(.caption).foregroundStyle(.secondary)
                            .accessibilityIdentifier("machineRuns")
                    }
                    if o.exists {
                        Text(Self.outdatedText(o)).font(.caption).foregroundStyle(.sbYellow)
                            .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                    }
                }
                Spacer()
                if let (t, c) = Self.stateTag(m) { Tag(text: t, color: c) }
                Text(Self.loadText(m)).monospacedDigit()
                    .foregroundStyle(m.capacity > 0 && m.raw["running"].int >= m.capacity ? AnyShapeStyle(Color.sbYellow) : AnyShapeStyle(.secondary))
                    .help("Chats running here, of how many at once")
                Button { inspecting = m } label: { Image(systemName: "chart.bar.xaxis") }
                    .buttonStyle(.borderless).accessibilityLabel("CPU, memory, disks and storage").help("CPU, memory, disks and storage")
                Button { editing = m } label: { Image(systemName: "pencil") }
                    .buttonStyle(.borderless).accessibilityLabel("Labels, chats at once and price").help("Labels, chats at once and price")
                Toggle("Runs chats", isOn: Binding(get: { m.state == "active" }, set: { patch(m, ["state": .string($0 ? "active" : "draining")]) }))
                    .toggleStyle(.switch).labelsHidden().controlSize(.small)
                    .opacity(m.raw["removing"].bool ? 0 : 1).disabled(m.raw["removing"].bool)  // (Keep or Remove now, below)
                    .accessibilityHidden(m.raw["removing"].bool)
                    .help(m.state == "active" ? "New chats can start here" : "No new chats start here; running ones finish here, then move elsewhere when they next start")
            }
            ForEach(Self.dockerNotices(m.raw["docker"]), id: \.self) { n in
                MachineNotice(notice: n).padding(.leading, 38)
            }
            if m.raw["removing"].bool {
                HStack {
                    Label("Removed once its chats finish. Remove now loses uncommitted work there.", systemImage: "clock")
                        .font(.callout).fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button("Keep") { patch(m, ["state": "active"]) }
                    ArmedButton(title: "Remove now", armed: "Stop its chats and uninstall it?") { remove(m, force: true) }.help(Self.uninstallTip)
                }
                .padding(.leading, 32)
            }
        }
        .contextMenu {
            Button("Edit…") { editing = m }
            Button("Usage and storage…") { inspecting = m }
        }
    }

    @ViewBuilder private var addSection: some View {
        let net = store.whoami["network"]
        let local = net["kind"].string == "local" || (net.exists && !net["machines"].bool)
        Section {
            Text(local ? "This server is reachable on its own computer only, so other computers can't join it. Set it up on a network (Tailscale, Headscale or another mesh), or have the machine forward the port over SSH (see the docs: Add machines)."
                 : "Any Linux computer with Docker on the server's network (\(net["kind"].string)).")
                .font(.callout).foregroundStyle(.secondary)
            if added.exists && (ssh.running || ssh.exitCode != nil) {
                sshProgress
            } else if added.exists {
                Text("On “\(added["machine"]["name"].string)” (Linux with Docker, on the server's network), run this and paste the token when it asks:")
                CopyRow(label: "Command", value: added["install"].string)
                CopyRow(label: "Token", value: added["token"].string)
                if local {
                    Text("This server only knows its local address, which other machines can't reach: forward its port to the machine over SSH (ssh -N -L 7777:127.0.0.1:7777 on the machine), or set the server up on a network and add the machine again.")
                        .font(.caption).foregroundStyle(.sbYellow)
                }
                HStack {
                    Text("The token is shown only now. The machine appears above as soon as it connects.").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("Done") { added = .null }
                }
            } else {
                TextField("Name", text: $name, prompt: Text("Machine name"))
                TextField("Labels", text: $labels, prompt: Text("Labels (optional), separated by commas"))
                TextField("SSH address", text: $ssh.target, prompt: Text("me@box (to set it up from here)"))
                if let p = RemoteShell.targetProblem(ssh.target), !ssh.target.isEmpty {
                    Label(p, systemImage: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(.sbOrange)
                }
                HStack {
                    Text("Over SSH, with your key: it needs Docker and systemd there, on the server's network.")
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("Install it by hand") { add(viaSSH: false) }
                        .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty || busy)
                    Button { add(viaSSH: true) } label: { Label("Set Up over SSH", systemImage: "terminal.fill") }
                        .buttonStyle(.borderedProminent)
                        .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty || busy || local
                                  || RemoteShell.targetProblem(ssh.target) != nil)
                }
            }
        } header: { Text("Add a machine") }
    }

    private func patch(_ m: Machine, _ body: JSON) {
        guard let c = store.client else { return }
        Task {
            do { _ = try await c.call("PATCH", "/machines/\(m.id)", body: body); err = "" } catch { err = error.localizedDescription }
            await store.loadMachines()
        }
    }

    private func remove(_ m: Machine, force: Bool) {
        guard let c = store.client else { return }
        Task {
            do {
                _ = try await c.callFull("DELETE", "/machines/\(m.id)", query: force ? ["force": "1"] : [:], purpose: "Remove this machine")
                err = ""
            } catch let e as ConfirmRefused where e.reason == ConfirmRefused.cancelled.reason {  // given up: it stays
            } catch { err = error.localizedDescription }
            await store.loadMachines()
        }
    }

    @ViewBuilder private var sshProgress: some View {
        HStack(spacing: 10) {
            IconTile(symbol: ssh.succeeded ? "checkmark" : ssh.failed ? "exclamationmark" : "terminal.fill",
                     color: ssh.succeeded ? .sbGreen : ssh.failed ? .sbRed : .sbIndigo, size: 26)
            Text(ssh.succeeded ? "“\(added["machine"]["name"].string)” joined the pool"
                 : ssh.failed ? "Setting up \(ssh.target) stopped" : "Setting up \(ssh.target)…").font(.headline)
            Spacer()
            if ssh.running { ProgressView().controlSize(.small); Button("Stop") { ssh.cancel() } }
        }
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(ssh.log.enumerated()), id: \.offset) { i, l in
                        Text(l).font(.caption.monospaced()).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).id(i)
                    }
                }
                .padding(8)
            }
            .frame(height: 140)
            .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 8))
            .onChange(of: ssh.log.count) { proxy.scrollTo(ssh.log.count - 1, anchor: .bottom) }
        }
        ForEach(Array(ssh.advice.enumerated()), id: \.offset) { _, a in
            VStack(alignment: .leading, spacing: 4) {
                Text(a.text).font(.callout)
                if !a.command.isEmpty { CopyRow(label: "Command", value: a.command) }
            }
        }
        if ssh.failed {
            Text("You can also run it there by hand:").font(.callout)
            CopyRow(label: "Command", value: added["install"].string)
            CopyRow(label: "Token", value: added["token"].string)
        }
        HStack {
            Spacer()
            if ssh.failed {
                Button("Try Again") { ssh.start(install: added["install"].string, token: added["token"].string) }
            }
            Button("Done") { added = .null; ssh.exitCode = nil; ssh.log = [] }.disabled(ssh.running)
        }
    }

    private func add(viaSSH: Bool) {
        guard let c = store.client else { return }
        busy = true
        let ls = labels.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        Task {
            do {
                // (Owner and confirmed: its token lets a computer take chats and their secrets)
                added = try await c.confirmed("POST", "/machines", body: ["name": .string(name.trimmingCharacters(in: .whitespaces)), "labels": .array(ls.map { .string($0) })],
                                              purpose: "Add this machine")
                name = ""; labels = ""; err = ""
                if viaSSH { ssh.start(install: added["install"].string, token: added["token"].string) }
            } catch let e as ConfirmRefused where e.reason == ConfirmRefused.cancelled.reason {  // given up: the form stays
            } catch { err = error.localizedDescription }
            busy = false
            await store.loadMachines()
        }
    }
}

/// A line under a machine: what its Docker needs, with the command that fixes it to copy and the how-to.
private struct MachineNotice: View {
    let notice: MachinesPane.Notice
    @State private var open = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: "exclamationmark.triangle").foregroundStyle(.sbYellow)
                Text(notice.text).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                if !notice.command.isEmpty || !notice.docs.isEmpty {
                    Button(open ? "Hide" : "Fix…") { open.toggle() }.controlSize(.small)
                }
            }
            if open {
                if !notice.command.isEmpty {
                    Text("Run this on that machine:").foregroundStyle(.secondary)
                    CopyRow(label: "Command", value: notice.command)
                }
                if let u = URL(string: notice.docs), u.scheme == "https" { Link("How to fix", destination: u) }
            }
        }
        .font(.caption)
        .accessibilityIdentifier("machineDockerNotice")
    }
}

private struct MachineEditSheet: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let machine: Machine
    @State private var name = ""
    @State private var labels = ""
    @State private var capacity = 4
    @State private var price = ""
    @State private var err = ""

    var body: some View {
        Form {
            Section(machine.displayName) {
                TextField("Name", text: $name)
                TextField("Labels", text: $labels, prompt: Text("Separated by commas"))
                Stepper("Chats at once: \(capacity)", value: $capacity, in: 1...256)
                if Res.capOf(machine.raw["capability"], "android").exists { BrowserLimitField(machine: machine, kind: "android") }
                if Res.capOf(machine.raw["capability"], "browser").exists { BrowserLimitField(machine: machine) }
                TextField("Price an hour", text: $price, prompt: Text("Free"))
                    .help("What it costs per hour, in any currency (the same for every machine). Leave it empty if it costs nothing extra. Between machines with as much room, new chats go to the cheaper one.")
                if let why = Fmt.priceProblem(price) {
                    Text(why).font(.caption).foregroundStyle(.sbRed)
                }
            }
            if machine.id != "local", !machine.raw["removing"].bool {
                Section {
                    HStack {
                        Text(MachinesPane.uninstallTip).font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        ArmedButton(title: "Remove machine", armed: machine.raw["running"].int > 0 ? "Uninstall after its chats?" : "Uninstall it?") { remove() }
                    }
                }
            }
            ErrorLine(text: $err)
        }
        .formStyle(.grouped).frame(width: 480)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) { Button("Save", action: save).disabled(name.trimmingCharacters(in: .whitespaces).isEmpty || Fmt.priceProblem(price) != nil) }
        }
        .onAppear {
            name = machine.name; labels = machine.labels.joined(separator: ", "); capacity = max(1, machine.capacity)
            price = machine.price > 0 ? "\(machine.price)" : ""
        }
    }

    private func save() {
        guard let c = store.client, Fmt.priceProblem(price) == nil else { return }
        let ls = labels.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        Task {
            do {
                _ = try await c.call("PATCH", "/machines/\(machine.id)", body: ["name": .string(name.trimmingCharacters(in: .whitespaces)), "labels": .array(ls.map { .string($0) }),
                                                                                 "capacity": .num(capacity), "price": .number(Fmt.number(price))])
                await store.loadMachines()
                dismiss()
            } catch { err = error.localizedDescription }
        }
    }

    private func remove() {
        guard let c = store.client else { return }
        Task {
            do {
                _ = try await c.confirmed("DELETE", "/machines/\(machine.id)", purpose: "Remove this machine")
                await store.loadMachines()
                dismiss()
            } catch let e as ConfirmRefused where e.reason == ConfirmRefused.cancelled.reason {  // given up: it stays
            } catch { err = error.localizedDescription }
        }
    }
}

/// A machine's live usage (CPU, memory, disks, Docker) and what Switchboard keeps on its disk,
/// with the clean-ups each item allows.
private struct MachineInspectSheet: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let machine: Machine
    @State private var usage: JSON = .null
    @State private var usageErr = ""
    @State private var storage: JSON = .null
    @State private var storageErr = ""
    @State private var measuring = false
    @State private var cleaning = ""
    @State private var armedClean = ""
    @State private var err = ""

    var body: some View {
        VStack(spacing: 0) {
            Text(machine.displayName).font(.headline).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 20).padding(.top, 14)
            Form {
                usageSection
                if ResourceStore.supported(store.machines) { MachineResourcesSection(machine: machine) }
                storageSection
                ErrorLine(text: $err)
            }
            .formStyle(.grouped)
            Divider()
            HStack {
                Button("Measure again", systemImage: "arrow.clockwise") { Task { await loadUsage(); await loadStorage(refresh: true) } }
                    .disabled(measuring)
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            .padding(12)
        }
        // fits inside the Settings window: a sheet can't grow past its window
        .frame(width: 640, height: 500)
        .task { await loadUsage(); await loadStorage(refresh: false) }
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                await loadUsage()
            }
        }
    }

    @ViewBuilder private var usageSection: some View {
        Section("Now") {
            if !usageErr.isEmpty { Text(usageErr).foregroundStyle(.secondary) }
            if usage.exists {
                let cpu = usage["cpu"], mem = usage["memory"]
                LabeledContent("CPU") {
                    Text(String(format: "%.0f%% of %d cores · load %.2f %.2f %.2f", cpu["percent"].double, cpu["cores"].int,
                                cpu["load"][0].double, cpu["load"][1].double, cpu["load"][2].double)).monospacedDigit()
                }
                ProgressView(value: min(1, cpu["percent"].double / 100))
                LabeledContent("Memory") { Text("\(Fmt.bytes(mem["used"].int64)) of \(Fmt.bytes(mem["total"].int64))").monospacedDigit() }
                ProgressView(value: mem["total"].double > 0 ? min(1, mem["used"].double / mem["total"].double) : 0)
                ForEach(Array(usage["disks"].array.enumerated()), id: \.offset) { _, d in
                    LabeledContent("\(d["mount"].string) (\(d["roles"].strings.joined(separator: ", ")))") {
                        Text("\(Fmt.bytes(d["free"].int64)) free of \(Fmt.bytes(d["total"].int64))").monospacedDigit()
                    }
                    ProgressView(value: min(1, d["percent"].double / 100)).tint(d["percent"].double > 90 ? .sbRed : .sbAccent)
                }
                let dk = usage["docker"]
                if dk.exists {
                    LabeledContent("Docker") {
                        Text("\(dk["chats"].int) chats · \(dk["containers"].int) containers · \(dk["images"].int) images (\(Fmt.bytes(dk["images_bytes"].int64))) · build cache \(Fmt.bytes(dk["cache_bytes"].int64))")
                            .font(.caption).monospacedDigit()
                    }
                }
                LabeledContent("Host") {
                    Text([usage["hostname"].string, usage["os"].string, usage["kernel"].string, usage["arch"].string,
                          "up \(usage["uptime_s"].int / 3600) h"].filter { !$0.isEmpty }.joined(separator: " · ")).font(.caption)
                }
                let docker = MachinesPane.dockerLine(usage["docker_host"].exists ? usage["docker_host"] : machine.raw["docker"])
                if !docker.isEmpty { LabeledContent("Its Docker") { Text(docker).font(.caption) } }
            }
        }
    }

    @ViewBuilder private var storageSection: some View {
        Section {
            if measuring && !storage.exists { HStack { ProgressView().controlSize(.small); Text("Measuring… (up to two minutes on a big machine)") } }
            if !storageErr.isEmpty {
                Text(storageErr).foregroundStyle(.secondary)
                // Tidy needs no reading; not offered to a machine that must be updated first
                if !storage.exists, !storageErr.lowercased().contains("update this machine") {
                    HStack {
                        Text("Tidy now still frees what this machine no longer needs.").font(.callout).foregroundStyle(.secondary)
                        Spacer()
                        cleanButton("Tidy now", kind: "tidy", id: "", ok: true).help(ScreensLogic.tidyNote)
                    }
                }
            }
            if storage.exists {
                let t = storage["totals"], d = storage["disk"]
                LabeledContent("Disk") { Text("\(Fmt.bytes(d["free"].int64)) free of \(Fmt.bytes(d["total"].int64))").monospacedDigit() }
                LabeledContent("Images · projects · chats") {
                    Text("\(Fmt.bytes(t["images"].int64)) · \(Fmt.bytes(t["projects"].int64)) · \(Fmt.bytes(t["chats"].int64))").monospacedDigit()
                }
                if ScreensLogic.lowDisk(free: d["free"].int64, total: d["total"].int64) {
                    Label("Low on disk: below 15% free (5 to 100 GB), Switchboard tidies this machine at once, and new chats start elsewhere when they can.",
                          systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.sbYellow)
                }
                HStack {
                    Text(ScreensLogic.freeText(t)).font(.callout).fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    cleanButton("Tidy now", kind: "tidy", id: "", ok: true).help(ScreensLogic.tidyNote)
                    cleanButton("Clear build cache", kind: "build_cache", id: "", ok: storage["build_cache"]["clean"]["ok"].bool)
                }
                if storage["partial"].bool { Text("Part of it couldn't be measured in time: sizes are at least these.").font(.caption).foregroundStyle(.sbYellow) }
                ForEach(storage["images"].array, id: \.self) { im in
                    item(title: im["project_name"].string.isEmpty ? (im["names"].strings.first ?? "untagged image") : "\(im["project_name"].string) image",
                         sub: "\(im["kind"].string)\(im["current_unknown"].bool ? " · unknown" : im["current"].bool ? " · current" : "")\(im["in_use"].bool ? " · in use" : "") · frees \(Fmt.bytes(im["unique"].int64)) of \(Fmt.bytes(im["size"].int64))",
                         clean: im["clean"], kind: "image", id: im["id"].string, about: im)
                }
                ForEach(storage["projects"].array, id: \.self) { p in
                    item(title: p["name"].string.isEmpty ? p["id"].string : p["name"].string,
                         sub: "project · \(Fmt.bytes(p["size"].int64))", clean: p["clean"], kind: "project", id: p["id"].string,
                         extra: p["clean_cache"]["ok"].bool ? ("Clear package cache", "project_cache") : nil)
                }
                // chats' Docker, devices and browsers, and what the machine keeps for them (RES-004)
                ForEach(storage["resources"].array, id: \.self) { r in
                    item(title: (r["title"].string.isEmpty ? r["thread_id"].string : r["title"].string) + " · " + (r["clean"].string == "resource_shared" ? Res.sharedName(r["kind"].string) : Res.kindName(r["kind"].string)),
                         sub: [r["project"].string, r["state"].string, Fmt.bytes(r["size"].int64)].filter { !$0.isEmpty }.joined(separator: " · "),
                         clean: r["clean_option"], kind: r["clean"].string, id: r["id"].string, about: r)
                }
                ForEach(storage["chats"].array, id: \.self) { ch in
                    item(title: ch["title"].string.isEmpty ? ch["id"].string : ch["title"].string,
                         sub: "chat · \(ch["state"].string) · \(Fmt.bytes(ch["size"].int64))", warn: ["deleted", "unknown"].contains(ch["state"].string), clean: ch["clean_cache"], kind: "chat_cache", id: ch["id"].string)
                }
            }
        } header: { Text("Storage") } footer: {
            Text("What Switchboard keeps on this machine's disk, item by item, with the clean-ups each allows.").font(.caption).foregroundStyle(.secondary)
        }
    }

    private func item(title: String, sub: String, warn: Bool = false, clean: JSON, kind: String, id: String, extra: (String, String)? = nil, about: JSON = .null) -> some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title).lineLimit(1).foregroundStyle(warn ? .secondary : .primary)
                Text(sub).font(.caption).foregroundStyle(warn ? Color.sbYellow : .secondary)
                Text(clean["ok"].bool ? clean["note"].string : clean["why_not"].string).font(.caption2).foregroundStyle(.tertiary).lineLimit(2)
            }
            Spacer()
            if let extra { cleanButton(extra.0, kind: extra.1, id: id, ok: true) }
            cleanButton(kind == "chat_cache" ? "Clear cache" : "Clean up", kind: kind, id: id, ok: clean["ok"].bool, about: about)
                .help(clean["ok"].bool ? clean["note"].string : clean["why_not"].string)
        }
    }

    /// A clean-up asks once more, saying what it costs (as the desktop words it).
    private func cleanButton(_ title: String, kind: String, id: String, ok: Bool, about: JSON = .null) -> some View {
        let key = kind + ":" + id
        let armed = armedClean == key
        return Button(role: .destructive) {
            if armed {
                armedClean = ""
                clean(kind, id)
            } else {
                armedClean = key
                Task { try? await Task.sleep(for: .seconds(3)); if armedClean == key { armedClean = "" } }
            }
        } label: {
            if cleaning == kind + id { ProgressView().controlSize(.small) }
            else if armed { Text(Self.confirmFor(kind, about)).foregroundStyle(.sbRed) }
            else { Text(title) }
        }
        .controlSize(.small)
        .disabled(!ok || !cleaning.isEmpty || measuring)
    }

    static func confirmFor(_ kind: String, _ item: JSON) -> String {
        switch kind {
        case "image":
            if !item["current"].bool { return "Remove? Nothing starts from it" }
            return item["pulled"].bool ? "Remove? Pulled again next start" : "Remove? Rebuilt next start (minutes)"
        case "project": return "Remove? Fetched again next start"
        case "project_cache": return "Empty? Refilled when needed"
        case "chat_cache": return "Clear? Made again when needed"
        case "build_cache": return "Clear? Builds redo their steps"
        case "tidy": return "Tidy now?"
        case "resource_disk": return Res.freeConfirm(["kind": item["kind"], "disk": ["own": item["size"]]])
        case "resource_shared": return "Remove? Built again when needed"
        default: return "Confirm"
        }
    }

    private func loadUsage() async {
        guard let c = store.client else { return }
        do { usage = try await c.get("/machines/\(machine.id)/usage"); usageErr = "" } catch {
            usageErr = (error as? AppError)?.status == 503 ? "Can't be read now: it's offline, restarting, out of date, or not Linux." : error.localizedDescription
        }
    }

    private func loadStorage(refresh: Bool) async {
        guard let c = store.client else { return }
        measuring = true
        armedClean = ""
        do {
            storage = try await c.call("GET", "/machines/\(machine.id)/storage", query: refresh ? ["refresh": "1"] : [:], timeout: 180)
            storageErr = ""
        } catch { storageErr = error.localizedDescription }
        measuring = false
    }

    private func clean(_ kind: String, _ id: String) {
        guard let c = store.client else { return }
        cleaning = kind + id
        Task {
            do {
                let r = try await c.call("POST", "/machines/\(machine.id)/storage/clean", body: ["kind": .string(kind), "id": .string(id)], timeout: 660)
                store.toast(r["done"].string.isEmpty ? "Freed \(Fmt.bytes(r["freed"].int64))" : r["done"].string)
                err = ""
            } catch { err = error.localizedDescription }
            cleaning = ""
            await loadStorage(refresh: false)
        }
    }
}
