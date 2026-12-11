import SwiftUI

/// The right pane of Automations: one automation's header (switch, Run now, Delete) and its two
/// tabs, Setup (what runs, when, what happens) and Runs. It edits the model's draft.
struct OnbAutomationEditor: View {
    @Environment(AppStore.self) private var store
    @Bindable var model: OnbAutomationsModel
    let close: () -> Void
    @State private var shake = 0

    private var d: AutomationDraft { model.draft ?? AutomationDraft() }
    private var live: Automation? { model.isNew ? nil : model.live(model.selectedID) }
    private var project: Project? { store.project(d.projectID) }

    /// A binding into the draft that clears the save error and the Esc arm on change.
    private func field<T>(_ kp: WritableKeyPath<AutomationDraft, T>) -> Binding<T> {
        Binding(get: { (model.draft ?? AutomationDraft())[keyPath: kp] },
                set: { model.draft?[keyPath: kp] = $0; model.touched() })
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Picker("", selection: $model.tab) {
                Text("Setup").tag("setup")
                Text("Runs").tag("runs")
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .padding(.bottom, 4)
            .disabled(model.isNew)
            .onChange(of: model.tab) { if model.tab == "runs" { Task { await model.loadRuns() } } }
            if model.tab == "runs" && !model.isNew {
                OnbAutomationRuns(model: model, close: close)
            } else {
                setup
            }
            if model.dirty || model.conflict || model.escArmed {
                saveBar
            }
        }
        .background {
            Button("Duplicate") { model.duplicate() }.keyboardShortcut("d").hidden()
        }
    }

    // MARK: - Header

