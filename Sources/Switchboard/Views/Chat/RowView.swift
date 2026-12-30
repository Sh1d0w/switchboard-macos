import SwiftUI

struct RowView: View {
    let row: Row
    let chat: ChatSession
    var join: (prev: Bool, next: Bool) = (false, false)

    var body: some View {
        switch row.kind {
        case .user: UserBubble(row: row, chat: chat)
        case .assistant: AssistantRow(row: row)
        case .work: WorkRowView(row: row, chat: chat)
        case .tool: ToolRowView(row: row)
        case .reasoning: ReasoningRowView(row: row)
        case .agentMessage: AgentMessageCard(row: row, chat: chat)
        case .system: SystemLine(row: row)
        case .error:
            if row.status.hasPrefix("plan_") { PlanStopRow(row: row) } else { ErrorRow(text: row.text) }
        case .git: GitCard(row: row, chat: chat, joinPrev: join.prev, joinNext: join.next)
        case .artifact: ArtifactCard(row: row)
        case .agentCard: AgentCard(row: row)
        case .consult: ConsultCard(row: row)
        case .question: QuestionCard(row: row, chat: chat)
        case .approval: ApprovalCard(row: row, chat: chat)
        case .media: MediaRow(row: row, chat: chat)
        case .mediaGroup: MediaGroupView(files: row.files)
        case .agentFiles: AgentFilesRow(row: row, chat: chat)
        case .advice: AdviceCard(row: row, chat: chat)
        case .compaction: CompactionLine(row: row)
        case .review: ReviewMessageCard(row: row)
        case .reviewReply: ReviewReplyCard(row: row)
        case .automationRan: AutomationRanRow(row: row)
        case .memoryTidy: MemoryTidyRow(row: row)
        }
    }
}

struct CopyButton: View {
    let text: String
    var label = "Copy message"
    @State private var copied = false
    var body: some View {
        Button {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            copied = true
            Task { try? await Task.sleep(for: .seconds(1.2)); copied = false }
        } label: {
            Image(systemName: copied ? "checkmark" : "doc.on.doc").font(.caption)
        }
        .buttonStyle(.borderless)
        .help(label)
        .accessibilityLabel(label)
    }
}

// MARK: - Messages

struct UserBubble: View {
    @Environment(AppStore.self) private var store
    let row: Row
    let chat: ChatSession
    @State private var hover = false

