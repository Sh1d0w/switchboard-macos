import SwiftUI

/// The list every model picker opens: a search field, the setting's own choices, then the models
/// by account with older ones folded. Words typed match a model's name, id and account.
struct ModelList: View {
    struct Choice: Identifiable, Equatable { var id: String; var name: String; var note = "" }

    @Environment(AppStore.self) private var store
    var models: [LLMModel]
    var choices: [Choice] = []
    let value: String
    var height: CGFloat = 330
    /// The model the keys chose last (what an effort row beside the list is for).
    var target: Binding<String>? = nil
    var onPicked: (String) -> Void

    @State private var query = ""
    @State private var unfolded: Set<String> = []
    @State private var at = ""  // the highlighted row's id
    @FocusState private var focused: Bool

    private var searching: Bool { !ModelNames.words(query).isEmpty }
    private var pins: [Choice] {
        let w = ModelNames.words(query)
        return choices.filter { c in w.allSatisfy { (c.name + " " + c.note).lowercased().contains($0) } }
    }
    private var groups: [ModelNames.Group] {
        ModelNames.rows(models, store.providers, names: store.modelNames, query: query, keep: [value], unfolded: unfolded)
    }
    static func pinID(_ id: String) -> String { "p " + id }

    var body: some View {
        let pins = pins, groups = groups
        let ids = pins.map { Self.pinID($0.id) } + groups.flatMap { $0.rows.map(\.id) }
        let matches = groups.reduce(0) { $0 + $1.rows.count { $0.modelID != nil } }
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Search models or accounts", text: $query)
                    .textFieldStyle(.plain).focused($focused)
                    .onKeyPress(.downArrow) { move(1, ids); return .handled }
                    .onKeyPress(.upArrow) { move(-1, ids); return .handled }
                    .onKeyPress(.pageDown) { move(8, ids); return .handled }
                    .onKeyPress(.pageUp) { move(-8, ids); return .handled }
                    .onSubmit { choose(at) }
                Text(searching ? "\(matches) of \(models.count)" : "\(models.count)")
                    .font(.caption).foregroundStyle(.secondary).monospacedDigit()
            }
            .padding(.horizontal, 14).frame(height: 42)
            Divider()
            if !pins.isEmpty {
                VStack(spacing: 0) {
                    ForEach(pins) { c in
                        rowBox(Self.pinID(c.id), chosen: c.id == value) {
                            Text(c.name)
                            Spacer(minLength: 8)
                            Text(c.note).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                }
                .padding(5)
                Divider()
            }
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 0, pinnedViews: .sectionHeaders) {
                        ForEach(groups) { g in
                            Section {
                                ForEach(g.rows) { r in row(r) }
                            } header: {
                                if !g.id.isEmpty { header(g.id) }
                            }
                        }
                    }
                    .padding(5)
                    if groups.isEmpty && pins.isEmpty {
                        Text(models.isEmpty ? "No models yet: add a provider in Settings → Models."
                             : "No model matches “\(query.trimmingCharacters(in: .whitespaces))”.")
                            .font(.caption).foregroundStyle(.secondary).padding(20)
                    }
                }
                .frame(height: height)
                .onChange(of: at) { proxy.scrollTo(at) }
                .onAppear {
                    focused = true
                    at = start(ids)
                    Task { proxy.scrollTo(at, anchor: .center) }
                }
            }
        }
        .onChange(of: query) { at = searching ? ids.first ?? "" : start(ids); follow() }
        .onChange(of: ids) { if !ids.contains(at) { at = searching ? ids.first ?? "" : start(ids); follow() } }
    }

    private func start(_ ids: [String]) -> String {
        [target?.wrappedValue ?? "", value].flatMap { ["m " + $0, Self.pinID($0)] }.first { ids.contains($0) } ?? ids.first ?? ""
    }
    private func move(_ d: Int, _ ids: [String]) {
        guard !ids.isEmpty else { return }
        at = ids[max(0, min(ids.count - 1, (ids.firstIndex(of: at) ?? 0) + d))]
        follow()
    }
    private func follow() { if at.hasPrefix("m ") { target?.wrappedValue = String(at.dropFirst(2)) } }

    private func choose(_ id: String) {
        let rest = String(id.dropFirst(2))
        switch id.prefix(2) {
        case "m ", "p ": onPicked(rest)
        case "o ": at = id; if unfolded.remove(rest) == nil { unfolded.insert(rest) }
        default: break
        }
    }

    private func rowBox<C: View>(_ id: String, chosen: Bool, @ViewBuilder _ content: () -> C) -> some View {
        Button { choose(id) } label: {
            HStack(spacing: 7) {
                Image(systemName: "checkmark").font(.caption.weight(.semibold)).foregroundStyle(.tint).opacity(chosen ? 1 : 0).frame(width: 14)
                content()
            }
            .padding(.horizontal, 9).frame(maxWidth: .infinity, minHeight: 30, alignment: .leading)
            .background(at == id ? Color.primary.opacity(0.09) : .clear, in: .rect(cornerRadius: 6))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .id(id)
        .onContinuousHover { if case .active = $0, at != id { at = id } }
        .accessibilityAddTraits(chosen ? .isSelected : [])
    }

    private func header(_ id: String) -> some View {
        let p = store.providers.first { $0.id == id }
        let k = ModelsPane.kind(p?.kind ?? "")
        return HStack(spacing: 7) {
            Image(systemName: k.symbol).font(.caption)
            Text(p?.name ?? id).font(.caption.weight(.semibold)).lineLimit(1)
            Spacer()
            Text(Self.kindNote(p?.kind ?? "")).font(.caption)
        }
        .foregroundStyle(.secondary)
        .padding(.horizontal, 9).frame(height: 28)
        .background(.background)
    }

    static func kindNote(_ kind: String) -> String {
        switch kind {
        case "claude-subscription": return "subscription"
        case "chatgpt-plan": return "Using ChatGPT plan"
        case "anthropic", "openai", "google": return "API key"
        default: return ""
        }
    }

    @ViewBuilder
    private func row(_ r: ModelNames.Row) -> some View {
        switch r {
        case .older(_, let count, let open):
            rowBox(r.id, chosen: false) {
                Image(systemName: open ? "chevron.down" : "chevron.right").font(.caption2)
                Text(open ? "Hide older models" : count == 1 ? "1 older model" : "\(count) older models")
                Spacer()
            }
            .foregroundStyle(.secondary)
        case .model(let m, let n):
            rowBox(r.id, chosen: m.id == value) {
                Text(marked(n.name)).fontWeight(m.id == value ? .semibold : .regular).lineLimit(1).layoutPriority(1)
                    .opacity(m.caps.tools == false ? 0.55 : 1)
                if searching, !n.account.isEmpty { Text(marked(n.account)).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                Spacer(minLength: 8)
                if m.testing || m.untested {
                    Tag(text: m.testing ? "testing" : "untested", color: .sbYellow).help("Not tested: no images yet")
                }
                if m.caps.tools == false { Tag(text: "chat only", color: .sbYellow).help("No tools, so it can't run an agent") }
                Text(ModelNames.contextText(m.caps.effectiveContext)).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    /// The searched words in the accent.
    private func marked(_ s: String) -> AttributedString {
        var a = AttributedString(s)
        for w in ModelNames.words(query) {
            if let r = a.range(of: w, options: .caseInsensitive) { a[r].foregroundColor = .sbAccent }
        }
        return a
    }
}

/// A setting's model: what's chosen, and the list in a popover.
struct ModelField: View {
    @Environment(AppStore.self) private var store
    let models: [LLMModel]
    var choices: [ModelList.Choice] = []
    let value: String
    /// How a model reads when closed ("Switch to %@").
    var phrase = "%@"
    var label = "Model"
    var onPicked: (String) -> Void
    @State private var open = false

    @MainActor static func text(_ store: AppStore, _ value: String, choices: [ModelList.Choice], phrase: String = "%@") -> String {
        if let c = choices.first(where: { $0.id == value }) { return c.note.isEmpty ? c.name : "\(c.name) (\(c.note))" }
        if value.isEmpty { return "Choose a model" }
        if !store.models.contains(where: { $0.id == value }) { return "\(value) (not available)" }
        return phrase.replacingOccurrences(of: "%@", with: store.modelLabel(value))
    }

    var body: some View {
        let text = Self.text(store, value, choices: choices, phrase: phrase)
        Button { open = true } label: {
            HStack(spacing: 6) {
                Text(text).lineLimit(1).truncationMode(.middle)
                Image(systemName: "chevron.up.chevron.down").font(.caption2).foregroundStyle(.secondary)
            }
        }
        .accessibilityLabel(label).accessibilityValue(text)
        .popover(isPresented: $open, arrowEdge: .bottom) {
            ModelList(models: models, choices: choices, value: value) { id in
                open = false
                if id != value { onPicked(id) }
            }
            .frame(width: 420)
        }
    }
}

/// A model's effort levels as a small menu ("Default" first); nothing for a model without levels.
struct EffortField: View {
    let model: LLMModel?
    let value: String
    var label = "Effort"
    var onPicked: (String) -> Void
    var body: some View {
        if let levels = model?.caps.efforts, !levels.isEmpty {
            Picker(label, selection: Binding(get: { levels.contains(value) ? value : "" }, set: onPicked)) {
                Text("Default").tag("")
                ForEach(levels, id: \.self) { Text(Steps.effortName($0).capitalized).tag($0) }
            }
            .labelsHidden().fixedSize()
        }
    }
}
