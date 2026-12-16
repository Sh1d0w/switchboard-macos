import SwiftUI

/// Settings → Operator (OPS-005): the server's own assistant. On or off, the model it runs on (only
/// one that passed the tool-call test; a model elsewhere than on this network is said plainly), its
/// daily token cap, what it may propose and what stays the user's, and clearing every conversation.
struct OperatorPane: View {
    @Environment(AppStore.self) private var store
    @State private var cap = ""

    private var op: OperatorStore { store.op }
    private var s: JSON { op.settings }
    private var usable: [LLMModel] { store.models.filter { $0.tested > 0 && $0.caps.tools == true } }
    private var proposesMessages: Bool { s["proposable"].strings.contains("send_message") }

    var body: some View {
        Form {
            Section("Operator") {
                Toggle(isOn: Binding(get: { s["enabled"].bool }, set: { op.setSettings(["enabled": .bool($0)]) })) {
                    Text("Operator")
                    Text("The server's own assistant: it reads agents, models, machines and settings, and proposes changes for you to approve. It runs inside the server, not in a container, and changes nothing on its own: every change is a card you approve or deny.")
                }
                .disabled(!op.loaded)
                Picker(selection: Binding(get: { s["model_id"].string },
                                          set: { if $0 != s["model_id"].string { op.setSettings(["model_id": .string($0)]) } })) {
                    Text("None").tag("")
                    ForEach(usable) { m in Text(m.label).tag(m.id) }
                    if !s["model_id"].string.isEmpty && !usable.contains(where: { $0.id == s["model_id"].string }) {
                        Text(store.modelLabel(s["model_id"].string)).tag(s["model_id"].string)
                    }
                } label: {
                    Text("Model")
                    Text(usable.isEmpty ? "No model has passed the tool-call test yet: test one in Models."
                                        : "Only models that passed the tool-call test can run it.")
                }
                .disabled(!op.loaded)
                if op.loaded && !s["model_id"].string.isEmpty && s["model_local"].boolOrNil == false {
                    Label("Operator sends what it reads (masked) to \(provider(s["model_id"].string).isEmpty ? "its provider" : provider(s["model_id"].string))",
                          systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.sbOrange).font(.callout)
                }
                if op.loaded && !s["model_id"].string.isEmpty && s["model_ok"].boolOrNil == false {
                    Text("This model can't run Operator now: it is off, gone, or hasn't passed the tool-call test.")
                        .foregroundStyle(.sbRed).font(.callout)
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
                    Text(op.loaded ? "Input and output tokens a day, until the server's midnight; 0 is no cap. Used today: \(s["used_today"].int64.formatted())."
                                   : "Input and output tokens a day, until the server's midnight; 0 is no cap.")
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
                        ForEach(yours, id: \.self) { w in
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
                        .disabled(op.conversations.isEmpty)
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

    private var yours: [String] {
        ["Keys, tokens and passwords", "Connections, sign-ins and connected tools", "Env, secrets and setup scripts",
         "Loosening permissions, network access", "Turning automations on or editing them",
         proposesMessages ? "Starting agents" : "Messaging or starting agents (it writes drafts)",
         "Deleting, archiving and retention", "Updates and backups"]
    }

    private var capValue: Int64? {
        guard let v = Int64(cap.trimmingCharacters(in: .whitespaces)), v >= 0, v <= 2_000_000_000 else { return nil }
        return v
    }
    private var capChanged: Bool { op.loaded && capValue != nil && capValue != s["daily_cap"].int64 }
    private func setCap() { if capChanged, let v = capValue { op.setSettings(["daily_cap": .number(Double(v))]) } }

    /// What the model's provider is, and where ("Anthropic · api.anthropic.com").
    private func provider(_ modelID: String) -> String {
        guard let m = store.models.first(where: { $0.id == modelID }),
              let p = store.providers.first(where: { $0.id == m.providerID }) else { return "" }
        let hosts = ["anthropic": "api.anthropic.com", "openai": "api.openai.com",
                     "google": "generativelanguage.googleapis.com", "openrouter": "openrouter.ai"]
        let host = URL(string: p.baseURL)?.host ?? hosts[p.kind] ?? ""
        let name = p.name.isEmpty ? p.kind : p.name
        return host.isEmpty ? name : "\(name) · \(host)"
    }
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
