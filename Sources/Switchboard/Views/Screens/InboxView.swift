import SwiftUI

/// Needs you (NOTIF-001): everything agents are waiting on, across projects, answered here
/// with the same cards the chat shows (InboxPopup.qml). Shown in a popover from the toolbar.
struct InboxView: View {
    @Environment(AppStore.self) private var store

    /// The items by project, in the server's order (newest first); projects in the order
    /// their newest item came. An item whose project is gone goes under "Other".
    private var groups: [(id: String, name: String, items: [InboxItem])] {
        var order: [String] = []
        var by: [String: [InboxItem]] = [:]
        for it in store.inbox {
            let key = store.project(it.projectID) == nil ? "" : it.projectID
            if by[key] == nil { order.append(key) }
            by[key, default: []].append(it)
        }
        return order.map { k in (k, k.isEmpty ? "Other" : (store.project(k)?.name ?? k), by[k] ?? []) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Needs you").font(.title2.bold())
                Text(store.inbox.isEmpty ? "Nothing is waiting for you."
                     : "Questions and approvals from your agents. They carry on with other work while they wait.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 18).padding(.top, 16).padding(.bottom, 12)
            Divider()
            if store.inbox.isEmpty {
                ContentUnavailableView("Nothing needs you", systemImage: "checkmark.circle",
                                       description: Text("Questions and approvals from your agents show up here."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 14) {
                        ForEach(groups, id: \.id) { g in
                            HStack(spacing: 8) {
                                if g.id.isEmpty { Image(systemName: "tray").foregroundStyle(.secondary) } else { Monogram(name: g.name, size: 20) }
                                Text(g.name).font(.headline)
                                CountBadge(count: g.items.count, color: .sbRed)
                                Spacer()
                            }
                            .padding(.top, 6)
                            ForEach(g.items) { item in InboxEntry(item: item).id(item.id) }
                        }
                    }
                    .padding(.horizontal, 16).padding(.vertical, 12)
                }
            }
        }
        .task { await store.loadInbox() }
    }
}

/// One item: what it is and where it came from (a link to its chat), then its card.
private struct InboxEntry: View {
    @Environment(AppStore.self) private var store
    let item: InboxItem