    var body: some View {
        VStack(alignment: .trailing, spacing: 6) {
            if !row.payload["reply_to"].string.isEmpty {
                Text("Reply on a review comment").font(.caption).foregroundStyle(.secondary)
            }
            if !row.files.isEmpty {
                AttachmentGrid(files: row.files, chat: chat, maxColumns: 3, alignTrailing: true, messageText: row.text)
            }
            if !row.text.isEmpty {
                HStack(alignment: .bottom, spacing: 6) {
                    if hover { CopyButton(text: row.text) }
                    VStack(alignment: .leading, spacing: 4) {
                        if !row.payload["skill"].string.isEmpty {
                            Label("/" + row.payload["skill"].string, systemImage: "wand.and.stars")
                                .font(.caption.weight(.semibold)).foregroundStyle(.tint)
                        }
                        let body = ArtifactLinks.linked(row.text, store.artifacts, plain: { Swatches.plain($0) })
                        if LinkText.hasLinks(body) {
                            LinkText(text: body)
                        } else {
                            Text(body)
                                .textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(.horizontal, 14).padding(.vertical, 9)
                    .background(LinearGradient(colors: [Color.sbAccent.opacity(0.18), Color.sbAccent.opacity(0.11)],
                                               startPoint: .topLeading, endPoint: .bottomTrailing),
                                in: UnevenRoundedRectangle(topLeadingRadius: 18, bottomLeadingRadius: 18, bottomTrailingRadius: 6, topTrailingRadius: 18, style: .continuous))
                }
            }
            if row.queued {
                HStack(spacing: 6) {
                    Label("Queued", systemImage: "clock").font(.caption).foregroundStyle(.secondary)
                    if chat.working {
                        Button { chat.sendNow() } label: { Label("Send now", systemImage: "bolt.fill").font(.caption) }
                            .buttonStyle(.borderedProminent).controlSize(.mini)
                            .help("Stop the agent's current step so it reads your message now")
                    }
                }
            } else if row.reached {
                Label("Reached the agent mid-task", systemImage: "checkmark").font(.caption).foregroundStyle(.secondary)
            }
            if row.payload["via"].string == "operator" {
                // (Operator sent it: a change the user approved)
                Label("via Operator", systemImage: "headset").font(.caption).foregroundStyle(.secondary)
                    .help("Operator sent this message after you approved it")
            }
        }
        .opacity(row.queued ? 0.6 : 1)
        .frame(maxWidth: .infinity, alignment: .trailing)
        .padding(.leading, TranscriptView.column * 0.18)
        .onHover { hover = $0 }
    }
}

struct AssistantRow: View {
    let row: Row
    @State private var hover = false
    @State private var typer: Typer

    init(row: Row) {
        self.row = row
        _typer = State(initialValue: Typer(live: row.streaming))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if typer.live {
                // The reply as it streams: rendered as markdown all along (so nothing changes
                // when it ends), and revealed at an even pace instead of in the chunks it comes in.
                TimelineView(.animation(minimumInterval: 1.0 / 60)) { ctx in
                    MarkdownView(text: typer.text(row.text, streaming: row.streaming, at: ctx.date), cached: false)
                }
            } else {
                MarkdownView(text: row.text)
            }
            HStack { CopyButton(text: row.text) }.opacity(hover && !typer.live ? 1 : 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onHover { hover = $0 }
    }
}

// MARK: - Work rows (tidy)

struct WorkRowView: View {
    @Environment(AppStore.self) private var store
    let row: Row
    let chat: ChatSession

    var body: some View {
        if let w = row.work {
            let key = w.key.isEmpty ? row.id : w.key
            let open = chat.openWork.contains(key)
            let live = !w.done && chat.rows.last?.id == row.id && chat.working
            VStack(alignment: .leading, spacing: 6) {
                Button {
                    withAnimation(.smooth(duration: 0.28)) {
                        if open { chat.openWork.remove(key) } else { chat.openWork.insert(key) }
                    }
                } label: {
                    if live { liveLine(w) } else { doneLine(w, open: open) }
                }
                .buttonStyle(.plain)
                .accessibilityLabel((live ? w.liveStage : w.summary) + (w.caption.isEmpty ? "" : ", " + w.caption))
                .accessibilityValue(open ? "expanded" : "collapsed")
                if live { IndeterminateBar() }
                if open {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(Array(w.log.enumerated()), id: \.offset) { _, e in
                            switch e {
                            case .step(let s): StepLine(step: s)
                            case .note(let text, _): NoteLine(text: text)
                            }
                        }
                    }
                    .padding(.leading, 18)
                    .transition(.opacity.combined(with: .offset(y: -4)))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .clipped()
        }
    }

    private func liveLine(_ w: Row.Work) -> some View {
        TimelineView(.periodic(from: .now, by: 1)) { ctx in
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                if w.caption.isEmpty {
                    // a shell command running now shows what it runs and for how long (CHAT-019)
                    let cmd = chat.command
                    Text(cmd?.stage ?? (w.liveStage.isEmpty ? "Working" : w.liveStage)).fontWeight(.medium).foregroundStyle(.tint)
                        .phaseAnimator([0.55, 1]) { c, o in c.opacity(o) } animation: { _ in .easeInOut(duration: 0.9) }
                    Text(cmd?.subject ?? w.liveSubject).font(.callout.monospaced()).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    if cmd != nil {
                        Text("·  " + chat.commandTime(now: ctx.date)).font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                            .fixedSize().accessibilityIdentifier("commandTime")
                    }
                    Spacer(minLength: 8)
                    Text(stepsTime(w)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                } else {
                    Text(w.caption).lineLimit(1).contentTransition(.opacity)
                    Spacer(minLength: 64)
                    Text("\(w.liveStage)  ·  " + stepsTime(w)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                }
            }
        }
    }

    private func stepsTime(_ w: Row.Work) -> String {
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        let el = Steps.elapsed(max(0, now - (w.start == 0 ? now : w.start)))
        return (w.steps == 1 ? "1 step" : "\(w.steps) steps") + " · " + el
    }

    private func doneLine(_ w: Row.Work, open: Bool) -> some View {
        HStack(spacing: 8) {
            Circle().fill(.tertiary).frame(width: 5, height: 5)
            Text(w.summary).font(.callout).foregroundStyle(.secondary).lineLimit(1)
            if !w.caption.isEmpty && !open {
                Text(w.caption).font(.callout).italic().foregroundStyle(.secondary).opacity(0.85).lineLimit(1)
            }
            Spacer(minLength: 4)
            if w.steps > 0 || !w.notes.isEmpty {
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                    .rotationEffect(.degrees(open ? 90 : 0))
            }
        }
        .contentShape(Rectangle())
    }
}

struct IndeterminateBar: View {
    @State private var x: CGFloat = -0.3
    var body: some View {
        GeometryReader { g in
            Capsule().fill(LinearGradient(colors: [.clear, .sbAccent, .clear], startPoint: .leading, endPoint: .trailing))
                .frame(width: g.size.width * 0.3, height: 2)
                .offset(x: g.size.width * x)
        }
        .frame(height: 2)
        .clipped()
        .onAppear { withAnimation(.linear(duration: 1.4).repeatForever(autoreverses: false)) { x = 1 } }
        .accessibilityHidden(true)
    }
}

struct StepLine: View {
    let step: Row.Step
    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: Self.icon(step.cat)).font(.caption).foregroundStyle(.secondary).frame(width: 16)
            Text(step.stage).font(.callout).foregroundStyle(.secondary)
            if !step.subject.isEmpty { Text(step.subject).font(.callout.monospaced()).lineLimit(1).truncationMode(.middle) }
            if step.running { ProgressView().controlSize(.mini) }
        }
        .frame(height: 20)
        .accessibilityElement(children: .combine)
    }

    static func icon(_ cat: String) -> String {
        switch cat {
        case "read": return "doc.text"
        case "search": return "magnifyingglass"
        case "execute": return "terminal"
        case "edit": return "pencil"
        case "fetch": return "globe"
        case "message": return "bubble.left.and.bubble.right"
        default: return "gearshape"
        }
    }
}

struct NoteLine: View {
    let text: String
    @State private var hover = false
    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            RoundedRectangle(cornerRadius: 1).fill(.quaternary).frame(width: 2)
            MarkdownView(text: text, size: NSFont.systemFontSize)
            if hover { CopyButton(text: text) }
        }
        .fixedSize(horizontal: false, vertical: true)
        .onHover { hover = $0 }
    }
}

