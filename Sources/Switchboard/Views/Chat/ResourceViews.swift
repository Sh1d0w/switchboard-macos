import SwiftUI

/// What runs beside the open chat (RES-002, RES-008), in its header: the kinds' icons and a word
/// ("Docker", "Getting ready"; a coordinator: how many its agents run). Shown while one is getting
/// ready, starting, running, stopping or failed (stopped ones only in the ••• menu's row); a
/// spinner while one gets ready, yellow when one failed. At the tight form only its icons stay.
/// A click, or the ••• menu's row, opens the list.
struct ResourceChipSlot: View {
    @Environment(AppStore.self) private var store
    let chat: ChatSession
    var tight = false

    var body: some View {
        @Bindable var store = store
        let t = chat.thread
        let tree = t?.isCoordinator ?? false
        let all = t.map { store.res.chat($0.id, tree: tree, store: store) } ?? []
        let shown = all.filter(Res.shown)
        let ks = Res.kinds(shown)
        let failed = shown.contains { $0["state"].string == "failed" }
        let busy = shown.contains(where: Res.busy)
        let word = tree ? "\(shown.count)" : shown.contains { $0["state"].string == "preparing" } ? "Getting ready" : Res.kindsWord(ks)
        let tip = Res.chipTip(shown, tree: tree) { store.threads[$0]?.title ?? "" }
        Group {
            if ResourceStore.supported(store.machines), !shown.isEmpty {
                Button { store.showResources.toggle() } label: {
                    HStack(spacing: 4) {
                        if failed {
                            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                        } else if busy {
                            ProgressView().controlSize(.mini)
                        }
                        if let k = ks.first { Image(systemName: Res.kindIcon(k)) }
                        if ks.count > 1 { Image(systemName: Res.kindIcon(ks[1])) }
                        if !tight { Text(word).lineLimit(1) }
                    }
                    .font(.caption).fixedSize()
                    .foregroundStyle(failed ? Color.orange : busy ? Color.sbAccent : Color.primary)
                }
                .buttonStyle(.bordered).controlSize(.small)
                .help(store.showResources ? "" : tip)
                .accessibilityLabel(tip)
                .accessibilityIdentifier("resourcesChip")
            } else {
                // (the ••• menu's row opens the list here when the chip doesn't show)
                Color.clear.frame(width: 1, height: 1)
            }
        }
        .popover(isPresented: $store.showResources, arrowEdge: .bottom) {
            if let t { ResourcesList(threadID: t.id, tree: tree).environment(store) }
        }
        .onChange(of: chat.threadID) { store.showResources = false }
    }
}

/// What runs beside a chat, as a list under the Resources chip or the ••• menu: its totals, each
/// resource's row with Stop and Free disk, and the way to the project's list. A coordinator's
/// lists its agents' too, under each agent's title, with Stop all. Stopped ones stay listed: this is
/// where a kept disk is freed.
struct ResourcesList: View {
    @Environment(AppStore.self) private var store
    let threadID: String
    let tree: Bool
    @State private var stoppingAll = false

