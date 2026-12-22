import SwiftUI

/// The Control Room (WF-004; switchboard-core: docs/site/reference/workflows.md): every project's
/// workflow runs, the questions they wait on and the workflows themselves, with the editor. In
/// place of the chat, beside Operator (⇧⌘R). Its lists take ↑↓ and Return; Esc goes from a run
/// back to the list it was opened from.
struct ControlRoomView: View {
    @Environment(AppStore.self) private var store
    @State private var cursorID = ""
    @State private var keyed = false
    @State private var startFor: String? = nil
    @FocusState private var focused: Bool

    private var wf: WorkflowStore { store.wf }

    var body: some View {
        VStack(spacing: 0) {
            if wf.editID.isEmpty {
                header
                Divider()
                HStack(spacing: 0) {
                    rail
                    Divider()
                    content
                }
            } else {
                WorkflowEditorView(workflowID: wf.editID, onClose: { wf.open(.workflows); Task { await wf.reload() } },
                                   onRun: { startFor = $0 })
                    .id(wf.editID)
            }
        }
        .background(Color(nsColor: .textBackgroundColor))
        .task { await wf.reload() }
        .sheet(item: Binding(get: { startFor.map { StartRunTarget(id: $0) } }, set: { startFor = $0?.id })) { t in
            StartRunSheet(preselected: t.id)
        }
    }

    struct StartRunTarget: Identifiable { let id: String }

    // MARK: Header and rail

    private var header: some View {
        HStack(spacing: 10) {
            Image(systemName: "headset").font(.system(size: 17, weight: .semibold)).foregroundStyle(Color.accentColor)
            Text("Operator").font(.title3.weight(.semibold))
            Picker("", selection: Binding(get: { 1 }, set: { if $0 == 0 { store.showOperator = true } })) {
                Text("Conversations").tag(0)
                Text("Control Room").tag(1)
            }
            .pickerStyle(.segmented).labelsHidden().fixedSize()
            .disabled(!store.op.supported)
            Spacer()
        }
        .padding(.horizontal, 18).frame(height: 52)
    }

    private var rail: some View {
        VStack(alignment: .leading, spacing: 4) {
            Picker("Project", selection: Binding(get: { wf.projectFilter }, set: { wf.projectFilter = $0 })) {
                Text("All projects").tag("")
                ForEach(store.projects) { Text($0.name).tag($0.id) }
            }
            .labelsHidden().padding(.bottom, 8)
            sectionRow(.runs, "Runs", "waveform.path.ecg", wf.runs.filter { ["running", "needs_you"].contains($0["status"].string) }.count)
            sectionRow(.questions, "Questions", "tray", wf.questions.count)
            sectionRow(.workflows, "Workflows", "point.3.connected.trianglepath.dotted", wf.shownWorkflows.count)
            Spacer()
            Button { startFor = "" } label: { Label("Run a workflow", systemImage: "play.fill").frame(maxWidth: .infinity) }
                .buttonStyle(.borderedProminent).controlSize(.large)
                .disabled(wf.runnable().isEmpty)
            Text("Or type $ in a chat's message box.").font(.caption).foregroundStyle(.secondary)
        }
        .padding(12)
        .frame(width: 216)
        .background(.background.secondary.opacity(0.5))
    }

