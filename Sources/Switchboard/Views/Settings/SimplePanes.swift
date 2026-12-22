import SwiftUI

// MARK: - Notifications (kept on this Mac)

struct NotificationsPane: View {
    @Environment(AppStore.self) private var store
    @State private var mode = Prefs.notifyMode
    @State private var needsYou = Prefs.notifyNeedsYou
    @State private var finished = Prefs.notifyFinished

    var body: some View {
        Form {
            Section {
                Picker(selection: $mode) {
                    Text("Off").tag("off")
                    Text("Sound only").tag("sound")
                    Text("Sound and notification").tag("both")
                } label: {
                    Text("Notifications")
                    Text("A notification with a short chime, the chime alone, or nothing.")
                }
                .onChange(of: mode) { Prefs.notifyMode = mode }
                Text("Nothing is told about the chat you're looking at while this window is in front. Several things at once make one notification, and one chime. Clicking a notification brings this window forward on that chat, or on Needs you. A notification goes once its question or approval is answered, here or on another device.")
                    .font(.caption).foregroundStyle(.secondary)
            } header: { Text("Notify me") }

            Section("What notifies") {
                Toggle(isOn: $needsYou) {
                    Text("Needs you")
                    Text("Questions and approvals from your agents, sign-ins and automations that couldn't start.")
                }
                .onChange(of: needsYou) { Prefs.notifyNeedsYou = needsYou }
                Toggle(isOn: $finished) {
                    Text("Agent finished")
                    Text("A chat you started finished its turn, and none of its agents is still working.")
                }
                .onChange(of: finished) { Prefs.notifyFinished = finished }
            }
            .disabled(mode == "off")

            Section {
                LabeledContent {
                    Button("Test notification") { store.notifier.test() }.disabled(mode == "off")
                } label: {
                    Text(mode == "off" ? "Notifications are off." : mode == "sound" ? "Plays the chime." : "Shows a notification and plays the chime.")
                }
                if Bundle.main.bundleIdentifier == nil && mode == "both" {
                    Text("Notifications need the app bundle; run from a terminal, only the sound plays.")
                        .font(.caption).foregroundStyle(.sbYellow)
                }
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - Chat

struct ChatSettingsPane: View {
    @Environment(AppStore.self) private var store
    @State private var days: Int? = nil
    @State private var choice = 0       // 0 never, 7, 14, 30, 90, -1 custom
    @State private var custom = ""
    @State private var err = ""

    var body: some View {
        @Bindable var store = store
        Form {
            Section("Transcript") {
                Toggle(isOn: $store.showDetails) {
                    Text("Show every tool call and thought")
                    Text("For debugging agents: every step, thought and message between agents. Off, each run is one live line, then a short summary.")
                }
            }
            Section("Archive") {
                Picker(selection: $choice) {
                    Text("Never").tag(0)
                    Text("7 days").tag(7)
                    Text("14 days").tag(14)
                    Text("30 days").tag(30)
                    Text("90 days").tag(90)
                    Text("Custom…").tag(-1)
                } label: {
                    Text("Delete archived chats after")
                    Text("A chat holding work that isn't saved or pushed yet is never deleted.")
                }
                .disabled(days == nil)
                .onChange(of: choice) {
                    if choice >= 0, choice != days { save(choice) }
                    if choice == -1 { custom = days.map { String($0) } ?? "" }
                }
                if choice == -1 {
                    LabeledContent("Days (1 to 365)") {
                        HStack {
                            TextField("days", text: $custom).frame(width: 80).onSubmit(saveCustom)
                            Button("Set", action: saveCustom).disabled(!(1...365).contains(Int(custom) ?? 0))
                        }
                    }
                }
                Text("A chat left in the archive this long goes with its agents: transcript, branch, workspace and the attachments only it used. What was pushed or opened as a pull request on GitHub or GitLab stays, and so do project memory and artifacts other chats made. A chat holding unsaved work, or work that isn't in the project base or upstream yet, is never deleted.")
                    .font(.caption).foregroundStyle(.secondary)
                ErrorLine(text: $err)
            }
        }
        .formStyle(.grouped)
        .task { await load() }
    }

    private func show(_ d: Int) {
        days = d
        choice = [0, 7, 14, 30, 90].contains(d) ? d : -1
        if choice == -1 { custom = String(d) }
    }

    private func load() async {
        guard let c = store.client else { return }
        do { show(try await c.get("/settings/retention")["days"].int) } catch { err = error.localizedDescription }
    }

    private func saveCustom() {
        guard let d = Int(custom), (1...365).contains(d) else { return }
        save(d)
    }

    private func save(_ d: Int) {
        guard let c = store.client else { return }
        Task {
            do {
                _ = try await c.call("PUT", "/settings/retention", body: ["days": .num(d)])
                err = ""
                show(d)
                store.toast(d == 0 ? "Archived chats stay until you delete them" : "Archived chats are deleted after \(d) days")
            } catch {
                err = error.localizedDescription
                if let d = days { show(d) }
            }
        }
    }
}

// MARK: - Usage

struct UsagePane: View {
    @Environment(AppStore.self) private var store
    struct Row: Identifiable {
        var id: String { (op ? "operator" : project) + "|" + model }
        var project: String, model: String
        var input: Int64, output: Int64, cached: Int64, cacheWrite: Int64, cost: Double, requests: Int64
        /// Operator's own requests (no project): shown as "Operator"
        var op = false
        /// Every token, cache reads and writes too (the server's total, else the sum).
        var tokens: Int64 = -1
        var allTokens: Int64 { tokens >= 0 ? tokens : input + cacheWrite + cached + output }
    }
    @State private var days = 1  // (as the Dashboard's Today card)
    @State private var rows: [Row] = []
    @State private var loaded = false
    @State private var err = ""

    var total: Double { rows.reduce(0) { $0 + $1.cost } }
    func sum(_ k: KeyPath<Row, Int64>) -> Int64 { rows.reduce(0) { $0 + $1[keyPath: k] } }

    var body: some View {
        Form {
            Section {
                Picker("Period", selection: $days) {
                    Text("Today").tag(1)
                    Text("7 days").tag(7)
                    Text("30 days").tag(30)
                }
                .pickerStyle(.segmented)
                HStack(spacing: 12) {
                    tile("Cost", total > 0 ? Fmt.money(total) : "—", total > 0 ? "" : "no prices set", "dollarsign.circle")
                    tile("Input", Fmt.tokens(sum(\.input) + sum(\.cacheWrite)), "tokens", "arrow.up")
                    tile("Cached", Fmt.tokens(sum(\.cached)), "tokens read again", "square.stack.3d.up")
                    tile("Output", Fmt.tokens(sum(\.output)), "tokens", "arrow.down")
                }
                Text("\(Fmt.tokens(sum(\.allTokens))) tokens  ·  " + (sum(\.requests) == 1 ? "1 request" : "\(sum(\.requests)) requests")).font(.caption).foregroundStyle(.secondary)
            }
            Section("Project and model") {
                if loaded && rows.isEmpty {
                    ContentUnavailableView {
                        Label(days == 1 ? "No usage today" : "No usage in the last \(days) days", systemImage: "gauge.with.dots.needle.0percent")
                    } description: {
                        Text("Tokens show up here as soon as agents use a model.")
                    } actions: {
                        if days < 30 { Button("Show the last 30 days") { days = 30 } }
                    }
                } else {
                    Grid(alignment: .trailing, horizontalSpacing: 14, verticalSpacing: 8) {
                        GridRow {
                            Text("").gridColumnAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
                            Text("Input").frame(minWidth: 56, alignment: .trailing); Text("Cached").frame(minWidth: 56, alignment: .trailing)
                            Text("Output").frame(minWidth: 56, alignment: .trailing); Text("Cost").frame(minWidth: 56, alignment: .trailing)
                        }
                        .font(.caption.weight(.medium)).foregroundStyle(.secondary)
                        ForEach(rows) { r in
                            GridRow {
                                VStack(alignment: .leading, spacing: 1) {
                                    Group {
                                        if r.op { Label("Operator", systemImage: "headset") }
                                        else { Text(store.project(r.project)?.name ?? (r.project.isEmpty ? "No project" : r.project)) }
                                    }.lineLimit(1)
                                    Text(store.modelLabel(r.model)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                Text(Fmt.tokens(r.input + r.cacheWrite)).monospacedDigit()
                                Text(Fmt.tokens(r.cached)).monospacedDigit()
                                Text(Fmt.tokens(r.output)).monospacedDigit()
                                Text(r.cost > 0 ? Fmt.money(r.cost) : "—").monospacedDigit()
                            }
                        }
                    }
                }
            }
            Section {
                HStack {
                    Text("Costs use the prices set on each model, as they were when it was used.").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("Set prices", systemImage: "tag") { store.settingsPane = "models" }
                }
                ErrorLine(text: $err)
            }
        }
        .formStyle(.grouped)
        .task(id: days) { await load() }
    }

    private func tile(_ label: String, _ value: String, _ note: String, _ symbol: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(label, systemImage: symbol).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.title2.weight(.semibold)).monospacedDigit()
            Text(note.isEmpty ? " " : note).font(.caption2).foregroundStyle(.tertiary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 12))
    }

    private func load() async {
        guard let c = store.client else { return }
        do {
            let j = try await c.get("/usage", query: ["days": "\(days)"])
            rows = Self.rows(j).sorted { $0.cost != $1.cost ? $0.cost > $1.cost : ($0.input + $0.output) > ($1.input + $1.output) }
            err = ""
        } catch {
            // a period switch cancels the earlier read: not an error
            if error is CancellationError || Task.isCancelled { return }
            err = error.localizedDescription; rows = []
        }
        loaded = true
    }

    static func rows(_ j: JSON) -> [Row] {
        j.array.map {
            Row(project: $0["project_id"].string, model: $0["model_id"].string, input: $0["input"].int64, output: $0["output"].int64,
                cached: $0["cached"].int64, cacheWrite: $0["cache_write"].int64, cost: $0["cost"].double, requests: $0["requests"].int64,
                op: $0["operator"].bool, tokens: $0["tokens"].intOrNil.map(Int64.init) ?? -1)
        }
    }
}