    var body: some View {
        let rows = store.res.chat(threadID, tree: tree, store: store)
        let live = rows.filter { Res.live($0) && !$0["stale"].bool }
        let groups = Self.groups(rows)
        TimelineView(.periodic(from: .now, by: 1)) { ctx in
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(tree ? "Running beside this chat's agents" : "Running beside this chat").font(.headline)
                    Spacer()
                    let totals = Res.totalsLine(rows)
                    if !tree, !totals.isEmpty { Text(totals).font(.caption).foregroundStyle(.secondary) }
                    if tree, !live.isEmpty {
                        ArmedButton(title: "Stop all", armed: "Stop all \(live.count)?") { stopAll(live) }
                            .disabled(stoppingAll).controlSize(.small)
                            .accessibilityIdentifier("resourcesStopAll")
                    }
                }
                if tree {
                    let line = [Res.countsLine(rows), Res.totalsLine(rows)].filter { !$0.isEmpty }.joined(separator: " · ")
                    if !line.isEmpty { Text(line).font(.caption).foregroundStyle(.secondary) }
                }
                if rows.isEmpty {
                    Text("Nothing runs beside this chat now.").font(.callout).foregroundStyle(.secondary).padding(.vertical, 6)
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(groups.enumerated()), id: \.element.thread) { i, g in
                            if i > 0 { Divider().padding(.vertical, 4) }
                            if tree {
                                Text(g.thread == threadID ? "This chat" : (store.threads[g.thread]?.title).flatMap { $0.isEmpty ? nil : $0 } ?? "An agent")
                                    .font(.caption.weight(.semibold)).foregroundStyle(.secondary).padding(.top, 4)
                            }
                            ForEach(Array(g.rows.enumerated()), id: \.element["id"].string) { j, r in
                                if j > 0 { Divider().padding(.leading, 24).opacity(0.6) }
                                ResourceRow(r: r, localNow: Int64(ctx.date.timeIntervalSince1970 * 1000))
                            }
                        }
                    }
                }
                .frame(maxHeight: 420)
                .fixedSize(horizontal: false, vertical: true)
                Text("Stops with the chat. Freed when the chat is done or deleted.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                HStack {
                    Spacer()
                    Button {
                        store.showResources = false
                        // (a sheet asked for while the popover closes is dropped: after it's gone)
                        let pid = store.threads[threadID]?.projectID
                        Task { @MainActor in
                            try? await Task.sleep(for: .milliseconds(350))
                            if let p = store.project(pid) { store.projectSettingsSection = .resources; store.projectSettingsFor = p }
                        }
                    } label: { Label("All in this project", systemImage: "arrow.right").labelStyle(TrailingIconLabel()) }
                        .buttonStyle(.link).font(.caption)
                        .accessibilityIdentifier("resourcesAllLink")
                }
            }
            .padding(12)
            .frame(width: 400)
        }
        .onChange(of: rows.isEmpty) { if rows.isEmpty { store.showResources = false } }
    }

    static func groups(_ rows: [JSON]) -> [(thread: String, rows: [JSON])] {
        var out: [(thread: String, rows: [JSON])] = []
        for r in rows {
            if let last = out.last, last.thread == r["thread_id"].string { out[out.count - 1].rows.append(r) }
            else { out.append((r["thread_id"].string, [r])) }
        }
        return out
    }

    private func stopAll(_ todo: [JSON]) {
        stoppingAll = true
        Task {
            for r in todo {
                do { _ = try await store.api().call("POST", "/threads/\(r["thread_id"].string)/resources/\(r["kind"].string)/stop") }
                catch { store.toast(error.localizedDescription, error: true) }
            }
            stoppingAll = false
        }
    }
}

struct TrailingIconLabel: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 4) { configuration.title; configuration.icon }
    }
}

/// One chat resource, as every list draws it (the chat's, the coordinator's, the project's and the
/// machine's): its kind and name (or its chat's title), the state with its uptime, what it holds,
/// its disk, when it stops or why it stopped, and its actions (Stop and Free disk ask once more;
/// Set up again when the machine is the cause; Watch on a running device or browser; Start on a
/// browser stopped in a live chat). A preparing one shows its step and a bar instead. A machine that
/// stopped reporting leaves it dimmed, with no actions.
struct ResourceRow: View {
    @Environment(AppStore.self) private var store
    let r: JSON
    let localNow: Int64
    /// The title is its chat's, and opens it (the project's and the machine's lists).
    var chatTitle: String? = nil
    /// "Stopped · 1.2 GB kept" (the project's and the machine's lists).
    var keptInState = false
    @State private var acting = false
    @State private var actingState = ""

    private var state: String { r["state"].string }
    private var base: String { "/threads/\(r["thread_id"].string)/resources/\(r["kind"].string)" }

