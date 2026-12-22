import SwiftUI
import UniformTypeIdentifiers

struct SkillInfo: Identifiable, Hashable {
    var name: String
    var description: String
    var arguments: String
    var source: String
    var overrides: Bool
    var shadowed: Bool
    var files: Int
    var origin: String
    var version: String
    var id: String { source + ":" + name }
    init(_ j: JSON) {
        name = j["name"].string; description = j["description"].string; arguments = j["arguments"].string
        source = j["source"].string; overrides = j["overrides"].bool; shadowed = j["shadowed"].bool
        files = j["files"].array.count; origin = j["origin"].string; version = j["version"].string
    }
}

/// Composer state that outlives a chat view (mentions, picker dismissals).
@MainActor @Observable final class ComposerModel {
    static let shared = ComposerModel()
    var skills: [SkillInfo] = []
    var skillsProject = ""
    var mentions: [String: [(token: String, model: String)]] = [:]  // per chat
    var clearArmed = false
    var dismissedFor = ""  // the text the / list was closed for
    var dismissedAt: Int? = nil  // position of a dismissed @ / #
    var typedTrigger = false  // an @ or # typed in this editing session

    func loadSkills(_ store: AppStore) async {
        guard let pid = store.currentProjectID, let c = store.client else { return }
        if let j = try? await c.get("/projects/\(pid)/skills") {
            let arr = j["skills"].exists ? j["skills"].array : j.array
            skills = arr.map(SkillInfo.init).filter { !$0.shadowed }
            skillsProject = pid
        }
    }
}

struct ComposerAction: Identifiable {
    var name: String
    var symbol: String
    var description: String
    var id: String { name }
    static let all = [
        ComposerAction(name: "compact", symbol: "rectangle.compress.vertical", description: "Summarise the conversation so far to free the agent's context"),
        ComposerAction(name: "clear", symbol: "eraser", description: "Start the agent afresh: only its instructions and memory. The transcript stays"),
    ]
}

struct ComposerView: View {
    @Environment(AppStore.self) private var store
    @Bindable var chat: ChatSession
    @State private var model = ComposerModel.shared
    @State private var pickerHeight: CGFloat = 0
    @State private var highlight = 0
    @FocusState private var focused: Bool
    @State private var selection: TextSelection? = nil
    @State private var showFileImporter = false
    @State private var colorAt: (at: Int, typed: String)? = nil  // the @color… the picker replaces

    // MARK: Picker state

    enum Picker { case none, slash, mention(query: String, at: Int), artifact(query: String, at: Int), workflow(query: String) }

    /// The project's workflows that can run (no problems): what `$` lists.
    private var runnableWorkflows: [JSON] {
        guard store.wf.supported, let pid = chat.thread?.projectID else { return [] }
        return store.wf.workflows.filter { $0["project_id"].string == pid && $0["problems"].array.isEmpty }
    }

    /// `$` at the message's start: the project's workflows (WF-003).
    private var dollarWord: String? {
        let t = chat.draft
        guard store.wf.supported, model.dismissedFor != t, !chat.sendQueued, let q = WorkflowLogic.dollarQuery(t) else { return nil }
        return q
    }

