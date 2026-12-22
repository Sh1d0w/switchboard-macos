import SwiftUI

/// Keyboard help (SET-003, HelpOverlay.qml): every shortcut the app binds, with the Mac's keys
/// (⌘ where the desktop used Ctrl), and a few lines on how Switchboard works. ⌘/ shows it.
struct HelpView: View {
    @Environment(\.dismiss) private var dismiss

    struct Shortcut: Identifiable {
        let keys: [String]
        let what: String
        var id: String { keys.joined() + what }
    }

    /// The bindings of AppCommands (SwitchboardApp.swift) and the composer's keys.
    static let shortcuts: [(String, [Shortcut])] = [
        ("Chats", [
            Shortcut(keys: ["↩", "⌘↩"], what: "Send message / send now, stopping the agent's current step"),
            Shortcut(keys: ["⇧↩"], what: "New line"),
            Shortcut(keys: ["/"], what: "At the start of a message: an action (/compact, /clear) or one of the project's skills"),
            Shortcut(keys: ["⌘K"], what: "Switch model"),
            Shortcut(keys: ["⌘."], what: "Stop this chat"),
            Shortcut(keys: ["⇧⌘."], what: "Stop chat and its agents"),
            Shortcut(keys: ["⌥⌘↑", "⌥⌘↓"], what: "Previous / next chat"),
        ]),
        ("Panels", [
            Shortcut(keys: ["⇧⌘O"], what: "Operator: ask the server's assistant"),
            Shortcut(keys: ["⌘E"], what: "Go to a coordinator or agent: any project's, filtered as you type"),
            Shortcut(keys: ["⌘P"], what: "The project's and the chat's actions: pull requests, artifacts, memory, skills, settings"),
            Shortcut(keys: ["⇧⌘R"], what: "Control Room: workflow runs, questions and workflows (↑↓ move, Return opens, Esc goes back)"),
            Shortcut(keys: ["⇧⌘L"], what: "Overview panel in the coordinator's chat"),
            Shortcut(keys: ["⇧⌘D"], what: "Changes on the chat's branch"),
            Shortcut(keys: ["⇧⌘A"], what: "Artifacts"),
            Shortcut(keys: ["⇧⌘M"], what: "Project memory"),
            Shortcut(keys: ["⇧⌘K"], what: "Skills"),
            Shortcut(keys: ["⇧⌘P"], what: "Pull requests"),
        ]),
        ("Everywhere", [
            Shortcut(keys: ["⌘I"], what: "Needs you"),
            Shortcut(keys: ["⇧⌘H"], what: "Dashboard: an overview across projects"),
            Shortcut(keys: ["⇧⌘T"], what: "Automations"),
            Shortcut(keys: ["⇧⌘F"], what: "Search and manage artifacts"),
            Shortcut(keys: ["⌘N"], what: "New project"),
            Shortcut(keys: ["⌥⌘,"], what: "Project settings"),
            Shortcut(keys: ["⌘,"], what: "Settings: models, connections, usage, server, machines and chat"),
            Shortcut(keys: ["esc"], what: "Close a dialog or Needs you, or leave the Dashboard"),
            Shortcut(keys: ["⌘/"], what: "This help"),
            Shortcut(keys: ["⌘Q"], what: "Quit"),
        ]),
    ]

    /// Short notes from the concept pages, for someone new.
    static let howItWorks: [(symbol: String, title: String, text: String)] = [
        ("folder", "Projects",
         "A project groups everything for one piece of work: its repositories, its image, variables and secrets, network policy, default model, memory, artifacts and chats."),
        ("person.crop.circle.badge.checkmark", "The coordinator",
         "Each project's main chat plans the work and hands it to agents. It answers what it already knows and delegates everything else."),
        ("cpu", "Agents",
         "An agent is a full chat with its own container, checkout and branch. It keeps a todo list, does its task, checks its work and reports back. Click its card to talk to it directly."),
        ("checkmark.shield", "Pushes and pull requests",
         "Tick “Allow push” or “open PR/MR” on your message to let an agent publish. Without that, it asks with an approval card naming the exact commit; only a click on the card approves."),
        ("tray.full", "Needs you",
         "Questions and approvals from every project wait in Needs you (⌘I). Agents carry on with other work while they wait."),
        ("square.grid.2x2", "Dashboard",
         "Every project at a glance: who is working, what needs you, tasks in flight, machines, automations, pull requests and today's numbers (⇧⌘H)."),
    ]

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Keyboard").font(.title2.bold())
                Spacer()
            }
            .padding(.horizontal, 24).padding(.top, 20).padding(.bottom, 10)
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    ForEach(Self.shortcuts, id: \.0) { section, rows in
                        VStack(alignment: .leading, spacing: 7) {
                            Text(section).font(.headline).foregroundStyle(.secondary)
                            ForEach(rows) { s in
                                HStack(alignment: .firstTextBaseline, spacing: 20) {
                                    HStack(spacing: 4) { ForEach(s.keys, id: \.self) { KeyCap(text: $0) } }
                                        .frame(width: 130, alignment: .leading)
                                    Text(s.what).fixedSize(horizontal: false, vertical: true)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                }
                                .accessibilityElement(children: .combine)
                            }
                        }
                    }
                    Divider()
                    VStack(alignment: .leading, spacing: 12) {
                        Text("How it works").font(.headline).foregroundStyle(.secondary)
                        ForEach(Self.howItWorks, id: \.title) { h in
                            HStack(alignment: .top, spacing: 12) {
                                Image(systemName: h.symbol).foregroundStyle(.tint).frame(width: 22)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(h.title).fontWeight(.semibold)
                                    Text(h.text).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                                }
                            }
                            .accessibilityElement(children: .combine)
                        }
                    }
                }
                .padding(.horizontal, 24).padding(.bottom, 16)
            }
            Divider()
            HStack {
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .buttonStyle(.borderedProminent)
            }
            .padding(16)
        }
        .frame(width: 560, height: 620)
    }
}

/// A key as a key cap.
private struct KeyCap: View {
    let text: String
    var body: some View {
        Text(text)
            .font(.callout.monospaced().weight(.medium))
            .padding(.horizontal, 7).padding(.vertical, 2)
            .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 5))
            .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Color.secondary.opacity(0.3)))
    }
}