    var body: some View {
        let serverNow = localNow + store.res.offset
        let preparing = state == "preparing"
        let stale = r["stale"].bool
        let canStop = Res.live(r)
        let canFree = ["stopped", "failed", "stopping"].contains(state)
        let canSetup = Self.machineCause(r, shared: Array(store.res.shared.values), machines: store.machines)
        let canWatch = Res.watchable(r["kind"].string) && state == "running" && store.canWatch(r["kind"].string)
        let chatStatus = store.threads[r["thread_id"].string]?.status ?? ""
        let canStart = r["kind"].string == "browser" && state == "stopped" && ["running", "idle", "starting"].contains(chatStatus)
        let busy = acting && actingState == state
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: Res.kindIcon(r["kind"].string))
                .foregroundStyle(state == "failed" ? Color.orange : Color.sbAccent)
                .frame(width: 16).padding(.top, 2)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    if let chatTitle {
                        Button { store.openChat(r["thread_id"].string) } label: {
                            Text(chatTitle.isEmpty ? "A chat" : chatTitle).fontWeight(.medium).lineLimit(1)
                        }
                        .buttonStyle(.link).foregroundStyle(.primary).help("Open this chat")
                    } else {
                        Text(Res.rowTitle(r)).fontWeight(.medium).lineLimit(1)
                    }
                    let detail = Res.titleDetail(r)
                    if !detail.isEmpty { Text(detail).font(.caption).foregroundStyle(.secondary) }
                    Spacer(minLength: 4)
                    Text(Res.stateWords(r, serverNow: serverNow, kept: keptInState))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(state == "failed" ? Color.orange : state == "running" ? Color.primary : Color.secondary)
                        .accessibilityIdentifier("resourceState")
                }
                if preparing {
                    Text(Res.prepLine(r, since: store.res.prepSince[r["id"].string] ?? 0, localNow: localNow))
                        .font(.caption).foregroundStyle(.secondary)
                    if let share = Res.prepShare(r) { ProgressView(value: share).controlSize(.small) }
                    else { ProgressView().progressViewStyle(.linear).controlSize(.small) }
                } else {
                    let parts = Res.holdParts(r)
                    if !parts.isEmpty {
                        parts.enumerated().reduce(Text("")) { acc, x in
                            let piece = Text(x.element.text).foregroundColor(x.element.warn ? .orange : .secondary)
                            return x.offset == 0 ? piece : acc + Text(" · ").foregroundColor(.secondary) + piece
                        }
                        .font(.caption)
                        .accessibilityIdentifier("resourceHolds")
                    }
                    let disk = Res.diskLine(r)
                    if !disk.isEmpty && !(state == "stopped" && r["disk"]["shared"].int64 <= 0) {
                        Text(disk).font(.caption).foregroundStyle(.secondary).help(Res.diskTip(r))
                    }
                    let viewers = Res.viewersOf(r)
                    if viewers > 0 && Res.live(r) {
                        Label(Res.watchingWord(viewers), systemImage: "eye").font(.caption).foregroundStyle(.secondary)
                    }
                }
                let stop = Res.stopLine(r, serverNow: serverNow)
                let actions = !stale && (canStop || canFree || canSetup || canWatch || canStart)
                if !stop.isEmpty || actions {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        if !stop.isEmpty {
                            Text(stop).font(.caption)
                                .foregroundStyle(state == "failed" ? Color.orange : Color.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                                .accessibilityIdentifier("resourceStops")
                        }
                        Spacer(minLength: 4)
                        if actions {
                            if canWatch {
                                Button("Watch") { store.watchScreen(threadID: r["thread_id"].string, kind: r["kind"].string) }
                                    .help(r["kind"].string == "browser" ? "Its page, live (view only)" : "Its screen, live (view only)")
                                    .accessibilityIdentifier("resourceWatch")
                            }
                            if canStart {
                                Button("Start") { act("POST", base + "/start") }
                                    .help("Starts it with the project's options.")
                                    .accessibilityIdentifier("resourceStart")
                            }
                            if canStop {
                                ArmedButton(title: "Stop", armed: Res.stopConfirm(r)) { act("POST", base + "/stop") }
                                    .help(Res.stopTip(r))
                                    .accessibilityIdentifier("resourceStop")
                            }
                            if canFree {
                                ArmedButton(title: "Free disk", armed: Res.freeConfirm(r)) { act("DELETE", base + "/disk") }
                                    .disabled(state == "stopping")
                                    .help(state == "stopping" ? "Stop it first." : "")
                                    .accessibilityIdentifier("resourceFree")
                            }
                            if canSetup {
                                Button("Set up again") {
                                    act("POST", "/machines/\(r["machine_id"].string)/resources/setup", body: ["kind": .string(r["kind"].string)], waits: false)
                                }
                                .accessibilityIdentifier("resourceSetup")
                            }
                        }
                    }
                    .controlSize(.small)
                    .disabled(busy)
                }
            }
        }
        .padding(.vertical, 8)
        .opacity(stale ? 0.55 : 1)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("resourceRow")
    }

    /// A Stop or Free disk the server took: the buttons wait for the row's next state (10 s at most).
    private func act(_ method: String, _ path: String, body: JSON? = nil, waits: Bool = true) {
        acting = true; actingState = state
        Task {
            do {
                _ = try await store.api().call(method, path, body: body)
                if waits { try? await Task.sleep(for: .seconds(10)) }
            } catch {
                store.toast(error.localizedDescription, error: true)
            }
            acting = false
        }
    }

    /// Set up again, only when the cause is the machine's (its shared item failed to be prepared,
    /// or it can't run the kind): an out-of-memory or a crash isn't.
    static func machineCause(_ r: JSON, shared: [JSON], machines: [Machine]) -> Bool {
        guard r["state"].string == "failed" else { return false }
        let kind = r["kind"].string, mid = r["machine_id"].string
        let api = kind == "android" ? r["detail"]["api"].int : 0
        for s in shared where s["machine_id"].string == mid && s["state"].string == "failed" {
            let sk = s["kind"].string
            if sk == kind + "-image" || (kind == "browser" && sk == "browser-root")
                || (kind == "android" && (sk == "android-emulator" || (sk == "android-system" && (api == 0 || s["api"].int == api)))) {
                return true
            }
        }
        return machines.contains { $0.id == mid && Res.capOf($0.raw["capability"], kind)["tier"].string == "none" }
    }
}