    var body: some View {
        let form = ScreensLogic.inboxForm(kind: item.kind, action: item.action)
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(ScreensLogic.kindWord(kind: item.kind, action: item.action))
                    .font(.callout.weight(.semibold)).foregroundStyle(.sbOrange)
                if let t = store.threads[item.threadID] {
                    Button {
                        open(t.id)
                    } label: {
                        Label(store.chatLabel(t), systemImage: "arrow.up.forward.square").lineLimit(1)
                    }
                    .buttonStyle(.link)
                    .help("Open the chat")
                }
                Spacer()
                Text(Steps.ago(item.created)).font(.caption.monospaced()).foregroundStyle(.secondary)
            }
            card(form)
        }
    }

    @ViewBuilder
    private func card(_ form: ScreensLogic.InboxForm) -> some View {
        let b = item.body
        switch form {
        case .question:
            VStack(alignment: .leading, spacing: 10) {
                NetworkHostLine(ask: item.ask)
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "questionmark.bubble.fill").foregroundStyle(.tint)
                    Text(item.bodyText).fontWeight(.medium).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                }
                AskCard(inboxID: item.id, ask: item.ask.exists ? item.ask : ["kind": "text", "allow_other": true],
                        pending: true, answer: "", answered: false)
            }
            .padding(14)
            .background(Color.sbAccent.opacity(0.07), in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.sbAccent.opacity(0.5)))
        case .git:
            GitApprovalCard(body: b, inboxID: item.id, pending: true, status: "pending")
        case .mcp:
            VStack(alignment: .leading, spacing: 8) {
                Text("Approve \(b["server_name"].string): \(b["title"].string.isEmpty ? b["tool"].string : b["title"].string)")
                    .fontWeight(.medium).fixedSize(horizontal: false, vertical: true)
                McpApprovalCard(body: b, inboxID: item.id, pending: true, status: "pending")
            }
        case .skill:
            SkillApprovalCard(body: b, inboxID: item.id, pending: true, status: "pending")
        case .workflowSave:
            WorkflowApprovalCard(meta: b, inboxID: item.id, pending: true, status: "pending", inInbox: true,
                                 onOpenChat: store.threads[item.threadID] == nil ? nil : { open(item.threadID) })
        case .automationSave:
            Notice(tint: .sbPurple, symbol: "calendar.badge.clock",
                   title: ScreensLogic.automationProposal(b),
                   detail: b["reason"].string.isEmpty ? "" : "Why: " + b["reason"].string) {
                Button("Open in Chat") { open(item.threadID) }.buttonStyle(.borderedProminent).disabled(store.threads[item.threadID] == nil)
                Button("Decline") { answer("deny") }
            }
        case .bootstrap:
            Notice(tint: .sbOrange, symbol: "shippingbox",
                   title: "Approve a new bootstrap script for \(b["project"].string.isEmpty ? (store.project(item.projectID)?.name ?? "") : b["project"].string)",
                   detail: b["reason"].string.isEmpty ? "" : "Why: " + b["reason"].string) {
                Button("Open in Chat") { open(item.threadID) }.buttonStyle(.borderedProminent).disabled(store.threads[item.threadID] == nil)
                Button("Decline") { answer("deny") }
            }
        case .automationNotice:
            let paused = b["action"].string == "automations_paused"
            Notice(tint: .sbOrange, symbol: paused ? "pause.circle" : "exclamationmark.triangle",
                   title: paused ? "Automations paused after a restore" : "Automation couldn't start: \(b["name"].string)",
                   detail: !b["error"].string.isEmpty ? b["error"].string : b["reason"].string.isEmpty ? "" : "Why: " + b["reason"].string,
                   detailIsError: !b["error"].string.isEmpty) {
                Button(paused ? "Open Automations" : "Open Automation") {
                    store.showInbox = false
                    store.showAutomations = true
                }
                .buttonStyle(.borderedProminent)
                Button("Dismiss") { answer("dismiss") }
            }
        case .resourceNotice:
            // a machine lost what it runs for a cause only the user can fix (RES-006)
            let m = store.machines.first { $0.id == b["machine_id"].string }
            Notice(tint: .sbOrange, symbol: "exclamationmark.triangle",
                   title: b["title"].string.isEmpty ? "\(m?.name ?? "A machine") needs you" : b["title"].string,
                   detail: b["text"].string) {
                Button("Open") {
                    store.showInbox = false
                    store.openMachine(b["machine_id"].string)
                }
                .buttonStyle(.borderedProminent)
                Button("Dismiss") { answer("dismiss") }
            }
        case .signIn:
            Notice(tint: .sbYellow, symbol: "person.badge.key",
                   title: "\(b["server_name"].string.isEmpty ? "A connected tool" : b["server_name"].string) needs you to sign in again",
                   detail: b["reason"].string.isEmpty ? "" : b["reason"].string + ". Its tools fail until then; chats carry on without them.") {
                Button {
                    signIn(serverID: b["server_id"].string)
                } label: { Label("Sign In", systemImage: "person.badge.key") }
                .buttonStyle(.borderedProminent)
                Button("Dismiss") { answer("dismiss") }
            }
        }
    }

    private func open(_ threadID: String) {
        guard store.threads[threadID] != nil else { return }
        store.showInbox = false
        store.openChat(threadID)
    }

    private func answer(_ text: String) {
        Task { await store.answerInbox(item.id, body: ["text": .string(text)]) }
    }

    /// A project's own server is signed in to in that project's settings; the others in
    /// Settings → Connections.
    private func signIn(serverID: String) {
        store.showInbox = false
        if let srv = store.mcpServers.first(where: { $0.id == serverID }), !srv.projectID.isEmpty,
           let p = store.project(srv.projectID) {
            store.projectSettingsFor = p
        } else {
            store.settingsPane = "connections"
            SettingsOpener.open()
        }
    }
}

/// An item with no card of its own in the chat: a title, a line of detail and its buttons.
private struct Notice<Buttons: View>: View {
    let tint: Color
    let symbol: String
    let title: String
    var detail = ""
    var detailIsError = false
    @ViewBuilder var buttons: Buttons

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: symbol).foregroundStyle(tint)
                Text(title).fontWeight(.semibold).fixedSize(horizontal: false, vertical: true)
            }
            if !detail.isEmpty {
                Text(detail).font(.callout).foregroundStyle(detailIsError ? .sbRed : .secondary)
                    .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
            HStack { buttons }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(tint.opacity(0.07), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(tint.opacity(0.4)))
    }
}
