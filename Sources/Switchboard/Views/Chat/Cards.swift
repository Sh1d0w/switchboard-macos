import SwiftUI

// MARK: - Questions (client contract §4, "Ask cards")

struct QuestionCard: View {
    @Environment(AppStore.self) private var store
    let row: Row
    let chat: ChatSession?

    var body: some View {
        let id = row.payload["id"].string
        let pending = row.status == "pending" && store.inbox.contains { $0.id == id }
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "questionmark.bubble.fill").foregroundStyle(.tint)
                Text(row.text).fontWeight(.medium).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
            AskCard(inboxID: id, ask: row.payload["ask"], pending: pending, answer: row.payload["answer"].string, answered: row.status == "answered")
            if !row.saidAfter.isEmpty { SaidAfterLine(text: row.saidAfter) }
        }
        .padding(14)
        .background(Color.sbAccent.opacity(0.07), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(pending ? Color.sbAccent.opacity(0.5) : .clear))
    }
}

/// Drafts survive the card being rebuilt (kept per inbox id while the app runs).
@MainActor final class AskDrafts {
    static var picked: [String: Set<String>] = [:]
    static var other: [String: String] = [:]
    static var sentAt: [String: Date] = [:]
}

struct AskCard: View {
    @Environment(AppStore.self) private var store
    let inboxID: String
    let ask: JSON
    let pending: Bool
    let answer: String
    let answered: Bool
    @State private var picked: Set<String> = []
    @State private var other = ""
    @State private var showOther = false
    @State private var sentAt: Date? = nil

    var kind: String { ask["kind"].string.isEmpty ? "text" : ask["kind"].string }
    var allowOther: Bool { kind == "text" || ask["allow_other"].boolOrNil != false }
    var options: [JSON] { ask["options"].array }
    var busy: Bool { sentAt.map { Date().timeIntervalSince($0) < 6 } ?? false }
    var enabled: Bool { pending && !busy }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            VStack(alignment: .leading, spacing: 8) {
                switch kind {
                case "choice":
                    ForEach(Array(options.enumerated()), id: \.offset) { _, o in
                        Button { send(o["label"].string) } label: { optionRow(o, checked: chosen(o["label"].string), radio: true) }
                            .buttonStyle(.plain).disabled(!enabled)
                    }
                case "multi":
                    ForEach(Array(options.enumerated()), id: \.offset) { _, o in
                        let l = o["label"].string
                        Button {
                            if picked.contains(l) { picked.remove(l) } else { picked.insert(l) }
                            AskDrafts.picked[inboxID] = picked
                        } label: { optionRow(o, checked: picked.contains(l) || chosen(l), radio: false) }
                            .buttonStyle(.plain).disabled(!enabled)
                    }
                    if pending {
                        Button(picked.count > 1 ? "Send \(picked.count) choices" : "Send") {
                            var lines = options.map { $0["label"].string }.filter(picked.contains)
                            if showOther, !other.trimmingCharacters(in: .whitespaces).isEmpty { lines.append(other) }
                            send(lines.joined(separator: "\n"))
                        }
                        .buttonStyle(.borderedProminent).disabled(!enabled || (picked.isEmpty && other.isEmpty))
                    }
                case "confirm":
                    HStack {
                        Button("Yes") { send("Yes") }.buttonStyle(.borderedProminent).disabled(!enabled)
                        Button("No") { send("No") }.disabled(!enabled)
                    }
                    .opacity(pending ? 1 : 0.6)
                default:
                    if pending {
                        HStack {
                            TextField("Your answer", text: $other, axis: .vertical).textFieldStyle(.roundedBorder).lineLimit(1...6)
                                .onSubmit { if enabled, !other.trimmingCharacters(in: .whitespaces).isEmpty { send(other) } }
                                .onChange(of: other) { AskDrafts.other[inboxID] = other }
                            Button("Answer") { send(other) }.buttonStyle(.borderedProminent).disabled(!enabled || other.trimmingCharacters(in: .whitespaces).isEmpty)
                        }
                    }
                }
                if pending && allowOther && kind != "text" {
                    if showOther {
                        HStack {
                            TextField("Something else…", text: $other, axis: .vertical).textFieldStyle(.roundedBorder).lineLimit(1...6)
                                .onChange(of: other) { AskDrafts.other[inboxID] = other }
                            if kind != "multi" {
                                Button("Answer") { send(other) }.disabled(!enabled || other.trimmingCharacters(in: .whitespaces).isEmpty)
                            }
                        }
                    } else {
                        Button("Something else…") { showOther = true }.buttonStyle(.link)
                    }
                }
                if !pending {
                    if answered || !answer.isEmpty {
                        if kind == "text" || kind == "confirm" || !options.contains(where: { $0["label"].string == answer }) {
                            Text("You answered: \(answer)").font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                        }
                    } else {
                        Text("No longer waiting for an answer.").font(.callout).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .onAppear {
            picked = AskDrafts.picked[inboxID] ?? []
            other = AskDrafts.other[inboxID] ?? ""
            showOther = !other.isEmpty
            sentAt = AskDrafts.sentAt[inboxID]
        }
    }

    private func chosen(_ label: String) -> Bool {
        answer == label || answer.split(separator: "\n").contains { String($0) == label } || answer.components(separatedBy: "; ").contains(label)
    }

    private func optionRow(_ o: JSON, checked: Bool, radio: Bool) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: radio ? (checked ? "largecircle.fill.circle" : "circle") : (checked ? "checkmark.square.fill" : "square"))
                .foregroundStyle(checked ? Color.sbAccent : .secondary)
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Text(o["label"].string).fontWeight(.medium)
                    if o["recommended"].bool {
                        Text("Recommended").font(.caption2.weight(.semibold)).padding(.horizontal, 5).padding(.vertical, 1)
                            .background(Color.sbGreen.opacity(0.18), in: .capsule).foregroundStyle(.sbGreen)
                    }
                }
                if !o["description"].string.isEmpty { Text(o["description"].string).font(.callout).foregroundStyle(.secondary) }
            }
            Spacer(minLength: 0)
        }
        .padding(8)
        .background(checked ? Color.sbAccent.opacity(0.1) : Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
        .opacity(!pending && !checked && (answered || !answer.isEmpty) ? 0.5 : 1)
        .contentShape(Rectangle())
    }

    private func send(_ text: String) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        sentAt = Date(); AskDrafts.sentAt[inboxID] = sentAt
        Task {
            await store.answerInbox(inboxID, body: ["text": .string(t)])
            if store.inboxItem(inboxID) == nil { AskDrafts.picked[inboxID] = nil; AskDrafts.other[inboxID] = nil }
        }
    }
}

