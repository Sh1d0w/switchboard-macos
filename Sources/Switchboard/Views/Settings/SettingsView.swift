import SwiftUI

/// The Settings scene (⌘,): its sections in a sidebar, grouped as the desktop's, and the open one
/// on the right. `store.settingsPane` names the section to show ("models", "connections", …).
struct SettingsView: View {
    @Environment(AppStore.self) private var store

    struct Section: Identifiable, Hashable {
        let id: String
        let name: String
        let symbol: String
        let blurb: String
        var color: Color = .gray
    }

    static let agents: [Section] = [
        Section(id: "models", name: "Models", symbol: "cpu", blurb: "Model providers, the models agents use, the advisor and memory search.", color: .sbPurple),
        Section(id: "connections", name: "Connections", symbol: "powerplug", blurb: "Git hosts, outside tools, and which repositories projects may use.", color: .sbGreen),
        Section(id: "websearch", name: "Web search", symbol: "globe", blurb: "How agents search the web. Only the search words leave this server.", color: .sbBlue),
        Section(id: "chat", name: "Chat", symbol: "bubble.left.and.bubble.right", blurb: "How chats look.", color: .sbTeal),
        Section(id: "archived", name: "Archived chats", symbol: "archivebox", blurb: "Every project's: find one to read or bring back, and clear out old ones.", color: .sbBrown),
        Section(id: "notifications", name: "Notifications", symbol: "bell.badge", blurb: "How agents reach you when you're not looking: a notification, a chime, or nothing.", color: .sbRed),
        Section(id: "operator", name: "Operator", symbol: "headset", blurb: "The server's own assistant: its model, its daily cap, and what it may propose.", color: .sbIndigo),
    ]
    static let server: [Section] = [
        Section(id: "security", name: "Security", symbol: "lock.shield", blurb: "Paired devices, confirmations, machine tokens, the vault key and the audit log.", color: .sbRed),
        Section(id: "server", name: "Server", symbol: "server.rack", blurb: "The server this app works with, and its version.", color: .gray),
        Section(id: "machines", name: "Machines", symbol: "desktopcomputer", blurb: "The computers chats run on.", color: .sbIndigo),
        Section(id: "resources", name: "Docker & devices", symbol: "shippingbox", blurb: "What agents run beside their chats: Docker, Android devices and a browser, set up ahead.", color: .sbTeal),
        Section(id: "backups", name: "Backups", symbol: "externaldrive.badge.icloud", blurb: "Encrypted backups of everything on this server, to storage you own.", color: .sbOrange),
        Section(id: "usage", name: "Usage", symbol: "gauge.with.dots.needle.33percent", blurb: "Tokens and cost by account, model and project, and what is known of your plans' limits.", color: .sbPink),
        Section(id: "export", name: "Export", symbol: "square.and.arrow.down", blurb: "Chats as JSON Lines in a zip, to look into what a model did.", color: .sbCyan),
    ]
    static var all: [Section] { agents + server }

    private var selection: Binding<String?> {
        Binding(get: { Self.all.contains { $0.id == store.settingsPane } ? store.settingsPane : "models" },
                set: { if let v = $0 { store.settingsPane = v } })
    }

    var body: some View {
        NavigationSplitView {
            List(selection: selection) {
                SwiftUI.Section("Agents") {
                    // (Operator: a server that has it)
                    ForEach(Self.agents.filter { $0.id != "operator" || store.op.supported }) { s in row(s) }
                }
                SwiftUI.Section("Server") {
                    // (Docker & devices: a server with chat resources)
                    ForEach(Self.server.filter { ($0.id != "resources" || ResourceStore.supported(store.machines)) && ($0.id != "security" || store.sec.state.checks) }) { s in row(s) }
                }
            }
            .navigationSplitViewColumnWidth(min: 190, ideal: 210, max: 260)
            .safeAreaInset(edge: .bottom) {
                Text("Switchboard \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev")")
                    .font(.caption).foregroundStyle(.tertiary).frame(maxWidth: .infinity, alignment: .leading).padding(10)
            }
        } detail: {
            let s = Self.all.first { $0.id == selection.wrappedValue } ?? Self.agents[0]
            Group {
                if store.client == nil {
                    ContentUnavailableView("Not connected", systemImage: "network.slash",
                                           description: Text("Choose a server first: these settings live on it."))
                } else {
                    pane(s.id)
                }
            }
            .navigationTitle(s.name)
            .navigationSubtitle(s.blurb)
            .id(s.id)
        }
        .frame(minWidth: 820, idealWidth: 940, minHeight: 560, idealHeight: 720)
    }

    private func row(_ s: Section) -> some View {
        Label { Text(s.name) } icon: { IconTile(symbol: s.symbol, color: s.color, size: 20) }
            .tag(s.id)
    }

    @ViewBuilder private func pane(_ id: String) -> some View {
        switch id {
        case "connections": ConnectionsPane()
        case "websearch": WebSearchPane()
        case "chat": ChatSettingsPane()
        case "archived": ArchivedPane()
        case "notifications": NotificationsPane()
        case "server": ServerPane()
        case "security": SecurityPane()
        case "machines": MachinesPane()
        case "resources": ResourcesPane()
        case "operator": OperatorPane()
        case "backups": BackupsPane()
        case "usage": UsagePane()
        case "export": ExportPane()
        default: ModelsPane()
        }
    }
}
