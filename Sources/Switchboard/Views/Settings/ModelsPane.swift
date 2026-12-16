import SwiftUI

/// Settings → Models: providers with their models, the advisor, memory search and adding a
/// provider. Keys stay on the server: agents reach models only through Switchboard.
struct ModelsPane: View {
    @Environment(AppStore.self) private var store

    struct Kind: Identifiable {
        let id: String, name: String, symbol: String, hint: String, keyURL: String
        var color: Color {
            switch id {
            case "anthropic": return .sbOrange
            case "openai": return .sbGreen
            case "google": return .sbBlue
            case "openrouter": return .sbPurple
            default: return .sbIndigo
            }
        }
    }
    static let kinds: [Kind] = [
        Kind(id: "openai-compatible", name: "Self-hosted", symbol: "server.rack", hint: "Any server with an OpenAI-compatible API, such as one on your own hardware. The key is optional.", keyURL: ""),
        Kind(id: "anthropic", name: "Anthropic", symbol: "sparkles", hint: "Claude models, with an API key from the Claude Console.", keyURL: "https://platform.claude.com/settings/keys"),
        Kind(id: "openai", name: "OpenAI", symbol: "brain", hint: "GPT and o-series models, with an API key from the OpenAI platform.", keyURL: "https://platform.openai.com/api-keys"),
        Kind(id: "google", name: "Google", symbol: "square.on.circle", hint: "Gemini models, with an API key from Google AI Studio.", keyURL: "https://aistudio.google.com/apikey"),
        Kind(id: "openrouter", name: "OpenRouter", symbol: "arrow.triangle.branch", hint: "Hundreds of models through one OpenRouter account: connect it in the browser, or paste a key.", keyURL: "https://openrouter.ai/settings/keys"),
    ]
    static func kind(_ id: String) -> Kind { kinds.first { $0.id == id } ?? kinds[0] }

    @State private var expanded: Set<String> = []
    @State private var err = ""
    @State private var testing: Set<String> = []
    @State private var prices: LLMModel? = nil
    @State private var renaming: Provider? = nil
    @State private var rekey: Provider? = nil
    @State private var choosing: Provider? = nil
    @State private var advisor = ""
    @State private var advisorPick = ""
    @State private var memSearch: JSON = .null
    @State private var embPick = ""
    @State private var busy = ""
    @State private var removing: Provider? = nil

    var body: some View {
        Form {
            providersSection
            advisorSection
            memorySection
            AddProviderSection(err: $err, onAdded: { id, openrouter in
                expanded.insert(id)
                if openrouter, let p = store.providers.first(where: { $0.id == id }) { choosing = p }
            })
            ErrorLine(text: $err)
        }
        .formStyle(.grouped)
        .task { await loadAdvisor(); await loadMemSearch(); await store.loadProviders(); await store.loadModels() }
        .task(id: memFollowing) {
            while memFollowing && !Task.isCancelled {
                try? await Task.sleep(for: .seconds(3))
                await loadMemSearch()
            }
        }
        .sheet(item: $prices) { m in PricesSheet(model: m, err: $err) }
        .sheet(item: $renaming) { p in RenameProviderSheet(provider: p) }
        .sheet(item: $rekey) { p in ReplaceKeySheet(provider: p) }
        .sheet(item: $choosing) { p in OpenRouterModelsSheet(provider: p) }
        .confirmationDialog("Remove \(removing?.name ?? "")?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
                            presenting: removing) { p in
            Button("Remove", role: .destructive) { remove(p) }
        } message: { _ in
            Text("Its key and its models go. Chats on its models can't run until they switch to another model.")
        }
    }

    private var memFollowing: Bool {
        !memSearch["embedding_model"].string.isEmpty && memSearch["embedded"].int < memSearch["chunks"].int
    }

    // MARK: Providers