// MARK: - Debug rows

struct ToolRowView: View {
    let row: Row
    @State private var open = false
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button { open.toggle() } label: {
                HStack(spacing: 6) {
                    switch row.status {
                    case "running", "pending", "in_progress": ProgressView().controlSize(.mini)
                    case "failed": Image(systemName: "xmark").foregroundStyle(.sbRed)
                    default: Image(systemName: "checkmark").foregroundStyle(.sbGreen)
                    }
                    Image(systemName: StepLine.icon(Steps.category(kind: row.payload["kind"].string, title: row.title))).foregroundStyle(.secondary)
                    Text(row.title.replacingOccurrences(of: "switchboard_", with: "switchboard · ").replacingOccurrences(of: "\n", with: " ⏎ "))
                        .font(.callout.monospaced()).lineLimit(1).truncationMode(.tail)
                    Spacer()
                }
            }
            .buttonStyle(.plain)
            if open {
                ScrollView {
                    Text(row.text.isEmpty ? row.payload["input"].text(pretty: true) : row.text)
                        .font(.caption.monospaced()).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(8)
                }
                .frame(maxHeight: 320)
                .background(.background.secondary, in: RoundedRectangle(cornerRadius: 6))
            }
        }
    }
}

struct ReasoningRowView: View {
    let row: Row
    @State private var open = false
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button { withAnimation(.smooth(duration: 0.28)) { open.toggle() } } label: {
                HStack(spacing: 6) {
                    Image(systemName: "brain").foregroundStyle(.secondary)
                    Text(row.streaming ? "Thinking…" : "Thought").font(.callout.weight(.medium))
                    if !open { Text(String(row.text.prefix(140))).font(.callout).foregroundStyle(.secondary).lineLimit(1) }
                    Spacer()
                }
            }
            .buttonStyle(.plain)
            if open {
                Text(row.text).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                    .transition(.opacity.combined(with: .offset(y: -4)))
            }
        }
        .clipped()
    }
}

// MARK: - Cards

struct AgentMessageCard: View {
    @Environment(AppStore.self) private var store
    let row: Row
    let chat: ChatSession
    @State private var unfolded = false

    var body: some View {
        let p = row.payload
        let from = store.threads[p["from"].string].map(store.chatLabel) ?? "agent"
        let to = store.threads[p["to"].string].map(store.chatLabel) ?? "agent"
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "bubble.left.and.bubble.right").foregroundStyle(.tint)
                Text("\(from) → \(to)" + (p["kind"].string == "report" ? " · report" : "")).font(.callout.weight(.semibold))
                Spacer()
                CopyButton(text: row.text)
            }
            if !p["run_line"].string.isEmpty {
                Label { MarkdownView(text: p["run_line"].string, size: NSFont.smallSystemFontSize) } icon: { Image(systemName: "apple.terminal") }
                    .foregroundStyle(.secondary)
            }
            if !p["files"].strings.isEmpty {
                Label("With " + p["files"].strings.joined(separator: ", "), systemImage: "paperclip").font(.caption).foregroundStyle(.secondary)
            }
            let long = row.text.count >= 400
            MarkdownView(text: row.text)
                .frame(maxHeight: long && !unfolded ? 90 : nil, alignment: .top)
                .clipped()
            if long {
                Button(unfolded ? "Show less" : "Show all") { unfolded.toggle() }.buttonStyle(.link).font(.caption)
            }
            if !row.saidAfter.isEmpty { SaidAfterLine(text: row.saidAfter) }
        }
        .padding(12)
        .background(Color.sbAccent.opacity(0.06), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.sbAccent.opacity(0.2)))
    }
}

struct SaidAfterLine: View {
    let text: String
    @State private var hover = false
    var body: some View {
        HStack(alignment: .top) {
            Text(text.replacingOccurrences(of: "`", with: "").replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "__", with: ""))
                .font(.caption).italic().foregroundStyle(.secondary).textSelection(.enabled)
            if hover { CopyButton(text: text) }
        }
        .onHover { hover = $0 }
    }
}

struct SystemLine: View {
    @Environment(AppStore.self) private var store
    let row: Row

