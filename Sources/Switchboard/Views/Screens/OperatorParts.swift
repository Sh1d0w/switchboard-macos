import SwiftUI

/// The chats Operator hears back from (OPS-009): one line above its message box, and under a click
/// the chats with their states, each with Stop following (the chat works on).
struct OperatorFollowingLine: View {
    @Environment(AppStore.self) private var store
    @State private var open = false

    var body: some View {
        let conv = store.op.conv
        let paused = conv["following_paused"].bool
        let line = OperatorTranscript.followingLine(conv)
        if !line.isEmpty {
            Button { open.toggle() } label: {
                HStack(spacing: 6) {
                    Image(systemName: paused ? "pause.circle" : "eye")
                    Text(line).lineLimit(1)
                    Image(systemName: "chevron.down").font(.caption2.weight(.semibold)).rotationEffect(.degrees(open ? 0 : 180))
                }
                .font(.callout).foregroundStyle(paused ? Color.sbOrange : Color.secondary)
                .padding(.horizontal, 8).padding(.vertical, 4)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("The chats Operator hears back from")
            .popover(isPresented: $open, arrowEdge: .top) { OperatorFollowingList { open = false } }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

struct OperatorFollowingList: View {
    @Environment(AppStore.self) private var store
    var done: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Operator hears back when one of these finishes, fails or asks you something.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                .padding(12)
            Divider()
            ScrollView {
                VStack(spacing: 2) { ForEach(store.op.following, id: \.["chat"].string) { row($0) } }.padding(6)
            }
            .frame(maxHeight: 320)
        }
        .frame(width: 440)
        // (the last one let go: nothing left to show)
        .onChange(of: store.op.following.isEmpty) { _, none in if none { done() } }
    }

    private func row(_ c: JSON) -> some View {
        let id = c["chat"].string, title = c["title"].string.isEmpty ? id : c["title"].string
        return HStack(spacing: 10) {
            Button { done(); store.op.openChat(id) } label: {
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).lineLimit(1)
                    if !c["project_name"].string.isEmpty {
                        Text(c["project_name"].string).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Open the chat")
            state(c["state"].string)
            Button("Stop Following") { store.op.unfollow(id) }
                .controlSize(.small)
                .accessibilityLabel("Stop following \(title)")
        }
        .padding(.horizontal, 8).padding(.vertical, 6)
    }

    private func state(_ s: String) -> some View {
        let st = OperatorTranscript.followedState(s)
        let color: Color = st == .needs ? .sbOrange : st == .error ? .sbRed : st == .working ? .sbGreen : .secondary
        return StatusCapsule(text: st?.word ?? s, color: color)
    }
}

/// What a followed chat came to: a dim line that opens it.
struct OperatorNewsRow: View {
    @Environment(AppStore.self) private var store
    let row: OpRow
    @State private var hover = false

    var body: some View {
        let news = row.meta["news"].string
        Button { store.op.openChat(row.meta["chat"].string) } label: {
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                Image(systemName: ["finished": "checkmark.circle", "failed": "xmark.circle", "stopped": "stop.circle", "asks": "questionmark.circle"][news] ?? "bubble.left")
                    .foregroundStyle(news == "failed" ? Color.sbRed : news == "asks" ? Color.sbOrange : Color.secondary)
                Text(row.text).underline(hover).multilineTextAlignment(.leading)
            }
            .font(.callout).foregroundStyle(.secondary)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .help("Open the chat")
        .frame(maxWidth: .infinity)
    }
}

/// Changes that wait for an answer in another conversation.
struct OperatorElsewhereBar: View {
    @Environment(AppStore.self) private var store

    var body: some View {
        if let c = store.op.waitsElsewhere {
            let n = c["waiting"].int, title = c["title"].string.isEmpty ? "New conversation" : c["title"].string
            HStack(spacing: 10) {
                Text(n == 1 ? "1 change waits for your answer in “\(title)”" : "\(n) changes wait for your answer in “\(title)”")
                    .font(.callout).lineLimit(1)
                Spacer()
                Button("Open") { store.op.open(c["id"].string) }.controlSize(.small)
            }
            .padding(.horizontal, 18).padding(.vertical, 8)
            .background(Color.secondary.opacity(0.08))
        }
    }
}

/// In place of the message box in a conversation from when Operator knew one project at a time.
struct OperatorReadOnlyNote: View {
    @Environment(AppStore.self) private var store
    let project: String

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "clock.arrow.circlepath").foregroundStyle(.secondary)
            Text("This conversation is from when Operator knew one project at a time, \(project). You can read it and answer its cards; start a new one to go on.")
                .font(.callout).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Button("New Conversation") { store.op.new(scope: ""); store.op.askFocus() }.controlSize(.small)
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color(nsColor: .controlBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color(nsColor: .separatorColor)))
        .padding(.horizontal, 18).padding(.top, 6).padding(.bottom, 14)
        .frame(maxWidth: 900).frame(maxWidth: .infinity)
    }
}

/// Operator's model and effort in its message box, as Settings → Operator sets them.
struct OperatorModelMenu: View {
    @Environment(AppStore.self) private var store

    var body: some View {
        let op = store.op, s = op.settings
        let id = s["model_id"].string, efforts = s["efforts"].strings, effort = s["effort"].string
        let model = id.isEmpty ? "No model" : store.modelLabel(id)
        Menu {
            Picker("Model", selection: Binding(get: { id }, set: { if $0 != id { op.setSettings(["model_id": .string($0)]) } })) {
                ForEach(op.usableModels) { m in Text(store.modelLabel(m.id)).tag(m.id) }
            }
            .pickerStyle(.inline)
            if !efforts.isEmpty {
                Picker("Effort", selection: Binding(get: { effort }, set: { if $0 != effort { op.setSettings(["effort": .string($0)]) } })) {
                    Text("Default").tag("")
                    ForEach(efforts, id: \.self) { Text(Steps.effortName($0).capitalized).tag($0) }
                }
                .pickerStyle(.menu)
            }
            Section("Its provider sees text from every project.") {
                Button("Operator Settings…") { store.settingsPane = "operator"; SettingsOpener.open() }
            }
        } label: {
            Text(efforts.isEmpty ? model : "\(model) · \(effort.isEmpty ? "Default" : Steps.effortName(effort).capitalized)").lineLimit(1)
        }
        .menuStyle(.button).buttonStyle(.borderless).controlSize(.small).fixedSize()
        .help("Operator's model and effort")
        .accessibilityLabel("Operator's model: \(model)")
    }
}