    private var providersSection: some View {
        Section {
            if store.providers.isEmpty {
                ContentUnavailableView("No providers yet", systemImage: "cpu",
                                       description: Text("Add your own model server or a vendor's API below, and its models show up here."))
            }
            ForEach(store.providers) { p in
                DisclosureGroup(isExpanded: Binding(get: { expanded.contains(p.id) }, set: { if $0 { expanded.insert(p.id) } else { expanded.remove(p.id) } })) {
                    let ms = store.models.filter { $0.providerID == p.id }
                    if p.kind == "openrouter" { TierRow(provider: p, err: $err) }
                    if ms.isEmpty {
                        Text(p.kind == "openrouter" ? "No models chosen yet." : "No models found yet: refresh once the server is up.")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    ForEach(ms) { m in modelRow(m, provider: p) }
                } label: {
                    providerRow(p)
                }
            }
        } header: { Text("Providers") } footer: {
            Text("Keys stay on the server: agents reach models only through Switchboard, which adds the key.").font(.caption).foregroundStyle(.secondary)
        }
    }

    private func providerRow(_ p: Provider) -> some View {
        let k = Self.kind(p.kind)
        let count = store.models.filter { $0.providerID == p.id }.count
        return HStack(spacing: 10) {
            IconTile(symbol: k.symbol, color: k.color, size: 28)
            VStack(alignment: .leading, spacing: 1) {
                Text(p.name).fontWeight(.medium)
                Text(p.kind == "openai-compatible" ? p.baseURL : "\(k.name) API")
                    .font(p.kind == "openai-compatible" ? .caption.monospaced() : .caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            Tag(text: count == 1 ? "1 model" : "\(count) models")
            Tag(text: p.hasKey ? "key set" : "no key", color: p.hasKey ? .sbGreen : .secondary, symbol: p.hasKey ? "key.fill" : nil)
            if p.kind == "openrouter" {
                Button("Choose models", systemImage: "checklist") { choosing = p }.controlSize(.small)
            }
            Button {
                Task { await refresh(p) }
            } label: {
                if busy == p.id { ProgressView().controlSize(.small) } else { Image(systemName: "arrow.clockwise") }
            }
            .buttonStyle(.borderless).accessibilityLabel("Refresh models").help("Refresh models")
            Menu {
                Button("Rename…", systemImage: "pencil") { renaming = p }
                Button("Replace key…", systemImage: "key") { rekey = p }
                Divider()
                Button("Remove", systemImage: "trash", role: .destructive) { removing = p }
            } label: { Image(systemName: "ellipsis.circle") }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .accessibilityLabel("More for \(p.name)").help("Rename, replace key or remove")
        }
        .contextMenu {
            Button("Rename…") { renaming = p }
            Button("Replace key…") { rekey = p }
            Button("Refresh models") { Task { await refresh(p) } }
            Divider()
            Button("Remove", role: .destructive) { removing = p }
        }
    }

    private func modelRow(_ m: LLMModel, provider p: Provider) -> some View {
        // (the user's display name first; OpenRouter's ids say less than its names)
        let title = !m.caps.labelUser.isEmpty ? m.caps.labelUser
            : p.kind == "openrouter" && !m.caps.label.isEmpty ? (m.caps.label.components(separatedBy: ": ").last ?? m.caps.label) : m.name
        let priced = m.caps.priceIn + m.caps.priceOut > 0
        return HStack(spacing: 8) {
            Circle().fill(m.tested > 0 ? Color.sbGreen : Color.secondary.opacity(0.5)).frame(width: 6, height: 6)
                .help(m.tested > 0 ? "Tested" : "Not tested")
            VStack(alignment: .leading, spacing: 1) {
                Text(title).lineLimit(1)
                if title != m.name { Text(m.name).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1) }
                if !m.caps.note.isEmpty && (m.untested || m.caps.tools == false) {
                    Text(m.caps.note).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
            }
            Spacer()
            ModelChips(model: m)
            if m.caps.effectiveContext == 0 { Tag(text: "ctx ?", color: .sbYellow) }
            Button { prices = m } label: { Image(systemName: priced ? "tag.fill" : "tag") }
                .buttonStyle(.borderless)
                .accessibilityLabel("Prices and context size")
                .help(priced ? String(format: "Prices: $%g in / $%g out per million tokens", m.caps.priceIn, m.caps.priceOut) : "Set prices, for the cost in Usage")
            Button {
                test(m)
            } label: {
                if testing.contains(m.id) || m.testing { ProgressView().controlSize(.small).frame(width: 52) } else { Text(m.tested > 0 ? "Re-test" : "Test").frame(width: 52) }
            }
            .controlSize(.small)
            .disabled(testing.contains(m.id) || m.testing)
        }
        .padding(.leading, 30)
        .contextMenu {
            Button(m.tested > 0 ? "Re-test" : "Test") { test(m) }
            Button("Prices and context size…") { prices = m }
            Button("Copy model id") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(m.id, forType: .string) }
        }
    }

    private func test(_ m: LLMModel) {
        guard let c = store.client else { return }
        testing.insert(m.id)
        Task {
            do { _ = try await c.call("POST", "/models/test", body: ["id": .string(m.id)], timeout: 600); err = "" } catch { err = error.localizedDescription }
            testing.remove(m.id)
            await store.loadModels()
        }
    }

    private func refresh(_ p: Provider) async {
        guard let c = store.client else { return }
        busy = p.id
        do { _ = try await c.call("POST", "/providers/\(p.id)/refresh", timeout: 300); err = "" } catch { err = error.localizedDescription }
        busy = ""
        await store.loadModels()
    }

    private func remove(_ p: Provider) {
        guard let c = store.client else { return }
        Task {
            do { _ = try await c.call("DELETE", "/providers/\(p.id)"); err = "" } catch { err = error.localizedDescription }
            await store.loadProviders(); await store.loadModels()
        }
    }

    // MARK: Advisor

    private var advisorSection: some View {
        Section {
            LabeledContent {
                HStack {
                    Picker("", selection: $advisorPick) {
                        Text("None").tag("")
                        ForEach(store.models) { m in Text(store.modelLabel(m.id)).tag(m.id) }
                        if !advisor.isEmpty && !store.models.contains(where: { $0.id == advisor }) { Text(advisor).tag(advisor) }
                    }
                    .labelsHidden().frame(maxWidth: 240)
                    Button("Use") { saveAdvisor() }.disabled(advisorPick == advisor || busy == "advisor")
                }
            } label: {
                Text("Second opinions")
                Text("A model agents and plain chats consult on their plan, when stuck, or when you ask. Projects can choose their own or turn it off.")
            }
            Text("The coordinator never consults it: it only delegates. Each consultation shows in the chat as a card and counts in Usage under its model. Pick a stronger model than the ones doing the work.")
                .font(.caption).foregroundStyle(.secondary)
        } header: { Text("Advisor") }
    }

    private func loadAdvisor() async {
        guard let c = store.client, let j = try? await c.get("/settings/advisor") else { return }
        advisor = j["model"].string
        advisorPick = advisor
    }

    private func saveAdvisor() {
        guard let c = store.client else { return }
        busy = "advisor"
        Task {
            do {
                let r = try await c.call("PUT", "/settings/advisor", body: ["model": .string(advisorPick)])
                advisor = r["model"].string; advisorPick = advisor; err = ""
                store.toast(advisor.isEmpty ? "No default advisor" : "Chats now consult \(store.modelLabel(advisor))")
            } catch { err = error.localizedDescription; advisorPick = advisor }
            busy = ""
        }
    }

    // MARK: Memory search

    private var memorySection: some View {
        Section {
            let current = memSearch["embedding_model"].string
            LabeledContent {
                HStack {
                    Picker("", selection: $embPick) {
                        Text("Keywords only").tag("")
                        ForEach(store.models) { m in Text(store.modelLabel(m.id)).tag(m.id) }
                        if !current.isEmpty && !store.models.contains(where: { $0.id == current }) { Text(current).tag(current) }
                    }
                    .labelsHidden().frame(maxWidth: 240)
                    Button("Use") { saveEmbedding() }.disabled(embPick == current || busy == "mem")
                    if busy == "mem" { ProgressView().controlSize(.small) }
                }
            } label: {
                Text("Search by meaning")
                Text("Agents always search project memory by keywords. An embedding model also finds passages by meaning.")
            }
            if !current.isEmpty {
                let chunks = memSearch["chunks"].int, embedded = memSearch["embedded"].int
                HStack {
                    ProgressView(value: chunks > 0 ? Double(embedded) / Double(chunks) : 1).frame(maxWidth: 220)
                        .tint(embedded >= chunks ? .sbGreen : .sbAccent)
                    Text("\(embedded) of \(chunks) memory passages embedded").font(.caption).foregroundStyle(.secondary)
                }
            }
            Text("Any provider that serves embeddings works. Switchboard tests the model before saving it; switching models embeds memory again in the background.")
                .font(.caption).foregroundStyle(.secondary)
        } header: { Text("Memory search") }
    }

    private func loadMemSearch() async {
        guard let c = store.client, let j = try? await c.get("/memory-search") else { return }
        let first = !memSearch.exists
        memSearch = j
        if first || busy != "mem" { if first { embPick = j["embedding_model"].string } }
    }

    private func saveEmbedding() {
        guard let c = store.client else { return }
        busy = "mem"
        Task {
            do { _ = try await c.call("PUT", "/memory-search", body: ["embedding_model": .string(embPick)], timeout: 120); err = "" } catch { err = error.localizedDescription }
            busy = ""
            await loadMemSearch()
            embPick = memSearch["embedding_model"].string
        }
    }
}

// MARK: - OpenRouter service tier

private struct TierRow: View {
    @Environment(AppStore.self) private var store
    let provider: Provider
    @Binding var err: String
    @State private var account: JSON = .null
    static let tiers: [(String, String, String)] = [
        ("", "OpenRouter default", "Whatever your OpenRouter workspace uses."),
        ("default", "Standard", "The usual speed and price."),
        ("flex", "Flex", "Cheaper, may be slower or refused when busy."),
        ("priority", "Priority", "Faster, costs more."),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Picker(selection: Binding(get: { provider.serviceTier }, set: { setTier($0) })) {
                ForEach(Self.tiers, id: \.0) { t in Text(t.1).tag(t.0) }
            } label: {
                Text("Service tier")
                Text(Self.tiers.first { $0.0 == provider.serviceTier }?.2 ?? "")
            }
            .help("Sent with every request to this account. Flex is cheaper but slower, and OpenRouter may refuse it when busy; Priority is faster and costs more. A tier your workspace doesn't allow fails the request.")
            if account.exists {
                let usage = account["usage"].double, limit = account["limit"].double
                Text([account["label"].string,
                      String(format: "spent $%.2f", usage),
                      limit > 0 ? String(format: "limit $%.2f ($%.2f left)", limit, account["limit_remaining"].double) : "no limit",
                      account["free_tier"].bool ? "free tier" : ""].filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.leading, 30)
        .task {
            guard let c = store.client else { return }
            account = (try? await c.get("/providers/\(provider.id)/account")) ?? .null
        }
    }

    private func setTier(_ key: String) {
        guard let c = store.client, key != provider.serviceTier else { return }
        Task {
            do { _ = try await c.call("PATCH", "/providers/\(provider.id)", body: ["service_tier": .string(key)]); err = "" } catch { err = error.localizedDescription }
            await store.loadProviders()
        }
    }
}

// MARK: - Sheets

private struct PricesSheet: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let model: LLMModel
    @Binding var err: String
    @State private var ctx = ""
    @State private var pin = ""
    @State private var pcached = ""
    @State private var pout = ""
    @State private var label = ""
    @State private var local = ""

    /// A server with Operator also takes display names (they came at the same API level).
    private var labels: Bool { store.whoami["operator"].bool }

    var body: some View {
        Form {
            if labels {
                Section {
                    TextField("Display name", text: $label, prompt: Text(model.caps.label.isEmpty ? model.name : model.caps.label))
                        .accessibilityIdentifier("modelDisplayName")
                } footer: {
                    Text("Shown wherever this model is named: the pickers, a chat's header, @ mentions and the agents' list of models. Empty uses the vendor's name.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Section {
                TextField("Context (tokens)", text: $ctx, prompt: Text(model.caps.context > 0 ? "\(model.caps.context)" : "as reported"))
                    .help("Context size in tokens; empty uses what the endpoint reports. Agents summarise the conversation before reaching it.")
                TextField("Input $/M", text: $pin, prompt: Text("0.00"))
                TextField("Cached $/M", text: $pcached, prompt: Text("0.00"))
                TextField("Output $/M", text: $pout, prompt: Text("0.00"))
            } header: {
                Text(model.label)
            } footer: {
                Text("Prices are USD per million tokens, used only for the cost in Usage. Cache writes are priced as input; an empty cached price uses the input price.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            ErrorLine(text: $local)
        }
        .formStyle(.grouped)
        .frame(width: 440)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) { Button("Save") { save() } }
        }
        .onAppear {
            ctx = model.caps.contextUser > 0 ? "\(model.caps.contextUser)" : ""
            pin = model.caps.priceIn > 0 ? "\(model.caps.priceIn)" : ""
            pcached = model.caps.priceCached > 0 ? "\(model.caps.priceCached)" : ""
            pout = model.caps.priceOut > 0 ? "\(model.caps.priceOut)" : ""
            label = model.caps.labelUser
        }
    }

    private func save() {
        guard let c = store.client else { return }
        var body: JSON = ["price_in": .number(Fmt.number(pin)), "price_out": .number(Fmt.number(pout)),
                          "price_cached": .number(Fmt.number(pcached)), "context": .num(Int(Fmt.number(ctx).rounded()))]
        let name = label.trimmingCharacters(in: .whitespacesAndNewlines)  // ("" clears it)
        if labels && name != model.caps.labelUser {
            var o = body.object; o["label"] = .string(name); body = .object(o)
        }
        Task {
            do {
                _ = try await c.call("PATCH", "/models/\(model.id)", body: body)
                await store.loadModels()
                dismiss()
            } catch { local = error.localizedDescription }
        }
    }
}

private struct RenameProviderSheet: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let provider: Provider
    @State private var name = ""
    @State private var err = ""
    @State private var saving = false

    var problem: String { Fmt.nameProblem(name, taken: store.providers.filter { $0.id != provider.id }.map(\.name), what: "provider") }

    var body: some View {
        Form {
            Section("Rename \(provider.name)") {
                TextField("Name", text: $name, prompt: Text("Name, e.g. Work")).onSubmit(save)
                if !problem.isEmpty && !name.isEmpty { Text(problem).font(.caption).foregroundStyle(.sbYellow) }
            }
            ErrorLine(text: $err)
        }
        .formStyle(.grouped)
        .frame(width: 400)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) { Button("Save", action: save).disabled(!problem.isEmpty || saving) }
        }
        .onAppear { name = provider.name }
    }

    private func save() {
        guard problem.isEmpty, let c = store.client else { return }
        saving = true
        Task {
            do {
                _ = try await c.call("PATCH", "/providers/\(provider.id)", body: ["name": .string(Fmt.cleanName(name))])
                await store.loadProviders()
                dismiss()
            } catch { err = error.localizedDescription }
            saving = false
        }
    }
}

private struct ReplaceKeySheet: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let provider: Provider
    @State private var key = ""
    @State private var err = ""
    @State private var saving = false