    var body: some View {
        HStack(spacing: 6) {
            Spacer(minLength: 0)
            Image(systemName: icon).foregroundStyle(iconColor).font(.caption)
            (Text(row.title) + Text(row.detail.isEmpty ? "" : " — " + row.detail).foregroundStyle(.tertiary))
                .font(.caption).foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .textSelection(.enabled)
            if row.icon == "deferred", let chat = store.chat, interruptible(chat) {
                // its messages still wait for the command while the chat works: end the step anyway
                Button("Interrupt anyway") { chat.sendNow(anyway: true) }
                    .buttonStyle(.link).font(.caption)
                    .help("Stop the command now: the agent reads your message at once")
            }
            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
        .onTapGesture { if !row.linkThread.isEmpty, store.threads[row.linkThread] != nil { store.openChat(row.linkThread) } }
        .accessibilityElement(children: .combine)
    }

    private func interruptible(_ chat: ChatSession) -> Bool {
        guard chat.working, let q = chat.thread?.queued, !q.isEmpty else { return false }
        return row.payload["events"].array.contains { q.contains($0.int64) }
    }

    private var icon: String {
        switch row.icon {
        case "deferred": return "clock"
        case let k where k.hasPrefix("res:"): return Res.kindIcon(String(k.dropFirst(4)))
        case "spawn": return "plus"
        case "done": return "checkmark.circle"
        case "memory": return "pencil"
        case "handoff": return "arrow.left.arrow.right"
        case "answer": return "arrow.turn.down.left"
        case "warning": return "exclamationmark.triangle.fill"
        case "delete": return "trash"
        case "relay": return "arrow.triangle.branch"
        case "eraser": return "eraser"
        case "refresh": return "arrow.clockwise"
        case "zap": return "bolt.fill"
        case "plug": return "powerplug"
        case "unplug": return "cable.connector.slash"
        case "timer": return "alarm"
        case "clock": return "clock"
        case "skill": return "wand.and.stars"
        case "effort": return "gauge.with.dots.needle.50percent"
        case "calendar": return "calendar.badge.clock"
        default: return "circle.fill"
        }
    }

    private var iconColor: Color {
        switch row.icon {
        case "done": return .sbGreen
        case "warning": return .sbYellow
        default: return .secondary
        }
    }
}

struct ErrorRow: View {
    let text: String
    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.octagon.fill").foregroundStyle(.sbRed)
            Text(text).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(10)
        .background(Color.sbRed.opacity(0.1), in: RoundedRectangle(cornerRadius: 10))
    }
}

