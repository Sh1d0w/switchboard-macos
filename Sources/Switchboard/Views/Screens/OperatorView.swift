import SwiftUI

/// Operator's page (OPS-001..010), in place of the chat (⇧⌘O): over every project (an older server's
/// conversation is about the server or one project, picked in the header), the earlier conversations, a new one; what keeps it from answering;
/// its transcript (its text with no way out of the app, deep links as buttons, changes it
/// proposes as cards, its health check, its feed posts, news of the chats it follows); the chats it
/// follows; and a composer that queues while it works and takes files.
struct OperatorView: View {
    @Environment(AppStore.self) private var store
    @State private var showConvs = false
    @State private var showFileImporter = false
    @State private var selection: TextSelection? = nil
    @FocusState private var focused: Bool
    @State private var page = PageWindow()
    @State private var focusing: Task<Void, Never>?

    private var op: OperatorStore { store.op }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if !op.blocker.isEmpty { blocker }
            OperatorElsewhereBar()
            if op.rows.isEmpty && !op.historyLoading && !op.running && !op.readOnly {
                empty
            } else {
                transcript
            }
            if op.readOnly { OperatorReadOnlyNote(project: scopeName) } else { composer }
        }
        .background(Color(nsColor: .textBackgroundColor))
        .dropDestination(for: URL.self) { urls, _ in
            let files = urls.filter(\.isFileURL)
            guard op.takesFiles, !op.readOnly, !files.isEmpty else { return false }
            op.box.attach(urls: files)
            focusEnd()
            return true
        }
        .background(page)
        .onAppear { op.start(); focusEnd() }
        .onDisappear { focusing?.cancel() }
        .onChange(of: op.focusAsked) { focusEnd() }
        // (the field is held while a send waits for its uploads)
        .onChange(of: op.box.state.sendQueued) { _, held in if !held { focusEnd() } }
    }

    /// The keyboard in the message box, the caret after its text. The field selects all of it when
    /// it takes the keyboard, and a sheet or menu on its way out (⌘P, the chat's •••) takes the
    /// keyboard back: said again until both have settled, unless something is typed
    /// meanwhile, and not while a palette is open (the keys are its own then).
    private func focusEnd() {
        guard !op.readOnly else { return }
        focused = true
        let text = op.draft
        focusing?.cancel()
        focusing = Task { @MainActor in
            // (eight turns once nothing is over the page: a sheet takes its time to go on a busy Mac)
            var turns = 0
            let end = Date().addingTimeInterval(5)
            while turns < 8, Date() < end {
                try? await Task.sleep(for: .milliseconds(60))
                guard !Task.isCancelled, op.draft == text, !op.readOnly else { return }
                if store.palette != nil || page.view.window?.attachedSheet != nil { continue }
                turns += 1
                if focused, let w = page.view.window, !(w.firstResponder is NSTextView) {
                    focused = false  // (asked for under the sheet, which took the keyboard with it: asked for again)
                    continue
                }
                if !focused { focused = true }
                selection = TextSelection(insertionPoint: text.endIndex)
            }
        }
    }

    // MARK: Header

    private var scopeName: String {
        if !op.convID.isEmpty, !op.conv["scope_name"].string.isEmpty { return op.conv["scope_name"].string }
        if op.scope.isEmpty { return "Server" }
        return store.project(op.scope)?.name ?? op.scope
    }

    private var aboutChat: String {
        let t = op.about[op.convID] ?? op.conv["chat"].string
        guard !t.isEmpty else { return "" }
        return store.threads[t].map { store.chatTitle($0.id) } ?? ""
    }

    private var header: some View {
        HStack(spacing: 10) {
            Image(systemName: "headset").font(.system(size: 17, weight: .semibold)).foregroundStyle(Color.accentColor)
            Text("Operator").font(.title3.weight(.semibold))
            if op.global {
                if !op.conv["title"].string.isEmpty {
                    Text(op.conv["title"].string).foregroundStyle(.secondary).lineLimit(1)
                }
            } else {
            Menu {
                Section("A new conversation about") {
                    Button { op.new(scope: "") } label: {
                        Text("Server"); Text("Settings, machines, models, health")
                    }
                    ForEach(store.projects) { p in
                        Button { op.new(scope: p.id) } label: {
                            Text(p.name); Text("Its agents, chats and settings")
                        }
                    }
                }
            } label: {
                Label(scopeName, systemImage: op.scope.isEmpty ? "server.rack" : "folder")
            }
            .menuStyle(.button).buttonStyle(.bordered).buttonBorderShape(.capsule).controlSize(.small).fixedSize()
            .help("What this conversation is about: the server, or one project")
            }
            if !aboutChat.isEmpty {
                Label(aboutChat, systemImage: "bubble.left").font(.callout).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            if op.running {
                ProgressView().controlSize(.small)
            }
            Button { showConvs.toggle() } label: {
                Label(op.list.isEmpty ? "Conversations" : "\(op.list.count)", systemImage: "clock.arrow.circlepath")
            }
            .buttonStyle(.bordered).buttonBorderShape(.capsule).controlSize(.small)
            .help("Earlier conversations")
            .accessibilityLabel("Earlier conversations")
            .disabled(op.list.isEmpty)
            .popover(isPresented: $showConvs, arrowEdge: .bottom) {
                OperatorConversations { showConvs = false }
            }
            Button { op.new(scope: op.scope); focusEnd() } label: { Image(systemName: "square.and.pencil") }
                .buttonStyle(.bordered).buttonBorderShape(.capsule).controlSize(.small)
                .help("New conversation")
                .accessibilityLabel("New Conversation")
                .disabled(op.convID.isEmpty)
        }
        .padding(.horizontal, 18).padding(.vertical, 10)
    }

    private var blocker: some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.sbOrange)
            Text(op.blocker).font(.callout)
            Spacer()
            Button("Open Settings") { store.settingsPane = "operator"; SettingsOpener.open() }
                .controlSize(.small)
        }
        .padding(.horizontal, 18).padding(.vertical, 9)
        .background(Color.sbOrange.opacity(0.1))
    }

    // MARK: Empty

    private var empty: some View {
        VStack(spacing: 14) {
            Spacer()
            Image(systemName: "headset").font(.system(size: 40, weight: .light)).foregroundStyle(Color.accentColor)
            Text("Operator here. Which line is giving you trouble?").font(.title3.weight(.semibold))
            Text(!aboutChat.isEmpty ? "Ask about \(aboutChat): why it is stuck, what it did, what it costs."
                 : op.global ? "Ask about any project, its agents or the server. It can message agents and start work once you approve."
                 : op.scope.isEmpty ? "Ask about the server: its health, models, machines and what agents cost."
                 : "Ask about \(scopeName): its agents, why one is stuck, its settings.")
                .foregroundStyle(.secondary).multilineTextAlignment(.center)
            FlowChips(spacing: 8) {
                ForEach(OperatorTranscript.suggestions, id: \.self) { s in
                    Button(s) { op.send(s) }
                        .buttonStyle(.bordered).buttonBorderShape(.capsule)
                        .disabled(!op.blocker.isEmpty || op.creating || op.sending > 0)
                }
            }
            .frame(maxWidth: 560)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(24)
    }

    // MARK: Transcript

    private var transcript: some View {
        let rows = op.rows
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    if op.historyLoading { ProgressView().frame(maxWidth: .infinity) }
                    ForEach(rows) { r in
                        OperatorRowView(row: r) { ask in op.send(ask) }
                            .id(r.id)
                    }
                    if op.running && rows.last.map({ !($0.kind == .assistant && $0.streaming) && $0.kind != .steps }) ?? true {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text("Operator is working…").foregroundStyle(.secondary)
                        }
                    }
                    Color.clear.frame(height: 1).id("end")
                }
                .padding(.horizontal, 24).padding(.vertical, 18)
                .frame(maxWidth: 860)
                .frame(maxWidth: .infinity)
            }
            .onAppear { proxy.scrollTo("end", anchor: .bottom) }
            .onChange(of: op.convID) { proxy.scrollTo("end", anchor: .bottom) }
            .onChange(of: rows.count) { withAnimation { proxy.scrollTo("end", anchor: .bottom) } }
            .onChange(of: rows.last?.text.count) { proxy.scrollTo("end", anchor: .bottom) }
        }
    }

    // MARK: Composer

    private var composer: some View {
        @Bindable var op = store.op
        let files = op.box.state
        return VStack(alignment: .leading, spacing: 6) {
            OperatorFollowingLine()
            if !files.files.isEmpty { AttachmentStrip(files: files.files) { op.box.remove($0) } }
            ForEach(Array(op.fileNotes.enumerated()), id: \.offset) { _, n in
                Label(n, systemImage: "info.circle").font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            VStack(alignment: .leading, spacing: 2) {
                TextField(placeholder, text: $op.draft, selection: $selection, axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(.body)
                    .lineLimit(1...8)
                    .focused($focused)
                    .disabled(files.sendQueued)
                    .onKeyPress(phases: .down, action: key)
                    .padding(.horizontal, 4)
                    .padding(.vertical, ComposerBox.textInset)
                    .frame(minHeight: ComposerBox.row)
                    .accessibilityLabel("Message to Operator")
                HStack(spacing: 6) {
                    if op.takesFiles {
                        Button { showFileImporter = true } label: {
                            Image(systemName: "paperclip").font(.system(size: 15, weight: .medium))
                                .frame(width: ComposerBox.row, height: ComposerBox.row).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain).foregroundStyle(.secondary)
                        .help("Attach files").accessibilityLabel("Attach files")
                    }
                    if op.global && op.loaded { OperatorModelMenu() }
                    Spacer(minLength: 0)
                    if op.running {
                        Button { op.stop() } label: {
                            Image(systemName: "stop.circle.fill").font(.system(size: 26)).foregroundStyle(.sbRed)
                                .frame(width: ComposerBox.row, height: ComposerBox.row)
                        }
                        .buttonStyle(.plain)
                        .help("Stop Operator's turn").accessibilityLabel("Stop")
                    }
                    Button { op.submit() } label: {
                        Image(systemName: "arrow.up.circle.fill").font(.system(size: 26))
                            .foregroundStyle(op.canSend ? Color.sbAccent : Color.secondary.opacity(0.45))
                            .frame(width: ComposerBox.row, height: ComposerBox.row)
                    }
                    .buttonStyle(.plain)
                    .disabled(!op.canSend)
                    .help("Send (Return)").accessibilityLabel("Send")
                }
            }
            .composerBox(focused: focused)
            if op.box.anyFailed {
                Text("Remove the files that couldn't be attached to send").font(.caption).foregroundStyle(.sbRed)
            } else if files.sendQueued {
                Text("Sending once the files are uploaded…").font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 18).padding(.top, 6).padding(.bottom, 14)
        .frame(maxWidth: 900)
        .frame(maxWidth: .infinity)
        .fileImporter(isPresented: $showFileImporter, allowedContentTypes: [.item], allowsMultipleSelection: true) { r in
            if case .success(let urls) = r {
                for u in urls { _ = u.startAccessingSecurityScopedResource() }
                op.box.attach(urls: urls)
                focusEnd()
            }
        }
    }

    private var placeholder: String {
        op.running ? "Queued until Operator's turn ends"
            : op.global ? "Ask Operator about your projects, agents or server" : "Ask Operator about your server, agents or settings"
    }

    private func key(_ k: KeyPress) -> KeyPress.Result {
        if k.key == .return {
            if k.modifiers.contains(.shift) { return .ignored }
            if op.canSend { op.submit() }
            return .handled
        }
        if k.characters == "v" && k.modifiers.contains(.command) && op.takesFiles { return op.box.paste() ? .handled : .ignored }
        return .ignored
    }
}

/// The earlier conversations: newest first, each with its scope, a lamp while it works, how many
/// changes wait in it, and Delete (asked once).
struct OperatorConversations: View {
    @Environment(AppStore.self) private var store
    var done: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Conversations").font(.headline).padding(12)
            Divider()
            ScrollView {
                VStack(spacing: 2) {
                    ForEach(store.op.list, id: \.["id"].string) { c in row(c) }
                }
                .padding(6)
            }
            .frame(maxHeight: 420)
        }
        .frame(width: 380)
    }

    private func row(_ c: JSON) -> some View {
        let id = c["id"].string
        let open = id == store.op.convID
        return HStack(spacing: 8) {
            Button {
                store.op.open(id); done()
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text(c["title"].string.isEmpty ? "New conversation" : c["title"].string).lineLimit(1)
                        .fontWeight(open ? .semibold : .regular)
                    HStack(spacing: 6) {
                        let sub = Self.about(c, global: store.op.global)
                        if !sub.isEmpty { Text(sub).lineLimit(1) }
                        if c["updated"].int64 > 0 { if !sub.isEmpty { Text("·") }; Text(relativeAge(c["updated"].int64)) }
                    }
                    .font(.caption).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if c["running"].bool { Circle().fill(Color.sbGreen).frame(width: 7, height: 7).help("Operator is working in it") }
            if c["waiting"].int > 0 {
                StatusCapsule(text: "\(c["waiting"].int)", color: .sbRed, filled: true)
                    .help(c["waiting"].int == 1 ? "1 change waits for you" : "\(c["waiting"].int) changes wait for you")
            }
            ArmedButton(title: "Delete", armed: "Delete?", systemImage: "trash") { store.op.delete(id) }
                .buttonStyle(.borderless).controlSize(.small)
        }
        .padding(.horizontal, 8).padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 6).fill(open ? Color.accentColor.opacity(0.12) : .clear))
    }

    /// What a conversation is about, under its title: its scope, or over every project the chats it
    /// follows, else where it was opened from.
    static func about(_ c: JSON, global: Bool) -> String {
        if !global || !c["scope"].string.isEmpty {
            let scope = c["scope_name"].string.isEmpty ? (c["scope"].string.isEmpty ? "Server" : c["scope"].string) : c["scope_name"].string
            return c["read_only"].bool ? scope + " · only to read" : scope
        }
        let n = c["following"].array.count
        if n > 0 { return n == 1 ? "Following 1 chat" : "Following \(n) chats" }
        return c["origin_name"].string.isEmpty ? "" : "From \(c["origin_name"].string)"
    }

    private func relativeAge(_ ms: Int64) -> String {
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .short
        return f.localizedString(for: Date(timeIntervalSince1970: Double(ms) / 1000), relativeTo: Date())
    }
}