/// A chat's resource getting ready for the first time on its machine (RES-009): its Docker's VM
/// image built then the VM started, a device's downloads, the browser's root and Chrome; step by
/// step, in the start card's look. Shown once the preparation has taken 4 s (at once for a
/// download), through the start, and 6 s after it runs with every step's time. A start on a
/// prepared machine (its steps are `start` alone) never shows it: the chip says enough.
struct ResourceCard: View {
    @Environment(AppStore.self) private var store
    let threadID: String
    static let after: Int64 = 4000, linger: Int64 = 6000

    static func firstUse(_ r: JSON) -> Bool { r["progress"]["steps"].strings.contains { $0 != "start" } }

    /// The first use being prepared or started (or just started), first in kind order.
    static func pick(_ all: [JSON], prepSince: [String: Int64], readyAt: [String: Int64], now: Int64) -> JSON? {
        all.first { r in
            let id = r["id"].string
            guard firstUse(r), let since = prepSince[id], since > 0 else { return false }
            let ready = readyAt[id] ?? 0
            let live = Res.busy(r) || (r["state"].string == "running" && now - ready < linger)
            guard live else { return false }
            let end = r["state"].string == "running" ? ready : now
            return r["progress"]["unit"].string == "bytes" || end - since >= after
        }
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { ctx in
            let now = Int64(ctx.date.timeIntervalSince1970 * 1000)
            let all = store.res.chat(threadID, tree: false, store: store)
            if let r = Self.pick(all, prepSince: store.res.prepSince, readyAt: store.res.readyAt, now: now) {
                card(r, now: now)
            }
        }
    }

    @ViewBuilder func card(_ r: JSON, now: Int64) -> some View {
        let id = r["id"].string, kind = r["kind"].string
        let since = store.res.prepSince[id] ?? now
        let ready = r["state"].string == "running"
        let p = r["progress"]
        let steps = p["steps"].strings
        let took = p["took"].object.mapValues(\.int64)
        let current = ready ? "" : (p["step"].string.isEmpty ? (steps.first ?? "") : p["step"].string)
        let machine = r["machine"].string.isEmpty ? "the machine" : r["machine"].string
        let spent: Int64 = { let n = steps.reduce(Int64(0)) { $0 + (took[$1] ?? 0) }; return ready && n > 0 ? n : now - since }()
        let what = kind == "android" ? "Android" : Res.kindName(kind)
        let cur = steps.firstIndex(of: current) ?? (ready ? steps.count : 0)
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                if ready { Image(systemName: "checkmark.circle.fill").foregroundStyle(.sbGreen) } else { ProgressView().controlSize(.small) }
                Text(kind == "browser" ? (ready ? "Browser ready on \(machine)" : "Getting the browser ready on \(machine)")
                     : ready ? "\(what) ready on \(machine)" : "Getting \(what) ready on \(machine)").font(.headline)
                Spacer()
                Text(Res.clock(spent)).font(.callout.monospaced()).foregroundStyle(.secondary)
            }
            Text(Self.note(kind, ready: ready, machine: machine)).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            ForEach(Array(steps.enumerated()), id: \.offset) { i, step in
                HStack(spacing: 8) {
                    if i < cur { Image(systemName: "checkmark.circle.fill").foregroundStyle(.sbGreen) }
                    else if i == cur { ProgressView().controlSize(.mini) }
                    else { Image(systemName: "circle").foregroundStyle(.quaternary) }
                    Text(Self.title(step, r)).foregroundStyle(i == cur ? .primary : .secondary)
                    Spacer()
                    if i == cur {
                        // (the current step's clock: the start's, less the steps done before it)
                        let before = steps.prefix(i).reduce(Int64(0)) { $0 + (took[$1] ?? 0) }
                        let t = Res.clock(max(0, now - since - before))
                        Text(r["state"].string == "preparing" && p["unit"].string == "bytes" && p["total"].int64 > 0
                             ? "\(Res.bytesOf(p["done"].int64, p["total"].int64)) · \(t)" : t)
                            .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    } else if i < cur, let ms = took[step] {
                        Text(Res.clock(max(1000, ms))).font(.caption.monospacedDigit()).foregroundStyle(.tertiary)
                    }
                }
            }
            if !ready, r["state"].string == "preparing" {
                if let share = Res.prepShare(r) { ProgressView(value: share) } else { ProgressView().progressViewStyle(.linear) }
            }
        }
        .padding(16)
        .frame(maxWidth: 520)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.quaternary))
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("resourceCard")
    }

    static func title(_ step: String, _ r: JSON) -> String {
        switch r["kind"].string {
        case "docker": return step == "image" ? "VM image" : step == "start" ? "Starting Docker" : step
        case "android": return Res.deviceStep(step, r["detail"])
        case "browser": return Res.browserStep(step)
        default: return step == "start" ? "Starting" : step
        }
    }

    static func note(_ kind: String, ready: Bool, machine: String) -> String {
        if ready {
            return kind == "android" ? "Later devices start in under a minute."
                : kind == "browser" ? "Later browsers start in about a second." : "Later chats start \(Res.kindName(kind)) in seconds."
        }
        let m = Res.cap(machine)
        switch kind {
        case "docker": return "\(m) builds this once. Later chats start Docker in seconds."
        case "android": return "\(m) downloads this once. Later devices start in under a minute, for every chat on it."
        case "browser": return "\(m) builds the browser's root and downloads Chrome once. Later browsers start in about a second, for every chat on it."
        default: return "\(m) prepares this once."
        }
    }
}

