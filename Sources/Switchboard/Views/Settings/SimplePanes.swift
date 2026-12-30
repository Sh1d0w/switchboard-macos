import SwiftUI

// MARK: - Notifications (kept on this Mac)

struct NotificationsPane: View {
    @Environment(AppStore.self) private var store
    @State private var mode = Prefs.notifyMode
    @State private var needsYou = Prefs.notifyNeedsYou
    @State private var finished = Prefs.notifyFinished

    var body: some View {
        Form {
            Section {
                Picker(selection: $mode) {
                    Text("Off").tag("off")
                    Text("Sound only").tag("sound")
                    Text("Sound and notification").tag("both")
                } label: {
                    Text("Notifications")
                    Text("A notification with a short chime, the chime alone, or nothing.")
                }
                .onChange(of: mode) { Prefs.notifyMode = mode }
                Text("Nothing is told about the chat you're looking at while this window is in front. Several things at once make one notification, and one chime. Clicking a notification brings this window forward on that chat, or on Needs you. A notification goes once its question or approval is answered, here or on another device.")
                    .font(.caption).foregroundStyle(.secondary)
            } header: { Text("Notify me") }

            Section("What notifies") {
                Toggle(isOn: $needsYou) {
                    Text("Needs you")
                    Text("Questions and approvals from your agents, sign-ins and automations that couldn't start.")
                }
                .onChange(of: needsYou) { Prefs.notifyNeedsYou = needsYou }
                Toggle(isOn: $finished) {
                    Text("Agent finished")
                    Text("A chat you started finished its turn, and none of its agents is still working.")
                }
                .onChange(of: finished) { Prefs.notifyFinished = finished }
            }
            .disabled(mode == "off")

            Section {
                LabeledContent {
                    Button("Test notification") { store.notifier.test() }.disabled(mode == "off")
                } label: {
                    Text(mode == "off" ? "Notifications are off." : mode == "sound" ? "Plays the chime." : "Shows a notification and plays the chime.")
                }
                if Bundle.main.bundleIdentifier == nil && mode == "both" {
                    Text("Notifications need the app bundle; run from a terminal, only the sound plays.")
                        .font(.caption).foregroundStyle(.sbYellow)
                }
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - Chat

struct ChatSettingsPane: View {
    @Environment(AppStore.self) private var store

    var body: some View {
        @Bindable var store = store
        Form {
            Section("Transcript") {
                Toggle(isOn: $store.showDetails) {
                    Text("Show every tool call and thought")
                    Text("For debugging agents: every step, thought and message between agents. Off, each run is one live line, then a short summary.")
                }
            }
        }
        .formStyle(.grouped)
    }
}