    private var slashWord: String? {
        let t = chat.draft
        guard t.hasPrefix("/"), t.range(of: #"^/[a-z0-9-]*$"#, options: .regularExpression) != nil else { return nil }
        if model.dismissedFor == t || chat.sendQueued { return nil }
        return String(t.dropFirst())
    }

    private var picker: Picker {
        if slashWord != nil { return .slash }
        if let q = dollarWord { return .workflow(query: q) }
        guard model.typedTrigger else { return .none }
        let t = chat.draft
        // the trigger nearest the end (the cursor is at the end while typing)
        guard let i = t.lastIndex(where: { $0 == "@" || $0 == "#" }) else { return .none }
        let pos = t.distance(from: t.startIndex, to: i)
        if model.dismissedAt == pos { return .none }
        let before = i == t.startIndex ? " " : t[t.index(before: i)]
        guard before.isWhitespace || "([{\"'“‘«".contains(before) else { return .none }
        let q = String(t[t.index(after: i)...])
        if q.count > 40 || q.contains("\n") || q.hasPrefix(" ") { return .none }
        // not inside a code span or fence
        if t[..<i].components(separatedBy: "```").count % 2 == 0 { return .none }
        if let line = t[..<i].split(separator: "\n", omittingEmptySubsequences: false).last, line.filter({ $0 == "`" }).count % 2 == 1 { return .none }
        if t[i] == "@" { return .mention(query: q, at: pos) }
        if q.range(of: #"^[0-9 ]+$"#, options: .regularExpression) != nil { return .none }
        return .artifact(query: q, at: pos)
    }

    /// The list shown and its query, as a value to follow.
    private var pickerKey: String {
        switch picker {
        case .none: return ""
        case .slash: return "/" + (slashWord ?? "")
        case .mention(let q, let at): return "@\(at) " + q
        case .artifact(let q, let at): return "#\(at) " + q
        case .workflow(let q): return "$" + q
        }
    }

    var body: some View {
        VStack(spacing: 6) {
            pickerView
            pill
            if !chat.files.isEmpty { AttachmentStrip(chat: chat) }
            if chat.showGrants { grants }
            // the text, then a row of tools under it: attach, the chat's model and effort … send
            VStack(alignment: .leading, spacing: 2) {
                TextField(placeholder, text: $chat.draft, selection: $selection, axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(.body)
                    .lineLimit(1...12)
                    .focused($focused)
                    .disabled(chat.sendQueued)
                    .padding(.vertical, ComposerBox.textInset).padding(.horizontal, 4)
                    .frame(minHeight: ComposerBox.row)
                    .onKeyPress(phases: .down) { press in handleKey(press) }
                    .onChange(of: chat.draft) { old, new in textChanged(old, new) }
                    // the highlight goes back to its default when the list or its query changes (not
                    // only the text: the list follows the trigger state, which can change after it)
                    .onChange(of: pickerKey) { _, _ in highlight = defaultHighlight(pickerItems) }
                    .accessibilityLabel("Message")
                    .popover(isPresented: Binding(get: { colorAt != nil }, set: { if !$0 { colorAt = nil; caretToEnd() } }), arrowEdge: .top) {
                        ColorPickerPopover(onInsert: insertColor, onCancel: { colorAt = nil; caretToEnd() })
                    }
                HStack(spacing: 6) {
                    Button { showFileImporter = true } label: {
                        Image(systemName: "paperclip").font(.system(size: 15, weight: .medium))
                            .frame(width: ComposerBox.row, height: ComposerBox.row).contentShape(Rectangle())
                    }
                        .buttonStyle(.plain).foregroundStyle(.secondary)
                        .help("Attach files")
                        .accessibilityLabel("Attach files")
                    ComposerModelChip(chat: chat)
                    Spacer(minLength: 0)
                    sendButton
                }
            }
            .composerBox(focused: focused)
            hint
        }
        .padding(.horizontal, 16).padding(.bottom, 14).padding(.top, 6)
        .frame(maxWidth: TranscriptView.column + 32)
        .frame(maxWidth: .infinity)
        .fileImporter(isPresented: $showFileImporter, allowedContentTypes: [.item], allowsMultipleSelection: true) { r in
            if case .success(let urls) = r {
                for u in urls { _ = u.startAccessingSecurityScopedResource() }
                chat.attach(urls: urls)
            }
        }
        .task(id: store.currentProjectID) { await model.loadSkills(store) }
        .onReceive(NotificationCenter.default.publisher(for: .skillsChanged)) { _ in Task { await model.loadSkills(store) } }
        .onAppear {
            model.typedTrigger = false
            // (a draft kept, or one Operator wrote: the caret after it, not all of it selected)
            focused = true
            if !chat.draft.isEmpty {
                let text = chat.draft
                Task { @MainActor in
                    // (after the field has taken the keyboard, which selects all of it)
                    for _ in 0..<3 {
                        try? await Task.sleep(for: .milliseconds(60))
                        guard chat.draft == text else { return }
                        selection = TextSelection(insertionPoint: text.endIndex)
                    }
                }
            }
        }
    }

    private var placeholder: String {
        if chat.working { return "Queued until the agent's current step ends" }
        if chat.thread?.consult == "ended" { return "This consult ended: the chat is read-only" }
        return chat.isMain || chat.thread?.parentID.isEmpty == true ? "What should we work on?" : "Message this agent"
    }

    // MARK: Send

    private var sendButton: some View {
        Group {
            if chat.working && chat.draft.isEmpty && chat.files.isEmpty {
                Button { chat.stop(tree: true) } label: {
                    Image(systemName: "stop.circle.fill").font(.system(size: 26)).foregroundStyle(.sbRed)
                        .frame(width: ComposerBox.row, height: ComposerBox.row)
                }
                .help("Stop this chat and its agents")
                .accessibilityLabel("Stop")
            } else {
                Button { submit(now: false) } label: {
                    Image(systemName: "arrow.up.circle.fill").font(.system(size: 26))
                        .foregroundStyle(canSend ? Color.sbAccent : Color.secondary.opacity(0.45))
                        .frame(width: ComposerBox.row, height: ComposerBox.row)
                }
                .disabled(!canSend)
                .help(chat.working ? "Queue (Return) · Send now (⌘Return)" : "Send (Return)")
                .accessibilityLabel("Send")
            }
        }
        .buttonStyle(.plain)
    }

    private var canSend: Bool {
        !chat.anyFailed && !goneMention && (!chat.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !chat.files.isEmpty)
    }

    private var hint: some View {
        Group {
            if chat.anyFailed {
                Text("Remove the files that couldn't be attached to send").foregroundStyle(.sbRed)
            } else if chat.sendQueued {
                Text("Sending once the files are uploaded…").foregroundStyle(.secondary)
            } else if goneMention {
                Text("A mentioned model is gone: replace it to send").foregroundStyle(.sbRed)
            } else if chat.working {
                Text("Return queue · ⌘Return send now · ⇧Return new line").foregroundStyle(.tertiary)
            }
        }
        .font(.caption)
    }

    private var currentMentions: [(token: String, model: String)] {
        (model.mentions[chat.threadID] ?? []).filter { chat.draft.contains($0.token) }
    }

    private var goneMention: Bool {
        !store.models.isEmpty && currentMentions.contains { m in !store.models.contains { $0.id == m.model } }
    }

    private func submit(now: Bool) {
        let t = chat.draft.trimmingCharacters(in: .whitespacesAndNewlines)
        if startWorkflow(t) { return }
        if t == "/compact" || t == "/clear" { runAction(String(t.dropFirst())); return }
        if goneMention { return }
        let mentions = Dictionary(currentMentions.map { ($0.token, $0.model) }, uniquingKeysWith: { a, _ in a })
            .map { JSON.object(["model_id": .string($0.value), "text": .string($0.key)]) }
        chat.send(now: now && chat.working, mentions: mentions)
        model.mentions[chat.threadID] = []
        model.clearArmed = false
        model.typedTrigger = false
    }

    /// The message names a runnable workflow first: it starts a run with the rest as its task,
    /// and nothing is sent to the chat.
    private func startWorkflow(_ text: String) -> Bool {
        guard store.wf.supported, let m = WorkflowLogic.typed(text),
              let w = runnableWorkflows.first(where: { $0["slug"].string == m.slug }) else { return false }
        if m.task.isEmpty { store.toast("Write the task after $\(m.slug)"); return true }
        let keep = chat.draft
        chat.draft = ""
        Task {
            guard let c = store.client else { return }
            do {
                let r = try await c.call("POST", "/workflows/\(w["id"].string)/runs", body: ["task": .string(m.task)])
                store.toast("\(w["name"].string) started")
                await store.wf.reload()
                store.wf.open(.runs, run: r["id"].string)
            } catch {
                if chat.draft.isEmpty { chat.draft = keep }
                store.toast("The run didn't start: \(error.localizedDescription)", error: true)
            }
        }
        return true
    }

    private func runAction(_ name: String) {
        if name == "clear" && !model.clearArmed { model.clearArmed = true; return }
        model.clearArmed = false
        chat.draft = ""
        Task {
            do {
                let j = try await store.api().call("POST", "/threads/\(chat.threadID)/\(name)")
                if name == "compact" {
                    store.toast(j["after_turn"].bool ? "The context is compacted when the agent's current turn ends" : "Compacting the context…")
                } else if j["after_turn"].bool {
                    store.toast("The context is cleared when the agent's current turn ends")
                }
            } catch { store.toast(error.localizedDescription, error: true) }
        }
    }

    /// Back in the field after the colour picker closed without a colour (Esc, Cancel, a click
    /// outside): the field selects all its words when it takes the keyboard back, so the caret goes
    /// to the end and typing goes on instead of replacing the message.
    private func caretToEnd() {
        focused = true
        let text = chat.draft
        Task { @MainActor in
            await Task.yield()
            guard chat.draft == text else { return }
            selection = TextSelection(insertionPoint: text.endIndex)
        }
    }

    /// Replaces the `@color…` typed with the colour, if it's still there as it was.
    private func insertColor(_ hex: String) {
        defer { colorAt = nil }
        guard let c = colorAt, c.at <= chat.draft.count else { return }
        let start = chat.draft.index(chat.draft.startIndex, offsetBy: c.at)
        guard chat.draft[start...].hasPrefix(c.typed) else { return }
        let end = chat.draft.index(start, offsetBy: c.typed.count)
        let rest = chat.draft[end...]
        let head = String(chat.draft[..<start]) + hex + (rest.first == " " ? "" : " ")
        let next = head + rest
        chat.draft = next
        focused = true
        // the field selects all its words when it takes the keyboard back: the caret goes after the
        // colour (and its space), so typing goes on instead of replacing the message
        let caret = head.count
        Task { @MainActor in
            await Task.yield()
            guard chat.draft == next, let i = next.index(next.startIndex, offsetBy: caret, limitedBy: next.endIndex) else { return }
            selection = TextSelection(insertionPoint: i)
        }
    }

    // MARK: Keys

    /// ⇧↩: a line break where the cursor is (over the selection, if any).
    private func insertNewline() {
        let d = chat.draft
        guard let sel = selection, case .selection(let r) = sel.indices,
              r.lowerBound >= d.startIndex, r.upperBound <= d.endIndex else {
            chat.draft += "\n"; return
        }
        let at = d.utf16.distance(from: d.utf16.startIndex, to: r.lowerBound.samePosition(in: d.utf16) ?? d.utf16.endIndex)
        var next = d
        next.replaceSubrange(r, with: "\n")
        chat.draft = next
        let u = next.utf16
        if let i = u.index(u.startIndex, offsetBy: at + 1, limitedBy: u.endIndex), let p = i.samePosition(in: next) {
            selection = TextSelection(insertionPoint: p)
        }
    }

    private func handleKey(_ press: KeyPress) -> KeyPress.Result {
        let items = pickerItems
        let open = !items.isEmpty
        switch press.key {
        case .return:
            if press.modifiers.contains(.shift) { insertNewline(); return .handled }
            if press.modifiers.contains(.command) { submit(now: true); return .handled }
            if open, let r = enterOnPicker(items) { return r }
            submit(now: false)
            return .handled
        case .tab:
            if open { complete(items[min(highlight, items.count - 1)], tab: true); return .handled }
            return .ignored
        case .upArrow:
            if open { highlight = (highlight - 1 + items.count) % items.count; return .handled }
            return .ignored
        case .downArrow:
            if open { highlight = (highlight + 1) % items.count; return .handled }
            return .ignored
        case .escape:
            if model.clearArmed { model.clearArmed = false; return .handled }
            switch picker {
            case .slash, .workflow: model.dismissedFor = chat.draft; return .handled
            case .mention(_, let at), .artifact(_, let at): model.dismissedAt = at; return .handled
            case .none: return .ignored
            }
        default:
            if press.characters == "v" && press.modifiers.contains(.command) {
                return chat.pasteFromClipboard() ? .handled : .ignored
            }
            if press.characters == "@" || press.characters == "#" { model.typedTrigger = true; model.dismissedAt = nil }
            return .ignored
        }
    }

    private func textChanged(_ old: String, _ new: String) {
        highlight = defaultHighlight(pickerItems)
        if model.clearArmed && new != "/clear" { model.clearArmed = false }
        if model.dismissedFor != new { model.dismissedFor = "" }
        // Backspace touching a token removes all of it
        if new.count < old.count {
            for m in model.mentions[chat.threadID] ?? [] where old.contains(m.token) && !new.contains(m.token) {
                if let r = old.range(of: m.token) {
                    let removed = old.replacingCharacters(in: r, with: "")
                    if new.count >= removed.count, new.hasPrefix(String(removed[..<removed.index(removed.startIndex, offsetBy: min(removed.count, old.distance(from: old.startIndex, to: r.lowerBound)))])) {
                        chat.draft = removed
                    }
                }
            }
        }
    }

    // MARK: Pickers

    enum Item: Identifiable {
        case action(ComposerAction)
        case skill(SkillInfo, byDescription: Bool)
        case model(LLMModel, disabled: String?)
        case artifact(ArtifactSummary)
        case color
        case workflow(JSON)
        var id: String {
            switch self {
            case .workflow(let w): return "w:" + w["id"].string
            case .action(let a): return "a:" + a.name
            case .skill(let s, _): return "s:" + s.id
            case .model(let m, _): return "m:" + m.id
            case .artifact(let a): return "r:" + a.id
            case .color: return "c:"
            }
        }
    }

    private var pickerItems: [Item] {
        switch picker {
        case .none: return []
        case .slash:
            let w = slashWord ?? ""
            let acts = ComposerAction.all.filter { w.isEmpty || $0.name.hasPrefix(w) || $0.name.contains(w) }
            let skills = model.skills.filter { s in !ComposerAction.all.contains { $0.name == s.name } }
            var starts = skills.filter { $0.name.hasPrefix(w) }
            let contains = skills.filter { !$0.name.hasPrefix(w) && $0.name.contains(w) }
            let byDesc = w.count >= 2 ? skills.filter { !$0.name.contains(w) && $0.description.lowercased().contains(w) } : []
            if let exact = starts.firstIndex(where: { $0.name == w }) { starts.insert(starts.remove(at: exact), at: 0) }
            let sk: [Item] = (starts + contains).map { .skill($0, byDescription: false) } + byDesc.map { .skill($0, byDescription: true) }
            // a skill named exactly what's typed comes first
            if let first = starts.first, first.name == w { return sk + acts.map(Item.action) }
            return acts.map(Item.action) + sk
        case .mention(let q, _):
            let words = q.lowercased().split(separator: " ").map(String.init).filter { $0 != "·" }
            let models: [Item] = Array(store.models.filter { m in
                let hay = (m.label + " " + m.name + " " + store.providerName(m.providerID)).lowercased()
                return words.allSatisfy { hay.contains($0) }
            }.prefix(50)).map { m in .model(m, disabled: m.caps.tools == false ? "chat only: can't run an agent" : nil) }
            return (Self.colorQuery(q) ? [.color] : []) + models
        case .artifact(let q, _):
            let words = q.lowercased().split(separator: " ").map(String.init).filter { $0 != "·" }
            let matches = store.artifacts.filter { a in words.allSatisfy { a.title.lowercased().contains($0) } }
            let ql = q.lowercased()
            let ranked = matches.sorted { a, b in
                let ra = a.title.lowercased().hasPrefix(ql) ? 0 : 1, rb = b.title.lowercased().hasPrefix(ql) ? 0 : 1
                return ra != rb ? ra < rb : a.updated > b.updated
            }
            return Array(ranked.prefix(50)).map(Item.artifact)
        case .workflow(let q):
            return WorkflowLogic.matches(runnableWorkflows, q).map(Item.workflow)
        }
    }

    private func enterOnPicker(_ items: [Item]) -> KeyPress.Result? {
        let item = items[min(highlight, items.count - 1)]
        switch item {
        case .action(let a):
            if chat.draft == "/" + a.name { runAction(a.name) } else {
                chat.draft = "/" + a.name
                selection = TextSelection(insertionPoint: chat.draft.endIndex)  // (the caret after it)
            }
            return .handled
        case .skill(let s, let byDesc):
            if byDesc || chat.draft == "/" + s.name { return nil }
            complete(item, tab: false); return .handled
        case .model(_, let disabled):
            if disabled != nil { return .handled }
            complete(item, tab: false); return .handled
        case .artifact, .color, .workflow:
            complete(item, tab: false); return .handled
        }
    }

    /// The Color row shows while the query is empty or begins "color" / "colour".
    static func colorQuery(_ q: String) -> Bool {
        let l = q.lowercased()
        return "color".hasPrefix(l) || "colour".hasPrefix(l)
    }

    /// The highlighted row when the @ list opens or changes: Color once three letters are typed
    /// or when no model matches; else the first model.
    private func defaultHighlight(_ items: [Item]) -> Int {
        guard case .mention(let q, _) = picker, case .color = items.first else { return 0 }
        return q.count >= 3 || items.count == 1 ? 0 : 1
    }

    private func complete(_ item: Item, tab: Bool) {
        // the caret goes after what was put in (changed from here, the field keeps the old caret)
        let before = chat.draft
        defer {
            if chat.draft != before { selection = TextSelection(insertionPoint: chat.draft.endIndex) }
        }
        switch item {
        case .action(let a): chat.draft = "/" + a.name
        case .skill(let s, _): chat.draft = "/" + s.name + " "
        case .model(let m, let disabled):
            guard disabled == nil, case .mention(_, let at) = picker else { return }
            let token = "@" + mentionLabel(m)
            let start = chat.draft.index(chat.draft.startIndex, offsetBy: at)
            chat.draft = String(chat.draft[..<start]) + token + " "
            model.mentions[chat.threadID, default: []].append((token, m.id))
            model.typedTrigger = false
        case .color:
            guard case .mention(_, let at) = picker else { return }
            let start = chat.draft.index(chat.draft.startIndex, offsetBy: at)
            colorAt = (at, String(chat.draft[start...]))
            model.dismissedAt = at
        case .workflow(let w):
            chat.draft = "$" + w["slug"].string + " "
            model.dismissedFor = chat.draft
        case .artifact(let a):
            guard case .artifact(_, let at) = picker else { return }
            var title = a.title.replacingOccurrences(of: "[", with: "(").replacingOccurrences(of: "]", with: ")")
            title = title.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
            if title.count > 120 { title = String(title.prefix(119)) + "…" }
            if title.isEmpty { title = a.id }
            let start = chat.draft.index(chat.draft.startIndex, offsetBy: at)
            chat.draft = String(chat.draft[..<start]) + "[\(title)](artifact:\(a.id)) "
            model.typedTrigger = false
        }
    }

    /// `@Label`, `(model name)` when the account has another of that label, `· Account` when
    /// another account does.
    private func mentionLabel(_ m: LLMModel) -> String { store.mentionLabel(m) }

    @ViewBuilder private var pickerView: some View {
        let items = pickerItems
        if !items.isEmpty {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        if case .slash = picker {
                            sectionHeader("Actions", "bolt", show: items.contains { if case .action = $0 { return true }; return false })
                        }
                        if case .artifact = picker { sectionHeader("Artifacts", "number", show: true) }
                        if case .workflow = picker { sectionHeader("Run a workflow", "point.3.connected.trianglepath.dotted", show: true) }
                        ForEach(Array(items.enumerated()), id: \.element.id) { i, item in
                            if case .slash = picker, case .skill = item, i > 0, case .action = items[i - 1] {
                                sectionHeader("Skills", "wand.and.stars", show: true)
                            } else if case .slash = picker, i == 0, case .skill = item {
                                sectionHeader("Skills", "wand.and.stars", show: true)
                            }
                            pickerRow(item, lit: i == highlight).id(i)
                                .onTapGesture {
                                    if case .action(let a) = item { runAction(a.name) } else { complete(item, tab: false) }
                                }
                        }
                        footer
                    }
                    .padding(6)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { pickerHeight = $0 }
                }
                // as tall as its rows, at most 280 (a scroll view alone takes all it's offered)
                .frame(height: min(max(pickerHeight, 1), 280))
                .onChange(of: highlight) { proxy.scrollTo(highlight) }
            }
            .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 14))
        } else if case .slash = picker {
            VStack(alignment: .leading) {
                Text(model.skills.isEmpty && (slashWord ?? "").isEmpty
                     ? "This project has no skills yet. Add them in the Skills panel (⇧⌘K)."
                     : "No action or skill “/\(slashWord ?? "")”: sent like this, it's an ordinary message.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            .padding(12).frame(maxWidth: .infinity, alignment: .leading)
            .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 14))
        }
    }

    @ViewBuilder private var footer: some View {
        if case .workflow = picker {
            Divider().padding(.vertical, 4)
            Text("Your message becomes the run's task: it starts in its own chat and shows in the Control Room.")
                .font(.caption).foregroundStyle(.secondary).padding(.horizontal, 8)
        }
        if case .mention = picker {
            Divider().padding(.vertical, 4)
            Text(chat.isMain || (chat.thread?.kind == "orchestrator" && chat.thread?.parentID.isEmpty == true)
                 ? "The coordinator starts an agent on each model you mention, on exactly that account."
                 : "Sending asks the model you mention as a consult agent: it works in this chat's workspace, alongside it, and reports back.")
                .font(.caption).foregroundStyle(.secondary).padding(.horizontal, 8)
        }
    }

    private func sectionHeader(_ title: String, _ symbol: String, show: Bool) -> some View {
        Group {
            if show {
                HStack(spacing: 6) {
                    Image(systemName: symbol); Text(title)
                    Rectangle().fill(.quaternary).frame(height: 1)
                }
                .font(.caption).foregroundStyle(.secondary).padding(.horizontal, 8).padding(.top, 6).padding(.bottom, 2)
            }
        }
    }

    private func pickerRow(_ item: Item, lit: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            switch item {
            case .action(let a):
                let armed = a.name == "clear" && model.clearArmed
                Image(systemName: a.symbol).foregroundStyle(armed ? .sbOrange : .secondary).frame(width: 18)
                Text("/" + a.name).font(.body.monospaced())
                Text(armed ? "Press Return again (or click) to clear the agent's context" : a.description)
                    .font(.callout).foregroundStyle(armed ? .sbOrange : .secondary).lineLimit(1)
            case .skill(let s, _):
                Image(systemName: s.source == "project" ? "wand.and.stars" : "wand.and.rays").foregroundStyle(.secondary).frame(width: 18)
                Text("/" + s.name).font(.body.monospaced())
                if !s.arguments.isEmpty { Text(s.arguments).italic().foregroundStyle(.secondary).lineLimit(1).frame(maxWidth: 220, alignment: .leading) }
                if s.source == "project" {
                    Text(s.overrides ? "project · replaces built-in" : "project").font(.caption2).padding(.horizontal, 5)
                        .background(.quaternary, in: .capsule)
                }
                Text(s.description).font(.callout).foregroundStyle(.secondary).lineLimit(1)
            case .model(let m, let disabled):
                Image(systemName: "cpu").foregroundStyle(.secondary).frame(width: 18)
                Text(m.label)
                Text(store.providerName(m.providerID)).font(.callout).foregroundStyle(.secondary)
                if let d = disabled { Text(d).font(.caption).foregroundStyle(.sbOrange) }
            case .workflow(let w):
                Image(systemName: "point.3.connected.trianglepath.dotted").foregroundStyle(.secondary).frame(width: 18)
                Text("$" + w["slug"].string).font(.body.monospaced()).foregroundStyle(Color.accentColor)
                Text(w["name"].string).fontWeight(.medium)
                Text(w["graph"]["blocks"].array.filter { $0["kind"].string == "agent" }.map { $0["title"].string }.joined(separator: "  →  "))
                    .font(.callout).foregroundStyle(.secondary).lineLimit(1)
                Text("rev \(w["rev"].int)").font(.caption).foregroundStyle(.tertiary).frame(maxWidth: .infinity, alignment: .trailing)
            case .color:
                Image(systemName: "paintpalette").foregroundStyle(.secondary).frame(width: 18)
                Text("Color")
                Text("Pick a color, sent as its hex").font(.callout).foregroundStyle(.secondary)
            case .artifact(let a):
                Image(systemName: ArtifactKind.symbol(a.kind)).foregroundStyle(.secondary).frame(width: 18)
                Text(a.title).lineLimit(1)
                if a.version >= 2 { Text("v\(a.version)").font(.caption).foregroundStyle(.secondary) }
                // when it was updated, at the row's end
                Text(Date(timeIntervalSince1970: Double(a.updated) / 1000), style: .relative).font(.caption).foregroundStyle(.tertiary)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8).padding(.vertical, 5)
        .background(lit ? Color.sbAccent.opacity(0.18) : .clear, in: RoundedRectangle(cornerRadius: 7))
        .opacity({ if case .model(_, let d) = item, d != nil { return 0.5 } else { return 1 } }())
        .contentShape(Rectangle())
    }

    @ViewBuilder private var pill: some View {
        let t = chat.draft
        if model.clearArmed && t.trimmingCharacters(in: .whitespaces) == "/clear" && slashWord == nil {
            Text("Press Return again to clear the agent's context · Esc cancels").font(.caption).foregroundStyle(.sbOrange)
        } else if slashWord == nil, t.hasPrefix("/") {
            let name = String(t.dropFirst().prefix { $0 != " " })
            if let a = ComposerAction.all.first(where: { $0.name == name }), t.trimmingCharacters(in: .whitespaces) == "/" + name {
                Label("Runs the action /\(a.name) · \(a.description)", systemImage: a.symbol).font(.caption).foregroundStyle(.secondary)
            } else if t.contains(" "), let s = model.skills.first(where: { $0.name == name }) {
                Label("Runs the skill /\(s.name) · \(s.description)", systemImage: "wand.and.stars").font(.caption).foregroundStyle(.tint).lineLimit(1)
            }
        }
    }

    private var grants: some View {
        HStack(spacing: 8) {
            Text("Allow:").font(.caption).foregroundStyle(.secondary)
            Toggle("push", isOn: Binding(get: { chat.grantPush || chat.grantPR }, set: { chat.grantPush = $0; if !$0 { chat.grantPR = false } }))
                .toggleStyle(.button).controlSize(.small)
            Toggle("open PR/MR", isOn: Binding(get: { chat.grantPR }, set: { chat.grantPR = $0; if $0 { chat.grantPush = true } }))
                .toggleStyle(.button).controlSize(.small)
            Spacer()
        }
        .help("Words alone never grant anything: tick to let the agent push or open a pull request for this turn without asking.")
    }
}

