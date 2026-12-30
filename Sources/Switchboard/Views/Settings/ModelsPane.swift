import SwiftUI

/// Settings → Models: providers with their models, the advisor, memory search and adding a
/// provider. Keys stay on the server: agents reach models only through Switchboard.
struct ModelsPane: View {
    @Environment(AppStore.self) private var store

    struct Kind: Identifiable {
        let id: String, name: String, symbol: String, hint: String, keyURL: String
        var color: Color {
            switch id {
            case "anthropic", "claude-subscription": return .sbOrange
            case "openai", "chatgpt-plan": return .sbGreen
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
        // Anthropic's second way in (picked under Anthropic, not in the kinds' row): the plan's token, for Claude Code
        Kind(id: "claude-subscription", name: "Claude subscription", symbol: "sparkles", hint: "Your Claude Pro or Max plan, for agents only, through the official Claude Code. Run claude setup-token in a terminal and paste the token it prints: it's valid for a year and stays on the server.", keyURL: ""),
        // OpenAI's second way in: signing in with ChatGPT
        Kind(id: "chatgpt-plan", name: "ChatGPT plan", symbol: "brain", hint: "", keyURL: ""),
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
    /// This session's failed tests (id → why, when): shown until a test passes since.
    @State private var failed: [String: (why: String, at: Int64)] = [:]
    /// The providers whose older models are unfolded.
    @State private var showOlder: Set<String> = []
    @State private var now = Int64(Date().timeIntervalSince1970 * 1000)

    var body: some View {
        Form {
            providersSection
            if !store.stagesSupported { advisorSection }  // (each project's own stages since API level 3)
            memorySection
            AddProviderSection(err: $err, onAdded: { id, openrouter in
                expanded.insert(id)
                if openrouter, let p = store.providers.first(where: { $0.id == id }) { choosing = p }
            })
            ErrorLine(text: $err)
        }
        .formStyle(.grouped)
        .task { await loadAdvisor(); await loadMemSearch(); await store.loadProviders(); await store.loadModels(fresh: true) }
        .task(id: memFollowing) {
            while memFollowing && !Task.isCancelled {
                try? await Task.sleep(for: .seconds(3))
                await loadMemSearch()
            }
        }
        // (the token's end is read against a clock that moves while the page is open)
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(600))
                now = Int64(Date().timeIntervalSince1970 * 1000)
            }
        }
        .sheet(isPresented: Bindable(ChatGPTPlan.shared).asksConsent) { ChatGPTPlanConsent() }
        .sheet(item: $prices) { m in PricesSheet(model: m, err: $err) }
        .sheet(item: $renaming) { p in RenameProviderSheet(provider: p) }
        .sheet(item: $rekey) { p in ReplaceKeySheet(provider: p) }
        .sheet(item: $choosing) { p in OpenRouterModelsSheet(provider: p) }
        .confirmationDialog(removing?.kind == "chatgpt-plan" ? "Disconnect \(removing?.name ?? "")?" : "Remove \(removing?.name ?? "")?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
                            presenting: removing) { p in
            Button(p.kind == "chatgpt-plan" ? "Disconnect" : "Remove", role: .destructive) { remove(p) }
        } message: { p in
            Text((p.kind == "chatgpt-plan" ? "The sign-in ends at OpenAI and its models go." : "Its key and its models go.") + " Chats on its models can't run until they switch to another model.")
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
                    let base = ModelsLogic.shared(ms)
                    let older = ModelsLogic.olderIDs(ms) { $0.id == advisor || !failure($0).isEmpty }
                    let unfolded = showOlder.contains(p.id)
                    if p.kind == "openrouter" { TierRow(provider: p, err: $err) }
                    if p.kind == "chatgpt-plan" { ChatGPTPlanView(provider: p) { expanded.insert($0) }.padding(.leading, 30) }
                    if ms.isEmpty {
                        Text(p.kind == "openrouter" ? "No models chosen yet." : "No models found yet: refresh once the server is up.")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    ForEach(ms.filter { unfolded || !older.contains($0.id) }) { m in modelRow(m, provider: p, base: base) }
                    if !older.isEmpty {
                        Button {
                            if unfolded { showOlder.remove(p.id) } else { showOlder.insert(p.id) }
                        } label: {
                            Label(unfolded ? "Hide older models" : older.count == 1 ? "1 older model" : "\(older.count) older models",
                                  systemImage: unfolded ? "chevron.down" : "chevron.right")
                                .font(.callout).foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain).padding(.leading, 30)
                    }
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
        let ms = store.models.filter { $0.providerID == p.id }
        let count = ms.count
        let tok = ModelsLogic.tokenState(p, now: now)
        let tag = ModelsLogic.keyTag(p, now: now)
        let sharedLine = ModelsLogic.sharedText(ModelsLogic.shared(ms))
        return HStack(spacing: 10) {
            IconTile(symbol: k.symbol, color: k.color, size: 28)
            VStack(alignment: .leading, spacing: 1) {
                Text(p.name).fontWeight(.medium)
                Text(ModelsLogic.providerLine(p, kindName: k.name, now: now))
                    .font(p.kind == "openai-compatible" ? .caption.monospaced() : .caption)
                    .foregroundStyle(tok == .expired ? Color.sbRed : tok == .soon ? .sbYellow : .secondary).lineLimit(1)
            }
            Spacer()
            // what all its models share, said once
            if !sharedLine.isEmpty { Text(sharedLine).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
            Tag(text: count == 1 ? "1 model" : "\(count) models")
            if p.kind == "chatgpt-plan" {
                let st = ChatGPTPlan.stateText(p.chatgptPlan)
                Tag(text: st.text, color: st.color, symbol: st.symbol)
            } else {
            Tag(text: tag.text, color: tok == .expired ? .sbRed : tok == .soon ? .sbYellow : p.hasKey ? .sbGreen : .secondary,
                symbol: p.hasKey ? "key.fill" : nil)
                .help(tag.tip)
            }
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
                if p.kind != "chatgpt-plan" { Button(p.subscription ? "Replace token…" : "Replace key…", systemImage: "key") { rekey = p } }
                Divider()
                Button(p.kind == "chatgpt-plan" ? "Disconnect" : "Remove", systemImage: "trash", role: .destructive) { removing = p }
            } label: { Image(systemName: "ellipsis.circle") }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .accessibilityLabel("More for \(p.name)").help(p.kind == "chatgpt-plan" ? "Rename or disconnect" : p.subscription ? "Rename, replace token or remove" : "Rename, replace key or remove")
        }
        .contextMenu {
            Button("Rename…") { renaming = p }
            if p.kind != "chatgpt-plan" { Button(p.subscription ? "Replace token…" : "Replace key…") { rekey = p } }
            Button("Refresh models") { Task { await refresh(p) } }
            Divider()
            Button(p.kind == "chatgpt-plan" ? "Disconnect" : "Remove", role: .destructive) { removing = p }
        }
    }

    private func failure(_ m: LLMModel) -> String { ModelsLogic.failure(m, session: failed[m.id]) }

    /// One line a model: how its test stands (a dot, and when), only what it has that the rest
    /// don't (the provider's header says what they share), Test while it needs one, and a menu.
    private func modelRow(_ m: LLMModel, provider p: Provider, base: ModelsLogic.Shared) -> some View {
        // (the user's display name first; OpenRouter's ids say less than its names)
        let title = !m.caps.labelUser.isEmpty ? m.caps.labelUser
            : p.kind == "openrouter" && !m.caps.label.isEmpty ? (m.caps.label.components(separatedBy: ": ").last ?? m.caps.label) : m.name
        let fail = failure(m)
        let sub = p.agentsOnly  // (answers agents only: no test)
        let busy = testing.contains(m.id) || m.testing
        let needsTest = !sub && (!fail.isEmpty || m.tested == 0)
        let ctx = m.caps.effectiveContext
        let dot: Color = !fail.isEmpty ? .sbRed : sub ? .secondary.opacity(0.6) : m.tested > 0 ? .sbGreen : .sbYellow
        return HStack(spacing: 8) {
            Circle().fill(dot).frame(width: 7, height: 7)
                .help(!fail.isEmpty ? "Its last test failed" : sub ? "Answers agents only: not tested" : m.tested > 0 ? "Tested" : "Not tested")
            VStack(alignment: .leading, spacing: 1) {
                Text(title).lineLimit(1)
                if !fail.isEmpty {
                    Text("last test: " + fail).font(.caption).foregroundStyle(.sbRed).lineLimit(2).textSelection(.enabled)
                } else if title != m.name {
                    Text(m.name).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            .layoutPriority(1)
            if m.id == advisor { Tag(text: "advisor", color: .sbAccent).help("The advisor chats consult") }
            if !base.tools && m.caps.tools == true { Tag(text: "tools") }
            if m.caps.tools == false { Tag(text: "chat only", color: .sbYellow) }
            if !base.vision && m.caps.vision == true { Tag(text: "vision") }
            if !base.reasoning && m.caps.reasoning == true { Tag(text: "reasoning") }
            // a larger context than the rest, or none known (set it with the prices)
            if ctx == 0 || ctx > base.ctx {
                Button { prices = m } label: {
                    Tag(text: ctx > 0 ? "\(ModelsLogic.ctxText(ctx)) context" : "context ?", color: ctx > 0 ? .sbBlue : .sbYellow)
                }
                .buttonStyle(.plain).help("Context size: set it with the prices")
            }
            Spacer()
            if !sub && fail.isEmpty {
                Text(busy ? "testing" : m.tested > 0 ? ModelsLogic.testedText(m.tested, now: now) : "untested")
                    .font(.caption).foregroundStyle(busy || m.tested == 0 ? Color.sbYellow : .secondary)
                    .help(busy ? "Testing what this model can do…" : m.tested == 0 ? "Not tested yet, so chats on it can't see images. Switchboard tests it on its own; Test runs it now." : "")
            }
            if needsTest {
                Button { test(m) } label: {
                    if busy { ProgressView().controlSize(.small).frame(width: 52) } else { Text(fail.isEmpty ? "Test" : "Re-test").frame(width: 52) }
                }
                .controlSize(.small).disabled(busy)
            }
            Menu {
                if !needsTest && !sub { Button("Re-test", systemImage: "arrow.clockwise") { test(m) }.disabled(busy) }
                Button("Name, prices and context…", systemImage: "tag") { prices = m }
                Button("Copy model id", systemImage: "doc.on.doc") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(m.id, forType: .string) }
            } label: { Image(systemName: "ellipsis") }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .accessibilityLabel("More for \(title)")
        }
        .padding(.leading, 30)
        .contextMenu {
            if !sub { Button(m.tested > 0 ? "Re-test" : "Test") { test(m) } }
            Button("Name, prices and context…") { prices = m }
            Button("Copy model id") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(m.id, forType: .string) }
        }
    }

    private func test(_ m: LLMModel) {
        guard let c = store.client else { return }
        testing.insert(m.id)
        Task {
            do {
                _ = try await c.call("POST", "/models/test", body: ["id": .string(m.id)], timeout: 600)
                failed[m.id] = nil
            } catch {
                // (said on its row, not in the pane's error line)
                var why = error.localizedDescription.replacingOccurrences(of: "`", with: "")
                if why.hasPrefix("model call failed:") { why = String(why.dropFirst("model call failed:".count)).trimmingCharacters(in: .whitespaces) }
                failed[m.id] = (why, Int64(Date().timeIntervalSince1970 * 1000))
            }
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
            do {
                let r = try await c.confirmed("DELETE", "/providers/\(p.id)", purpose: p.kind == "chatgpt-plan" ? "Disconnect your ChatGPT plan" : "Remove this provider")
                err = r["warning"].string
            } catch let e as ConfirmRefused where e.reason == ConfirmRefused.cancelled.reason {} catch { err = error.localizedDescription }
            await store.loadProviders(); await store.loadModels()
        }
    }

    // MARK: Advisor

    private var advisorSection: some View {
        Section {
            LabeledContent {
                HStack {
                    ModelField(models: store.models, choices: [.init(id: "", name: "None")], value: advisorPick, label: "Advisor") { advisorPick = $0 }
                        .frame(maxWidth: 260, alignment: .trailing)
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
                    // (not a subscription's models: they answer agents only)
                    ModelField(models: ownCallModels, choices: [.init(id: "", name: "Keywords only")], value: embPick, label: "Embedding model") { embPick = $0 }
                        .frame(maxWidth: 260, alignment: .trailing)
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

    /// The models Switchboard's own calls can use: not a subscription's (agents only).
    private var ownCallModels: [LLMModel] {
        let subs = Set(store.providers.filter(\.agentsOnly).map(\.id))
        return store.models.filter { !subs.contains($0.providerID) }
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

    var problem: String { ModelsLogic.keyProblem(provider.kind, key) }

    var body: some View {
        let sub = provider.subscription
        Form {
            Section {
                SecureField(sub ? "New token from claude setup-token" : "API key", text: $key)
                if !problem.isEmpty { Text(problem).font(.caption).foregroundStyle(.sbRed) }
            } header: { Text(sub ? "Replace this Claude subscription's token" : "Replace the key of \(provider.name)") } footer: {
                Text(sub ? "Run claude setup-token in a terminal and paste the token it prints: its year starts again."
                     : provider.kind == "openrouter" ? "OpenRouter checks the key before it's saved. The models are listed again."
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
                Button("Replace") { save() }.disabled(ModelsLogic.keyText(provider.kind, key).isEmpty || !problem.isEmpty || saving)
            }
        }
    }

    private func save() {
        guard let c = store.client else { return }
        saving = true
        let purpose = provider.subscription ? "Replace this Claude subscription's token" : "Change a model provider"
        Task {
            do {
                // (the token is in the held body only, never in the confirmation's purpose or path)
                _ = try await c.confirmed("PATCH", "/providers/\(provider.id)", body: ["api_key": .string(ModelsLogic.keyText(provider.kind, key))],
                                          purpose: purpose, timeout: 120)
                await store.loadProviders(); await store.loadModels()
                dismiss()
            } catch let e as ConfirmRefused where e.reason == ConfirmRefused.cancelled.reason {
                // given up: the field stays, as it was
            } catch { err = error.localizedDescription.replacingOccurrences(of: "`", with: "") }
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
    var sub: Bool { kind == "claude-subscription" }
    var gpt: Bool { kind == "chatgpt-plan" }
    var problem: String { compat ? "" : ModelsLogic.keyProblem(kind, key) }
    var ready: Bool {
        !name.trimmingCharacters(in: .whitespaces).isEmpty && problem.isEmpty
            && (compat ? (url.trimmingCharacters(in: .whitespaces).hasPrefix("http://") || url.trimmingCharacters(in: .whitespaces).hasPrefix("https://"))
                : !ModelsLogic.keyText(kind, key).isEmpty)
    }
    /// The kinds' row: a Claude subscription is picked under Anthropic.
    private var rowKind: Binding<String> {
        Binding(get: { sub ? "anthropic" : gpt ? "openai" : kind }, set: { kind = $0 })
    }

    var body: some View {
        Section("Add a provider") {
            Picker("Kind", selection: rowKind) {
                ForEach(ModelsPane.kinds.filter { $0.id != "claude-subscription" && $0.id != "chatgpt-plan" }) { k in Text(k.name).tag(k.id) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .onChange(of: kind) {
                // (a key belongs to its vendor, and a subscription's token goes to Anthropic only:
                //  a pasted one never follows a switch of kind)
                key = ""
                if name.isEmpty || ModelsPane.kinds.contains(where: { $0.name == name || freeName($0.name) == name }) { name = compat ? "" : freeName(info.name) }
            }
            if kind == "anthropic" || sub {
                Picker("Connect with", selection: $kind) {
                    Text("API key").tag("anthropic")
                    Text("Claude subscription").tag("claude-subscription")
                }
                .pickerStyle(.radioGroup).horizontalRadioGroupLayout()
            }
            if kind == "openai" || gpt, store.whoami["chatgpt_plan"].bool {
                Picker("Connect with", selection: $kind) {
                    Text("API key").tag("openai")
                    Text("ChatGPT plan").tag("chatgpt-plan")
                }
                .pickerStyle(.radioGroup).horizontalRadioGroupLayout()
            }
            if gpt {
                if store.providers.contains(where: { $0.kind == "chatgpt-plan" }) {
                    Label("Your ChatGPT plan is in the list of providers above. A server has one ChatGPT account at a time.", systemImage: "info.circle")
                        .foregroundStyle(.secondary)
                } else {
                    ChatGPTPlanView { onAdded($0, false) }
                }
            } else {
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
            SecureField(compat ? "API key (optional)" : sub ? "Token from claude setup-token" : "API key", text: $key)
            if !problem.isEmpty { Text(problem).font(.caption).foregroundStyle(.sbRed) }
            HStack {
                Spacer()
                if busy { ProgressView().controlSize(.small) }
                Button("Add provider", systemImage: "plus") { add() }.disabled(!ready || busy)
            }
            }
        }
        // (a typed key or token doesn't outlive the page)
        .onDisappear { cancelOpenRouter(); if !busy { key = "" } }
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
        let k = kind
        let body: JSON = ["name": .string(Fmt.cleanName(name)), "kind": .string(k),
                          "base_url": .string(compat ? url.trimmingCharacters(in: .whitespaces) : ""),
                          "api_key": .string(ModelsLogic.keyText(k, key))]
        Task {
            do {
                let r = try await c.confirmed("POST", "/providers", body: body, purpose: "Add a model provider", timeout: 180)
                err = r["warning"].string
                name = ""; url = ""; key = ""
                await store.loadProviders(); await store.loadModels()
                onAdded(r["provider"]["id"].string, k == "openrouter")
            } catch let e as ConfirmRefused where e.reason == ConfirmRefused.cancelled.reason {
                // given up: the form stays, as it was
            } catch { err = ModelsLogic.addError(k, error.localizedDescription) }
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
                if m["context"].int > 0 { Tag(text: ModelNames.contextText(m["context"].int)) }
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