    var body: some View {
        Form {
            Section {
                SecureField("API key", text: $key)
            } header: { Text("Replace the key of \(provider.name)") } footer: {
                Text(provider.kind == "openrouter" ? "OpenRouter checks the key before it's saved. The models are listed again."
                     : "The key is kept encrypted on the server and never shown again. The models are listed again.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            ErrorLine(text: $err)
        }
        .formStyle(.grouped)
        .frame(width: 440)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button("Replace") { save() }.disabled(key.trimmingCharacters(in: .whitespaces).isEmpty || saving)
            }
        }
    }

    private func save() {
        guard let c = store.client else { return }
        saving = true
        Task {
            do {
                _ = try await c.call("PATCH", "/providers/\(provider.id)", body: ["api_key": .string(key.trimmingCharacters(in: .whitespaces))], timeout: 120)
                await store.loadProviders(); await store.loadModels()
                dismiss()
            } catch { err = error.localizedDescription }
            saving = false
        }
    }
}

// MARK: - Adding a provider

private struct AddProviderSection: View {
    @Environment(AppStore.self) private var store
    @Binding var err: String
    var onAdded: (String, Bool) -> Void
    @State private var kind = "openai-compatible"
    @State private var name = ""
    @State private var url = ""
    @State private var key = ""
    @State private var busy = false
    @State private var orStep = ""   // "", starting, browser, finishing
    @State private var auth: LoopbackAuth? = nil
    @State private var orNonce = ""

