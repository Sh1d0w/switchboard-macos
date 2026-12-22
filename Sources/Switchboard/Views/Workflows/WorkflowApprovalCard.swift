import SwiftUI

/// An agent proposes a workflow, or a change to one (`workflow_save`). Nothing is saved until the
/// user approves what it changes; a workflow saved since the agent read it isn't overwritten (the
/// outcome says "stale"). The chat's event carries `changes` as lines and `graph`; the inbox's body
/// carries `changes` as one text and the graph in `payload`.
struct WorkflowApprovalCard: View {
    @Environment(AppStore.self) private var store
    let meta: JSON
    let inboxID: String
    let pending: Bool
    let status: String
    var inInbox = false
    var onOpenChat: (() -> Void)? = nil
    @State private var sent = false

    private var changes: [String] {
        meta["changes"].array.isEmpty ? meta["changes"].string.split(separator: "\n").map(String.init) : meta["changes"].strings
    }
    private var graph: JSON {
        if meta["graph"].exists { return meta["graph"] }
        return ((try? JSON(data: Data(meta["payload"].string.utf8))) ?? .null)["graph"]
    }
    private var problems: [JSON] { meta["problems"].array }
    private var edit: Bool { meta["op"].string == "edit" }
    private var project: String { meta["project_name"].string.isEmpty ? meta["project"].string : meta["project_name"].string }

    var body: some View {
        let agents = graph["blocks"].array.filter { $0["kind"].string == "agent" }
        let shown = inInbox ? Array(changes.prefix(8)) : changes
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 8) {
                Image(systemName: "point.3.connected.trianglepath.dotted").foregroundStyle(Color.accentColor)
                Text(inInbox ? (edit ? "Approve a change to the workflow “\(meta["name"].string)” in \(project)" : "Approve a new workflow “\(meta["name"].string)” in \(project)")
                     : (edit ? "The agent wants to change the workflow “\(meta["name"].string)”" : "The agent wants to create the workflow “\(meta["name"].string)”"))
                    .fontWeight(.semibold).lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
                if edit { Tag(text: "from rev \(meta["rev"].int)") }
            }
            if !meta["reason"].string.isEmpty { Text(meta["reason"].string).font(.callout).textSelection(.enabled) }
            if !edit && !agents.isEmpty {
                Text(agents.map { $0["title"].string.isEmpty ? $0["id"].string : $0["title"].string }.joined(separator: "  →  "))
                    .font(.callout).foregroundStyle(.secondary)
            }
            if !shown.isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(Array(shown.enumerated()), id: \.offset) { _, line in
                        let k = WorkflowLogic.changeMark(line)
                        Text(k + "  " + line).font(.callout.monospaced())
                            .foregroundStyle(k == "+" ? Color.sbGreen : k == "-" ? .sbRed : .primary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if inInbox && changes.count > 8 { Text("+\(changes.count - 8) more").font(.callout).foregroundStyle(.secondary) }
                }
                .padding(10).frame(maxWidth: .infinity, alignment: .leading)
                .background(.background.secondary, in: RoundedRectangle(cornerRadius: 8))
            }
            // what keeps it from running: saved as a draft
            ForEach(Array((inInbox ? Array(problems.prefix(5)) : problems).enumerated()), id: \.offset) { _, p in
                WorkflowProblemRow(problem: p, graph: graph)
            }
            if inInbox && problems.count > 5 { Text("+\(problems.count - 5) more").font(.callout).foregroundStyle(.secondary) }
            if pending {
                HStack(spacing: 8) {
                    Button(problems.isEmpty ? "Save Workflow" : "Save as Draft", systemImage: "checkmark") { answer("approve") }
                        .buttonStyle(.borderedProminent)
                    Button("Decline") { answer("deny") }
                    if let onOpenChat { Button("Open in Chat", action: onOpenChat).buttonStyle(.link) }
                }
                .disabled(sent)
            } else {
                outcomeLine
            }
        }
        .padding(14)
        .background(Color.accentColor.opacity(pending ? 0.07 : 0.03), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.accentColor.opacity(pending ? 0.45 : 0.18)))
    }

    @ViewBuilder private var outcomeLine: some View {
        let o = meta["outcome"].string.isEmpty ? (status == "approved" ? "saved" : status == "denied" || status == "declined" ? "declined" : "") : meta["outcome"].string
        let canOpen = o == "saved" && !meta["workflow_id"].string.isEmpty && store.wf.supported
        let text = o == "saved" ? (canOpen ? "Saved · open it in the Control Room" : "Saved")
            : o == "stale" ? "Not saved: the workflow was saved after the agent read it"
            : o == "failed" ? "Not saved: \(meta["message"].string)"
            : o == "declined" ? "Declined" : "Answered"
        Button {
            if canOpen { store.wf.open(.workflows, workflow: meta["workflow_id"].string) }
        } label: {
            Label(text, systemImage: o == "saved" ? "checkmark" : "xmark")
                .foregroundStyle(o == "saved" ? Color.sbGreen : ["stale", "failed"].contains(o) ? .sbRed : .secondary)
        }
        .buttonStyle(.plain).disabled(!canOpen).font(.callout)
    }

    private func answer(_ a: String) {
        sent = true
        Task {
            await store.answerInbox(inboxID, body: ["text": .string(a)])
            if store.inboxItem(inboxID) != nil { sent = false }
        }
    }
}
