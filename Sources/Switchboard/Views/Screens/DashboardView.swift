import SwiftUI

/// The Dashboard (CHAT-011): a card per project, the one that needs the user first, what waits on
/// the server itself, and the feed beside them. Needs you shows everything that waits, in full.
/// It stands in place of the chat; picking a chat, Esc or ⇧⌘H again leaves it.
struct DashboardView: View {
    @Environment(AppStore.self) private var store
    @State private var model = DashboardModel()
    @State private var settle = Settle()
    /// Off only for rendering the page offscreen (an image renderer draws no scroll view's content).
    var scrolls = true
    @State private var width: CGFloat = 1000

    private var work: WorkModel { store.work }

    /// The projects as the server sorts them; one made a moment ago isn't in the answer yet.
    private var projects: [WorkProject] {
        let known = Set(store.projects.map(\.id))
        let list = work.projects.filter { known.contains($0.id) }
        guard work.allLoaded else { return list }
        let have = Set(list.map(\.id))
        return list + store.projects.filter { !have.contains($0.id) }.map { WorkProject(id: $0.id, updated: $0.created) }
    }

    /// Alerts that are a row of their project's card aren't said twice in the feed.
    private var alertRows: Set<String> { Set(work.projects.flatMap { $0.rows.filter { $0.kind == "alert" }.map(\.id) }) }

    var body: some View {
        ZStack {
            if let p = model.piece, !store.needsYou {
                DashPiece(ref: p) { model.piece = nil }.id(p)
            } else {
                VStack(spacing: 0) {
                    bar
                    if store.needsYou { InboxView() } else { all }
                }
            }
        }
        // (as wide as the detail column gives; a new width lands after the window's layout pass:
        // changing the split view's minimum while AppKit updates constraints ended the app)
        .frame(minWidth: 0, maxWidth: .infinity)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { w in
            DispatchQueue.main.async { if width != w { width = w } }
        }
        .accentBackdrop()
        .background {
            Button("Leave the Dashboard") { if model.piece == nil { store.leaveDashboard() } }
                .keyboardShortcut(model.piece == nil ? .cancelAction : nil)
                .opacity(0).frame(width: 0, height: 0).accessibilityHidden(true)
        }
        .onAppear { work.showAll(after: 400) }
        .onDisappear { work.showAll(after: -1) }
        // (again once the store connects or the projects change: the page may show before either)
        .task(id: "\(store.connected)|\(store.whoami.exists)|" + store.projects.map(\.id).joined(separator: ",")) {
            await work.loadAll()
            await model.readUsage(store)
            if !work.allSupported { model.loadTodos(store) }
        }
        .task(id: "\(store.connected)|\(store.whoami["feed"].bool)|\(model.scope)") {
            if store.connected { await store.feed.load(store, scope: model.scope) }
        }
        // the clock, and today's usage, every 30 s (the server sends no event when it meters a request)
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(30))
                if NSApp.windows.contains(where: { $0.isVisible && !$0.isMiniaturized }) {
                    model.now = Date()
                    await model.readUsage(store)
                }
            }
        }
        // a real chat change (a newer update than any seen) re-reads today's usage 1.5 s later
        .task(id: DashboardModel.newestChange(store.threads.values)) {
            let at = DashboardModel.newestChange(store.threads.values), seen = model.chatsAt
            model.chatsAt = max(seen, at)
            guard seen > 0, at > seen else { return }
            try? await Task.sleep(for: .milliseconds(1500))
            if !Task.isCancelled { await model.readUsage(store) }
        }
        .onChange(of: store.threads.count) { if !work.allSupported { model.loadTodos(store) } }
        .navigationTitle("Dashboard").navigationSubtitle("")
    }

    // MARK: The bar

    private var bar: some View {
        let n = store.needsCount
        return HStack(spacing: 16) {
            Text("Dashboard").font(.title.weight(.semibold)).lineLimit(1)
            Spacer()
            if model.todayTokens > 0 && width >= 520 {
                Button(model.todayCost > 0 ? "\(ScreensLogic.fmtCost(model.todayCost)) today" : "\(ScreensLogic.fmtTokens(model.todayTokens)) tokens today") {
                    store.settingsPane = "usage"; SettingsOpener.open()
                }
                .buttonStyle(.borderless).monospacedDigit()
                .help("\(ScreensLogic.fmtTokens(model.todayTokens)) tokens today: open Usage")
            }
            Picker("Show", selection: Binding(get: { store.needsYou }, set: { v in model.piece = nil; store.needsMark = ""; store.needsYou = v })) {
                Text("All").tag(false)
                Text(n > 0 ? "Needs you \(n)" : "Needs you").tag(true)
            }
            .pickerStyle(.segmented).labelsHidden().fixedSize()
        }
        .padding(.horizontal, 24).frame(height: 60)
    }

    // MARK: Every project

    private var feedWanted: Bool { FeedColumn.wanted(store, scope: model.scope, elsewhere: alertRows) }

    @ViewBuilder private var all: some View {
        let beside = feedWanted && width >= 960
        let cards = VStack(alignment: .leading, spacing: 16) {
            if !work.allError.isEmpty { errorLine }
            ServerCard()
            if !work.allLoaded && work.allError.isEmpty { ForEach(0..<3, id: \.self) { _ in skeleton } }
            ForEach(projects) { p in
                DashProject(project: p, now: model.now, onPiece: { model.piece = PieceRef(project: p.id, chat: p.chat, id: $0) }, onAnswered: { settle.hold() })
            }
            if feedWanted && !beside { feed.padding(.top, 8) }
            if store.whoami.exists && !store.whoami["feed"].bool {
                HStack(spacing: 6) {
                    Image(systemName: "info.circle")
                    Text("The feed needs a newer server.")
                    Button("Update in Settings › Server") { store.settingsPane = "server"; SettingsOpener.open() }.buttonStyle(.link)
                }
                .font(.callout).foregroundStyle(.secondary)
            }
        }
        .padding(.leading, 24).padding(.trailing, beside ? 0 : 24).padding(.top, 4).padding(.bottom, 28)
        HStack(alignment: .top, spacing: 0) {
            if scrolls { ScrollView { cards }.allowsHitTesting(!settle.holding) } else { cards }
            if beside {
                if scrolls { ScrollView { feed.padding(.horizontal, 24).padding(.bottom, 28) }.frame(width: 336) } else { feed.padding(.horizontal, 24).frame(width: 336) }
            }
        }
    }

    private var feed: some View { FeedColumn(model: model, elsewhere: alertRows) }

    private var errorLine: some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.circle").foregroundStyle(.sbRed)
            Text("The work couldn't be read: \(work.allError)").frame(maxWidth: .infinity, alignment: .leading).fixedSize(horizontal: false, vertical: true)
            Button("Try Again") { Task { await work.loadAll() } }
        }
    }

    /// The first answer is on its way: cards of the same shape.
    private var skeleton: some View {
        VStack(alignment: .leading, spacing: 14) {
            ForEach([140, 320, 260], id: \.self) { w in Capsule().fill(.quaternary).frame(width: CGFloat(w), height: 10) }
        }
        .padding(18).frame(maxWidth: .infinity, alignment: .leading).cardSurface().accessibilityHidden(true)
    }
}