    private func sectionRow(_ s: WorkflowStore.Section, _ title: String, _ symbol: String, _ n: Int) -> some View {
        let on = wf.section == s && wf.runID.isEmpty || (s == .runs && !wf.runID.isEmpty)
        return Button { wf.open(s); keyed = false; cursorID = ""; focused = true } label: {
            HStack(spacing: 8) {
                Image(systemName: symbol).foregroundStyle(on ? Color.accentColor : .primary).frame(width: 18)
                Text(title).frame(maxWidth: .infinity, alignment: .leading)
                if n > 0 {
                    Text("\(n)").font(.caption.weight(.semibold)).padding(.horizontal, 6).padding(.vertical, 1)
                        .background(s == .questions ? Color.sbYellow : Color.secondary.opacity(0.25), in: Capsule())
                        .foregroundStyle(s == .questions ? Color.black.opacity(0.8) : .primary)
                }
            }
            .padding(.horizontal, 10).frame(height: 32)
            .background(on ? Color.accentColor.opacity(0.14) : .clear, in: RoundedRectangle(cornerRadius: 7))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: The section

    /// What ↑↓ move through: the section's cards.
    private var keyList: [String] {
        guard wf.runID.isEmpty else { return [] }
        switch wf.section {
        case .runs: return wf.runs.map { $0["id"].string }
        case .questions: return WorkflowLogic.newestFirst(wf.questions).map { $0["id"].string }
        case .workflows: return wf.shownWorkflows.map { $0["id"].string }
        }
    }

    private func step(_ d: Int) {
        let l = keyList
        guard !l.isEmpty else { return }
        let i = l.firstIndex(of: cursorID).map { max(0, min(l.count - 1, $0 + d)) } ?? (d > 0 ? 0 : l.count - 1)
        cursorID = l[i]; keyed = true
    }

    private func openCursor() {
        guard keyed, keyList.contains(cursorID) else { return }
        switch wf.section {
        case .workflows: wf.open(.workflows, workflow: cursorID)
        case .runs: wf.open(.runs, run: cursorID)
        case .questions: if let q = wf.questions.first(where: { $0["id"].string == cursorID }) { wf.open(.runs, run: q["run_id"].string) }
        }
        keyed = false; cursorID = ""
    }

    private var content: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if !wf.error.isEmpty {
                        Label(wf.error, systemImage: "exclamationmark.triangle").foregroundStyle(.sbRed).font(.callout)
                    }
                    switch wf.section {
                    case .runs: if wf.runID.isEmpty { runsList } else { RunDetailView(onStart: { startFor = $0 }) }
                    case .questions: questionsList
                    case .workflows: workflowsList
                    }
                }
                .frame(maxWidth: 1100, alignment: .leading)
                .padding(.horizontal, 28).padding(.vertical, 22)
            }
            .onChange(of: cursorID) { _, id in if !id.isEmpty { withAnimation { proxy.scrollTo(id, anchor: .center) } } }
        }
        .focusable().focused($focused).focusEffectDisabled()
        .onKeyPress(.upArrow) { guard wf.runID.isEmpty else { return .ignored }; step(-1); return .handled }
        .onKeyPress(.downArrow) { guard wf.runID.isEmpty else { return .ignored }; step(1); return .handled }
        .onKeyPress(.return) { guard wf.runID.isEmpty, keyed else { return .ignored }; openCursor(); return .handled }
        .onKeyPress(.escape) {
            if !wf.runID.isEmpty { wf.back(); focused = true; return .handled }
            if keyed { keyed = false; return .handled }
            return .ignored
        }
        .onAppear { focused = true }
    }

    private var runsList: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 14) {
                Text("Runs").font(.title2.weight(.semibold)).frame(maxWidth: .infinity, alignment: .leading)
                ForEach([("running", "Running"), ("needs_you", "Needs you"), ("done", "Done today")], id: \.0) { k, t in
                    let n = wf.cr["counts"][k].int
                    Text("\(t) \(n)").font(.callout).foregroundStyle(k == "needs_you" && n > 0 ? Color.sbYellow : .secondary)
                }
            }
            if wf.runs.isEmpty {
                ContentUnavailableView("No runs in the last day", systemImage: "point.3.connected.trianglepath.dotted",
                                       description: Text("Start one with Run a workflow, or type $ in a chat's message box and pick a workflow: your message is its task."))
            }
            ForEach(wf.runs, id: \.["id"].string) { r in
                RunCard(run: r, lit: keyed && cursorID == r["id"].string) { wf.open(.runs, run: r["id"].string) }
                    .id(r["id"].string)
            }
        }
    }

    private var questionsList: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Questions").font(.title2.weight(.semibold)).frame(maxWidth: .infinity, alignment: .leading)
                Picker("", selection: Binding(get: { wf.allChats }, set: { wf.allChats = $0 })) {
                    Text("Workflows").tag(false)
                    Text("All chats").tag(true)
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
            }
            if wf.questions.isEmpty && (!wf.allChats || wf.chatQuestions.isEmpty) {
                ContentUnavailableView("Nothing waits for you", systemImage: "tray",
                                       description: Text("Approvals, loops that reached their cap and blocks that need a hand show here."))
            }
            ForEach(WorkflowLogic.newestFirst(wf.questions), id: \.["id"].string) { q in
                RunQuestionCard(q: q, lit: keyed && cursorID == q["id"].string,
                             onOpenRun: { wf.open(.runs, run: q["run_id"].string) })
                    .id(q["id"].string)
            }
            if wf.allChats {
                // the chats' own questions: answered in their chat
                ForEach(wf.chatQuestions) { it in
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: "text.bubble").foregroundStyle(.secondary)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(it.bodyText.components(separatedBy: "\n").first ?? "").fontWeight(.medium).lineLimit(3)
                            Text((store.threads[it.threadID].map(store.chatLabel) ?? "A chat") + " · " + (store.project(it.projectID)?.name ?? ""))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        Button("Open Chat") { store.showControlRoom = false; store.openChat(it.threadID) }
                    }
                    .padding(14)
                    .background(.background.secondary, in: RoundedRectangle(cornerRadius: 12))
                }
            }
        }
    }

    private var workflowsList: some View {
        let pid = wf.projectFilter.isEmpty ? (store.currentProjectID ?? "") : wf.projectFilter
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Text("Workflows").font(.title2.weight(.semibold)).frame(maxWidth: .infinity, alignment: .leading)
                Button("New from Feature dev", systemImage: "plus") { Task { await wf.create(preset: true, project: pid) } }.disabled(pid.isEmpty)
                Button("Blank", systemImage: "plus") { Task { await wf.create(preset: false, project: pid) } }.disabled(pid.isEmpty)
            }
            if wf.shownWorkflows.isEmpty {
                ContentUnavailableView("No workflows yet", systemImage: "point.3.connected.trianglepath.dotted",
                                       description: Text("Start from Feature dev (plan, approve, build, test and review in parallel, verify), or ask your coordinator to draft one."))
            }
            ForEach(wf.shownWorkflows, id: \.["id"].string) { w in
                WorkflowRow(w: w, project: store.project(w["project_id"].string)?.name ?? "", lit: keyed && cursorID == w["id"].string,
                            onEdit: { wf.open(.workflows, workflow: w["id"].string) }, onRun: { startFor = w["id"].string })
                    .id(w["id"].string)
            }
        }
    }
}

