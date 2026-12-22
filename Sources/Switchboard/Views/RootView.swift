import SwiftUI

struct RootView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.openSettings) private var openSettings
    @State private var columns: NavigationSplitViewVisibility = .all
    @State private var windowSize = CGSize(width: 1280, height: 800)
    private var windowWidth: CGFloat { windowSize.width }

    /// The narrowest the chat may get beside the panels. Narrower, the composer and the split
    /// view disagree on the layout and AppKit re-runs it until it throws (the app quits), so the
    /// panels can't be dragged wider than leaves this much.
    static let chatMinWidth: CGFloat = 500
    static let inspectorMin: CGFloat = 340

    private var inspectorMax: CGFloat {
        let sidebar: CGFloat = columns == .detailOnly ? 0 : 300
        return max(Self.inspectorMin, min(900, windowWidth - sidebar - Self.chatMinWidth))
    }

    /// A dock view shows over the window (an artifact opened then shows in its place).
    private var dockSheetShown: Bool { store.chat != nil && !store.showDashboard && !store.showOperator && !store.showControlRoom && store.dock != nil && store.dock != .overview }

    /// The Overview column shows beside an orchestrator chat only.
    private var overviewShown: Bool {
        store.showOverview && !store.showDashboard && !store.showOperator && !store.showControlRoom && store.chat?.thread?.kind == "orchestrator"
    }

    var body: some View {
        @Bindable var store = store
        Group {
            if store.serverURL == nil && ProcessInfo.processInfo.environment["SB_ADDR"] == nil {
                WelcomeView()
            } else if store.compat.blocked {
                TooOldView()
            } else if let g = store.sec.gate {
                SecurityGateView(gate: g)
            } else {
                main
            }
        }
        .background { SecurityPanelsDriver() }
        .environment(\.openURL, OpenURLAction { url in store.openLink(url); return .handled })
        .overlay { LightboxView() }
        .overlay { VideoEnlargeView() }
        .overlay(alignment: .bottom) { ToastStack() }
        .onAppear { SettingsOpener.action = { openSettings() } }
        .sheet(isPresented: $store.showHelp) { HelpView() }
    }

    @ViewBuilder
    private var main: some View {
        @Bindable var store = store
        NavigationSplitView(columnVisibility: $columns) {
            SidebarView()
                .navigationSplitViewColumnWidth(min: 230, ideal: 290, max: 400)
        } detail: {
            VStack(spacing: 0) {
            GraceBanner()
            ZStack {
                if let gate = firstRunGate {
                    FirstRunCard(gate: gate)
                } else if store.showControlRoom && store.wf.supported {
                    ControlRoomView()
                } else if store.showOperator && store.op.supported {
                    OperatorView()
                } else if store.showDashboard {
                    DashboardView()
                } else if let chat = store.chat {
                    ChatView(chat: chat)
                        .id(chat.threadID)
                } else if let pid = store.currentProjectID, let err = store.mainError[pid], let p = store.project(pid) {
                    ContentUnavailableView {
                        Label(p.name, systemImage: "exclamationmark.triangle")
                    } description: {
                        Text("This project can't start its agent yet: \(err)")
                    } actions: {
                        Button("Open Project Settings") { store.projectSettingsFor = p }
                            .buttonStyle(.borderedProminent)
                        Button("Try Again") { store.openMainChat() }
                    }
                } else {
                    ContentUnavailableView("No chat open", systemImage: "bubble.left.and.bubble.right",
                                           description: Text(store.projects.isEmpty ? "Create a project to start." : "Pick a project in the sidebar."))
                }
            }
            .frame(maxHeight: .infinity)
            }
            // the Overview column: only beside an orchestrator chat
            .inspector(isPresented: Binding(get: { overviewShown }, set: { if !$0 { store.showOverview = false } })) {
                DockOverview()
                    .inspectorColumnWidth(min: Self.inspectorMin, ideal: 420, max: inspectorMax)
            }
        }
        .onGeometryChange(for: CGSize.self) { $0.size } action: { windowSize = $0 }
        // with the panels open, the window keeps room for the sidebar, the chat and the panels
        .frame(minWidth: overviewShown ? 300 + Self.chatMinWidth + Self.inspectorMin : nil)
        // a dock view over the window
        .sheet(item: Binding(get: { store.chat != nil && !store.showDashboard && !store.showOperator && !store.showControlRoom ? store.dock.flatMap { $0 == .overview ? nil : $0 } : nil },
                             set: { v in
                                 guard v == nil, let d = store.dock, DockStore.shared.editHolds != d else { return }
                                 // Esc steps back in the diff first (its comment box, then its cursor)
                                 if DockStore.shared.diffHoldsEsc { DockStore.shared.diffEsc += 1 } else { store.dock = nil }
                             })) { p in
            DockSheet(panel: p, size: DockSheet.size(p, window: windowSize))
        }
        .toolbar { MainToolbar() }
        .sheet(isPresented: $store.showNewProject) { ProjectEditor(project: nil) }
        .sheet(item: $store.palette) { k in PaletteView(kind: k) }
        .sheet(item: $store.projectSettingsFor, onDismiss: { store.projectSettingsSection = nil }) { p in
            ProjectEditor(project: p, section: store.projectSettingsSection ?? .general)
        }
        .sheet(isPresented: $store.showAutomations) { AutomationsView() }
        .sheet(isPresented: $store.showArtifactsBrowser) { ArtifactsBrowser() }
        // an artifact shown in a dock view goes with it (never a second sheet as the first closes)
        .onChange(of: store.dock) { old, new in
            guard let old, old != .overview, new != old, store.openArtifactID != nil else { return }
            if ArtifactViewerModel.shared.holds {
                store.dock = old
                store.toast("Save or cancel the edit (or send the comment) first.")
            } else {
                ArtifactViewerModel.shared.close()
            }
        }
        .onChange(of: store.openThreadID) { _, _ in
            if dockSheetShown, store.openArtifactID != nil, !ArtifactViewerModel.shared.holds { ArtifactViewerModel.shared.close() }
        }
        .sheet(isPresented: Binding(get: { store.openArtifactID != nil && !dockSheetShown }, set: { if !$0 { store.openArtifactID = nil } })) {
            if store.openArtifactKind == "video" {
                // a video gets the room it needs: the window's, less a margin
                ArtifactPanel()
                    .frame(width: max(760, min(1600, windowSize.width - 80)), height: max(560, windowSize.height - 80))
                    .presentationSizing(.fitted)
            } else {
                ArtifactPanel()
                    .frame(minWidth: 720, idealWidth: 960, minHeight: 520, idealHeight: 700)
                    .presentationSizing(.fitted)
            }
        }
        .sheet(isPresented: Binding(get: { store.meshQuestion != nil }, set: { if !$0 { store.meshQuestion = nil } })) {
            MeshConfirmSheet()
        }
    }

    enum Gate { case connecting, model, project }

    private var firstRunGate: Gate? {
        if !store.everLoaded { return .connecting }
        if store.providers.isEmpty { return .model }
        if store.projects.isEmpty { return .project }
        return nil
    }
}