/// A piece of work opened over the Dashboard: its project, that project's coordinator, its chat.
struct PieceRef: Hashable {
    var project: String
    var chat: String
    var id: String
}

/// A project on the Dashboard: its top pieces of work and how many more it has. A quiet one is a
/// line that says since when.
private struct DashProject: View {
    @Environment(AppStore.self) private var store
    let project: WorkProject
    let now: Date
    var onPiece: (String) -> Void
    var onAnswered: () -> Void

    var body: some View {
        let name = store.project(project.id).map { $0.name.isEmpty ? $0.id : $0.name } ?? project.id
        let quiet = project.rows.isEmpty && project.error.isEmpty
        VStack(alignment: .leading, spacing: 2) {
            HoverRow(action: { store.openProject(project.id) }) {
                Text(verbatim: name).font(quiet ? .body.weight(.semibold) : .title3.weight(.semibold)).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                if quiet { Text(WorkLogic.since(project.updated, now: now)).foregroundStyle(.secondary) }
                Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            }
            if !project.error.isEmpty {
                HStack(spacing: 10) {
                    Image(systemName: "exclamationmark.circle").foregroundStyle(.sbRed)
                    Text("Its work couldn't be read: \(project.error)").frame(maxWidth: .infinity, alignment: .leading).fixedSize(horizontal: false, vertical: true)
                    Button("Try Again") { Task { await store.work.loadAll() } }
                }
                .padding(8)
            }
            ForEach(project.rows, id: \.key) { r in
                DashRowView(card: r, project: project.id, now: now, onOpen: { open(r) }, onAnswered: onAnswered)
            }
            if project.more > 0 {
                HoverRow(action: { store.openProject(project.id) }) {
                    Text("\(project.more) more").foregroundStyle(.secondary).padding(.leading, 28)
                    Spacer()
                }
            }
        }
        .padding(quiet ? 2 : 8)
        .cardSurface()
    }