/// One row of Operator's transcript.
struct OperatorRowView: View {
    @Environment(AppStore.self) private var store
    let row: OpRow
    var ask: (String) -> Void
    @State private var thoughtOpen = false

    var body: some View {
        switch row.kind {
        case .user:
            HStack {
                Spacer(minLength: 80)
                VStack(alignment: .trailing, spacing: 6) {
                    if !row.files.isEmpty { AttachmentGrid(files: row.files, chat: nil, maxColumns: 3, alignTrailing: true) }
                    if !row.text.isEmpty {
                        Text(row.text)
                            .textSelection(.enabled)
                            .padding(.horizontal, 13).padding(.vertical, 9)
                            .background(RoundedRectangle(cornerRadius: 12).fill(Color.accentColor.opacity(0.14)))
                    }
                }
            }
        case .assistant:
            let (md, links) = OperatorLinks.prepare(row.text)
            VStack(alignment: .leading, spacing: 8) {
                MarkdownView(text: md, cached: !row.streaming, onLink: link)
                if !links.isEmpty {
                    FlowChips(spacing: 6) {
                        ForEach(links, id: \.href) { d in
                            Button { store.op.open(d) } label: { Label(linkTitle(d), systemImage: d.icon) }
                                .buttonStyle(.bordered).buttonBorderShape(.capsule).controlSize(.small)
                                .help(d.href)
                        }
                    }
                }
            }
        case .reasoning:
            DisclosureGroup(isExpanded: $thoughtOpen) {
                Text(row.text).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } label: {
                Label(row.streaming ? "Thinking…" : "Thought", systemImage: "brain").font(.callout).foregroundStyle(.secondary)
            }
        case .steps:
            VStack(alignment: .leading, spacing: 4) {
                ForEach(Array(row.steps.enumerated()), id: \.offset) { _, s in
                    HStack(spacing: 7) {
                        if s.status == "running" { ProgressView().controlSize(.mini) }
                        else {
                            Image(systemName: s.status == "failed" ? "xmark.circle" : "checkmark.circle")
                                .foregroundStyle(s.status == "failed" ? Color.sbRed : Color.secondary)
                        }
                        Text(s.title.isEmpty ? "A step" : s.title).lineLimit(1)
                    }
                    .font(.callout).foregroundStyle(.secondary)
                    if !s.output.isEmpty {  // (why it failed: a file it can't read, say)
                        Text(s.output).font(.caption).foregroundStyle(.secondary).textSelection(.enabled).padding(.leading, 23)
                    }
                }
            }
        case .note:
            Text(row.text).font(.callout).foregroundStyle(.secondary).frame(maxWidth: .infinity)
        case .error:
            Label(row.text.isEmpty ? "Operator ran into an error." : row.text, systemImage: "exclamationmark.octagon")
                .foregroundStyle(.sbRed).textSelection(.enabled)
        case .proposal:
            OperatorChangeCard(proposal: row.meta)
        case .health:
            OperatorHealthCard(meta: row.meta, ask: ask)
        case .post:
            OperatorPostRow(meta: row.meta)
        case .news:
            OperatorNewsRow(row: row)
        }
    }

