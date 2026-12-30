import SwiftUI

/// Needs you (NOTIF-001): everything that waits for the user, in full, across every project and
/// on the server; the Dashboard's second mode. Answered here with the cards the chat shows.
/// Notifications open it, at their item when there is one.
struct InboxView: View {
    @Environment(AppStore.self) private var store
    @State private var settle = Settle()

    var body: some View {
        let items = WorkLogic.needsItems(store.inbox), approvals = store.sec.waitingApprovals
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if items.isEmpty && approvals.isEmpty {
                        ContentUnavailableView("Nothing is waiting for you.", systemImage: "tray",
                                               description: Text("Questions and approvals from your agents show here. They carry on with other work while they wait."))
                            .padding(.top, 72)
                    }
                    ForEach(approvals, id: \.["id"].string) { a in approval(a) }
                    ForEach(items) { item in
                        InboxEntry(item: item)
                            .padding(6)
                            .background(store.needsMark == item.id ? Color.sbAccent.opacity(0.10) : .clear, in: RoundedRectangle(cornerRadius: 14))
                            .animation(.easeOut(duration: 0.25), value: store.needsMark)
                            .id(item.id)
                    }
                }
                .frame(maxWidth: 760).padding(.horizontal, 24).padding(.bottom, 28).frame(maxWidth: .infinity)
            }
            .allowsHitTesting(!settle.holding)
            .task(id: store.needsMark) {
                guard !store.needsMark.isEmpty else { return }
                let id = store.needsMark
                for _ in 0..<2 {  // (again once the cards above have their height)
                    withAnimation { proxy.scrollTo(id, anchor: .top) }
                    try? await Task.sleep(for: .milliseconds(800))
                    if Task.isCancelled { return }
                }
                store.needsMark = ""
            }
        }
        .onChange(of: items.map(\.id)) { old, new in if old.contains(where: { !new.contains($0) }) { settle.hold() } }
        .task { await store.loadInbox() }
    }

    private func approval(_ a: JSON) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("Approval request").font(.callout.weight(.semibold)).foregroundStyle(.sbOrange)
                Text(verbatim: a["device_name"].string).font(.callout).foregroundStyle(.secondary).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                TimelineView(.periodic(from: .now, by: 1)) { _ in
                    let s = max(0, (a["expires_at"].int64 - store.serverNow) / 1000)
                    Text("\(s / 60):" + String(format: "%02d", s % 60) + " left").font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                }
            }
            Text(verbatim: a["method"].string + " " + a["path"].string).font(.callout.monospaced()).textSelection(.enabled)
            HStack { Spacer(); Button("Review") { store.sec.reviewApproval(a["id"].string) }.buttonStyle(.borderedProminent) }
        }
        .padding(14).cardSurface()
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
                    QuestionText(text: item.bodyText, project: item.projectID)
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
                    if !paused { OnbAutomationsFocus.shared.selectID = b["automation_id"].string }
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
                    store.openServerItem(item)
                }
                .buttonStyle(.borderedProminent)
                Button("Dismiss") { answer("dismiss") }
            }
        case .signIn:
            Notice(tint: .sbYellow, symbol: "person.badge.key",
                   title: "\(b["server_name"].string.isEmpty ? "A connected tool" : b["server_name"].string) needs you to sign in again",
                   detail: b["reason"].string.isEmpty ? "" : b["reason"].string + ". Its tools fail until then; chats carry on without them.") {
                Button {
                    store.openServerItem(item)
                } label: { Label("Sign In", systemImage: "person.badge.key") }
                .buttonStyle(.borderedProminent)
                Button("Dismiss") { answer("dismiss") }
            }
        }
    }

    private func open(_ threadID: String) {
        guard store.threads[threadID] != nil else { return }
        store.openChat(threadID)
    }

    private func answer(_ text: String) {
        Task { await store.answerInbox(item.id, body: ["text": .string(text)]) }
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