    /// An agent's piece opens over the Dashboard; anything else where it lives.
    private func open(_ r: WorkCard) {
        switch r.kind {
        case "automation": OnbAutomationsFocus.shared.selectID = r.id; store.showAutomations = true
        case "agent" where store.work.supported && !project.chat.isEmpty: onPiece(r.id)
        default: store.openChat(r.id)
        }
    }
}

/// A row that lights under the pointer and acts on a click.
private struct HoverRow<C: View>: View {
    let action: () -> Void
    @ViewBuilder let content: () -> C
    @State private var hover = false
    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) { content() }
                .padding(.horizontal, 10).padding(.vertical, 9)
                .background(hover ? Color.primary.opacity(0.06) : .clear, in: RoundedRectangle(cornerRadius: 8))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain).onHover { hover = $0 }
    }
}

/// A piece of work on a project's card: what it asks is answered under it, an urgent alert is read
/// under it, and one ready to merge has its way there.
private struct DashRowView: View {
    @Environment(AppStore.self) private var store
    let card: WorkCard
    let project: String
    let now: Date
    var onOpen: () -> Void
    var onAnswered: () -> Void
    @State private var reading = false
    @State private var fetched: FeedItem? = nil

    private var post: FeedItem? { store.feed.items.first { $0.id == card.id } ?? fetched }

    var body: some View {
        let ready = WorkLogic.ready(card), alert = card.kind == "alert"
        VStack(alignment: .leading, spacing: 4) {
            if card.asks.isEmpty {
                HStack(spacing: 8) {
                    WorkRow(card: card, now: now, plain: false) {
                        if alert { read() } else if card.kind == "pull", let p = ready.first ?? card.pulls.first { store.openPull(p, project: project) } else { onOpen() }
                    }
                    if !ready.isEmpty {
                        Button("Review and Merge") { if ready.count == 1 { store.openPull(ready[0], project: project) } else { onOpen() } }
                    }
                    if alert { Button(reading ? "Mark Read" : "Read") { if reading { store.feed.patch(store, card.id, ["read": true]) } else { read() } } }
                }
                .padding(.trailing, !ready.isEmpty || alert ? 8 : 0)
            }
            if reading, let post {
                VStack(alignment: .leading, spacing: 8) {
                    if !post.body.isEmpty { MarkdownView(text: post.body, size: NSFont.systemFontSize, onLink: post.fromOperator ? { _ in } : nil) }
                    if !post.fromOperator && (!post.artifact.isEmpty || !post.url.isEmpty) {
                        Button(post.artifact.isEmpty ? "Open the Link" : "Open the Report") {
                            if !post.artifact.isEmpty { store.selectProjectBehind(project); store.openArtifact(post.artifact) }
                            else if let u = URL(string: post.url) { store.openLink(u) }
                        }
                    }
                }
                .padding(.leading, 38).padding(.trailing, 12).padding(.bottom, 6)
            }
            ForEach(card.asks) { a in
                WorkAsk(item: a, note: card.title, onNote: onOpen, onOpen: { store.openNeeds(a.id) }, onAnswered: onAnswered).padding(.bottom, 4)
            }
            if card.asksTotal > card.asks.count {
                Button("\(card.asksTotal - card.asks.count) more waiting") { store.openNeeds() }.buttonStyle(.link).padding(.leading, 12).padding(.bottom, 4)
            }
        }
    }

    /// The alert's text: from the feed, or read when its page isn't loaded.
    private func read() {
        reading.toggle()
        guard reading, post == nil, let c = store.client else { return }
        Task {
            if let j = try? await c.get("/feed", query: ["project": project, "kinds": "alert", "unread": "1"]) {
                fetched = j["items"].array.first { $0["id"].string == card.id }.map(FeedItem.init)
            }
        }
    }
}

/// The server itself, only while something there waits: other devices' approvals, a tool's
/// sign-in, a refused token rotation.
private struct ServerCard: View {
    @Environment(AppStore.self) private var store
    var body: some View {
        let approvals = store.sec.waitingApprovals, items = WorkLogic.serverItems(store.inbox)
        if !approvals.isEmpty || !items.isEmpty {
            VStack(alignment: .leading, spacing: 2) {
                Text("Server").font(.title3.weight(.semibold)).padding(.horizontal, 10).padding(.vertical, 9)
                ForEach(approvals, id: \.["id"].string) { a in
                    let d = a["device_name"].string, p = a["purpose"].string
                    TimelineView(.periodic(from: .now, by: 1)) { _ in
                        // (what the device says it is, quoted as its words: the panel shows what will run)
                        row("checkmark.shield", p.isEmpty ? "\(d) asks for your approval" : "\(d) asks: “\(p)”",
                            Self.left(a["expires_at"].int64 - store.serverNow) + " left to approve or deny", "Review") { store.sec.reviewApproval(a["id"].string) }
                    }
                }
                ForEach(items) { i in
                    row(ScreensLogic.inboxLook(kind: i.kind).symbol, store.inboxTitle(i),
                        i.kind == "mcp_auth" ? "Its tools fail until then; chats carry on without them" : i.body["text"].string,
                        ScreensLogic.inboxLook(kind: i.kind).action) { store.openServerItem(i) }
                }
            }
            .padding(8).cardSurface()
        }
    }