    private var header: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(d.name.trimmingCharacters(in: .whitespaces).isEmpty ? (model.isNew ? "New automation" : "Untitled") : d.name)
                    .font(.title2.weight(.semibold)).lineLimit(1)
                Text([project?.name ?? "",
                      (live?.raw["created_by"].string ?? "user") != "user" ? "made by the coordinator" : "",
                      model.isNew ? "not saved yet" : ""].filter { !$0.isEmpty }.joined(separator: "  ·  "))
                    .font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            Toggle(isOn: Binding(get: { model.isNew ? d.enabled : (live?.enabled ?? false) },
                                 set: { on in if model.isNew { model.draft?.enabled = on } else if let id = model.selectedID { model.setEnabled(id, on) } })) {
                Text((model.isNew ? d.enabled : (live?.enabled ?? false)) ? "On" : "Paused")
            }
            .toggleStyle(.switch)
            .help("Space on a row in the list switches it too")
            if let t = model.startedThread {
                Button { openChat(t) } label: { Label("Started · Open chat", systemImage: "bubble.left.and.text.bubble.right") }
            } else {
                Button {
                    if let id = model.selectedID { model.runNow(id) }
                } label: { Label("Run now", systemImage: "play.fill") }
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(model.isNew || model.dirty)
                    .help(model.isNew || model.dirty ? "Save first (⌘S)" : "Run now (⌘↩)")
            }
            Menu {
                Button("Duplicate") { model.duplicate() }
                if !model.isNew, let id = model.selectedID {
                    Button((live?.enabled ?? false) ? "Pause" : "Resume") { model.setEnabled(id, !(live?.enabled ?? false)) }
                    Button("Run history") { model.tab = "runs" }
                }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel("More")
            .help("More")
            if !model.isNew, let id = model.selectedID {
                OnbConfirmButton(title: "Delete", armedTitle: "Delete it and its run history?", window: 4) {
                    model.delete(id)
                }
            }
        }
        .padding(.horizontal, 20).padding(.top, 18).padding(.bottom, 10)
    }

    private func openChat(_ id: String) {
        if model.dirty { model.nudged += 1; return }  // (leaving closes the screen: never with a draft)
        store.openChat(id)
        close()
    }

    // MARK: - Setup

    private var toolModels: [LLMModel] {
        store.models.filter { $0.caps.tools != false && $0.name.range(of: "embed", options: .caseInsensitive) == nil }
    }

    private var setup: some View {
        Form {
            if !model.resolves.isEmpty {
                Section {
                    Label("The coordinator's proposal, as a draft. Saving it here declines its request: you saved your own version.",
                          systemImage: "cpu")
                        .foregroundStyle(.sbPurple)
                }
            }
            Section("What runs") {
                TextField(text: field(\.name), prompt: Text("e.g. Nightly dependency check")) { Text("Name") }
                VStack(alignment: .leading, spacing: 6) {
                    Text("Instructions")
                    OnbCodeEditor(text: field(\.task),
                                  placeholder: "What should the agent do each time? e.g. Update the dependencies, run the tests, and if they pass, commit on your branch and report what changed.",
                                  minHeight: 120)
                        .font(.body)
                    Text("The agent starts fresh each run and sees only this text plus the project's memory and skills.")
                        .font(.caption).foregroundStyle(.secondary)
                    if project?.permission == "ask" {
                        Label("This project asks before commands and edits: a run waits for your approval at each one.", systemImage: "checkmark.shield")
                            .font(.caption).foregroundStyle(.sbYellow)
                    }
                }
                Picker("Project", selection: Binding(get: { d.projectID }, set: { pid in
                    model.draft?.projectID = pid; model.draft?.repos = []; model.touched(); model.checkTools()
                })) {
                    ForEach(store.projects) { p in Text(p.name).tag(p.id) }
                    if project == nil { Text(d.projectID).tag(d.projectID) }
                }
                .disabled(!model.isNew)
                .help(model.isNew ? "" : "An automation stays in its project. Duplicate it (⌘D) to copy it to another.")
                Picker("Model", selection: field(\.model)) {
                    let def = project?.defaultModel ?? ""
                    Text("Project default (\(def.isEmpty ? "none" : store.modelLabel(def)))").tag("")
                    if !d.model.isEmpty && !toolModels.contains(where: { $0.id == d.model }) {
                        Text("\(d.model) (not available)").tag(d.model)
                    }
                    ForEach(toolModels) { m in Text(store.modelLabel(m.id)).tag(m.id) }
                }
                reposRow
            }
            OnbSchedulePicker(model: model)
            Section("What happens") {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Run as")
                    HStack(alignment: .top, spacing: 10) {
                        OnbChoiceCard(symbol: "person.2", title: "Agent under the coordinator",
                                      text: "Reports to the project's main chat, which can follow up.",
                                      on: d.mode == "helper") { model.draft?.mode = "helper"; model.touched() }
                        OnbChoiceCard(symbol: "bubble.left", title: "Its own chat",
                                      text: "A standalone chat in the project; the coordinator isn't involved.",
                                      on: d.mode == "chat") { model.draft?.mode = "chat"; model.touched() }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }
                Picker("Tell me", selection: field(\.notify)) {
                    Text("Never").tag("never")
                    Text("Only when it needs me").tag("attention")
                    Text("Every time it finishes").tag("always")
                }
                Picker("After the run", selection: field(\.after)) {
                    Text("Archive it when it finishes").tag("archive")
                    Text("Keep it open until I mark it done").tag("keep")
                }
                Text("“Needs me”: it couldn't start, it failed or was stopped, or it asked you something. A run that needs you is never archived.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section {
                Toggle(isOn: Binding(get: { d.allowPush }, set: { model.draft?.setPush($0); model.touched() })) {
                    Text("Allow push")
                    Text("This automation may push its own branch.")
                }
                Toggle(isOn: Binding(get: { d.allowPR }, set: { model.draft?.setPR($0); model.touched() })) {
                    Text("Allow pull request")
                    Text("…and open a pull request for it.")
                }
                if model.hasTools || d.allowMcpAsk {
                    Toggle(isOn: field(\.allowMcpAsk)) {
                        Text("May use 'Ask' tools without asking")
                        Text("Connected tools set to Ask (creating or changing things in Jira, for example) run without waiting for you, only while this automation is running. Tools set to Off stay off.")
                    }
                }
            } header: {
                Text("Permissions")
            } footer: {
                Text("Only you can turn these on: an automation an agent proposes always starts with them off. Without them a run asks you before it pushes, or before it uses a connected tool set to Ask.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .id(model.selectedID ?? "__new")
    }

    @ViewBuilder
    private var reposRow: some View {
        let all = (project?.repos ?? []).map(\.name)
        if all.count > 1 {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Repositories")
                    Spacer()
                    Button("All") { model.draft?.repos = []; model.touched() }
                        .disabled(d.repos.isEmpty)
                        .controlSize(.small)
                }
                OnbFlowLayout(spacing: 6) {
                    ForEach(all, id: \.self) { n in
                        let on = d.repos.isEmpty || d.repos.contains(n)
                        Button {
                            if model.draft?.toggleRepo(n, all: all) == true { model.touched() }
                        } label: {
                            OnbChip(text: n, symbol: on ? "checkmark" : "plus", tint: on ? .sbAccent : .secondary, filled: on)
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(on ? .isSelected : [])
                    }
                }
                Text(d.repos.isEmpty ? "All of them, and any added to the project later. A run's container checks out only the repositories chosen here."
                                     : "A run's container checks out only these. At least one.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    // MARK: - Save bar

    private var saveBar: some View {
        HStack(spacing: 10) {
            Image(systemName: model.conflict || !model.canSave || !model.saveError.isEmpty ? "exclamationmark.triangle.fill" : "circle.fill")
                .foregroundStyle(model.conflict || !model.saveError.isEmpty ? Color.sbRed : !model.canSave || model.escArmed ? .sbYellow : .sbAccent)
                .imageScale(model.conflict || !model.canSave || !model.saveError.isEmpty ? .medium : .small)
            Text(model.problemText).lineLimit(2)
            Spacer()
            Button(model.conflict ? "Reload" : "Discard") { model.discard() }
            Button {
                if model.conflict { model.overwrite() } else { model.save() }
            } label: {
                if model.saving { ProgressView().controlSize(.small) } else { Text(model.conflict ? "Overwrite" : model.isNew ? "Create" : "Save") }
            }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut("s", modifiers: .command)
            .disabled(model.saving || (!model.conflict && !model.canSave))
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
        .background(model.escArmed || model.conflict ? AnyShapeStyle(Color.sbYellow.opacity(0.12)) : AnyShapeStyle(.bar))
        .overlay(alignment: .top) { Divider() }
        .modifier(OnbShake(amount: CGFloat(shake)))
        .onChange(of: model.nudged) {
            withAnimation(.linear(duration: 0.35)) { shake += 1 }
        }
    }
}

/// Shakes sideways once per step of `amount`.
struct OnbShake: GeometryEffect {
    var amount: CGFloat
    var animatableData: CGFloat {
        get { amount }
        set { amount = newValue }
    }
    func effectValue(size: CGSize) -> ProjectionTransform {
        ProjectionTransform(CGAffineTransform(translationX: 6 * sin(amount * .pi * 4), y: 0))
    }
}

// MARK: - When

/// The timetable: a preset (Once, Hourly, Daily, Weekdays, Weekly, Monthly, Cron), its time and
/// days, the time zone, and the server's preview (the timetable in words and the next runs).
struct OnbSchedulePicker: View {
    @Bindable var model: OnbAutomationsModel

    private var tz: String { model.draft?.tz ?? "" }
    private var effectiveZone: String { tz.isEmpty ? model.serverTZ : tz }

    private func specBinding<T>(_ kp: WritableKeyPath<Timetable.Spec, T>) -> Binding<T> {
        Binding(get: { model.spec[keyPath: kp] }, set: { model.spec[keyPath: kp] = $0; model.applySpec() })
    }

    private var time: Binding<Date> {
        Binding(get: {
            var c = DateComponents(); c.hour = model.spec.hour; c.minute = model.spec.minute
            return Calendar.current.date(from: c) ?? Date()
        }, set: { d in
            let c = Calendar.current.dateComponents([.hour, .minute], from: d)
            model.spec.hour = c.hour ?? 0; model.spec.minute = c.minute ?? 0
            model.applySpec()
        })
    }

    var body: some View {
        Section {
            Picker("Repeats", selection: Binding(get: { model.spec.preset }, set: { model.setPreset($0) })) {
                ForEach(Timetable.Preset.allCases) { p in Text(p.label).tag(p) }
            }
            .pickerStyle(.segmented)
            controls
            Picker("Time zone", selection: Binding(get: { tz }, set: { model.setZone($0) })) {
                if tz.isEmpty { Text("Server time (\(model.serverTZ.isEmpty ? "unknown" : model.serverTZ))").tag("") }
                if !tz.isEmpty && !Timetable.zones.contains(tz) { Text(tz).tag(tz) }
                ForEach(Timetable.zones, id: \.self) { z in Text(z.replacingOccurrences(of: "_", with: " ")).tag(z) }
            }
            previewView
        } header: {
            Text("When")
        }
    }

    @ViewBuilder
    private var controls: some View {
        switch model.spec.preset {
        case .once:
            DatePicker("On", selection: Binding(get: { model.onceDate }, set: { model.onceDate = $0; model.applySpec() }),
                       displayedComponents: [.date, .hourAndMinute])
                .environment(\.timeZone, Timetable.zone(effectiveZone))
        case .hourly:
            HStack {
                Picker("Every", selection: specBinding(\.every)) {
                    ForEach(Timetable.hourSteps, id: \.self) { n in Text("\(n)").tag(n) }
                }
                .fixedSize()
                Text(model.spec.every == 1 ? "hour, at minute" : "hours, at minute")
                Picker("Minute", selection: specBinding(\.minute)) {
                    ForEach(0..<60, id: \.self) { n in Text(String(format: "%02d", n)).tag(n) }
                }
                .labelsHidden()
                .fixedSize()
                Spacer()
            }
        case .daily, .weekdays:
            DatePicker(model.spec.preset == .weekdays ? "Monday to Friday, at" : "Every day, at", selection: time, displayedComponents: .hourAndMinute)
        case .weekly:
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 4) {
                    Text("On")
                    ForEach([1, 2, 3, 4, 5, 6, 0], id: \.self) { day in
                        let on = model.spec.days.contains(day)
                        Button {
                            var ds = model.spec.days
                            if on { if ds.count > 1 { ds.removeAll { $0 == day } } } else { ds.append(day) }
                            model.spec.days = ds.sorted()
                            model.applySpec()
                        } label: {
                            Text(Timetable.shortDays[day])
                                .frame(width: 36)
                                .padding(.vertical, 3)
                                .background(on ? AnyShapeStyle(Color.sbAccent) : AnyShapeStyle(.quaternary), in: Capsule())
                                .foregroundStyle(on ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(Timetable.dayNames[day])
                        .accessibilityAddTraits(on ? .isSelected : [])
                    }
                }
                DatePicker("at", selection: time, displayedComponents: .hourAndMinute)
            }
        case .monthly:
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Picker("On day", selection: specBinding(\.dom)) {
                        ForEach(1...31, id: \.self) { n in Text("\(n)").tag(n) }
                    }
                    .fixedSize()
                    Text("of each month, at")
                    DatePicker("", selection: time, displayedComponents: .hourAndMinute).labelsHidden()
                    Spacer()
                }
                if model.spec.dom > 28 {
                    Text(model.spec.dom == 31 ? "Months without day 31 are skipped." : "Months without day \(model.spec.dom) are skipped.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        case .cron:
            VStack(alignment: .leading, spacing: 4) {
                TextField("Cron", text: specBinding(\.cron), prompt: Text(verbatim: "0 9 * * 1-5"))
                    .font(.body.monospaced())
                Text("minute hour day month weekday, e.g. 0 9 * * 1-5").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private var previewView: some View {
        let p = model.preview
        let words = model.spec.preset == .cron && model.spec.cron.isEmpty ? "Type a cron timetable"
            : (p["describe"].string.isEmpty ? Timetable.describe(model.draft?.cron ?? "", onceAt: model.draft?.onceAt ?? 0, tz: effectiveZone) : p["describe"].string)
        let next = p["next"].array.map(\.int64)
        let spent = (model.draft?.onceAt ?? 0) > 0 && (model.draft?.onceAt ?? 0) <= Timetable.nowMs() && !model.isNew
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: p["error"].string.isEmpty ? "calendar" : "exclamationmark.triangle.fill")
                    .foregroundStyle(p["error"].string.isEmpty ? Color.secondary : .sbRed)
                Text(words).fontWeight(.medium)
                if model.previewing { ProgressView().controlSize(.mini) }
            }
            if !p["error"].string.isEmpty {
                Text(p["error"].string).font(.callout).foregroundStyle(.sbRed).fixedSize(horizontal: false, vertical: true)
            } else if spent {
                Text("It already ran. Pick a new time to run it again.").font(.callout).foregroundStyle(.secondary)
            } else if !next.isEmpty {
                Text("Next: \(next.map { Timetable.when($0, tz: effectiveZone) }.joined(separator: "  ·  "))")
                    .font(.callout).foregroundStyle(.secondary)
                if Timetable.zone(effectiveZone).secondsFromGMT() != TimeZone.current.secondsFromGMT() {
                    Text("\(effectiveZone) · your time: \(next.map { Timetable.when($0, tz: TimeZone.current.identifier, timeOnly: true) }.joined(separator: ", "))")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .padding(.vertical, 2)
    }
}

// MARK: - Runs

/// The newest 50 runs: when, trigger, outcome and the run's chat.
struct OnbAutomationRuns: View {
    @Environment(AppStore.self) private var store
    let model: OnbAutomationsModel
    let close: () -> Void

    var body: some View {
        Group {
            if model.runs.isEmpty {
                ContentUnavailableView {
                    Label(model.runsError.isEmpty ? "No runs yet" : model.runsError, systemImage: "clock.arrow.circlepath")
                } description: {
                    Text("Each run shows here with its chat. Run now (⌘↩) to try it.")
                }
            } else {
                List(model.runs, id: \.self) { r in
                    let running = r["status"].string == "running" || r["status"].string == "starting"
                    HStack(spacing: 10) {
                        Group {
                            if running { ProgressView().controlSize(.small) } else { Image(systemName: symbol(r["status"].string)).foregroundStyle(tint(r["status"].string)) }
                        }
                        .frame(width: 20)
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(Timetable.when(r["started"].int64))
                                OnbChip(text: r["trigger"].string == "manual" ? "run now" : "scheduled")
                            }
                            Text(Timetable.runText(r)).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                                .textSelection(.enabled)
                        }
                        Spacer()
                        if running && !r["thread_id"].string.isEmpty {
                            Button("Stop") { model.stopRun(r["thread_id"].string) }
                        }
                        if r["thread_gone"].bool {
                            Text("chat deleted").font(.caption).foregroundStyle(.tertiary)
                        } else if !r["thread_id"].string.isEmpty {
                            Button("Open chat") {
                                if model.dirty { model.nudged += 1; return }
                                store.openChat(r["thread_id"].string)
                                close()
                            }
                        }
                    }
                    .padding(.vertical, 2)
                }
                .listStyle(.inset)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task { await model.loadRuns() }
    }

    private func symbol(_ st: String) -> String {
        switch st {
        case "done": return "checkmark.circle.fill"
        case "needs_you": return "exclamationmark.bubble.fill"
        case "error", "stopped": return "xmark.circle.fill"
        case "start_failed": return "exclamationmark.triangle.fill"
        default: return "forward.fill"
        }
    }

    private func tint(_ st: String) -> Color {
        switch st {
        case "done": return .sbGreen
        case "needs_you", "start_failed": return .sbYellow
        case "error", "stopped": return .sbRed
        default: return .secondary
        }
    }
}