    private func linkTitle(_ d: OperatorLinks.DeepLink) -> String {
        switch d.kind {
        case .settings:
            return "Settings → " + (SettingsView.all.first { $0.id == (d.tab == "web-search" ? "websearch" : d.tab) }?.name ?? d.tab)
        case .project:
            return (store.project(d.id)?.name ?? "Project") + " → " + Res.cap(d.section)
        case .machine:
            return store.machines.first { $0.id == d.id }?.name ?? "Machine"
        case .chat:
            return store.threads[d.id] != nil ? store.chatTitle(d.id) : "Chat"
        case .automation:
            return store.automations.first { $0.id == d.id }?.name ?? "Automation"
        case .draft:
            return "Draft in " + (store.threads[d.id] != nil ? store.chatTitle(d.id) : "a chat")
        }
    }

    /// A link in Operator's text: a deep link opens its place; a chat link the chat; nothing else leaves the app.
    private func link(_ url: URL) {
        let s = url.absoluteString
        if let d = OperatorLinks.deepLink(s) { store.op.open(d); return }
        if s.lowercased().hasPrefix("chat:") || s.lowercased().hasPrefix("sbcolor:") { store.openLink(url); return }
        store.toast("Operator's links stay in the app", error: true)
    }
}

/// A change Operator proposes: what changes where, the change as a diff (a text whole, as plain text:
/// it is what Approve sends; a new thing's fields a line each), what it
/// does, a red line when it sends data somewhere new, then Operator's note, dimmed; Approve / Deny
/// while it waits, else how it ended. One card, one answer.
struct OperatorChangeCard: View {
    @Environment(AppStore.self) private var store
    let proposal: JSON
    @State private var busy = false