struct MainToolbar: ToolbarContent {
    @Environment(AppStore.self) private var store

    var body: some ToolbarContent {
        @Bindable var store = store
        ToolbarItem(placement: .navigation) {
            Button {
                store.showDashboard.toggle()
            } label: {
                Label("Dashboard", systemImage: store.showDashboard ? "square.grid.2x2.fill" : "square.grid.2x2")
            }
            .help("Dashboard: every project at a glance (⇧⌘H)")
        }
        if store.op.supported {
            ToolbarItem(placement: .navigation) {
                Button {
                    store.showOperator.toggle()
                } label: {
                    Label("Operator", systemImage: store.op.anyRunning ? "headset.circle.fill" : "headset")
                }
                .badge(store.op.waiting)
                .help(store.op.waiting > 0
                      ? "Ask the server's assistant · \(store.op.waiting == 1 ? "1 change waits" : "\(store.op.waiting) changes wait") for you (⇧⌘O)"
                      : "Ask the server's assistant about agents, models and machines (⇧⌘O)")
            }
        }
        if store.wf.supported {
            ToolbarItem(placement: .navigation) {
                Button {
                    store.showControlRoom.toggle()
                } label: {
                    Label("Control Room", systemImage: store.wf.running > 0 ? "point.3.filled.connected.trianglepath.dotted" : "point.3.connected.trianglepath.dotted")
                }
                .badge(store.wf.waiting)
                .help(store.wf.waiting > 0
                      ? "Control Room: workflow runs · \(store.wf.waiting == 1 ? "1 question waits" : "\(store.wf.waiting) questions wait") for you (⇧⌘R)"
                      : "Control Room: workflow runs, their questions and the workflows (⇧⌘R)")
            }
        }
        ToolbarItem(placement: .primaryAction) {
            Button {
                store.showInbox.toggle()
            } label: {
                Label("Needs You", systemImage: store.inbox.isEmpty ? "tray" : "tray.full.fill")
            }
            .badge(store.inbox.count)
            .help(store.inbox.isEmpty ? "Nothing needs you" : (store.inbox.count == 1 ? "1 needs you" : "\(store.inbox.count) need you"))
            .popover(isPresented: $store.showInbox, arrowEdge: .bottom) {
                InboxView().frame(width: 520, height: 600)
            }
        }
        ToolbarItem(placement: .primaryAction) {
            Button { store.showAutomations = true } label: { Label("Automations", systemImage: "calendar.badge.clock") }
                .help("Automations (⇧⌘T)")
        }
        if store.chat?.thread?.kind == "orchestrator" && !store.showDashboard && !store.showOperator && !store.showControlRoom {
            ToolbarItem(placement: .primaryAction) {
                Button { store.showOverview.toggle() } label: { Label("Overview", systemImage: "sidebar.right") }
                    .help(store.showOverview ? "Hide the Overview (⇧⌘L)" : "Show the Overview (⇧⌘L)")
            }
        }
    }
}

