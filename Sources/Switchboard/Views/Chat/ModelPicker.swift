import SwiftUI

/// Switch the open chat's model (client contract §4, "Model picker").
struct ModelPicker: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let chat: ChatSession
    @State private var query = ""
    @State private var selected: String = ""
    @State private var effort: String? = nil

    var filtered: [LLMModel] {
        let q = query.lowercased()
        return store.models.filter { m in
            q.isEmpty || m.providerID.lowercased().contains(q) || m.name.lowercased().contains(q) || m.label.lowercased().contains(q)
                || store.providerName(m.providerID).lowercased().contains(q)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            TextField("Filter models", text: $query)
                .textFieldStyle(.roundedBorder)
                .padding(12)
                .onKeyPress(.downArrow) { move(1); return .handled }
                .onKeyPress(.upArrow) { move(-1); return .handled }
                .onSubmit { pick() }
            List(selection: $selected) {
                ForEach(store.providers) { p in
                    let ms = filtered.filter { $0.providerID == p.id }
                    if !ms.isEmpty {
                        Section(p.name) {
                            ForEach(ms) { m in ModelRow(model: m, current: m.id == chat.thread?.modelID).tag(m.id) }
                        }
                    }
                }
            }
            .listStyle(.inset)
            .frame(minHeight: 340)
            if let m = store.models.first(where: { $0.id == selected }), let levels = m.caps.efforts, !levels.isEmpty {
                HStack {
                    Text("Effort").foregroundStyle(.secondary)
                    Picker("", selection: Binding(get: { effort ?? (chat.thread?.effort ?? "") }, set: { effort = $0 })) {
                        Text("Default").tag("")
                        ForEach(levels, id: \.self) { Text(Steps.effortName($0).capitalized).tag($0) }
                    }
                    .pickerStyle(.segmented).labelsHidden()
                }
                .padding(.horizontal, 12).padding(.top, 8)
                Text("Changing it re-reads the conversation once.").font(.caption).foregroundStyle(.secondary)
            }
            Text("Switching writes a handoff summary and starts a new session on the new model. Files and branch stay as they are.")
                .font(.caption).foregroundStyle(.secondary).padding(.horizontal, 12).padding(.top, 8)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Switch") { pick() }.keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
                    .disabled(selected.isEmpty)
            }
            .padding(12)
        }
        .frame(width: 560, height: 560)
        .onAppear { selected = chat.thread?.modelID ?? "" }
    }

    private func move(_ d: Int) {
        let ids = store.providers.flatMap { p in filtered.filter { $0.providerID == p.id }.map(\.id) }
        guard !ids.isEmpty else { return }
        let i = ids.firstIndex(of: selected) ?? -1
        selected = ids[max(0, min(ids.count - 1, i + d))]
    }

    private func pick() {
        guard !selected.isEmpty else { return }
        if selected == chat.thread?.modelID {
            if let e = effort, e != chat.thread?.effort { chat.setEffort(e) }
        } else {
            chat.setModel(selected, effort: effort)
        }
        dismiss()
    }
}

struct ModelRow: View {
    let model: LLMModel
    var current = false

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "checkmark").opacity(current ? 1 : 0).foregroundStyle(.tint)
            Text(model.label).lineLimit(1)
            if model.label != model.name { Text(model.name).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
            Spacer()
            ModelChips(model: model)
        }
        .opacity(model.caps.tools == false ? 0.55 : 1)
        .accessibilityElement(children: .combine)
    }
}

struct ModelChips: View {
    let model: LLMModel
    var body: some View {
        HStack(spacing: 4) {
            if model.testing { chip("testing", "hourglass", .secondary) }
            else if model.untested { chip("untested", "exclamationmark.circle", .sbYellow) }
            if model.caps.tools == true { chip("tools", nil, .secondary) }
            if model.caps.tools == false { chip("chat only", nil, .sbYellow) }
            if model.caps.vision == true { chip("vision", nil, .secondary) }
            if model.caps.reasoning == true { chip("reasoning", nil, .secondary) }
            if model.caps.effectiveContext > 0 { chip(Self.context(model.caps.effectiveContext), nil, .secondary) }
        }
    }

    static func context(_ c: Int) -> String {
        c >= 1_000_000 ? String(format: "%gM", (Double(c) / 1_048_576 * 10).rounded() / 10) : "\(Int((Double(c) / 1024).rounded()))k"
    }

    func chip(_ s: String, _ icon: String?, _ c: Color) -> some View {
        HStack(spacing: 2) {
            if let icon { Image(systemName: icon) }
            Text(s)
        }
        .font(.caption2).padding(.horizontal, 5).padding(.vertical, 1)
        .background(c.opacity(0.15), in: .capsule)
        .foregroundStyle(c == .secondary ? Color.secondary : c)
    }
}