// MARK: - Pieces

private struct RunCard: View {
    let run: JSON
    let lit: Bool
    var onOpen: () -> Void

    var body: some View {
        let look = WorkflowLogic.statusLook(run["status"].string)
        let pr = WorkflowLogic.progress(run)
        Button(action: onOpen) {
            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(run["task"].string).font(.body.weight(.semibold)).lineLimit(1)
                    Text([run["name"].string, run["project"].string, pr.now.isEmpty ? "" : "now: " + pr.now.joined(separator: ", "),
                          WorkflowLogic.time(run["ended"].int64 > 0 ? run["ended"].int64 : run["created"].int64)]
                        .filter { !$0.isEmpty }.joined(separator: "  ·  "))
                        .font(.callout).foregroundStyle(.secondary).lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if run["gen"].int > 0 { Text("Pass \(run["gen"].int + 1)").font(.callout).foregroundStyle(.sbYellow) }
                if pr.of > 0 { Text("\(pr.done)/\(pr.of)").font(.callout.monospaced()).foregroundStyle(.secondary) }
                Tag(text: look.text, color: look.color)
            }
            .padding(.leading, 18).padding(.trailing, 16).padding(.vertical, 13)
            .overlay(alignment: .leading) { Capsule().fill(look.color).frame(width: 3).padding(.vertical, 10) }
            .background(.background.secondary, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(lit ? Color.accentColor : run["status"].string == "needs_you" ? Color.sbYellow.opacity(0.5) : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// A run's question: the options as buttons and a note for the next pass.
struct RunQuestionCard: View {
    @Environment(AppStore.self) private var store
    let q: JSON
    var compact = false
    var lit = false
    var onOpenRun: () -> Void = {}
    @State private var note = ""
    @State private var sending = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: q["kind"].string == "gate" ? "checkmark.shield" : "exclamationmark.circle").foregroundStyle(.sbYellow)
                Text([q["block"].string, q["run_name"].string, q["project"].string].filter { !$0.isEmpty }.joined(separator: "  ·  "))
                    .font(.callout).foregroundStyle(.secondary).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                if !compact { Button("Open Run", action: onOpenRun).buttonStyle(.link) }
                if !q["thread_id"].string.isEmpty {
                    Button("Open Chat") { store.showControlRoom = false; store.openChat(q["thread_id"].string) }.buttonStyle(.link)
                }
            }
            if !compact && !q["run_task"].string.isEmpty {
                Text(q["run_task"].string).font(.callout).lineLimit(2)
            }
            // (agent-written: plain text)
            Text(q["prompt"].string).fontWeight(.medium).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            TextField("A note for the next pass (optional)", text: $note).textFieldStyle(.roundedBorder)
            HStack(spacing: 8) {
                ForEach(Array(q["options"].array.enumerated()), id: \.offset) { i, o in
                    let label = o["label"].string.isEmpty ? o["id"].string : o["label"].string
                    if i == 0 {
                        Button(label) { answer(o["id"].string) }.buttonStyle(.borderedProminent)
                    } else {
                        Button(label) { answer(o["id"].string) }
                    }
                }
            }
            .disabled(sending)
        }
        .padding(14)
        .background(Color.sbYellow.opacity(0.05), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(lit ? Color.accentColor : Color.sbYellow.opacity(0.4)))
    }