/// The ChatGPT plan stopped the chat, until the user does something.
struct PlanStopRow: View {
    @Environment(AppStore.self) private var store
    @Environment(\.openSettings) private var openSettings
    let row: Row
    var body: some View {
        let limit = row.status == "plan_limit"
        let tint: Color = limit ? .sbYellow : .sbRed
        VStack(alignment: .leading, spacing: 8) {
            if limit {
                Label("Usage limit reached", systemImage: "gauge.with.dots.needle.100percent").fontWeight(.semibold)
                Text("Your ChatGPT plan, or the share of it Switchboard may use, has no more room for now. OpenAI doesn't say when that changes. Send a message to carry on.")
                Button("Manage usage", systemImage: "arrow.up.forward.square") { store.openExternal(row.payload["usage_url"].string) }
                    .disabled(row.payload["usage_url"].string.isEmpty)
            } else {
                Text(row.text).textSelection(.enabled)
                // (Settings has no way on for a refusal)
                if row.status == "plan_reconnect" || row.status == "plan_consent" {
                    Button("Open Settings") { store.settingsPane = "models"; openSettings() }
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(12).frame(maxWidth: .infinity, alignment: .leading)
        .background(tint.opacity(0.1), in: RoundedRectangle(cornerRadius: 10))
    }
}

struct CompactionLine: View {
    let row: Row
    @State private var open = false
    var body: some View {
        VStack(spacing: 6) {
            Button { if !row.text.isEmpty { open.toggle() } } label: {
                HStack(spacing: 6) {
                    Image(systemName: "rectangle.compress.vertical")
                    Text(row.title)
                    if !row.text.isEmpty { Image(systemName: open ? "chevron.down" : "chevron.right") }
                }
                .font(.caption).foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .frame(maxWidth: .infinity)
            if open {
                MarkdownView(text: row.text, size: NSFont.systemFontSize)
                    .padding(12).background(.background.secondary, in: RoundedRectangle(cornerRadius: 10))
            }
        }
    }
}

/// A pushed branch or an opened pull request: one line, how the request stands (pr_status).
/// Rows next to each other form one card. #number title · by the agent · state chips · links.
struct GitCard: View {
    @Environment(AppStore.self) private var store
    let row: Row
    let chat: ChatSession
    var joinPrev = false
    var joinNext = false
    @State private var hover = false

    var body: some View {
        let p = row.payload
        let status = p["status"].exists ? p["status"] : p
        let isPR = p["number"].exists
        let url = URL(string: p["url"].string).flatMap { p["url"].string.isEmpty ? nil : $0 }
        let title = isPR && !p["title"].string.isEmpty ? p["title"].string : row.title
        let by = chat.isMain && !row.linkThread.isEmpty ? (store.threads[row.linkThread].map(store.chatLabel) ?? "an agent") : ""
        let r: CGFloat = 10
        let shape = UnevenRoundedRectangle(topLeadingRadius: joinPrev ? 0 : r, bottomLeadingRadius: joinNext ? 0 : r,
                                           bottomTrailingRadius: joinNext ? 0 : r, topTrailingRadius: joinPrev ? 0 : r, style: .continuous)
        HStack(spacing: 9) {
            Image(systemName: isPR ? PRStatusChips.icon(status["state"].string) : "icloud.and.arrow.up")
                .font(.system(size: 14)).foregroundStyle(isPR ? PRStatusChips.color(status["state"].string) : Color.sbAccent)
            if isPR && !p["number"].string.isEmpty || p["number"].int > 0 {
                Text("#\(p["number"].int > 0 ? String(p["number"].int) : p["number"].string)").foregroundStyle(.secondary).monospacedDigit()
            }
            Text(title).fontWeight(.medium).lineLimit(1).truncationMode(.tail).layoutPriority(1)
            if !by.isEmpty {
                Button { store.openChat(row.linkThread) } label: { Text("by \(by)").lineLimit(1) }
                    .buttonStyle(.link).font(.caption).foregroundStyle(.secondary)
                    .help("Open \(by)")
            }
            Spacer(minLength: 4)
            if isPR { PRStatusChips(pr: status).fixedSize() }
            if let url {
                CopyButton(text: url.absoluteString, label: "Copy link").opacity(hover ? 1 : 0)
                Image(systemName: "arrow.up.right.square").foregroundStyle(hover ? Color.sbAccent : .secondary)
            }
        }
        .padding(.horizontal, 12).frame(minHeight: 40)
        .background(.background.secondary, in: shape)
        .overlay(shape.strokeBorder(.quaternary))
        .contentShape(shape)
        .onTapGesture { if let url { store.openLink(url) } }
        .onHover { hover = $0 }
        .help([isPR ? p["repo"].string : "", p["url"].string].filter { !$0.isEmpty }.joined(separator: "\n"))
        .accessibilityElement(children: .contain)
        .accessibilityLabel((isPR ? "Pull request " : "") + title)
    }
}

struct PRStatusChips: View {
    let pr: JSON
    var body: some View {
        HStack(spacing: 6) {
            chip(pr["draft"].bool ? "draft" : pr["state"].string, Self.color(pr["state"].string))
            switch pr["checks"].string {
            case "passing": chip("checks pass", .sbGreen)
            case "failing": chip("checks fail", .sbRed)
            case "pending": chip("checks running", .sbYellow)
            default: EmptyView()
            }
            if pr["conflict"].bool { chip("conflict", .sbRed) }
            if pr["changes_requested"].bool { chip("changes requested", .sbOrange) }
            else if pr["reviews"].int > 0 { chip(pr["reviews"].int == 1 ? "1 review" : "\(pr["reviews"].int) reviews", .secondary) }
        }
    }

    func chip(_ s: String, _ c: Color) -> some View {
        Text(s).font(.caption2.weight(.medium)).padding(.horizontal, 6).padding(.vertical, 2)
            .background(c.opacity(0.15), in: .capsule).foregroundStyle(c)
    }

    static func icon(_ state: String) -> String {
        switch state {
        case "merged": return "arrow.triangle.merge"
        case "closed": return "xmark.circle"
        default: return "arrow.triangle.pull"
        }
    }
    static func color(_ state: String) -> Color {
        switch state {
        case "merged": return .sbPurple
        case "closed": return .sbRed
        default: return .sbGreen
        }
    }
}

struct ArtifactCard: View {
    @Environment(AppStore.self) private var store
    let row: Row
    var body: some View {
        if row.payload["kind"].string == "video" { VideoCard(row: row) } else { fileCard }
    }

    private var fileCard: some View {
        let p = row.payload
        return Button { if !row.deleted { store.openArtifact(p["id"].string) } } label: {
            HStack(spacing: 10) {
                Image(systemName: ArtifactKind.symbol(p["kind"].string)).font(.title3).foregroundStyle(.tint).frame(width: 28)
                VStack(alignment: .leading, spacing: 2) {
                    Text(row.title).fontWeight(.semibold).lineLimit(1)
                    Text("\(p["kind"].string) · version \(p["version"].int) · \(row.deleted ? "deleted" : (p["action"].string == "created" ? "new" : "updated"))")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: "chevron.right").foregroundStyle(.tertiary)
            }
            .padding(12)
            .background(.background.secondary, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.quaternary))
            .opacity(row.deleted ? 0.5 : 1)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Artifact \(row.title)")
    }
}

enum ArtifactKind {
    static func symbol(_ kind: String) -> String {
        switch kind {
        case "plan": return "list.bullet.clipboard"
        case "markdown": return "doc.text"
        case "code": return "chevron.left.forwardslash.chevron.right"
        case "html": return "globe"
        case "mermaid": return "point.3.connected.trianglepath.dotted"
        case "video": return "film"
        default: return "doc"
        }
    }
}

/// An agent this chat started: one line, its state live; opens its chat. State · title · what it's
/// at (working: steps and the current one; reported: by which model; needs you: the badge). The
/// task, model and price are in its tip.
struct AgentCard: View {
    @Environment(AppStore.self) private var store
    let row: Row
    @State private var hover = false

    var body: some View {
        let id = row.linkThread
        let t = store.threads[id]
        let st = t.map(store.stateOf) ?? .idle
        let p = row.payload
        let busy = st == .working || st == .starting
        let needs = st == .needs
        let finished = (row.status == "reported" || row.status == "done") && !busy && !needs
        let meta = Self.meta(busy: busy, finished: finished, needs: needs, status: row.status,
                             todos: (store.todos[id] ?? []).map { ($0.isDone, $0.status == "in_progress" ? $0.content : nil) }, activity: store.activity[id],
                             model: p["model"].string.isEmpty ? "" : store.modelLabel(p["model"].string))
        let canDone = hover && !busy && row.status != "done" && t.map { !$0.isWorking && $0.doneBy.isEmpty } == true
        HStack(spacing: 9) {
            StateGlyph(state: finished ? .done : st)
            Text(t?.title.isEmpty == false ? t!.title : row.title).fontWeight(.semibold).lineLimit(1).truncationMode(.tail)
            if !grantWords(p).isEmpty {
                Text(grantWords(p) + " allowed").font(.caption2.weight(.medium)).padding(.horizontal, 6).padding(.vertical, 2)
                    .background(Color.sbYellow.opacity(0.2), in: .capsule)
                    .help("Your message allowed this, so it happens without asking (on this agent's own branch only)")
            }
            Spacer(minLength: 4)
            if canDone {
                Button("Mark Done") { store.markDone(id) }.controlSize(.small)
                    .help("Archive this agent with its agents and free their containers and files. Its transcript, artifacts and committed branch stay.")
            } else if !meta.isEmpty {
                Text(meta).font(.caption).foregroundStyle(finished ? Color.sbGreen : .secondary).lineLimit(1).truncationMode(.tail)
            }
            if needs { StatusCapsule(text: "Needs you", color: .sbRed, symbol: "exclamationmark", filled: true) }
        }
        .padding(.horizontal, 12).frame(height: 40)
        .cardSurface(radius: 10, tint: needs ? .sbRed : busy ? .sbAccent : nil,
                     stroke: needs ? Color.sbRed.opacity(0.55) : busy ? Color.sbAccent.opacity(0.5) : nil)
        .contentShape(Rectangle())
        .onTapGesture { store.openChat(id) }
        .onHover { hover = $0 }
        .help([row.text, subtitle(p)].filter { !$0.isEmpty }.joined(separator: "\n"))
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }

    /// What it's at: working, its steps and the current one; finished, done or reported and by
    /// which model; else the model (nothing while it needs you: the badge says it).
    static func meta(busy: Bool, finished: Bool, needs: Bool, status: String, todos: [(done: Bool, current: String?)],
                     activity: (stage: String, subject: String)?, model: String) -> String {
        if busy {
            let done = todos.filter { $0.done }.count
            var cur = todos.compactMap { $0.current }.first ?? ""
            if cur.isEmpty, let a = activity { cur = a.subject.isEmpty ? a.stage : a.stage + " " + a.subject }
            let steps = todos.isEmpty ? "" : "\(done)/\(todos.count)"
            return [steps, cur].filter { !$0.isEmpty }.joined(separator: " · ")
        }
        if finished { return (status == "done" ? "done" : "reported") + (model.isEmpty ? "" : " · \(model)") }
        return needs ? "" : model
    }

    /// A symbol for what an agent does, from its role.
    static func symbol(_ role: String) -> String {
        switch role.lowercased() {
        case "frontend", "ui", "design": return "paintbrush.pointed.fill"
        case "backend", "api", "server": return "server.rack"
        case "tests", "qa", "testing": return "checkmark.seal.fill"
        case "ios", "android", "mobile": return "iphone"
        case "infra", "devops", "ops": return "cloud.fill"
        case "docs", "writer": return "doc.text.fill"
        case "reviewer", "review": return "eye.fill"
        default: return "cpu"
        }
    }

    private func subtitle(_ p: JSON) -> String {
        let role = p["role"].string
        var parts = ["Agent"]
        if !role.isEmpty && role != "agent" && role != "helper" { parts.append(role) }
        if !p["model"].string.isEmpty { parts.append(store.modelLabel(p["model"].string)) }
        if !p["price"].string.isEmpty { parts.append(p["price"].string.replacingOccurrences(of: " per M tokens", with: "/M")) }
        return parts.joined(separator: " · ")
    }

    private func grantWords(_ p: JSON) -> String {
        let push = p["grant"]["push"].bool, pr = p["grant"]["pr"].bool
        return push && pr ? "push, PR" : pr ? "PR" : push ? "push" : ""
    }
}

struct ConsultCard: View {
    @Environment(AppStore.self) private var store
    let row: Row
    @State private var ending = false

    var body: some View {
        let p = row.payload
        let child = row.linkThread
        let ended = row.status == "ended"
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "bubble.left.and.bubble.right").font(.title3).foregroundStyle(.tint)
            VStack(alignment: .leading, spacing: 4) {
                Text("\(Self.name(p["stage"].string)) · \(p["label"].string.isEmpty ? store.modelLabel(p["model"].string) : p["label"].string)")
                    .fontWeight(.semibold)
                if !row.title.isEmpty { Text(row.title).font(.callout).lineLimit(2) }
                stateLine(p)
                if let changed = Self.changed(p) {
                    Text(changed).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
                if let ack = Self.ack(p) {
                    Text(ack).font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 8)
            if !ended {
                HStack(spacing: 6) {
                    Button("End") {
                        ending = true
                        Task {
                            do { _ = try await store.api().call("POST", "/threads/\(child)/end-consult") }
                            catch { store.toast(error.localizedDescription, error: true) }
                            ending = false
                        }
                    }
                    .disabled(ending)
                    Button("Open") { store.openChat(child) }
                        .disabled(store.threads[child] == nil)
                }
                .controlSize(.small)
            }
        }
        .padding(12)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 12))
        .contentShape(Rectangle())
        .onTapGesture { if store.threads[child] != nil { store.openChat(child) } }
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder private func stateLine(_ p: JSON) -> some View {
        switch row.status {
        case "handover":
            HStack(spacing: 6) {
                ProgressView().controlSize(.mini)
                Text("Waiting for this chat to hand it over")
            }
            .font(.callout).foregroundStyle(.secondary)
        case "working":
            VStack(alignment: .leading, spacing: 2) {
                if p["handover"].string == "record" {
                    Text("Started on Switchboard's record of this chat: \(p["why"].string)")
                        .font(.callout).foregroundStyle(.secondary)
                }
                if let t = store.threads[row.linkThread] {
                    let st = store.stateOf(t)
                    HStack(spacing: 6) { StateGlyph(state: st); Text(st.word) }
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
        default:
            let verdict = p["verdict"].string
            HStack(spacing: 5) {
                if verdict == "pass" || verdict == "fail" { Image(systemName: verdict == "pass" ? "checkmark.circle.fill" : "xmark.circle.fill") }
                Text(Self.stateWords(row.status, p))
            }
            .font(.callout).foregroundStyle(verdict == "pass" ? Color.sbGreen : verdict == "fail" ? .sbRed : .secondary)
        }
    }

    /// A stage agent's name, else a consult's.
    nonisolated static func name(_ stage: String) -> String {
        ["planner": "Planner", "tester": "Tester", "reviewer": "Reviewer"][stage] ?? "Consult agent"
    }
    private nonisolated static func said(_ p: JSON) -> String { p["verdict"].string == "pass" ? "Passed" : p["verdict"].string == "fail" ? "Failed" : "Reported back" }

    nonisolated static func stateWords(_ state: String, _ p: JSON) -> String {
        switch state {
        case "reported": return said(p)
        case "ended":
            let freed = p["left"].int < 0 ? "not confirmed it all stopped yet" : "everything of it freed"
            if p["outcome"].string == "finished" { return said(p) + " · ended, " + freed }
            let why = p["why"].string
            return (why.isEmpty ? "Ended" : "Ended: " + why) + " · " + freed
        default: return state
        }
    }

    /// "Changed: a, b" (at most 6, then "and N more").
    static func changed(_ p: JSON) -> String? {
        var files: [String] = []
        for f in p["edited"].strings + p["ran"].strings where !files.contains(f) { files.append(f) }
        guard !files.isEmpty else { return nil }
        var s = "Changed: " + files.prefix(6).joined(separator: ", ")
        if files.count > 6 { s += " and \(files.count - 6) more" }
        return s
    }

    static func ack(_ p: JSON) -> String? {
        let words = ["adopted": "Adopted", "partly": "Partly adopted", "declined": "Declined"]
        guard let w = words[p["ack"].string] else { return nil }
        let note = p["ackNote"].string
        return note.isEmpty ? w : w + ": " + note
    }
}

struct AdviceCard: View {
    @Environment(AppStore.self) private var store
    let row: Row
    let chat: ChatSession
    var body: some View {
        let p = row.payload
        let key = "\(chat.threadID):\(row.eventID)"
        let all = store.openAdvice.contains(key)
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: "sparkles").foregroundStyle(.sbPurple)
                Text(p["situation"].string == "stuck" ? "Consulted the advisor: stuck" : p["situation"].string == "asked" ? "Consulted the advisor, as asked" : "Consulted the advisor on its plan")
                    .fontWeight(.semibold)
                Spacer()
                Text("\(store.modelLabel(p["model"].string)) · \(String(format: "%.0f", Double(p["ms"].int) / 1000)) s").font(.caption).foregroundStyle(.secondary)
            }
            if !p["question"].string.isEmpty { Text(p["question"].string).italic().lineLimit(all ? nil : 2).foregroundStyle(.secondary) }
            MarkdownView(text: row.text).frame(maxHeight: all ? nil : 96, alignment: .top).clipped()
            if row.text.count > 300 { Button(all ? "Show less" : "Show all advice") {
                if all { store.openAdvice.remove(key) } else { store.openAdvice.insert(key) }
            }.buttonStyle(.link).font(.caption) }
        }
        .padding(12)
        .background(Color.sbPurple.opacity(0.06), in: RoundedRectangle(cornerRadius: 12))
    }
}

struct AutomationRanRow: View {
    @Environment(AppStore.self) private var store
    let row: Row
    @State private var busy = false
    @State private var done = ""  // "Resumed" or "Restored, paused", once clicked

    private var automationID: String { row.payload["automation"]["id"].stringOrNil ?? row.payload["automation"].string }
    private var live: Automation? { store.automations.first { $0.id == automationID } }

    private func act(_ f: @escaping () async throws -> String) {
        busy = true
        Task {
            defer { busy = false }
            do { done = try await f(); await store.loadAutomations() }
            catch { store.toast(error.localizedDescription, error: true) }
        }
    }

    private func openAutomation() {
        if live != nil { OnbAutomationsFocus.shared.selectID = automationID }
        store.showAutomations = true
    }
    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "calendar.badge.clock").foregroundStyle(.tint)
            Button(row.title) { openAutomation() }.buttonStyle(.link)
            if !row.payload["reason"].string.isEmpty && (row.status == "paused" || row.status == "deleted") {
                Text("— " + row.payload["reason"].string).foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer()
            if !done.isEmpty {
                Text(done).foregroundStyle(.secondary)
            } else if row.status == "paused" {
                // only while it's still paused (resumed since, or deleted: nothing to do)
                if let live, !live.enabled {
                    Button("Resume") {
                        act { _ = try await store.client?.call("PATCH", "/automations/\(live.id)", body: ["enabled": true]); return "Resumed" }
                    }.controlSize(.small).disabled(busy)
                }
            } else if row.status == "deleted" {
                // only while it's still gone; it comes back paused
                if live == nil {
                    Button("Restore") {
                        act { _ = try await store.client?.call("POST", "/automations/restore", body: ["definition": row.payload["automation"]]); return "Restored, paused" }
                    }.controlSize(.small).disabled(busy)
                }
            } else if store.threads[row.linkThread] != nil {
                Button("Open Chat") { store.openChat(row.linkThread) }.controlSize(.small)
            }
        }
        .font(.callout)
    }
}