// MARK: - Approvals

struct ApprovalCard: View {
    @Environment(AppStore.self) private var store
    let row: Row
    let chat: ChatSession?

    var body: some View {
        let p = row.payload
        let id = p["id"].string
        let pending = row.status == "pending" && store.inbox.contains { $0.id == id }
        switch p["action"].string {
        case "mcp_call": McpApprovalCard(body: p, inboxID: id, pending: pending, status: row.status)
        case "skill_save", "skill_import", "skill_delete": SkillApprovalCard(body: p, inboxID: id, pending: pending, status: row.status)
        default: GitApprovalCard(body: p, inboxID: id, pending: pending, status: row.status)
        }
    }
}

struct ResolvedWord: View {
    let status: String
    let allow: Bool
    var body: some View {
        switch status {
        case "approved": Label(allow ? "Allowed" : "Approved", systemImage: "checkmark.circle.fill").foregroundStyle(.sbGreen)
        case "denied": Label("Denied", systemImage: "xmark.circle.fill").foregroundStyle(.sbRed)
        default: Label("Answered", systemImage: "checkmark.circle").foregroundStyle(.secondary)
        }
    }
}

struct GitApprovalCard: View {
    @Environment(AppStore.self) private var store
    let body_: JSON
    let inboxID: String
    let pending: Bool
    let status: String
    @State private var showDiff = false
    @State private var sent = false

    init(body: JSON, inboxID: String, pending: Bool, status: String) {
        self.body_ = body; self.inboxID = inboxID; self.pending = pending; self.status = status
    }

    var body: some View {
        let b = body_
        let action = b["action"].string
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: icon(action, b["kind"].string)).foregroundStyle(.sbOrange)
                Text(headline(action, b["kind"].string)).fontWeight(.semibold)
            }
            Text(store.approvalText(b))
                .font(action == "tool" ? .callout.monospaced() : .callout)
                .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            if !b["commit"].string.isEmpty {
                Text("Commit \(String(b["commit"].string.prefix(12))) — exactly this commit is published if you approve")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if pending && (action == "push_branch" || action == "open_pull_request") {
                DisclosureGroup(isExpanded: $showDiff) {
                    StagedDiffView(inboxID: inboxID, commit: b["commit"].string)
                } label: { Text(showDiff ? "Hide changes" : "Show changes") }
            }
            if pending {
                HStack {
                    Button(action == "tool" ? "Allow" : "Approve") { answer("approve") }.buttonStyle(.borderedProminent).disabled(sent)
                    Button("Deny") { answer("deny") }.disabled(sent)
                    Spacer()
                }
                if action != "tool" {
                    Text("Tip: tick “Allow push / open PR/MR” in your message next time, and the agent won't need to ask.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            } else {
                ResolvedWord(status: status, allow: action == "tool").font(.callout)
            }
        }
        .padding(14)
        .background(Color.sbOrange.opacity(0.07), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(pending ? Color.sbOrange.opacity(0.5) : .clear))
    }

    private func answer(_ t: String) {
        sent = true
        Task { await store.answerInbox(inboxID, body: ["text": .string(t)]); sent = false }
    }

    private func icon(_ action: String, _ kind: String) -> String {
        switch action {
        case "push_branch": return "arrow.up.circle"
        case "open_pull_request": return "arrow.triangle.pull"
        default: return kind == "execute" ? "terminal" : kind == "edit" ? "pencil" : "wrench.and.screwdriver"
        }
    }

    private func headline(_ action: String, _ kind: String) -> String {
        switch action {
        case "push_branch": return "The agent wants to push"
        case "open_pull_request": return "The agent wants to open a pull request"
        default: return kind == "edit" ? "The agent wants to edit a file" : kind == "execute" ? "The agent wants to run a command" : "The agent wants to use a tool"
        }
    }
}