    private func answer(_ id: String) {
        sending = true
        Task { await store.wf.answer(q, option: id, note: note); sending = false }
    }
}

private struct WorkflowRow: View {
    let w: JSON
    let project: String
    let lit: Bool
    var onEdit: () -> Void
    var onRun: () -> Void

    var body: some View {
        let agents = w["graph"]["blocks"].array.filter { $0["kind"].string == "agent" }
        let runnable = w["problems"].array.isEmpty
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "point.3.connected.trianglepath.dotted").foregroundStyle(Color.accentColor).font(.title3)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(w["name"].string).font(.body.weight(.semibold))
                    if !w["slug"].string.isEmpty { Text("$" + w["slug"].string).font(.callout.monospaced()).foregroundStyle(Color.accentColor) }
                    Text([project, "rev \(w["rev"].int)"].filter { !$0.isEmpty }.joined(separator: "  ·  ")).font(.callout).foregroundStyle(.secondary)
                }
                Text(agents.isEmpty ? "No agent blocks yet" : agents.map { $0["title"].string }.joined(separator: "  →  ")).font(.callout).lineLimit(1)
                if !runnable {
                    Text("Draft: " + w["problems"][0]["message"].string).font(.callout).foregroundStyle(.sbYellow).lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button("Edit", systemImage: "pencil", action: onEdit)
            Button("Run", systemImage: "play.fill", action: onRun).buttonStyle(.borderedProminent).disabled(!runnable)
        }
        .padding(.horizontal, 18).padding(.vertical, 13)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(lit ? Color.accentColor : .clear))
        .contentShape(Rectangle())
        .onTapGesture(perform: onEdit)
    }
}

/// One run: its questions, its graph coloured by its steps, and the steps newest first.
private struct RunDetailView: View {
    @Environment(AppStore.self) private var store
    var onStart: (String) -> Void
    @State private var stopArmed = false