struct ToastStack: View {
    @Environment(AppStore.self) private var store
    var body: some View {
        VStack(spacing: 8) {
            ForEach(store.toasts) { t in
                HStack(spacing: 10) {
                    Image(systemName: t.isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                        .foregroundStyle(t.isError ? .sbRed : .sbGreen)
                    Text(t.text).lineLimit(3).textSelection(.enabled)
                    if let a = t.action {
                        Button(a) { t.onAction?() }.buttonStyle(.borderless)
                    }
                }
                .padding(.horizontal, 14).padding(.vertical, 10)
                .glassEffect(.regular, in: .capsule)
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .accessibilityElement(children: .combine)
            }
        }
        .padding(.bottom, 24)
        .animation(.spring(duration: 0.3), value: store.toasts)
    }
}

struct FirstRunCard: View {
    @Environment(AppStore.self) private var store
    @Environment(\.openSettings) private var openSettings
    let gate: RootView.Gate

    var body: some View {
        VStack(spacing: 16) {
            switch gate {
            case .connecting:
                if store.connectionError.isEmpty {
                    ProgressView().controlSize(.large)
                    Text("Connecting to Switchboard…").font(.title2)
                } else {
                    Image(systemName: "bolt.horizontal.circle").font(.system(size: 48)).foregroundStyle(.secondary)
                    Text("Connecting to Switchboard…").font(.title2)
                    Text(store.connectionError).foregroundStyle(.secondary).multilineTextAlignment(.center).textSelection(.enabled)
                        .frame(maxWidth: 460)
                }
                Button("Connect to a Server…") { store.changeServer() }
            case .model:
                Image(systemName: "cpu").font(.system(size: 48)).foregroundStyle(.tint)
                Text("Add your first model").font(.title2)
                Text("Agents need a model provider: Anthropic, OpenAI, Google, OpenRouter, or your own server.")
                    .foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 420)
                Button("Open Settings → Models") { store.settingsPane = "models"; openSettings() }
                    .buttonStyle(.borderedProminent)
            case .project:
                Image(systemName: "folder.badge.plus").font(.system(size: 48)).foregroundStyle(.tint)
                Text("Create your first project").font(.title2)
                Text("A project is a set of repositories with a coordinator that plans the work and hands it to agents.")
                    .foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 420)
                Button("New Project…") { store.showNewProject = true }.buttonStyle(.borderedProminent)
            }
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct TooOldView: View {
    @Environment(AppStore.self) private var store
    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "exclamationmark.arrow.trianglehead.2.clockwise.rotate.90").font(.system(size: 48)).foregroundStyle(.sbOrange)
            if store.compat == .appTooOld {
                Text("This app is too old for this server").font(.title2)
                Text(store.compatMessage.isEmpty ? "Update the app to keep using this server." : store.compatMessage)
                    .foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 460)
            } else {
                Text("This server is too old for this app").font(.title2)
                Text(ServerUpdate.canUpdate(store)
                     ? "Update it from here: the app fetches the signed release, checks it and installs it."
                     : "Update the server on its computer with `swbctl server update`.")
                    .foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 460)
                if ServerUpdate.canUpdate(store) {
                    let u = ServerUpdater.shared
                    Button(u.running ? u.progress : "Update Server") { u.start(store) }
                        .buttonStyle(.borderedProminent).disabled(u.running)
                    if !u.error.isEmpty { Text(u.error).foregroundStyle(.sbRed).font(.callout).frame(maxWidth: 460) }
                }
            }
            Text("Server \(store.whoami["version"].string) · level \(store.whoami["api_min"].string)–\(store.whoami["api"].string); this app speaks level \(APIClient.clientApi)")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Button("Check Again") { Task { await store.checkWhoami() } }
                Button("Change Server…") { store.changeServer() }
            }
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct MeshConfirmSheet: View {
    @Environment(AppStore.self) private var store
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("Plain http", systemImage: "lock.open").font(.headline)
            Text(store.meshQuestion ?? "").fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Change Server…") { store.meshQuestion = nil; store.changeServer() }
                Button("Connect Anyway") { store.confirmMesh() }.buttonStyle(.borderedProminent)
            }
        }
        .padding(24).frame(width: 460)
    }
}