struct MemoryTidyRow: View {
    @Environment(AppStore.self) private var store
    let row: Row
    @State private var open = false
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Image(systemName: "brain").foregroundStyle(.tint)
                Text(row.title).font(.callout)
                if row.status == "reverted" { Text("· undone").font(.caption).foregroundStyle(.secondary) }
                Spacer()
                if !row.detail.isEmpty { Button(open ? "Hide changes" : "Show changes") { open.toggle() }.buttonStyle(.link).font(.caption) }
            }
            if open {
                ScrollView(.horizontal) {
                    Text(row.detail).font(.caption.monospaced()).textSelection(.enabled).padding(8)
                }
                .background(.background.secondary, in: RoundedRectangle(cornerRadius: 8))
            }
        }
    }
}

struct ReviewMessageCard: View {
    let row: Row
    var body: some View {
        let comments = row.payload["review"]["comments"].array
        VStack(alignment: .leading, spacing: 6) {
            Label("Code review · \(comments.count == 1 ? "1 comment" : "\(comments.count) comments")", systemImage: "text.bubble")
                .fontWeight(.semibold)
            if !row.text.isEmpty { Text(row.text).textSelection(.enabled) }
            ForEach(Array(comments.enumerated()), id: \.offset) { _, c in
                VStack(alignment: .leading, spacing: 2) {
                    ReviewLineLink(comment: c).font(.caption.monospaced())
                    Text(c["text"].string).font(.callout).lineLimit(4)
                }
            }
        }
        .padding(12)
        .background(Color.sbAccent.opacity(0.1), in: RoundedRectangle(cornerRadius: 14))
        .frame(maxWidth: TranscriptView.column * 0.82, alignment: .leading)
        .frame(maxWidth: .infinity, alignment: .trailing)
    }
}