    var body: some View {
        let wf = store.wf
        let r = wf.run
        let look = WorkflowLogic.statusLook(r["status"].string)
        let blocks = r["graph"]["blocks"].array
        func title(_ id: String) -> String { blocks.first { $0["id"].string == id }.map { $0["title"].string.isEmpty ? id : $0["title"].string } ?? id }
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Button { wf.back() } label: { Image(systemName: "chevron.left") }.buttonStyle(.borderless).help("All runs (Esc)")
                VStack(alignment: .leading, spacing: 2) {
                    Text(r["task"].string).font(.title3.weight(.semibold)).lineLimit(1)
                    Text([r["name"].string + (r.exists ? " rev \(r["rev"].int)" : ""), r["project"].string,
                          r["gen"].int > 0 ? "pass \(r["gen"].int + 1)" : "", r["error"].string].filter { !$0.isEmpty }.joined(separator: "  ·  "))
                        .font(.callout).foregroundStyle(.secondary).lineLimit(2)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if r.exists { Tag(text: look.text, color: look.color) }
                if !r["host_thread"].string.isEmpty {
                    Button("Run Chat", systemImage: "bubble.left") { store.showControlRoom = false; store.openChat(r["host_thread"].string) }
                }
                if ["running", "needs_you"].contains(r["status"].string) {
                    Button(stopArmed ? "Stop every block?" : "Stop Run", systemImage: "stop.fill") {
                        if stopArmed { stopArmed = false; Task { await wf.cancelRun() } } else { stopArmed = true }
                    }
                    .tint(stopArmed ? .sbRed : nil)
                    .task(id: stopArmed) { if stopArmed { try? await Task.sleep(for: .seconds(4)); stopArmed = false } }
                }
            }
            ForEach(WorkflowLogic.newestFirst(wf.questions.filter { $0["run_id"].string == r["id"].string }), id: \.["id"].string) { q in
                RunQuestionCard(q: q, compact: true)
            }
            WorkflowGraphView(graph: WFGraph(r["graph"]), steps: r["steps"].array, loops: r["loops"],
                              onOpenStep: { s in
                                  if !s["thread_id"].string.isEmpty { store.showControlRoom = false; store.openChat(s["thread_id"].string) }
                              })
                .frame(height: 330)
                .background(.background.secondary.opacity(0.6), in: RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.quaternary))
            Text("Steps").font(.headline).padding(.top, 4)
            ForEach(r["steps"].array.reversed(), id: \.["id"].string) { s in
                let stale = !s["stale_by"].string.isEmpty
                let l = WorkflowLogic.statusLook(stale ? "cancelled" : s["status"].string == "waiting" ? "running" : s["status"].string)
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Text(title(s["block_id"].string)).fontWeight(.semibold)
                        Text("pass \(s["pass"].int)" + (s["generation"].int > 0 ? " · loop \(s["generation"].int)" : "")).font(.caption).foregroundStyle(.secondary)
                        if !s["outcome"].string.isEmpty && s["block_id"].string != "start" {
                            Image(systemName: "arrow.right").font(.caption2).foregroundStyle(.secondary)
                            Text(s["outcome"].string).font(.caption.monospaced())
                        }
                        Spacer()
                        Tag(text: stale ? "Outdated" : s["status"].string == "waiting" ? "Waiting" : l.text, color: l.color)
                        if !s["thread_id"].string.isEmpty {
                            Button("Open Chat") { store.showControlRoom = false; store.openChat(s["thread_id"].string) }.buttonStyle(.link)
                        }
                    }
                    if !s["headline"].string.isEmpty { Text(s["headline"].string).textSelection(.enabled) }
                    ForEach(s["issues"].strings, id: \.self) { i in
                        Label(i, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.sbYellow)
                    }
                    if !s["note"].string.isEmpty { Text("Your note: " + s["note"].string).font(.callout).foregroundStyle(.secondary) }
                }
                .padding(.horizontal, 16).padding(.vertical, 11)
                .background(.background.secondary, in: RoundedRectangle(cornerRadius: 12))
                .opacity(stale ? 0.6 : 1)
            }
        }
    }
}

/// Run a workflow: which, and the task.
struct StartRunSheet: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let preselected: String
    @State private var pick = ""
    @State private var task = ""

    var body: some View {
        let runnable = store.wf.runnable()
        VStack(alignment: .leading, spacing: 12) {
            Text("Run a workflow").font(.title3.weight(.semibold))
            Picker("Workflow", selection: $pick) {
                ForEach(runnable, id: \.["id"].string) { w in
                    Text(w["name"].string + "  ·  " + (store.project(w["project_id"].string)?.name ?? "")).tag(w["id"].string)
                }
            }
            .labelsHidden()
            TextEditor(text: $task).font(.body).frame(height: 110)
                .overlay(alignment: .topLeading) {
                    if task.isEmpty { Text("The task: what to build, fix or check").foregroundStyle(.tertiary).padding(.leading, 5).allowsHitTesting(false) }
                }
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.quaternary))
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Start", systemImage: "play.fill") {
                    let id = pick, t = task.trimmingCharacters(in: .whitespacesAndNewlines)
                    dismiss()
                    Task { await store.wf.startRun(id, task: t) }
                }
                .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                .disabled(pick.isEmpty || task.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20).frame(width: 520)
        .onAppear { pick = runnable.contains { $0["id"].string == preselected } ? preselected : runnable.first?["id"].string ?? "" }
    }
}