struct AttachmentStrip: View {
    let chat: ChatSession
    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(chat.files) { f in
                    ZStack(alignment: .topTrailing) {
                        Group {
                            if f.isPicture, Int64(f.size) <= UploadLimits.small, let d = f.data ?? f.path.flatMap({ try? Data(contentsOf: $0) }), let img = NSImage(data: d) {
                                Image(nsImage: img).resizable().scaledToFill().frame(width: 64, height: 64).clipShape(RoundedRectangle(cornerRadius: 8))
                                    .overlay {
                                        if f.uploading {
                                            ZStack {
                                                Color.black.opacity(0.45)
                                                ProgressView(value: f.progress).progressViewStyle(.circular).tint(.white).controlSize(.small)
                                            }.clipShape(RoundedRectangle(cornerRadius: 8))
                                        }
                                    }
                                    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(f.error.isEmpty ? .clear : .sbRed, lineWidth: 2))
                            } else {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(f.name).font(.caption).lineLimit(1).truncationMode(.middle)
                                    if !f.error.isEmpty { Text(f.error).font(.caption2).foregroundStyle(.sbRed).lineLimit(2) }
                                    else if f.uploading {
                                        ProgressView(value: f.progress).controlSize(.mini)
                                        Text(f.note.isEmpty ? "Uploading… \(Int(f.progress * 100))%" : f.note)
                                            .font(.caption2).foregroundStyle(.secondary).lineLimit(2).monospacedDigit()
                                    }
                                    else { Text(ByteCountFormatter.string(fromByteCount: Int64(f.size), countStyle: .file)).font(.caption2).foregroundStyle(.secondary) }
                                }
                                .padding(8).frame(width: Int64(f.size) > UploadLimits.small ? 230 : 170, height: 64, alignment: .leading)
                                .background(f.error.isEmpty ? Color.secondary.opacity(0.08) : Color.sbRed.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
                            }
                        }
                        Button { chat.remove(f) } label: {
                            Image(systemName: "xmark.circle.fill").symbolRenderingMode(.palette).foregroundStyle(.white, .black.opacity(0.6))
                        }
                        .buttonStyle(.plain).offset(x: 5, y: -5)
                        .accessibilityLabel("Remove \(f.name)")
                    }
                }
            }
            .padding(.top, 6).padding(.horizontal, 4)
        }
    }
}

extension Notification.Name {
    static let skillsChanged = Notification.Name("sb.skillsChanged")
}

/// The composers' box: a card of the page's own colour with a hairline edge and a soft shadow,
/// the accent's ring while it has the keyboard. Its row is 28 pt: one line of text sits centred
/// between the buttons, and more lines grow upward with the buttons on the last one.
enum ComposerBox {
    static let row: CGFloat = 28
    static let textInset: CGFloat = 5
}

extension View {
    func composerBox(focused: Bool) -> some View {
        padding(.leading, 8).padding(.trailing, 6).padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color(nsColor: .controlBackgroundColor)))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(focused ? Color.sbAccent.opacity(0.5) : Color.primary.opacity(0.12), lineWidth: focused ? 1.5 : 1)
                .allowsHitTesting(false).accessibilityHidden(true))
            .shadow(color: .black.opacity(0.06), radius: 8, y: 2)
            .shadow(color: Color.sbAccent.opacity(focused ? 0.12 : 0), radius: 10, y: 2)
            .animation(.easeOut(duration: 0.15), value: focused)
    }
}