    private var phase: String { proposal["state"].string.isEmpty ? "waiting" : proposal["state"].string }
    private var waiting: Bool { phase == "waiting" }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: "headset").foregroundStyle(Color.accentColor)
                Text(proposal["title"].string).fontWeight(.semibold).textSelection(.enabled)
                if !proposal["target"]["id"].string.isEmpty {
                    Text(proposal["target"]["id"].string).font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                }
            }
            ForEach(Array(proposal["changes"].array.enumerated()), id: \.offset) { _, c in
                change(c)
            }
            ForEach(proposal["effects"].strings, id: \.self) { e in
                Text(e).font(.callout).foregroundStyle(.secondary)
            }
            if !proposal["warning"].string.isEmpty {
                Label(proposal["warning"].string, systemImage: "exclamationmark.triangle")
                    .font(.callout).foregroundStyle(.sbRed)
            }
            if !proposal["note"].string.isEmpty {
                Text(verbatim: "Operator: " + proposal["note"].string).font(.callout).foregroundStyle(.secondary).opacity(0.85)
            }
            if waiting && proposal["confirm"].bool {
                Text("Approving asks for your second device").font(.callout).foregroundStyle(.secondary)
            }
            if waiting {
                HStack(spacing: 8) {
                    Button { answer("approve") } label: {
                        if busy { ProgressView().controlSize(.small) } else { Label("Approve", systemImage: "checkmark") }
                    }
                    .buttonStyle(.borderedProminent).disabled(busy)
                    Button("Deny") { answer("deny") }.buttonStyle(.bordered).disabled(busy)
                }
            } else {
                HStack(spacing: 8) {
                    StatusCapsule(text: OperatorTranscript.stateWord(phase), color: stateColor,
                                  symbol: phase == "applied" ? "checkmark" : phase == "failed" ? "exclamationmark.circle" : phase == "denied" ? "xmark" : nil,
                                  filled: true)
                    if phase == "failed" && !proposal["error"].string.isEmpty {
                        Text(proposal["error"].string).font(.callout).foregroundStyle(.sbRed).textSelection(.enabled)
                    }
                    if phase == "applied" && !proposal["chat"].string.isEmpty {
                        Button("Open Chat") { store.op.openChat(proposal["chat"].string) }.controlSize(.small)
                            .help("The chat it started, or gave work to")
                    }
                }
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 13)
        .frame(maxWidth: 640, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color(nsColor: .controlBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(waiting ? Color.accentColor.opacity(0.45) : Color(nsColor: .separatorColor)))
    }

    private var stateColor: Color {
        phase == "applied" ? .sbGreen : phase == "failed" ? .sbRed : phase == "stale" ? .sbOrange : .secondary
    }

    @ViewBuilder private func change(_ c: JSON) -> some View {
        let label = c["label"].string.isEmpty ? c["field"].string : c["label"].string
        let before = Self.value(c["before"]), after = Self.value(c["after"])
        switch OperatorTranscript.changeForm(kind: proposal["kind"].string, c) {
        case .line:
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(label).foregroundStyle(.secondary).frame(width: 140, alignment: .leading)
                Text(verbatim: after).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
            }
            .font(.callout)
        case .text:
            VStack(alignment: .leading, spacing: 3) {
                Text(label).font(.caption.weight(.medium)).foregroundStyle(.secondary)
                if !before.isEmpty { whole(before, gone: true) }
                if !after.isEmpty { whole(after, gone: c["field"].string == "old") }
            }
        case .diff:
            VStack(alignment: .leading, spacing: 3) {
                Text(label).font(.caption.weight(.medium)).foregroundStyle(.secondary)
                diff("−", before, .sbRed)
                diff("+", after, .sbGreen)
            }
        }
    }

    private func whole(_ t: String, gone: Bool) -> some View {
        Text(verbatim: t)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 10).padding(.vertical, 8)
            .background(RoundedRectangle(cornerRadius: 6).fill(gone ? Color.sbRed.opacity(0.08) : .clear))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(gone ? Color.sbRed.opacity(0.3) : Color.accentColor.opacity(0.3)))
    }

    private func diff(_ sign: String, _ v: String, _ tint: Color) -> some View {
        Text(verbatim: sign + " " + (v.isEmpty ? "(none)" : v))
            .font(.callout.monospaced())
            .foregroundStyle(tint)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 8).padding(.vertical, 4)
            .background(RoundedRectangle(cornerRadius: 5).fill(tint.opacity(0.08)))
    }

    /// A value as the server wrote it ("" for none).
    static func value(_ j: JSON) -> String {
        switch j {
        case .null: return ""
        case .string(let s): return s
        case .bool(let b): return b ? "true" : "false"
        case .number(let n): return n == n.rounded() && abs(n) < 1e15 ? String(Int64(n)) : String(n)
        case .array(let a): return a.map(value).joined(separator: ", ")
        case .object: return j.text()
        }
    }

    private func answer(_ a: String) {
        guard !busy else { return }
        busy = true
        let id = proposal["id"].string
        Task { await store.op.answer(id, a, title: proposal["title"].string); busy = false }
    }
}

