import SwiftUI

/// Operator's page (OPS-001..004), in place of the chat (⇧⌘O): what a conversation is about (the
/// server or one project), the earlier conversations, a new one; what keeps it from answering;
/// its transcript (its text with no way out of the app, deep links as buttons, changes it
/// proposes as cards, its health check, its feed posts); and a composer that queues while it works.
struct OperatorView: View {
    @Environment(AppStore.self) private var store
    @State private var text = ""
    @State private var showConvs = false
    @FocusState private var focused: Bool

    private var op: OperatorStore { store.op }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if !op.blocker.isEmpty { blocker }
            if op.rows.isEmpty && !op.historyLoading && !op.running {
                empty
            } else {
                transcript
            }
            composer
        }
        .background(Color(nsColor: .textBackgroundColor))
        .onAppear {
            // (the first time: a new conversation about the open project)
            if op.convID.isEmpty && op.rows.isEmpty { op.new(scope: store.currentProjectID ?? "") }
            focused = true
        }
        .onChange(of: op.bounced) { _, t in
            if let t { text = t; op.bounced = nil }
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
            if !aboutChat.isEmpty {
                Label(aboutChat, systemImage: "bubble.left").font(.callout).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            if op.running {
                ProgressView().controlSize(.small)
            }
            Button { showConvs.toggle() } label: {
                Label(op.conversations.isEmpty ? "Conversations" : "\(op.conversations.count)", systemImage: "clock.arrow.circlepath")
            }
            .buttonStyle(.bordered).buttonBorderShape(.capsule).controlSize(.small)
            .help("Earlier conversations")
            .accessibilityLabel("Earlier conversations")
            .disabled(op.conversations.isEmpty)
            .popover(isPresented: $showConvs, arrowEdge: .bottom) {
                OperatorConversations { showConvs = false }
            }
            Button { op.new(scope: op.scope); focused = true } label: { Image(systemName: "square.and.pencil") }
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
                 : op.scope.isEmpty ? "Ask about the server: its health, models, machines and what agents cost."
                 : "Ask about \(scopeName): its agents, why one is stuck, its settings.")
                .foregroundStyle(.secondary).multilineTextAlignment(.center)
            FlowChips(spacing: 8) {
                ForEach(OperatorTranscript.suggestions, id: \.self) { s in
                    Button(s) { op.send(s) }
                        .buttonStyle(.bordered).buttonBorderShape(.capsule)
                        .disabled(!op.blocker.isEmpty)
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
            .onChange(of: rows.count) { withAnimation { proxy.scrollTo("end", anchor: .bottom) } }
            .onChange(of: rows.last?.text.count) { proxy.scrollTo("end", anchor: .bottom) }
        }
    }

    // MARK: Composer

    private var composer: some View {
        let empty = text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return HStack(alignment: .bottom, spacing: 6) {
            TextField(op.running ? "Queued until Operator's turn ends" : "Ask Operator about your server, agents or settings",
                      text: $text, axis: .vertical)
                .textFieldStyle(.plain)
                .font(.body)
                .lineLimit(1...8)
                .focused($focused)
                .onKeyPress(.return, phases: .down) { k in
                    if k.modifiers.contains(.shift) { return .ignored }
                    send(); return .handled
                }
                .padding(.leading, 6)
                .padding(.vertical, ComposerBox.textInset)
                .frame(minHeight: ComposerBox.row)
            if op.running {
                Button { op.stop() } label: {
                    Image(systemName: "stop.circle.fill").font(.system(size: 26)).foregroundStyle(.sbRed)
                        .frame(width: ComposerBox.row, height: ComposerBox.row)
                }
                .buttonStyle(.plain)
                .help("Stop Operator's turn").accessibilityLabel("Stop")
            }
            let can = !empty && !op.creating && op.blocker.isEmpty
            Button { send() } label: {
                Image(systemName: "arrow.up.circle.fill").font(.system(size: 26))
                    .foregroundStyle(can ? Color.sbAccent : Color.secondary.opacity(0.45))
                    .frame(width: ComposerBox.row, height: ComposerBox.row)
            }
            .buttonStyle(.plain)
            .disabled(!can)
            .help("Send (Return)").accessibilityLabel("Send")
        }
        .composerBox(focused: focused)
        .padding(.horizontal, 18).padding(.top, 6).padding(.bottom, 14)
        .frame(maxWidth: 900)
        .frame(maxWidth: .infinity)
    }

    private func send() {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, !op.creating, op.blocker.isEmpty else { return }
        text = ""
        op.send(t)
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
                        Text(c["scope_name"].string.isEmpty ? (c["scope"].string.isEmpty ? "Server" : c["scope"].string) : c["scope_name"].string)
                        if c["updated"].int64 > 0 { Text("·"); Text(relativeAge(c["updated"].int64)) }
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
                Text(row.text)
                    .textSelection(.enabled)
                    .padding(.horizontal, 13).padding(.vertical, 9)
                    .background(RoundedRectangle(cornerRadius: 12).fill(Color.accentColor.opacity(0.14)))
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

/// A change Operator proposes: what changes where, the change as a diff (a message whole), what it
/// does, a red line when it sends data somewhere new, then Operator's note, dimmed; Approve / Deny
/// while it waits, else how it ended. One card, one answer.
struct OperatorChangeCard: View {
    @Environment(AppStore.self) private var store
    let proposal: JSON
    @State private var busy = false

    private var phase: String { proposal["state"].string.isEmpty ? "waiting" : proposal["state"].string }
    private var waiting: Bool { phase == "waiting" }
    private var message: Bool { proposal["kind"].string == "send_message" }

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
                VStack(alignment: .leading, spacing: 3) {
                    Text(c["label"].string.isEmpty ? c["field"].string : c["label"].string)
                        .font(.caption.weight(.medium)).foregroundStyle(.secondary)
                    if message {
                        Text(Self.value(c["after"]))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 10).padding(.vertical, 8)
                            .background(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.accentColor.opacity(0.3)))
                    } else {
                        diff("−", Self.value(c["before"]), .sbRed)
                        diff("+", Self.value(c["after"]), .sbGreen)
                    }
                }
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
        Task { await store.op.answer(id, a); busy = false }
    }
}

/// Operator's health check: one line per area (the server's data, no model text), each with "look into it".
struct OperatorHealthCard: View {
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
