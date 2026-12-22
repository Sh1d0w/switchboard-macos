import AppKit
import SwiftUI

@main
struct SwitchboardApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @State private var store = AppStore.shared

    var body: some Scene {
        Window("Switchboard", id: "main") {
            RootView()
                .environment(store)
                .tint(.sbAccent)
                .frame(minWidth: 860, minHeight: 560)
        }
        .defaultSize(width: 1280, height: 820)
        .commands { AppCommands(store: store) }

        Settings {
            SettingsView()
                .environment(store)
                .tint(.sbAccent)
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        RemoteShell.ignoreBrokenPipes  // a pipe or socket closed under a write must not end the app
        // SB_APPEARANCE=dark or light: one appearance whatever the system's (screenshots, checks)
        switch ProcessInfo.processInfo.environment["SB_APPEARANCE"] {
        case "dark": NSApp.appearance = NSAppearance(named: .darkAqua)
        case "light": NSApp.appearance = NSAppearance(named: .aqua)
        default: break
        }
        if Bundle.main.bundleIdentifier == nil { NSApp.setActivationPolicy(.regular) }
        NSApp.activate()
        Task { @MainActor in
            AppStore.shared.start()
            await BlobCache.shared.prune()
        }
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

struct AppCommands: Commands {
    let store: AppStore
    @Environment(\.openSettings) private var openSettings

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New Project…") { store.showNewProject = true }
                .keyboardShortcut("n")
                .disabled(store.client == nil)
        }
        CommandGroup(after: .appSettings) {
            Button("Project Settings…") {
                if let p = store.currentProject { store.projectSettingsFor = p }
            }
            .keyboardShortcut(",", modifiers: [.command, .option])
            .disabled(store.currentProject == nil)
        }
        CommandGroup(replacing: .help) {
            Button("Keyboard Shortcuts") { store.showHelp.toggle() }
                .keyboardShortcut("/")
        }
        CommandMenu("Chat") {
            Button("Switch Model…") { store.showModelPicker = true }
                .keyboardShortcut("k")
                .disabled(store.chat == nil)
            Divider()
            Button("Stop") { store.chat?.stop(tree: false) }
                .keyboardShortcut(".")
                .disabled(store.chat == nil)
            Button("Stop with Its Agents") { store.chat?.stop(tree: true) }
                .keyboardShortcut(".", modifiers: [.command, .shift])
                .disabled(store.chat == nil)
            if store.op.supported {
                Divider()
                Button("Ask Operator About This Chat") { if let id = store.chat?.threadID { store.op.askAbout(id) } }
                    .disabled(store.chat == nil || store.showDashboard || store.showOperator || store.showControlRoom)
            }
            Divider()
            Button("Previous Chat") { store.stepChat(-1) }
                .keyboardShortcut(.upArrow, modifiers: [.command, .option])
            Button("Next Chat") { store.stepChat(1) }
                .keyboardShortcut(.downArrow, modifiers: [.command, .option])
            Divider()
            Toggle("Show Every Tool Call and Thought", isOn: Binding(get: { store.showDetails }, set: { store.showDetails = $0 }))
        }
        CommandGroup(after: .sidebar) {
            Button("Go to Coordinator or Agent…") { store.palette = store.palette == .switcher ? nil : .switcher }
                .keyboardShortcut("e")
                .disabled(store.client == nil)
            Button("Project Actions…") { store.palette = store.palette == .actions ? nil : .actions }
                .keyboardShortcut("p")
                .disabled(store.currentProject == nil)
            Divider()
            Button("Dashboard") { store.showDashboard.toggle() }
                .keyboardShortcut("h", modifiers: [.command, .shift])
            Button("Operator") { store.showOperator.toggle() }
                .keyboardShortcut("o", modifiers: [.command, .shift])
                .disabled(!store.op.supported)
            Button("Control Room") { store.showControlRoom.toggle() }
                .keyboardShortcut("r", modifiers: [.command, .shift])
                .disabled(!store.wf.supported)
            Button("Needs You") { store.showInbox.toggle() }
                .keyboardShortcut("i")
            Button("Automations") { store.showAutomations = true }
                .keyboardShortcut("t", modifiers: [.command, .shift])
            Button("Search Artifacts…") { store.showArtifactsBrowser.toggle() }
                .keyboardShortcut("f", modifiers: [.command, .shift])
                .disabled(store.currentProject == nil)
            Divider()
            ForEach(Array(zip(DockPanel.allCases, ["l", "d", "a", "m", "k", "p"])), id: \.0) { panel, key in
                Button(panel.title) {
                    if store.showDashboard || store.showOperator || store.showControlRoom { return }
                    if panel == .overview { store.showOverview.toggle(); return }
                    if panel == .changes, store.dock != .changes, store.chat?.thread?.isCoordinator == true {
                        store.toast("The coordinator doesn't change code itself. Open one of its agents to see what it changed.")
                        return
                    }
                    if let held = DockStore.shared.editHolds, held != panel, store.dock == held {
                        store.toast("Save or cancel the edit first."); return
                    }
                    store.dock = store.dock == panel ? nil : panel
                }
                    .keyboardShortcut(KeyEquivalent(Character(key)), modifiers: [.command, .shift])
                    .disabled(store.chat == nil || (panel == .overview && store.chat?.thread?.kind != "orchestrator"))
            }
            Divider()
        }
    }
}