struct McpApprovalCard: View {
    @Environment(AppStore.self) private var store
    let body_: JSON
    let inboxID: String
    let pending: Bool
    let status: String
    @State private var pulse = false
    @State private var sent = false

    init(body: JSON, inboxID: String, pending: Bool, status: String) {
        self.body_ = body; self.inboxID = inboxID; self.pending = pending; self.status = status
    }

    var args: [(String, String)] {
        var a = body_["args"]
        if case .string(let s) = a, let j = try? JSON(data: Data(s.utf8)) { a = j }
        return a.object.sorted { $0.key < $1.key }.map { k, v in
            if case .string(let s) = v { return (k, s) }
            return (k, v.text(pretty: true))
        }
    }

    var destructive: Bool { body_["destructive"].bool || body_["destructive"].string == "1" }

    var body: some View {
        let b = body_
        let tint: Color = destructive ? .sbRed : .sbYellow
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "powerplug.fill").foregroundStyle(tint)
                Text("\(b["server_name"].string) wants to: \(b["title"].string.isEmpty ? b["tool"].string : b["title"].string)").fontWeight(.semibold)
                if destructive {
                    Text("destructive").font(.caption2.weight(.bold)).padding(.horizontal, 6).padding(.vertical, 2)
                        .background(Color.sbRed.opacity(0.2), in: .capsule).foregroundStyle(.sbRed)
                }
            }
            Text(b["tool"].string).font(.caption.monospaced()).foregroundStyle(.secondary)
            if args.isEmpty {
                Text("No arguments.").font(.callout).foregroundStyle(.secondary)
            } else {
                ForEach(args, id: \.0) { k, v in ArgRow(name: k, value: v) }
            }
            Text("This runs with your \(b["server_name"].string) sign-in, with exactly these arguments.").font(.caption).foregroundStyle(.secondary)
            if let auto = b["automation"].object["name"]?.string, !auto.isEmpty {
                Text("From the automation “\(auto)”. Its runs wait for you on 'Ask' tools unless “May use 'Ask' tools without asking” is on in its settings.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if pending {
                HStack {
                    Button("Decline") { answer("deny") }.disabled(sent)
                    Button("Approve") { answer("approve") }.buttonStyle(.borderedProminent).tint(destructive ? .sbRed : .sbAccent).disabled(sent)
                    Button("Approve and Always Allow This Tool") { answer("approve", always: true) }.disabled(sent)
                }
            } else {
                Text(outcome).font(.callout).foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .background(tint.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(tint.opacity(pending ? (pulse ? 0.8 : 0.3) : 0.15), lineWidth: 1.5))
        .onAppear { if pending { withAnimation(.easeInOut(duration: 1.6).repeatForever()) { pulse = true } } }
    }

    private var outcome: String {
        if status == "denied" { return "Declined" }
        switch body_["outcome"].string {
        case "failed": return "Approved, but it failed"
        case "stale": return "Not run: the tool or its server changed since"
        case "done": return "Approved · done"
        case "declined": return "Declined"
        default: return status == "approved" ? "Approved · running…" : "Answered"
        }
    }

    private func answer(_ t: String, always: Bool = false) {
        sent = true
        var body: [String: JSON] = ["text": .string(t)]
        if always { body["always"] = true }
        Task { await store.answerInbox(inboxID, body: .object(body)); sent = false }
    }
}