/// A review comment's "path:line": opens the repository's request on that line.
struct ReviewLineLink: View {
    @Environment(AppStore.self) private var store
    let comment: JSON
    var body: some View {
        Button { DockStore.shared.openLine(store, comment) } label: {
            Text(verbatim: "\(comment["path"].string):\(comment["line_end"].int)").foregroundStyle(.tint)
        }
        .buttonStyle(.plain).disabled(comment["repo"].string.isEmpty)
    }
}

struct ReviewReplyCard: View {
    let row: Row
    var body: some View {
        let p = row.payload
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Replied on").foregroundStyle(.secondary)
                ReviewLineLink(comment: p).font(.callout.monospaced())
                if p["resolved"].bool { Text("Resolved").font(.caption).foregroundStyle(.sbGreen) }
            }
            if !p["about"].string.isEmpty {
                Text(p["about"].string.split(separator: "\n").first.map(String.init) ?? "").italic().foregroundStyle(.secondary).lineLimit(1)
            }
            MarkdownView(text: row.text)
        }
    }
}

/// Reveals a streaming reply at an even pace: the text arrives in uneven chunks, so each frame
/// shows a little more of it, faster when far behind, and stops once it has caught up with the
/// finished message.
@Observable @MainActor
final class Typer {
    /// Still revealing. A row that was already finished when first drawn never is.
    var live: Bool
    @ObservationIgnored private var shown: Double = 0
    @ObservationIgnored private var last: Date? = nil
    @ObservationIgnored private var ending = false

    init(live: Bool) { self.live = live }

    /// Characters a second: a steady floor, and enough to close a backlog in about a third of
    /// a second, so the text never trails far behind what has arrived.
    nonisolated static func speed(backlog: Double) -> Double { max(90, backlog * 3) }

    func text(_ target: String, streaming: Bool, at now: Date) -> String {
        let total = Double(target.count)
        let dt = min(0.1, last.map { now.timeIntervalSince($0) } ?? 0)
        last = now
        shown = min(total, shown + Self.speed(backlog: total - shown) * dt)
        if !streaming && shown >= total && !ending {
            ending = true
            Task { @MainActor in self.live = false }
        }
        return shown >= total ? target : String(target.prefix(Int(shown)))
    }
}
