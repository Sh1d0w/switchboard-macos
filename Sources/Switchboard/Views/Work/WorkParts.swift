import SwiftUI

/// How a piece of work looks in every list (the desktop's Ui.workGlyph, workNewsLook, stageLook).
enum WorkLook {
    static func glyph(_ c: WorkCard) -> (symbol: String, tint: Color) {
        switch c.kind {
        case "pending": return ("circle.dashed", .secondary)
        case "alert": return ("exclamationmark.triangle", .sbRed)
        case "automation": return ("calendar.badge.clock", .sbRed)
        case "pull": return ("arrow.triangle.pull", .sbGreen)
        default: break
        }
        if c.group == "needs" { return ("exclamationmark.circle", .sbRed) }
        if !c.error.isEmpty || c.newKind == "checks_failing" || c.newKind == "stopped" { return ("xmark.circle", .sbRed) }
        if !c.pulls.isEmpty, c.pulls.allSatisfy({ $0["state"].string == "merged" }) { return ("arrow.triangle.merge", .sbPurple) }
        if c.checkedBy.contains(where: { $0["state"].string == "failed" }) { return ("xmark.circle", .sbRed) }
        return ("checkmark.circle", c.group == "earlier" ? .secondary : .sbGreen)
    }

    static func stage(_ state: String) -> (symbol: String, tint: Color) {
        switch state {
        case "passed": return ("checkmark.circle", .sbGreen)
        case "not_needed", "skipped": return ("minus.circle", .secondary)
        case "running": return ("arrow.trianglehead.2.clockwise.rotate.90", .sbYellow)
        case "unread": return ("circle.dashed", .sbYellow)
        case "waiting": return ("clock", .secondary)
        case "stale": return ("exclamationmark.circle", .sbYellow)
        case "blocked": return ("nosign", .sbRed)
        case "reported": return ("checkmark.circle", .secondary)
        case "missing": return ("circle.dashed", .secondary)
        default: return ("xmark.circle", .sbRed)
        }
    }

    static func news(_ n: JSON) -> (symbol: String, tint: Color) {
        let st = n["state"].string
        switch n["kind"].string {
        case "question": return ("questionmark.circle", .sbRed)
        case "approval": return ("checkmark.shield", .sbYellow)
        case "stopped", "checks_failing": return ("xmark.circle", .sbRed)
        case "report": return ("checkmark.circle", .sbGreen)
        case "pull_ready": return ("arrow.triangle.merge", .sbGreen)
        case "pull_merged": return ("arrow.triangle.merge", .sbPurple)
        case "pull_closed": return ("xmark.circle", .sbRed)
        case "pull_opened": return ("arrow.triangle.pull", .secondary)
        case "proof": return (st == "video" ? "film" : st == "application" ? "doc.text" : "photo", .sbAccent)
        case "artifact": return ("doc.text", .sbAccent)
        case "check": return st == "pass" ? ("checkmark.circle", .sbGreen) : st == "fail" ? ("xmark.circle", .sbRed) : ("checkmark.circle", .secondary)
        default: return ("circle", .secondary)
        }
    }

    static func inboxTint(_ kind: String) -> Color { kind == "question" ? .sbRed : .sbOrange }
}

/// A stage's state as its icon: running turns, waiting fades slowly.
struct StageIcon: View {
    let state: String
    @Environment(\.accessibilityReduceMotion) private var still
    var body: some View {
        let l = WorkLook.stage(state)
        Image(systemName: l.symbol).foregroundStyle(l.tint)
            .symbolEffect(.rotate, options: .repeat(.continuous), isActive: state == "running" && !still)
            .symbolEffect(.pulse, options: .repeat(.continuous), isActive: state == "waiting" && !still)
    }
}

/// Over a list for a moment after an answer: the answered row leaves and another comes under the
/// pointer, and a double click's second one isn't for it.
@MainActor @Observable final class Settle {
    static let ms = 700
    private(set) var holding = false
    @ObservationIgnored private var task: Task<Void, Never>?
    func hold() {
        holding = true
        task?.cancel()
        task = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(Self.ms))
            if !Task.isCancelled { self?.holding = false }
        }
    }
}

extension AppStore {
    /// One line for a Needs you item.
    func inboxTitle(_ i: InboxItem) -> String { ScreensLogic.inboxTitle(kind: i.kind, bodyText: ArtifactLinks.named(i.bodyText, artifacts), body: i.body) }

    /// Where a server item is settled: the tool's sign-in, or its machine.
    func openServerItem(_ i: InboxItem) {
        if i.kind == "resource" { openMachine(i.body["machine_id"].string); return }
        if let srv = mcpServers.first(where: { $0.id == i.body["server_id"].string }), !srv.projectID.isEmpty, let p = project(srv.projectID) {
            projectSettingsSection = .network
            projectSettingsFor = p
        } else {
            settingsPane = "connections"
            SettingsOpener.open()
        }
    }

    /// What needs the user everywhere: one count for the toolbar, the sidebar and the Dashboard.
    var needsCount: Int { WorkLogic.needsItems(inbox).count + sec.waitingApprovals.count }

    /// A request opens in the app's preview when the server has one, else on its host.
    func openPull(_ pr: JSON, project: String = "") {
        let pid = project.isEmpty ? pr["project_id"].string : project
        let owner = !sec.state.checks || sec.isOwner
        guard whoami["pull_preview"].bool, owner, !pr["repo"].string.isEmpty else {
            if let u = URL(string: pr["url"].string), !pr["url"].string.isEmpty { openLink(u) }
            return
        }
        pullOpen = PullRef(project: pid.isEmpty ? (currentProjectID ?? "") : pid, repo: pr["repo"].string, number: pr["number"].int, row: pr)
    }
}