/// Operator's health check: one line per area (the server's data, no model text), each with "look into it".
struct OperatorHealthCard: View {
    @Environment(AppStore.self) private var store
    let meta: JSON
    var ask: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "waveform.path.ecg").foregroundStyle(Color.accentColor)
                Text("Health check").fontWeight(.semibold)
                if meta["took_ms"].int > 0 {
                    Text(String(format: "took %.1f s", Double(meta["took_ms"].int) / 1000)).font(.caption).foregroundStyle(.secondary)
                }
            }
            ForEach(Array(meta["areas"].array.enumerated()), id: \.offset) { _, a in
                let level = a["level"].string.isEmpty ? "ok" : a["level"].string
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Circle().fill(level == "bad" ? Color.sbRed : level == "warn" ? Color.sbOrange : Color.sbGreen)
                        .frame(width: 8, height: 8)
                    Text(OperatorTranscript.areaName(a["area"].string)).fontWeight(.medium).frame(width: 96, alignment: .leading)
                    Text(a["text"].string).foregroundStyle(.secondary).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button("look into it") { ask("Look into \(a["area"].string): \(a["text"].string)") }
                        .buttonStyle(.link).font(.callout)
                        .disabled(store.op.readOnly)
                        .accessibilityLabel("Look into \(OperatorTranscript.areaName(a["area"].string))")
                }
                .font(.callout)
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
        .frame(maxWidth: 640, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color(nsColor: .controlBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color(nsColor: .separatorColor)))
    }
}

/// Operator posted to the Dashboard's feed: the post's title, when it is due, and Undo.
struct OperatorPostRow: View {
    @Environment(AppStore.self) private var store
    let meta: JSON

    var body: some View {
        let id = meta["item_id"].string
        let undone = store.op.undone.contains(id)
        let due = meta["due"].isNull || !meta["due"].exists ? ""
            : (meta["due"].int64 > 0 ? OperatorTranscript.due(meta["due"].int64) : meta["due"].string)
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "rectangle.3.group").foregroundStyle(undone ? Color.secondary : Color.accentColor)
            Text(due.isEmpty ? "Posted to the Dashboard: \(meta["title"].string)" : "Posted to the Dashboard: \(meta["title"].string) · due \(due)")
                .strikethrough(undone).foregroundStyle(undone ? .secondary : .primary)
            Button(undone ? "Undone" : "Undo") { store.op.undo(id) }
                .buttonStyle(.link).disabled(undone)
        }
        .font(.callout)
    }
}

/// Which window a page is in.
private struct PageWindow: NSViewRepresentable {
    let view = NSView()
    func makeNSView(context: Context) -> NSView { view }
    func updateNSView(_ v: NSView, context: Context) {}
}