    var info: ModelsPane.Kind { ModelsPane.kind(kind) }
    var compat: Bool { kind == "openai-compatible" }
    var ready: Bool {
        !name.trimmingCharacters(in: .whitespaces).isEmpty
            && (compat ? (url.trimmingCharacters(in: .whitespaces).hasPrefix("http://") || url.trimmingCharacters(in: .whitespaces).hasPrefix("https://"))
                : !key.trimmingCharacters(in: .whitespaces).isEmpty)
    }

    var body: some View {
        Section("Add a provider") {
            Picker("Kind", selection: $kind) {
                ForEach(ModelsPane.kinds) { k in Text(k.name).tag(k.id) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .onChange(of: kind) {
                if name.isEmpty || ModelsPane.kinds.contains(where: { $0.name == name }) { name = compat ? "" : freeName(info.name) }
            }
            HStack(alignment: .top) {
                IconTile(symbol: info.symbol, color: info.color, size: 24)
                Text(info.hint).font(.callout).foregroundStyle(.secondary)
                Spacer()
                if !info.keyURL.isEmpty {
                    Button("Get a key", systemImage: "arrow.up.forward.square") { store.openExternal(info.keyURL) }.buttonStyle(.link)
                }
            }
            if kind == "openrouter" {
                HStack {
                    Button {
                        orStep.isEmpty ? connectOpenRouter() : cancelOpenRouter()
                    } label: {
                        Label(orStep.isEmpty ? "Connect with OpenRouter" : "Cancel", systemImage: orStep.isEmpty ? "person.badge.key" : "xmark")
                    }
                    .buttonStyle(.borderedProminent)
                    if !orStep.isEmpty {
                        ProgressView().controlSize(.small)
                        Text(orStep == "browser" ? "Waiting for the browser…" : orStep == "finishing" ? "Finishing…" : "Starting…")
                            .foregroundStyle(.secondary)
                    }
                }
                Text("Sign in on OpenRouter in the browser and approve Switchboard: the key it makes is saved on the server. Or paste a key you made yourself:")
                    .font(.caption).foregroundStyle(.secondary)
            }
            TextField("Name", text: $name)
            if compat { TextField("Address", text: $url, prompt: Text("Address, e.g. http://host:port/v1")) }
            SecureField(compat ? "API key (optional)" : "API key", text: $key)
            HStack {
                Spacer()
                if busy { ProgressView().controlSize(.small) }
                Button("Add provider", systemImage: "plus") { add() }.disabled(!ready || busy)
            }
        }
        .onDisappear { cancelOpenRouter() }
    }

    private func freeName(_ base: String) -> String {
        let taken = Set(store.providers.map { $0.name.lowercased() })
        if !taken.contains(base.lowercased()) { return base }
        var i = 2
        while taken.contains("\(base) (\(i))".lowercased()) { i += 1 }
        return "\(base) (\(i))"
    }

    private func add() {
        guard let c = store.client else { return }
        busy = true
        let body: JSON = ["name": .string(Fmt.cleanName(name)), "kind": .string(kind),
                          "base_url": .string(compat ? url.trimmingCharacters(in: .whitespaces) : ""),
                          "api_key": .string(key.trimmingCharacters(in: .whitespaces))]
        Task {
            do {
                let r = try await c.call("POST", "/providers", body: body, timeout: 180)
                err = r["warning"].string
                name = ""; url = ""; key = ""
                await store.loadProviders(); await store.loadModels()
                onAdded(r["provider"]["id"].string, kind == "openrouter")
            } catch { err = error.localizedDescription }
            busy = false
        }
    }

    // OpenRouter's OAuth with PKCE: a loopback listener, the server's nonce, the browser.
    private func connectOpenRouter() {
        guard let c = store.client else { return }
        cancelOpenRouter()
        let a = LoopbackAuth()
        a.okPage = ("OpenRouter is connected", "You can close this tab and go back to Switchboard.")
        auth = a
        orStep = "starting"
        let wanted = freeName("OpenRouter")
        Task {
            let ok = await a.listen(timeoutSeconds: 600) { outcome in
                Task { @MainActor in
                    switch outcome {
                    case .failed(let why):
                        if !orNonce.isEmpty { _ = try? await c.call("DELETE", "/openrouter/auth/\(orNonce)") }
                        if why != "cancelled" { err = why }
                        orStep = ""; orNonce = ""; auth = nil
                    case .query(let q, _):
                        orStep = "finishing"
                        do {
                            let r = try await c.call("POST", "/openrouter/connect", body: ["state": .string(orNonce), "code": .string(q["code"] ?? ""), "name": .string(wanted)], timeout: 120)
                            err = r["warning"].string
                            await store.loadProviders(); await store.loadModels()
                            store.toast("OpenRouter is connected: choose its models")
                            onAdded(r["provider"]["id"].string, true)
                        } catch { err = error.localizedDescription }
                        orStep = ""; orNonce = ""; auth = nil
                    }
                }
            }
            guard ok else { err = "Couldn't open a local port for the browser to come back to."; orStep = ""; auth = nil; return }
            do {
                let r = try await c.call("POST", "/openrouter/auth", body: ["callback_url": .string(a.callbackBase)])
                let nonce = r["state"].string
                guard auth === a else { if !nonce.isEmpty { _ = try? await c.call("DELETE", "/openrouter/auth/\(nonce)") }; return }
                orNonce = nonce
                guard let page = URL(string: r["url"].string), page.scheme == "https", page.host() == "openrouter.ai", !nonce.isEmpty,
                      r["callback_url"].string == a.callbackBase + "/" + nonce else {
                    err = "The server sent an unexpected sign-in address."
                    a.cancel(); return
                }
                a.expect(path: "/callback/" + nonce)
                orStep = "browser"
                NSWorkspace.shared.open(page)
            } catch {
                err = error.localizedDescription
                a.cancel()
            }
        }
    }

    private func cancelOpenRouter() { auth?.cancel() }
}

// MARK: - OpenRouter: choosing models from its catalog

private struct OpenRouterModelsSheet: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let provider: Provider
    @State private var catalog: [JSON] = []
    @State private var picked: Set<String> = []
    @State private var query = ""
    @State private var onlyPicked = false
    @State private var loading = true
    @State private var saving = false
    @State private var initial: Set<String> = []
    @State private var err = ""

    var shown: [JSON] {
        let q = query.lowercased()
        return catalog.filter { m in
            (!onlyPicked || picked.contains(m["id"].string))
                && (q.isEmpty || m["id"].string.lowercased().contains(q) || m["name"].string.lowercased().contains(q))
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                TextField("Search models", text: $query).textFieldStyle(.roundedBorder)
                Toggle("Chosen only", isOn: $onlyPicked).toggleStyle(.checkbox)
                Button { Task { await load(fresh: true) } } label: { Image(systemName: "arrow.clockwise") }
                    .accessibilityLabel("Reload the catalog").help("Reload the catalog")
            }
            .padding(12)
            if loading {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(shown, id: \.self) { m in row(m) }.listStyle(.inset)
            }
            ErrorLine(text: $err).padding(.horizontal, 12)
            HStack {
                Text("\(picked.count) chosen").foregroundStyle(.secondary)
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") { save() }.keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
                    // never on an empty catalog: saving nothing would remove every model of it
                    .disabled(saving || loading || catalog.isEmpty || picked == initial)
            }
            .padding(12)
        }
        .frame(width: 680, height: 540)
        .task { await load(fresh: false) }
    }