struct ArgRow: View {
    let name: String
    let value: String
    @State private var all = false
    var body: some View {
        let lines = value.split(separator: "\n", omittingEmptySubsequences: false)
        let long = lines.count > 3 || value.count > 240
        VStack(alignment: .leading, spacing: 2) {
            Text(name).font(.caption.monospaced()).foregroundStyle(.secondary)
            Text(long && !all ? String(lines.prefix(2).joined(separator: "\n").prefix(200)) + "…" : value)
                .font(.callout).textSelection(.enabled)
            if long {
                Button(all ? "Show less" : "\(lines.count) lines, Show all") { all.toggle() }.buttonStyle(.link).font(.caption)
            }
        }
    }
}

struct SkillApprovalCard: View {
    @Environment(AppStore.self) private var store
    let body_: JSON
    let inboxID: String
    let pending: Bool
    let status: String
    @State private var showBody = false
    @State private var sent = false

    init(body: JSON, inboxID: String, pending: Bool, status: String) {
        self.body_ = body; self.inboxID = inboxID; self.pending = pending; self.status = status
    }

    var body: some View {
        let b = body_
        let verb = b["action"].string == "skill_delete" ? "delete" : b["action"].string == "skill_import" ? "install" : (b["exists"].bool ? "update" : "save")
        VStack(alignment: .leading, spacing: 8) {
            Label("The agent wants to \(verb) the skill /\(b["name"].string)", systemImage: "wand.and.stars").fontWeight(.semibold)
            if !b["description"].string.isEmpty { Text(b["description"].string).font(.callout).foregroundStyle(.secondary) }
            if !b["arguments"].string.isEmpty { Text("Arguments: " + b["arguments"].string).font(.caption.monospaced()) }
            if b["overrides"].bool { Text("It overrides a built-in skill of the same name.").font(.caption).foregroundStyle(.sbOrange) }
            if !b["body"].string.isEmpty {
                DisclosureGroup("Show the skill", isExpanded: $showBody) {
                    ScrollView { MarkdownView(text: b["body"].string, size: NSFont.systemFontSize).padding(8) }.frame(maxHeight: 300)
                }
            }
            if pending {
                HStack {
                    Button("Approve") { answer("approve") }.buttonStyle(.borderedProminent)
                    Button("Deny") { answer("deny") }
                }
                .disabled(sent)
            } else {
                ResolvedWord(status: status, allow: false).font(.callout)
            }
        }
        .padding(14)
        .background(Color.sbPurple.opacity(0.07), in: RoundedRectangle(cornerRadius: 12))
    }

    private func answer(_ text: String) {
        sent = true
        Task {
            await store.answerInbox(inboxID, body: ["text": .string(text)])
            // an answer that didn't go through can be given again
            try? await Task.sleep(for: .seconds(6))
            sent = false
        }
    }
}

/// The diff an approval would publish (client contract §4, "The staged diff on a push or PR card").
struct StagedDiffView: View {
    @Environment(AppStore.self) private var store
    let inboxID: String
    let commit: String
    @State private var data: JSON = .null
    @State private var error = ""
    @State private var loading = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                if loading { ProgressView().controlSize(.small) }
                Spacer()
                Button { Task { await load() } } label: { Image(systemName: "arrow.clockwise") }.buttonStyle(.borderless)
                    .accessibilityLabel("Reload")
            }
            if !error.isEmpty {
                Text(error).foregroundStyle(.sbRed).font(.callout).textSelection(.enabled)
            } else if data.exists {
                let files = data["files"].array
                let (add, del) = DiffParse.counts(files)
                Text(files.isEmpty ? "No changes compared with \(data["base"].string)." :
                    "\(files.count == 1 ? "1 file" : "\(files.count) files"), +\(add) −\(del) · compared with \(data["base"].string)")
                    .font(.callout)
                let commits = data["commits"].array.prefix(12)
                if !commits.isEmpty {
                    VStack(alignment: .leading) {
                        ForEach(Array(commits.enumerated()), id: \.offset) { _, c in
                            Text(c.stringOrNil ?? "\(String(c["sha"].string.prefix(10))) \(c["subject"].stringOrNil ?? c["message"].string)")
                                .font(.caption.monospaced()).lineLimit(1)
                        }
                    }
                }
                ReadOnlyDiffList(files: files)
            }
        }
        .task { await load() }
    }

    func load() async {
        loading = true
        defer { loading = false }
        do {
            let j = try await store.api().get("/inbox/\(inboxID)/diff")
            if !j["error"].string.isEmpty { error = j["error"].string; return }
            if commit.isEmpty || j["head"].string != commit {
                error = "The server's staged copy is at \(j["head"].string.isEmpty ? "nothing" : String(j["head"].string.prefix(12))), not at the commit this approval names (\(String(commit.prefix(12)))). Deny it and ask the agent to push again."
                return
            }
            data = j; error = ""
        } catch { self.error = error.localizedDescription }
    }
}
