import SwiftUI

/// Automations (⇧⌘T): every project's automations, filtered to the open project by default,
/// with the selected one's editor beside the list (AUTO-001…010).
struct AutomationsView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var model: OnbAutomationsModel? = nil
    @AppStorage("automations/hintDismissed") private var hintDismissed = false
    @State private var deleteAsk: Automation? = nil

    var body: some View {
        Group {
            if let m = model {
                content(m)
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(width: 1040, height: 720)
        .onAppear {
            guard model == nil else { return }
            let m = OnbAutomationsModel(store: store)
            let focus = OnbAutomationsFocus.shared
            m.projectFilter = focus.projectFilter ?? store.currentProjectID ?? ""
            let want = focus.selectID, review = focus.review
            focus.selectID = nil; focus.projectFilter = nil; focus.review = nil
            model = m
            Task {
                await m.load()
                if let review { m.review(review) } else if let want { m.select(want) }
            }
        }
        .onChange(of: store.automations) { model?.liveChanged() }
        .interactiveDismissDisabled(model?.dirty ?? false)
    }

    @ViewBuilder
    private func content(_ m: OnbAutomationsModel) -> some View {
        @Bindable var m = m
        HStack(spacing: 0) {
            listPane(m)
                .frame(width: 360)
            Divider()
            Group {
                if m.draft != nil {
                    OnbAutomationEditor(model: m, close: close)
                } else {
                    ContentUnavailableView {
                        Label("Select an automation, or create one (⌘N)", systemImage: "calendar.badge.clock")
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .toolbar(removing: .title)
        .confirmationDialog("Delete \(deleteAsk?.name ?? "")?", isPresented: Binding(get: { deleteAsk != nil }, set: { if !$0 { deleteAsk = nil } })) {
            Button("Delete it and its run history", role: .destructive) {
                if let a = deleteAsk { m.delete(a.id) }
                deleteAsk = nil
            }
        } message: {
            Text("It's removed with its run history.")
        }
    }

    private func close() {
        guard let m = model else { dismiss(); return }
        if m.dirty && !m.escArmed { m.escArmed = true; m.nudged += 1; return }
        dismiss()
    }

    // MARK: - The list

    private func listPane(_ m: OnbAutomationsModel) -> some View {
        @Bindable var m = m
        let on = store.automations.filter(\.enabled).count
        return VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Automations").font(.title2.weight(.semibold))
                        Text(store.automations.isEmpty ? "Recurring work, on a timetable" : "\(on) on  ·  \(store.automations.count) in all")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button { m.newAutomation() } label: { Label("New", systemImage: "plus") }
                        .keyboardShortcut("n")
                        .disabled(store.projects.isEmpty)
                        .help("New automation (⌘N)")
                    Button("Done", action: close)
                        .keyboardShortcut(.cancelAction)
                }
                HStack(spacing: 8) {
                    Picker("Project", selection: $m.projectFilter) {
                        Text("All projects").tag("")
                        ForEach(store.projects) { p in
                            Text(p.id == store.currentProjectID ? "\(p.name) (this project)" : p.name).tag(p.id)
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 150)
                    TextField("Search", text: $m.query, prompt: Text("Search"))
                        .textFieldStyle(.roundedBorder)
                }
                if store.automations.contains(where: { $0.raw["legacy"].bool }) && !hintDismissed {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "info.circle.fill").foregroundStyle(.tint)
                        Text("Scheduled runs now live here, with a time zone, run history and more. Your existing ones carry on as before.")
                            .font(.callout).fixedSize(horizontal: false, vertical: true)
                        Button { hintDismissed = true } label: { Image(systemName: "xmark") }
                            .buttonStyle(.borderless)
                            .accessibilityLabel("Got it")
                            .help("Got it")
                    }
                    .padding(10)
                    .background(.tint.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
                }
            }
            .padding(16)
            Divider()
            if store.automations.isEmpty && !m.isNew {
                emptyAll(m)
            } else {
                list(m)
            }
        }
        .background(.background.secondary)
    }

    private func emptyAll(_ m: OnbAutomationsModel) -> some View {
        VStack(spacing: 10) {
            Image(systemName: "calendar.badge.clock").font(.system(size: 40)).foregroundStyle(.tint)
            Text("Put recurring work on a timetable").font(.headline)
            Text("An automation starts an agent with your instructions on a schedule: a nightly dependency check, a Monday changelog, an hourly issue triage.")
                .foregroundStyle(.secondary).multilineTextAlignment(.center)
            Button { m.newAutomation() } label: { Label("New automation", systemImage: "plus") }
                .buttonStyle(.borderedProminent)
                .disabled(store.projects.isEmpty)
            Text("Or ask in chat: “every weekday at 9, summarise yesterday's merged PRs”")
                .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func rowsOf(_ rows: [Automation], _ m: OnbAutomationsModel) -> some View {
        ForEach(rows) { a in
            OnbAutomationRow(a: a, model: m)
                .tag(a.id)
                .contextMenu {
                    Button(a.enabled ? "Pause" : "Resume") { m.setEnabled(a.id, !a.enabled) }
                    Button("Run Now") { m.runNow(a.id) }
                    Divider()
                    Button("Delete…", role: .destructive) { deleteAsk = a }
                }
        }
    }

    @ViewBuilder
    private func list(_ m: OnbAutomationsModel) -> some View {
        let rows = m.visible
        let groups: [(id: String, name: String, rows: [Automation])] = m.projectFilter.isEmpty
            ? store.projects.map { p in (p.id, p.name, rows.filter { $0.projectID == p.id }) }.filter { !$0.rows.isEmpty }
            : [("", "", rows)]
        if rows.isEmpty && !m.isNew {
            VStack(spacing: 10) {
                Text(m.query.isEmpty ? "None in this project" : "No automations match").foregroundStyle(.secondary)
                Button(m.query.isEmpty ? "Show all projects" : "Clear") {
                    if m.query.isEmpty { m.projectFilter = "" } else { m.query = "" }
                }
                if m.query.isEmpty {
                    Button { m.newAutomation() } label: { Label("New automation", systemImage: "plus") }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            List(selection: Binding(get: { m.isNew ? "__new" : m.selectedID }, set: { id in
                if let id, id != "__new" { m.select(id) }
            })) {
                if m.isNew {
                    HStack {
                        Image(systemName: "plus.circle").foregroundStyle(.tint)
                        Text(m.draft?.name.isEmpty == false ? m.draft!.name : "New automation")
                        Spacer()
                        Text("draft").font(.caption).foregroundStyle(.sbYellow)
                    }
                    .tag("__new")
                }
                ForEach(groups, id: \.id) { g in
                    // one project's list has no header (an empty one would leave a blank strip)
                    if g.name.isEmpty {
                        rowsOf(g.rows, m)
                    } else {
                        Section(g.name) { rowsOf(g.rows, m) }
                    }
                }
            }
            .listStyle(.inset)
            .scrollContentBackground(.hidden)
            .onKeyPress(.space) {
                guard !m.isNew, let id = m.selectedID, let a = m.live(id) else { return .ignored }
                m.setEnabled(id, !a.enabled)
                return .handled
            }
        }
    }
}

/// One automation in the list: its switch, name, timetable, next run and last outcome.
struct OnbAutomationRow: View {
    @Environment(AppStore.self) private var store
    let a: Automation
    let model: OnbAutomationsModel
    @State private var hover = false

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { ctx in
            let now = Int64(ctx.date.timeIntervalSince1970 * 1000)
            let running = !a.raw["running_thread"].string.isEmpty
            HStack(alignment: .top, spacing: 10) {
                Toggle("", isOn: Binding(get: { a.enabled }, set: { model.setEnabled(a.id, $0) }))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.mini)
                    .help(a.enabled ? "On: pause it" : "Paused: turn it on")
                    .accessibilityLabel(a.enabled ? "On: pause it" : "Paused: turn it on")
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 5) {
                        Text(a.name).fontWeight(.medium).lineLimit(1)
                        if a.raw["created_by"].string != "user" && !a.raw["created_by"].string.isEmpty {
                            let at = a.raw["approved_at"].int64
                            Image(systemName: "sparkles")
                                .foregroundStyle(.secondary)
                                .help(at > 0 ? "Created by the coordinator, approved by you on \(Timetable.date(at).formatted(date: .numeric, time: .omitted))"
                                             : "Created by the coordinator, approved by you")
                                .accessibilityLabel("Created by the coordinator")
                        }
                        if a.raw["allow_mcp_ask"].bool {
                            Image(systemName: "powerplug").foregroundStyle(.secondary)
                                .help("May use 'Ask' tools without asking while it runs")
                                .accessibilityLabel("May use 'Ask' tools without asking while it runs")
                        }
                    }
                    Text(a.raw["once_at"].int64 > 0 || !a.raw["cron"].string.isEmpty
                         ? Timetable.describe(a.raw["cron"].string, onceAt: a.raw["once_at"].int64, tz: a.raw["tz"].string)
                         : a.raw["describe"].string)
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    HStack(spacing: 6) {
                        if running {
                            Circle().fill(.sbGreen).frame(width: 6, height: 6)
                            Text("Running now").font(.caption).foregroundStyle(.sbGreen)
                        } else {
                            let next = a.raw["next"].array.first?.int64 ?? 0
                            Text(!a.enabled ? "Paused" : next > 0 ? Timetable.nextText(next, now: now) : "Not scheduled")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        if let last = Timetable.lastRun(a.raw["last"], now: now) {
                            Text("·").font(.caption).foregroundStyle(.tertiary)
                            Text(last.text).font(.caption).foregroundStyle(color(last.tone))
                        }
                    }
                }
                Spacer(minLength: 0)
                if hover && !running {
                    Button { model.runNow(a.id) } label: { Image(systemName: "play.fill") }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Run now")
                        .help("Run now")
                }
            }
            .padding(.vertical, 3)
        }
        .onHover { hover = $0 }
    }

    private func color(_ t: Timetable.Tone) -> Color {
        switch t {
        case .ok: return .sbGreen
        case .warn: return .sbYellow
        case .bad: return .sbRed
        case .muted: return .secondary
        }
    }
}
