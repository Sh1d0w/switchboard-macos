import SwiftUI

/// A workflow's editor (WF-001): the palette, the canvas (blocks drag) and the selected block's
/// inspector. Saved at the rev it was read at; a save from anywhere else (an approved proposal,
/// another device) reloads it, or with unsaved changes says so. Its keys work while it has the
/// focus: Delete, ⌘Z / ⇧⌘Z, ⌘S, Esc.
struct WorkflowEditorView: View {
    @Environment(AppStore.self) private var store
    let workflowID: String
    var onClose: () -> Void
    var onRun: (String) -> Void

    struct Snapshot: Equatable { var g: WFGraph; var name: String; var description: String }

    @State private var wf: JSON = .null
    @State private var g = WFGraph()
    @State private var name = ""
    @State private var description = ""
    @State private var dirty = false
    @State private var problems: [JSON] = []
    @State private var selected = ""
    @State private var undoStack: [Snapshot] = []
    @State private var redoStack: [Snapshot] = []
    @State private var newerRev = 0
    @State private var saving = false
    @State private var leaveArmed = false
    @State private var validateTick = 0
    @State private var slotName = ""
    @FocusState private var focused: Bool

    private var block: [String: JSON]? { g.block(selected) }
    /// Models that run agents (tool-capable).
    private var usableModels: [LLMModel] { store.models.filter { $0.caps.tools != false } }
    private var projectName: String { store.project(wf["project_id"].string)?.name ?? "" }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if leaveArmed { banner(.sbYellow, "Leave without saving? Your changes go.") {
                Button("Keep Editing") { leaveArmed = false }
                Button("Leave", role: .destructive) { leaveArmed = false; onClose() }.tint(.sbRed)
            } }
            if newerRev > 0 { banner(.accentColor, "This workflow was saved elsewhere (rev \(newerRev)) while you edited. Load it to go on: your unsaved changes go.") {
                Button("Load rev \(newerRev)") { Task { await load() } }.buttonStyle(.borderedProminent)
            } }
            HStack(spacing: 0) {
                palette
                Divider()
                WorkflowGraphView(graph: g, editable: true, selected: selected,
                                  problemBlocks: Set(problems.map { $0["block"].string }.filter { !$0.isEmpty }),
                                  onPick: { selected = $0; focused = true },
                                  onMove: { id, x, y in
                                      guard let b = g.block(id), b["x"]?.double != x || b["y"]?.double != y else { return }
                                      mutate { $0.set(id, "x", .number(x)); $0.set(id, "y", .number(y)) }
                                  })
                    .padding(20)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                Divider()
                inspector.frame(width: 340)
            }
        }
        .focusable().focused($focused).focusEffectDisabled()
        .onKeyPress(.escape) { if !selected.isEmpty { selected = "" } else { close() }; return .handled }
        .onKeyPress(.delete) { removeSelected(); return .handled }
        .onKeyPress(.deleteForward) { removeSelected(); return .handled }
        .onKeyPress(characters: ["s", "z", "S", "Z"], phases: .down) { k in
            guard k.modifiers.contains(.command) else { return .ignored }
            if k.characters.lowercased() == "s" { Task { await save() } }
            else if k.modifiers.contains(.shift) { redo() } else { undo() }
            return .handled
        }
        .task { await load(); focused = true }
        .task(id: validateTick) {
            guard validateTick > 0 else { return }
            try? await Task.sleep(for: .milliseconds(350))
            if !Task.isCancelled { await validate() }
        }
        // a save from elsewhere: reload, or with changes say so (nothing is overwritten)
        .onChange(of: store.wf.savedElsewhere?.rev) { _, _ in
            guard let s = store.wf.savedElsewhere, s.id == wf["id"].string else { return }
            if s.deleted { onClose(); return }
            guard s.rev > wf["rev"].int else { return }
            if dirty { newerRev = s.rev } else { Task { await load() } }
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 10) {
            Button { close() } label: { Image(systemName: "chevron.left") }.buttonStyle(.borderless).help("Workflows (Esc)")
            Image(systemName: "point.3.connected.trianglepath.dotted").foregroundStyle(Color.accentColor)
            CommitField(placeholder: "Name", text: name) { t in
                let v = t.trimmingCharacters(in: .whitespaces)
                if !v.isEmpty && v != name { setMeta { $0.name = v } }
            }
            .font(.title3.weight(.semibold)).frame(width: 220)
            Text([projectName, wf.exists ? "rev \(wf["rev"].int)" : "", dirty ? "unsaved changes" : ""].filter { !$0.isEmpty }.joined(separator: "  ·  "))
                .font(.callout).foregroundStyle(.secondary)
            Spacer()
            Label(problems.isEmpty ? "Ready to run" : problems.count == 1 ? "1 problem" : "\(problems.count) problems",
                  systemImage: problems.isEmpty ? "checkmark.circle" : "exclamationmark.triangle")
                .font(.callout).foregroundStyle(problems.isEmpty ? Color.sbGreen : .sbYellow)
            Button { undo() } label: { Image(systemName: "arrow.uturn.backward") }.buttonStyle(.borderless)
                .disabled(undoStack.isEmpty).help("Undo (⌘Z)")
            Button { redo() } label: { Image(systemName: "arrow.uturn.forward") }.buttonStyle(.borderless)
                .disabled(redoStack.isEmpty).help("Redo (⇧⌘Z)")
            Button("Run", systemImage: "play.fill") { onRun(wf["id"].string) }
                .disabled(!wf.exists || dirty || !problems.isEmpty)
            Button {
                Task { await save() }
            } label: {
                HStack(spacing: 5) {
                    if saving { ProgressView().controlSize(.small) } else { Image(systemName: "checkmark") }
                    Text(wf.exists ? "Save rev \(wf["rev"].int + 1)" : "Save")
                }
            }
            .buttonStyle(.borderedProminent).disabled(!dirty || newerRev > 0 || saving).help("Save (⌘S)")
        }
        .padding(.horizontal, 16).frame(height: 56)
    }

    private func banner<B: View>(_ tint: Color, _ text: String, @ViewBuilder buttons: () -> B) -> some View {
        HStack(spacing: 10) {
            Text(text).frame(maxWidth: .infinity, alignment: .leading)
            buttons()
        }
        .padding(.horizontal, 18).padding(.vertical, 8)
        .background(tint.opacity(0.08))
    }

    // MARK: Palette

    private var palette: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 4) {
                Text("BLOCKS").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                paletteRow("Agent block", "cpu") { add("agent", nil) }
                paletteRow("Approval gate", "checkmark.shield") { add("gate", nil) }
                paletteRow("Join", "arrow.triangle.merge") { add("join", nil) }
                paletteRow("End", "flag") { add("end", nil) }
                Text("PRESETS").font(.caption.weight(.semibold)).foregroundStyle(.secondary).padding(.top, 12)
                ForEach(WFPreset.all) { p in paletteRow(p.title, p.symbol) { add("agent", p) } }
                Text("Presets only fill a block in: any block takes any model, instructions, outcomes and outputs. A new block follows the selected one.")
                    .font(.caption).foregroundStyle(.secondary).padding(.top, 10)
            }
            .padding(12)
        }
        .frame(width: 180)
        .background(.background.secondary.opacity(0.5))
    }

    private func paletteRow(_ t: String, _ symbol: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: symbol).foregroundStyle(Color.accentColor).frame(width: 18)
                Text(t).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "plus").font(.caption).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 8).frame(height: 30).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: Inspector

    private var inspector: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                if let b = block { blockInspector(b) } else { workflowInspector }
            }
            .padding(.horizontal, 18).padding(.vertical, 16)
        }
        .background(Color(nsColor: .controlBackgroundColor))
    }

    private func label(_ s: String) -> some View {
        Text(s).font(.caption.weight(.semibold)).foregroundStyle(.secondary).padding(.top, 4)
    }

    private var workflowInspector: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Workflow").font(.title3.weight(.semibold))
            if wf.exists {
                Text("Start it with $\(wf["slug"].string) in a chat of \(projectName)").font(.callout).foregroundStyle(.secondary)
            }
            label("Description")
            CommitField(placeholder: "What it's for", text: description) { t in if t != description { setMeta { $0.description = t } } }
            label(problems.isEmpty ? "Checks" : "What keeps it from running")
            if problems.isEmpty {
                Text("No problems: one start, every outcome routed, loops capped.").font(.callout).foregroundStyle(.sbGreen)
            }
            ForEach(Array(problems.enumerated()), id: \.offset) { _, p in
                WorkflowProblemRow(problem: p, graph: g.json)
                    .contentShape(Rectangle())
                    .onTapGesture { if !p["block"].string.isEmpty { selected = p["block"].string } }
            }
            Text("Select a block to change it. Drag blocks to arrange them. Delete removes the selected block; ⌘Z undoes, ⌘S saves.")
                .font(.caption).foregroundStyle(.secondary).padding(.top, 10)
        }
    }

    @ViewBuilder private func blockInspector(_ b: [String: JSON]) -> some View {
        let bid = b["id"]?.string ?? ""
        let kind = b["kind"]?.string ?? ""
        HStack {
            Image(systemName: WorkflowLogic.symbol(b)).foregroundStyle(Color.accentColor)
            Text((["start": "Start", "agent": "Agent block", "gate": "Approval gate", "join": "Join", "end": "End"][kind] ?? kind) + "  ·  " + bid)
                .font(.callout).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
            if kind != "start" {
                Button { removeSelected() } label: { Image(systemName: "trash") }.buttonStyle(.borderless).help("Remove block (Delete)")
            }
        }
        label("Title")
        CommitField(placeholder: "Title", text: b["title"]?.string ?? "") { t in if t != (b["title"]?.string ?? "") { setField(bid, "title", .string(t)) } }
            .id("title-" + bid)
        if kind == "agent" {
            label("Model")
            let cur = b["model"]?.string ?? ""
            Picker("", selection: Binding(get: { cur }, set: { setField(bid, "model", .string($0)) })) {
                Text("Choose a model").tag("")
                ForEach(usableModels) { Text(store.modelLabel($0.id)).tag($0.id) }
                if !cur.isEmpty && !usableModels.contains(where: { $0.id == cur }) { Text("\(cur) (not available)").tag(cur) }
            }
            .labelsHidden()
            label("Role (a label)")
            CommitField(placeholder: "planner, tester, …", text: b["role"]?.string ?? "") { t in if t != (b["role"]?.string ?? "") { setField(bid, "role", .string(t)) } }
                .id("role-" + bid)
            label("Instructions")
            InstructionsEditor(text: b["instructions"]?.string ?? "") { t in setField(bid, "instructions", .string(t)) }
                .id("instr-" + bid)
            label("Workspace")
            Picker("", selection: Binding(get: { b["workspace"]?.string ?? "read-only" }, set: { setField(bid, "workspace", .string($0)) })) {
                Text("Writes").tag("write"); Text("Reads").tag("read-only"); Text("None").tag("none")
            }
            .pickerStyle(.segmented).labelsHidden()
            label("Done when")
            chips(b["dod"]?.strings ?? [], [("headline", "a headline"), ("outputs", "its outputs"), ("tests_passed", "tests after the last edit"), ("committed", "committed")]) {
                setField(bid, "dod", .array($0.map(JSON.string)))
            }
            label("Outputs (what later blocks can use)")
            ForEach(Array((b["outputs"]?["slots"].array ?? []).enumerated()), id: \.offset) { i, slot in
                HStack {
                    Text("{{from.\(bid).\(slot["id"].string)}}").font(.caption.monospaced()).foregroundStyle(Color.accentColor).lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
                    Button { mutate { g in
                        guard let k = g.index(bid) else { return }
                        var o = g.blocks[k]["outputs"]?.object ?? [:]
                        var sl = o["slots"]?.array ?? []
                        if i < sl.count { sl.remove(at: i) }
                        o["slots"] = .array(sl); g.blocks[k]["outputs"] = .object(o)
                    } } label: { Image(systemName: "xmark") }.buttonStyle(.borderless).help("Remove output")
                }
            }
            HStack {
                TextField("new output, e.g. plan", text: $slotName).textFieldStyle(.roundedBorder)
                Button("Add") {
                    let id = slotName.trimmingCharacters(in: .whitespaces)
                    mutate { g in
                        guard let k = g.index(bid) else { return }
                        var o = g.blocks[k]["outputs"]?.object ?? ["headline": true]
                        var sl = o["slots"]?.array ?? []
                        if !sl.contains(where: { $0["id"].string == id }) { sl.append(["id": .string(id), "label": .string(id), "kind": "text", "required": true]) }
                        o["slots"] = .array(sl); g.blocks[k]["outputs"] = .object(o)
                    }
                    slotName = ""
                }
                .disabled(slotName.trimmingCharacters(in: .whitespaces).range(of: #"^[a-z][a-z0-9_]*$"#, options: .regularExpression) == nil)
            }
        }
        if kind == "gate" {
            label("What you're asked")
            CommitField(placeholder: "Approve, or ask for changes.", text: b["prompt"]?.string ?? "") { t in if t != (b["prompt"]?.string ?? "") { setField(bid, "prompt", .string(t)) } }
                .id("prompt-" + bid)
        }
        if kind == "join" {
            label("Goes on when")
            Picker("", selection: Binding(get: { b["join"]?.string ?? "all" }, set: { setField(bid, "join", .string($0)) })) {
                Text("Every branch is in").tag("all"); Text("The first is in").tag("any")
            }
            .pickerStyle(.segmented).labelsHidden()
        }
        if kind == "end" {
            label("At the end")
            chips(b["actions"]?.strings ?? [], [("pr", "a draft pull request"), ("report", "a report")]) { setField(bid, "actions", .array($0.map(JSON.string))) }
        }
        if kind != "end" {
            label(kind == "agent" || kind == "gate" ? "Outcomes and where they go" : "Goes to").padding(.top, 6)
            ForEach(Array(WFGraph.outcomes(b).enumerated()), id: \.element.id) { i, o in outcomeBox(b, i, o) }
            if kind == "agent" || kind == "gate" {
                Button("Add an outcome", systemImage: "plus") {
                    mutate { g in
                        guard let k = g.index(bid) else { return }
                        var outs = g.blocks[k]["outcomes"]?.array ?? []
                        let id = WFGraph.uid("outcome", outs.map { $0["id"].string })
                        outs.append(["id": .string(id), "label": .string(id)])
                        g.blocks[k]["outcomes"] = .array(outs)
                    }
                }
            }
        }
        ForEach(Array(problems.filter { $0["block"].string == bid }.enumerated()), id: \.offset) { _, p in
            WorkflowProblemRow(problem: ["message": p["message"]], graph: .null)
        }
    }

    private func chips(_ on: [String], _ all: [(String, String)], set: @escaping ([String]) -> Void) -> some View {
        FlowChips(spacing: 6) {
            ForEach(all, id: \.0) { k, t in
                let isOn = on.contains(k)
                Button {
                    set(isOn ? on.filter { $0 != k } : on + [k])
                } label: {
                    HStack(spacing: 3) {
                        if isOn { Image(systemName: "checkmark") }
                        Text(t)
                    }
                    .font(.caption.weight(.medium)).padding(.horizontal, 8).padding(.vertical, 4)
                    .background(isOn ? Color.accentColor.opacity(0.2) : Color.secondary.opacity(0.1), in: Capsule())
                    .foregroundStyle(isOn ? Color.accentColor : .secondary)
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func outcomeBox(_ b: [String: JSON], _ i: Int, _ o: (id: String, label: String)) -> some View {
        let bid = b["id"]?.string ?? ""
        let own = ["agent", "gate"].contains(b["kind"]?.string ?? "")
        let routes = g.edges.filter { $0["from"]?.string == bid && $0["outcome"]?.string == o.id }
        let targets = g.blocks.filter { $0["id"]?.string != bid && $0["kind"]?.string != "start" }
        return VStack(alignment: .leading, spacing: 6) {
            if own {
                HStack(spacing: 6) {
                    CommitField(placeholder: o.id, text: o.label) { t in
                        guard t != o.label else { return }
                        mutate { g in
                            guard let k = g.index(bid) else { return }
                            var outs = g.blocks[k]["outcomes"]?.array ?? []
                            if i < outs.count { var x = outs[i].object; x["label"] = .string(t); outs[i] = .object(x) }
                            g.blocks[k]["outcomes"] = .array(outs)
                        }
                    }
                    .id("out-\(bid)-\(o.id)")
                    Text(o.id).font(.caption.monospaced()).foregroundStyle(.secondary)
                    if (b["outcomes"]?.array.count ?? 0) > 1 {
                        Button { mutate { g in
                            guard let k = g.index(bid) else { return }
                            g.blocks[k]["outcomes"] = .array((g.blocks[k]["outcomes"]?.array ?? []).filter { $0["id"].string != o.id })
                            g.edges.removeAll { $0["from"]?.string == bid && $0["outcome"]?.string == o.id }
                        } } label: { Image(systemName: "xmark") }.buttonStyle(.borderless).help("Remove outcome")
                    }
                }
            }
            ForEach(routes.indices, id: \.self) { ri in
                let e = routes[ri]
                let eid = e["id"]?.string ?? ""
                let back = e["back"]?.bool == true
                HStack(spacing: 6) {
                    Image(systemName: back ? "arrow.counterclockwise" : "arrow.right").font(.caption).foregroundStyle(back ? Color.sbYellow : .secondary)
                    Picker("", selection: Binding(get: { e["to"]?.string ?? "" }, set: { to in
                        mutate { g in if let k = g.edges.firstIndex(where: { $0["id"]?.string == eid }) { g.edges[k]["to"] = .string(to) } }
                    })) {
                        ForEach(targets.indices, id: \.self) { ti in
                            let t = targets[ti]
                            Text(t["title"]?.string.isEmpty == false ? t["title"]!.string : t["id"]?.string ?? "").tag(t["id"]?.string ?? "")
                        }
                    }
                    .labelsHidden()
                    Button { mutate { $0.cycleLoop(eid) } } label: {
                        Text(back ? "loop ≤\(e["max"]?.int ?? 3)" : "loop").font(.caption.weight(.medium))
                            .padding(.horizontal, 7).padding(.vertical, 3)
                            .background(back ? Color.sbYellow.opacity(0.2) : Color.secondary.opacity(0.1), in: Capsule())
                            .foregroundStyle(back ? Color.sbYellow : .secondary)
                    }
                    .buttonStyle(.plain)
                    .help("A loop back: a new pass of the blocks it goes back over. Click again to raise its cap (1–10).")
                    Button { mutate { $0.edges.removeAll { $0["id"]?.string == eid } } } label: { Image(systemName: "xmark") }
                        .buttonStyle(.borderless).help("Remove route")
                }
            }
            Button(routes.isEmpty ? "Route it" : "Also to…", systemImage: "plus") {
                let bx = b["x"]?.double ?? 0
                let to = targets.first { t in !routes.contains { $0["to"]?.string == t["id"]?.string } && (t["x"]?.double ?? 0) > bx } ?? targets.first
                if let to { mutate { $0.route(from: bid, outcome: o.id, to: to["id"]?.string ?? "") } }
            }
            .buttonStyle(.borderless).font(.callout).disabled(targets.isEmpty)
        }
        .padding(10)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(routes.isEmpty ? Color.sbYellow : Color.secondary.opacity(0.25)))
    }

    // MARK: Editing

    private var snapshot: Snapshot { Snapshot(g: g, name: name, description: description) }

    private func push() {
        undoStack = Array((undoStack + [snapshot]).suffix(100))
        redoStack = []
    }

    private func mutate(_ f: (inout WFGraph) -> Void) {
        push()
        var c = g
        f(&c)
        g = c
        dirty = true
        validateTick += 1
    }

    private func setMeta(_ f: (inout Snapshot) -> Void) {
        push()
        var s = snapshot
        f(&s)
        name = s.name; description = s.description
        dirty = true
    }

    private func setField(_ id: String, _ field: String, _ v: JSON) { mutate { $0.set(id, field, v) } }

    private func restore(_ s: Snapshot) { g = s.g; name = s.name; description = s.description; dirty = true; validateTick += 1 }

    private func undo() {
        guard let s = undoStack.last else { return }
        redoStack.append(snapshot); undoStack.removeLast(); restore(s)
    }

    private func redo() {
        guard let s = redoStack.last else { return }
        undoStack.append(snapshot); redoStack.removeLast(); restore(s)
    }

    private func add(_ kind: String, _ preset: WFPreset?) {
        var nid = ""
        mutate { nid = $0.add(kind, preset: preset, after: selected, model: usableModels.first?.id ?? "") }
        selected = nid
        focused = true
    }

    private func removeSelected() {
        guard let b = block, b["kind"]?.string != "start" else { return }
        let id = selected
        mutate { $0.remove(id) }
        selected = ""
    }

    private func close() {
        if !dirty || leaveArmed { leaveArmed = false; onClose() } else { leaveArmed = true }
    }

    // MARK: Server

    private func load() async {
        guard let c = store.client, let d = try? await c.get("/workflows/\(workflowID)"), d["id"].string == workflowID else { return }
        wf = d; g = WFGraph(d["graph"]); name = d["name"].string; description = d["description"].string
        problems = d["problems"].array; dirty = false; newerRev = 0; undoStack = []; redoStack = []
        if g.block(selected) == nil { selected = "" }
    }

    private func validate() async {
        guard let c = store.client, let d = try? await c.call("POST", "/workflows/validate", body: ["graph": g.json]) else { return }
        problems = d["problems"].array
    }

    private func save() async {
        guard wf.exists, !saving, dirty, newerRev == 0, let c = store.client else { return }
        saving = true
        defer { saving = false }
        do {
            let d = try await c.call("PUT", "/workflows/\(wf["id"].string)",
                                     body: ["name": .string(name), "description": .string(description), "graph": g.json, "rev": .number(Double(wf["rev"].int))])
            wf = d; problems = d["problems"].array; dirty = false; newerRev = 0
            store.toast(d["problems"].array.isEmpty ? "Saved rev \(d["rev"].int)" : "Saved rev \(d["rev"].int) as a draft: it can't run yet")
        } catch AppError.http(409, _, _) {
            newerRev = max(newerRev, wf["rev"].int + 1)
        } catch {
            store.toast("Not saved: \(error.localizedDescription)", error: true)
        }
    }
}

/// A text field that hands its text over when Return is pressed or it loses the focus.
struct CommitField: View {
    let placeholder: String
    let text: String
    var onCommit: (String) -> Void
    @State private var draft = ""
    @FocusState private var on: Bool

    var body: some View {
        TextField(placeholder, text: $draft)
            .textFieldStyle(.roundedBorder)
            .focused($on)
            .onSubmit { onCommit(draft) }
            .onChange(of: on) { _, f in if !f { onCommit(draft) } }
            .onAppear { draft = text }
            .onChange(of: text) { _, t in if !on { draft = t } }
    }
}

/// A block's instructions: handed over 0.6 s after typing stops.
private struct InstructionsEditor: View {
    let text: String
    var onCommit: (String) -> Void
    @State private var draft = ""
    @State private var tick = 0

    var body: some View {
        TextEditor(text: $draft)
            .font(.callout.monospaced())
            .frame(height: 130)
            .overlay(alignment: .topLeading) {
                if draft.isEmpty {
                    Text("What this block does. {{from.<block>.<slot>}} brings in an earlier block's output.")
                        .font(.callout).foregroundStyle(.tertiary).padding(.leading, 5).allowsHitTesting(false)
                }
            }
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.quaternary))
            .onAppear { draft = text }
            .onChange(of: draft) { _, _ in tick += 1 }
            .task(id: tick) {
                guard tick > 1 else { return }
                try? await Task.sleep(for: .milliseconds(600))
                if !Task.isCancelled && draft != text { onCommit(draft) }
            }
    }
}

/// One thing that keeps a workflow from running; its block named by title when the graph has one.
struct WorkflowProblemRow: View {
    let problem: JSON
    let graph: JSON
    var body: some View {
        Label {
            Text(WorkflowLogic.problemText(problem, graph)).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: "exclamationmark.triangle").foregroundStyle(.sbYellow)
        }
    }
}