/// "Browser can't start here" (RES-017): a chat of a project whose browser is on, placed on a
/// machine that can't run one (capability.browser `none` with its reason; a machine on an older
/// Switchboard has no `browser` key). Says why, what this chat goes without and what still
/// works, and where to fix it. Closed, it stays closed for that machine until the app restarts.
/// The server sends nothing for it: it's drawn from the machine's capability and the project's switch.
struct BrowserCantCard: View {
    @Environment(AppStore.self) private var store
    let threadID: String
    static var closed: Set<String> = []
    @State private var hidden = false

    var body: some View {
        if let t = store.threads[threadID], let shown = Self.shown(t, store: store), !hidden {
            let older = shown.older
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "macwindow.badge.plus").foregroundStyle(.orange).font(.title3)
                VStack(alignment: .leading, spacing: 6) {
                    Text("Browser can't start here").fontWeight(.semibold)
                    Text(older ? "\(shown.name) runs an older Switchboard: \(Res.browserUpdateLine.prefix(1).lowercased() + Res.browserUpdateLine.dropFirst())."
                               : "\(shown.name) can't run a browser: \(shown.why).")
                        .fixedSize(horizontal: false, vertical: true)
                    Text("Screenshots and recordings of web pages and browser tests need it and aren't available in this chat. Graphics, motion videos and HTML to PDF still work. "
                         + (older ? "Update the machine in Settings → Machines." : "Fix it in Settings → Docker & devices → Browser."))
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Button("Open Settings") {
                        store.settingsPane = older ? "machines" : "resources"
                        SettingsOpener.open()
                    }
                    .controlSize(.small)
                }
                Spacer(minLength: 0)
                Button { Self.closed.insert(shown.machine); hidden = true } label: { Image(systemName: "xmark") }
                    .buttonStyle(.borderless).help("Hide for this machine")
            }
            .padding(12)
            .background(Color.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.orange.opacity(0.35)))
            .accessibilityIdentifier("browserCantCard")
        }
    }

    struct Shown: Equatable { var machine: String; var name: String; var older: Bool; var why: String }

    /// The card's facts, or nil when it isn't shown.
    static func shown(_ t: ChatThread, store: AppStore) -> Shown? {
        let mid = t.machineID.isEmpty ? "local" : t.machineID
        guard ResourceStore.kindSupported(store.machines, "browser"),
              let m = store.machines.first(where: { $0.id == mid }),
              !t.isCoordinator, !["done", "archived"].contains(t.status), !closed.contains(mid),
              store.project(t.projectID)?.raw["browser"].string == "on" else { return nil }
        let older = !m.raw["capability"]["browser"].exists
        let cap = Res.capOf(m.raw["capability"], "browser")
        guard older || cap["tier"].string == "none" else { return nil }
        var why = cap["reason"].string.isEmpty ? "it can't run one" : cap["reason"].string
        while why.hasSuffix(".") { why.removeLast() }
        return Shown(machine: mid, name: m.name.isEmpty ? mid : m.name, older: older, why: why)
    }
}
