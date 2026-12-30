import SwiftUI

/// Switch the open chat's model or its effort (client contract §4, "Model picker").
struct ModelPicker: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let chat: ChatSession
    @State private var target = ""
    @State private var effort: String? = nil  // picked for another model than the chat's

    private var current: String { chat.thread?.modelID ?? "" }

    var body: some View {
        VStack(spacing: 0) {
            ModelList(models: store.models, value: current, height: 360, target: $target) { pick($0) }
            if let m = store.models.first(where: { $0.id == target }), let levels = m.caps.efforts, !levels.isEmpty {
                Divider()
                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        Text("Effort").foregroundStyle(.secondary)
                        Picker("Effort", selection: Binding(get: { shownEffort(m) }, set: setEffort)) {
                            Text("Default").tag("")
                            ForEach(levels, id: \.self) { Text(Steps.effortName($0).capitalized).tag($0) }
                        }
                        .pickerStyle(.segmented).labelsHidden()
                    }
                    Text(target == current ? "Changing it re-reads the conversation once." : "For \(store.modelLabel(target)), once you switch to it.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                .padding(.horizontal, 14).padding(.vertical, 10)
            }
            Divider()
            HStack {
                Text("Switching writes a handoff summary and starts a new session. Files and branch stay as they are.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            .padding(12)
        }
        .frame(width: 560)
        .onAppear { target = current }
        .onChange(of: target) { effort = nil }
    }

    private func shownEffort(_ m: LLMModel) -> String {
        ModelNames.keptEffort(effort ?? chat.thread?.effort ?? "", for: m)
    }

    private func setEffort(_ e: String) {
        if target == current { chat.setEffort(e) } else { effort = e }
    }

    private func pick(_ id: String) {
        if id != current { chat.setModel(id, effort: id == target ? effort : nil) }
        dismiss()
    }
}