    static func left(_ ms: Int64) -> String {
        let s = max(0, ms / 1000)
        return "\(s / 60):" + String(format: "%02d", s % 60)
    }

    private func row(_ symbol: String, _ title: String, _ detail: String, _ button: String, _ act: @escaping () -> Void) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: symbol).foregroundStyle(.sbOrange).frame(width: 18, height: 18)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: title).fontWeight(.semibold).lineLimit(1)
                if !detail.isEmpty { Text(verbatim: detail).foregroundStyle(.secondary).lineLimit(1).monospacedDigit() }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button(button, action: act)
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
    }
}

/// A piece of work opened from the Dashboard, over it. It reads the piece's own project, so the
/// open project stays as it is; Back finds the page as it was left.
struct DashPiece: View {
    @Environment(AppStore.self) private var store
    let ref: PieceRef
    var onClose: () -> Void
    @State private var card: WorkCard? = nil
    @State private var since: Int64 = 0
    @State private var sinceAt: Int64 = 0
    @State private var error = ""
    @State private var marked: Int64 = 0
    @State private var reading = false
    @State private var again = false

    var body: some View {
        Group {
            if let card {
                WorkDetail(card: card, since: since, sinceAt: sinceAt, backTitle: "Back to the Dashboard", onBack: close, project: ref.project)
            } else {
                VStack(spacing: 0) {
                    HStack {
                        Button(action: close) { Image(systemName: "chevron.left") }.buttonStyle(.borderless).help("Back to the Dashboard")
                            .accessibilityLabel("Back to the Dashboard").keyboardShortcut(.cancelAction)
                        Spacer()
                    }
                    .padding(20)
                    if error.isEmpty { ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity) } else {
                        ContentUnavailableView {
                            Label("The work couldn't be read", systemImage: "exclamationmark.circle")
                        } description: { Text(error) } actions: { Button("Try Again") { error = ""; Task { await read() } } }
                    }
                }
            }
        }
        .task { await read() }
        .task(id: store.work.moveCount(ref.project)) {
            try? await Task.sleep(for: .milliseconds(150))
            if !Task.isCancelled, card != nil { await read() }
        }
        // an answer takes its question off at once, as in the lists
        .onChange(of: store.inbox.map(\.id)) { old, new in
            let gone = Set(old).subtracting(new)
            if let c = card, c.asks.contains(where: { gone.contains($0.id) }) {
                card = WorkLogic.drop({ gone.contains($0) }, rows: [c], counts: [:]).rows[0]
            }
        }
        .onDisappear { Task { await mark(reread: false) } }  // (what came while it was on screen was seen)
    }

    private func close() { onClose() }

    /// One read at a time, once more for what changed meanwhile.
    private func read() async {
        if reading { again = true; return }
        guard let c = store.client else { return }
        reading = true
        let sentAt = store.changes
        do {
            let j = try await c.get("/projects/\(ref.project)/work", query: ["chat": ref.chat])
            error = ""
            if let x = j["cards"].array.first(where: { $0["id"].string == ref.id }).map(WorkCard.init) {
                let first = card == nil
                if first { since = x.seen; sinceAt = x.seenAt }
                card = WorkLogic.drop({ store.settledSince($0, sentAt) }, rows: [x], counts: [:]).rows[0]
                if first { Task { await mark(reread: true) } }
            } else {  // (no card for it: its chat has it)
                let shown = card != nil
                close()
                if !shown { store.openChat(ref.id) }
            }
        } catch { if !(error is CancellationError) { self.error = error.localizedDescription } }  // (what was read before stays on screen)
        reading = false
        if again { again = false; await read() }
    }

    private func mark(reread: Bool) async {
        guard let c = card, c.through > max(c.seen, marked) else { return }
        marked = c.through
        do { try await WorkModel.postSeen(store, project: ref.project, chat: ref.chat, cards: [c]) } catch {
            marked = 0
            store.toast(error.localizedDescription, error: true)
        }
        if reread { await read() }
    }
}
