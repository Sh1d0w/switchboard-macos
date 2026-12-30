import SwiftUI

/// Settings → Operator (OPS-005): the server's own assistant. On or off, the model it runs on (only
/// one that passed the tool-call test; a model elsewhere than on this network is said plainly), its
/// effort and context size (a server with one Operator over every project), its daily token cap, what it may propose and what stays the user's, and clearing every conversation.
struct OperatorPane: View {
    @Environment(AppStore.self) private var store
    @State private var cap = ""

    private var op: OperatorStore { store.op }
    private var s: JSON { op.settings }
    private var usable: [LLMModel] { op.usableModels }

    var body: some View {
        Form {
            Section("Operator") {
                Toggle(isOn: Binding(get: { s["enabled"].bool }, set: { op.setSettings(["enabled": .bool($0)]) })) {
                    Text("Operator")
                    Text("The server's own assistant: it reads agents, models, machines and settings, and proposes changes and work for you to approve. It runs inside the server, not in a container, and changes nothing on its own: every change is a card you approve or deny.")
                }
                .disabled(!op.loaded)
                LabeledContent {
                    ModelField(models: usable, choices: [.init(id: "", name: "None")], value: s["model_id"].string) {
                        op.setSettings(["model_id": .string($0)])
                    }
                } label: {
                    Text("Model")
                    Text(usable.isEmpty ? "No model has passed the tool-call test yet: test one in Models."
                                        : "Only models that passed the tool-call test can run it.")
                }
                .disabled(!op.loaded)
                if op.global {
                    Text("This model's provider sees text from every project; a local model keeps it on your network. A Claude subscription's or ChatGPT plan's models aren't listed: they only run inside an agent's container.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                if op.loaded && !s["model_id"].string.isEmpty && s["model_local"].boolOrNil == false {
                    Label("Operator sends what it reads (masked) to \(op.provider(s["model_id"].string).isEmpty ? "its provider" : op.provider(s["model_id"].string))",
                          systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.sbOrange).font(.callout)
                }
                if op.loaded && !s["model_id"].string.isEmpty && s["model_ok"].boolOrNil == false {
                    Text("This model can't run Operator now: it is off, gone, or hasn't passed the tool-call test.")
                        .foregroundStyle(.sbRed).font(.callout)
                }
                if op.global {
                    let efforts = s["efforts"].strings
                    Picker(selection: Binding(get: { efforts.contains(s["effort"].string) ? s["effort"].string : "" },
                                              set: { if $0 != s["effort"].string { op.setSettings(["effort": .string($0)]) } })) {
                        Text("Default").tag("")
                        ForEach(efforts, id: \.self) { Text(Steps.effortName($0).capitalized).tag($0) }
                    } label: {
                        Text("Effort")
                        Text(efforts.isEmpty ? "This model has no effort levels to choose from." : "How much the model reasons before each step.")
                    }
                    .disabled(!op.loaded || efforts.isEmpty)
                    Picker(selection: Binding(get: { s["context"].int },
                                              set: { if $0 != s["context"].int { op.setSettings(["context": .number(Double($0))]) } })) {
                        ForEach(OperatorTranscript.contextSizes(s), id: \.self) { n in
                            Text(n == 0 ? "Default (\((s["context_default"].int > 0 ? s["context_default"].int : 100_000).formatted()))" : n.formatted()).tag(n)
                        }
                    } label: {
                        Text("Context size")
                        Text("The most tokens a step sends; a longer conversation is summarised to fit."
                             + (s["context_model"].int > 0 ? " This model takes \(s["context_model"].int.formatted())." : ""))
                    }
                    .disabled(!op.loaded)
                }
                LabeledContent {
                    HStack {
                        TextField("", text: $cap)
                            .multilineTextAlignment(.trailing).frame(width: 140)
                            .onSubmit(setCap)
                        Button("Set", action: setCap).disabled(!capChanged)
                    }
                } label: {
                    Text("Daily token cap")
                    Text(op.loaded ? "Tokens a day, the cache included, until the server's midnight; 0 is no cap. Used today: \(s["used_today"].int64.formatted())."
                                   : "Tokens a day, the cache included, until the server's midnight; 0 is no cap.")
                }
                .disabled(!op.loaded)
            }
            Section("What it may change") {
                HStack(alignment: .top, spacing: 24) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("It may propose").fontWeight(.semibold)
                        ForEach(s["proposable"].strings, id: \.self) { k in
                            Label(OperatorTranscript.kindName(k), systemImage: "checkmark").foregroundStyle(.primary)
                                .labelStyle(TintedIcon(color: .sbGreen))
                        }
                        if s["proposable"].strings.isEmpty {
                            Text(op.loaded ? "Nothing: it only reads." : "Loading…").foregroundStyle(.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    VStack(alignment: .leading, spacing: 5) {
                        Text("Yours only").fontWeight(.semibold)
                        ForEach(OperatorTranscript.yours(s["proposable"].strings), id: \.self) { w in
                            Label(w, systemImage: "shield").labelStyle(TintedIcon(color: .secondary))
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .font(.callout)
            }
            Section("Conversations") {
                LabeledContent {
                    ArmedButton(title: "Clear All", armed: "Delete them all?") { op.clearAll() }
                        .disabled(op.list.isEmpty)
                } label: {
                    Text("Clear all conversations")
                    Text("Deletes every Operator conversation; changes still waiting are cancelled.")
                }
            }
        }
        .formStyle(.grouped)
        .task { await op.loadSettings(); cap = "\(s["daily_cap"].int64)" }
        .onChange(of: s["daily_cap"].int64) { _, v in cap = "\(v)" }
    }

    private var capValue: Int64? {
        guard let v = Int64(cap.trimmingCharacters(in: .whitespaces)), v >= 0, v <= 2_000_000_000 else { return nil }
        return v
    }
    private var capChanged: Bool { op.loaded && capValue != nil && capValue != s["daily_cap"].int64 }
    private func setCap() { if capChanged, let v = capValue { op.setSettings(["daily_cap": .number(Double(v))]) } }
}

/// A label whose icon has its own tint.
struct TintedIcon: LabelStyle {
    var color: Color
    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            configuration.icon.foregroundStyle(color).font(.caption.weight(.semibold))
            configuration.title
        }
    }
}