/// A request opened by itself, over whatever page shows.
struct PullRef: Identifiable, Equatable {
    var project: String
    var repo: String
    var number: Int
    var row: JSON = .null
    var id: String { "\(project)/\(repo)#\(number)" }
}

/// What a piece of work waits for, on its card: a pick answers; anything else opens (an approval
/// always does, so the exact change is seen first). An answer in one's own words is written here.
struct WorkAsk: View {
    @Environment(AppStore.self) private var store
    let item: InboxItem
    var note = ""
    var onNote: (() -> Void)? = nil
    var onOpen: () -> Void
    var onAnswered: () -> Void
    @State private var full = false

    static func picks(_ i: InboxItem) -> [JSON] {
        guard i.kind == "question", !i.ask["network"].exists || i.ask["network"] == .bool(false) else { return [] }
        switch i.ask["kind"].string {
        case "confirm": return [["label": "Yes", "recommended": true], ["label": "No"]]
        case "choice": return i.ask["options"].array.count <= 3 ? i.ask["options"].array : []
        default: return []
        }
    }

    var body: some View {
        let question = item.kind == "question", picks = Self.picks(item)
        let sent = store.answering[item.id]
        VStack(alignment: .leading, spacing: 8) {
            if full {
                NetworkHostLine(ask: item.ask)
                QuestionText(text: item.bodyText, project: item.projectID, weight: .semibold)
                AskCard(inboxID: item.id, ask: item.ask.exists ? item.ask : ["kind": "text", "allow_other": true], pending: true, answer: "", answered: false)
                    .onChange(of: store.answering[item.id]) { _, v in if v != nil { onAnswered() } }
            } else {
                VStack(alignment: .leading, spacing: 2) {
                    Text(store.inboxTitle(item)).fontWeight(.semibold).lineLimit(3).fixedSize(horizontal: false, vertical: true)
                    if !note.isEmpty {
                        Button { (onNote ?? open)() } label: { Text(note).foregroundStyle(.secondary).lineLimit(1) }.buttonStyle(.plain)
                    }
                }
                FlowChips(spacing: 8) {
                    ForEach(Array(picks.enumerated()), id: \.offset) { i, o in
                        let l = o["label"].string
                        let main = picks.contains { $0["recommended"].bool } ? o["recommended"].bool : i == 0
                        Button { answer(l) } label: {
                            HStack(spacing: 5) { if sent == l { ProgressView().controlSize(.mini) }; Text(l).lineLimit(1) }
                        }
                        .modifier(MainButton(on: main))
                        .disabled(sent != nil)
                        .help(o["description"].string)
                    }
                    if !question || picks.isEmpty || item.ask["allow_other"].boolOrNil != false {
                        Button(!question ? ScreensLogic.inboxLook(kind: item.kind).action : picks.isEmpty ? "Answer" : "Something else…") { open() }
                            .disabled(sent != nil)
                    }
                }
                .controlSize(.regular)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.sbRed.opacity(0.07), in: RoundedRectangle(cornerRadius: 10))
        .contentShape(Rectangle())
        .onTapGesture { if !full { open() } }
        .accessibilityElement(children: .contain)
    }

    private struct MainButton: ViewModifier {
        let on: Bool
        func body(content: Content) -> some View { if on { content.buttonStyle(.borderedProminent) } else { content.buttonStyle(.bordered) } }
    }

    private func open() { if item.kind == "question" { full = true } else { onOpen() } }
    private func answer(_ t: String) {
        onAnswered()
        Task { await store.answerInbox(item.id, body: ["text": .string(t)]) }
    }
}

/// A piece of work in a list: a glyph, its title, what came of it and one fact.
struct WorkRow: View {
    let card: WorkCard
    let now: Date
    var chosen = false
    /// Its question isn't under it: the line says what's asked.
    var plain = true
    var onOpen: () -> Void
    @Environment(AppStore.self) private var store
    @State private var hover = false

    var body: some View {
        let ms = Int64(now.timeIntervalSince1970 * 1000)
        let note = WorkLogic.note(card, plain: plain, askTitle: store.inboxTitle), fact = WorkLogic.fact(card, now: ms)
        let g = WorkLook.glyph(card)
        Button(action: onOpen) {
            HStack(alignment: .top, spacing: 10) {
                Group {
                    if card.group == "working" && card.kind != "pending" { StateGlyph(state: .working) } else { Image(systemName: g.symbol).foregroundStyle(g.tint) }
                }
                .frame(width: 18, height: 18)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(verbatim: card.title.isEmpty ? "Untitled" : card.title).fontWeight(.semibold).lineLimit(1)
                        if card.isNew { Circle().fill(Color.sbAccent).frame(width: 7, height: 7).help(WorkLogic.newWord(card.newKind)) }
                    }
                    if !note.isEmpty { Text(verbatim: note).foregroundStyle(.secondary).lineLimit(1) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Text(fact).foregroundStyle(.secondary).monospacedDigit().fixedSize()
            }
            .padding(.horizontal, 10).padding(.vertical, 8)
            .background(chosen ? Color.sbAccent.opacity(0.16) : hover && card.kind != "pending" ? Color.primary.opacity(0.06) : .clear, in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(card.kind == "pending")
        .onHover { hover = $0 }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([card.title, card.isNew ? WorkLogic.newWord(card.newKind) : "", note, fact].filter { !$0.isEmpty }.joined(separator: ", "))
        .accessibilityAddTraits(chosen ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { onOpen() }
    }
}