    private func row(_ m: JSON) -> some View {
        let id = m["id"].string, usable = m["usable"].boolOrNil ?? true
        return Toggle(isOn: Binding(get: { picked.contains(id) }, set: { if $0 { picked.insert(id) } else { picked.remove(id) } })) {
            HStack {
                VStack(alignment: .leading, spacing: 1) {
                    Text(m["name"].string.isEmpty ? id : m["name"].string).lineLimit(1)
                    Text(usable ? id : "\(id) · \(m["reason"].string)").font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                if m["tools"].bool { Tag(text: "tools") }
                if m["vision"].bool { Tag(text: "vision") }
                if m["reasoning"].bool { Tag(text: "reasoning") }
                if m["context"].int > 0 { Tag(text: ModelChips.context(m["context"].int)) }
                Text(String(format: "$%g / $%g", m["price_in"].double, m["price_out"].double))
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary).frame(width: 90, alignment: .trailing)
            }
        }
        .toggleStyle(.checkbox)
        .disabled(!usable && !picked.contains(id))
    }

    private func load(fresh: Bool) async {
        guard let c = store.client else { return }
        loading = true
        do {
            let j = try await c.get("/providers/\(provider.id)/catalog", query: fresh ? ["fresh": "1"] : [:])
            catalog = j.array
            if picked.isEmpty { picked = Set(catalog.filter { $0["enabled"].bool }.map { $0["id"].string }) }
            initial = picked
            err = ""
        } catch { err = error.localizedDescription }
        loading = false
    }

    private func save() {
        guard let c = store.client else { return }
        saving = true
        Task {
            do {
                _ = try await c.call("PUT", "/providers/\(provider.id)/models", body: ["enabled": .array(picked.sorted().map { .string($0) })], timeout: 120)
                await store.loadModels()
                dismiss()
            } catch { err = error.localizedDescription }
            saving = false
        }
    }
}
