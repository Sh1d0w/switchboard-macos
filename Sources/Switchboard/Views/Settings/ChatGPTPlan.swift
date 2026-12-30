import SwiftUI

/// Signing in with ChatGPT, to run agents on the user's plan (server API level 6): the browser
/// signs in at OpenAI and comes back to a loopback address, and the server does the exchange.
/// It carries on while Settings is closed.
@Observable @MainActor
final class ChatGPTPlan {
    static let shared = ChatGPTPlan()

    enum Step { case none, starting, browser, finishing }
    private(set) var step = Step.none
    var error = ""
    /// A sign-in was started: another account can be asked for (OpenAI's page may be stuck on one).
    private(set) var tried = false
    /// The user's yes to spending the plan is due (a sheet of the Models page).
    var asksConsent = false
    private(set) var saving = false

    @ObservationIgnored private var auth: LoopbackAuth?
    @ObservationIgnored private var state = ""
    @ObservationIgnored private var client: APIClient?
    @ObservationIgnored private var onConnected: (String) -> Void = { _ in }
    /// What opens the sign-in page.
    @ObservationIgnored var openPage: (URL) -> Bool = { NSWorkspace.shared.open($0) }

    // MARK: Rules

    /// A sign-in page the server named: OpenAI's own only (or this computer, a stand-in for development).
    nonisolated static func signInPage(_ s: String) -> URL? {
        guard let u = URL(string: s), u.user == nil, u.password == nil else { return nil }
        let standIn = u.scheme == "http" && u.host() == "127.0.0.1"
        return standIn || (u.scheme == "https" && u.host() == "auth.openai.com") ? u : nil
    }

    /// The address the browser ended on, pasted: its `error`, or why it won't do.
    nonisolated static func pasted(_ address: String, state: String) -> (refusal: String, problem: String) {
        let c = URLComponents(string: address.trimmingCharacters(in: .whitespacesAndNewlines))
        var rest = URLComponents()
        var f = c?.percentEncodedFragment ?? ""
        if f.hasPrefix("?") { f.removeFirst() }
        rest.percentEncodedQuery = f
        func value(_ k: String) -> String {
            for items in [c?.queryItems, rest.queryItems] {
                if let v = items?.first(where: { $0.name == k })?.value, !v.isEmpty { return v }
            }
            return ""
        }
        if value("state").isEmpty || (value("code").isEmpty && value("error").isEmpty) {
            return ("", "That isn't the whole address the browser ended on: it has code=… and state=… in it.")
        }
        if value("state") != state { return ("", "That address belongs to another sign-in. Paste the one the browser ended on now.") }
        return (value("error"), "")
    }

    /// How the plan stands, in its provider's row.
    nonisolated static func stateText(_ plan: JSON) -> (text: String, symbol: String, color: Color) {
        if plan["state"].string == "reconnect" { return ("sign in again", "personalhotspot.slash", .sbRed) }
        if !plan["consent"].bool { return ("not confirmed", "questionmark.circle", .sbYellow) }
        if plan["state"].string == "limit" { return ("limit reached", "gauge.with.dots.needle.100percent", .sbYellow) }
        return ("connected", "checkmark.circle", .sbGreen)
    }

    // MARK: Signing in

    func signIn(_ store: AppStore, other: Bool, onConnected: @escaping (String) -> Void) {
        cancel()
        guard let c = store.client else { return }
        error = ""; tried = true; client = c
        self.onConnected = onConnected
        let a = LoopbackAuth()
        a.stays = true
        auth = a
        step = .starting
        Task {
            let ok = await a.listen(timeoutSeconds: 600) { [weak self] o in self?.cameBack(o, from: a, store) }
            guard auth === a else { a.cancel(); return }
            guard ok else { finish("Couldn't open a local port for the browser to come back to."); return }
            do {
                let r = try await c.call("POST", "/chatgpt-plan/auth", body: ["callback": .string(a.callbackURL), "other_account": .bool(other)])
                guard auth === a else {  // given up meanwhile: the server forgets it too
                    forget(r["state"].string, c)
                    return
                }
                open(r)
            } catch { if auth === a { finish(error.localizedDescription) } }
        }
    }

    private func open(_ r: JSON) {
        state = r["state"].string
        guard !state.isEmpty, let page = Self.signInPage(r["url"].string) else {
            finish("The server sent an unexpected sign-in address.")
            return
        }
        auth?.expect(path: "/callback", state: state)
        step = .browser
        if !openPage(page) { error = "Couldn't open the browser." }
    }

    private func cameBack(_ o: LoopbackAuth.Outcome, from a: LoopbackAuth, _ store: AppStore) {
        guard auth === a else { return }
        switch o {
        case .failed(let why): finish(why)
        case .query(let q, _):
            var body: [String: JSON] = [:]
            for k in ["state", "code", "client_id", "iss", "error"] { body[k] = .string(q[k] ?? "") }
            complete(refusal: q["error"] ?? "", body, store)
        }
    }

    /// The address pasted instead; why it won't do, or "".
    func paste(_ address: String, _ store: AppStore) -> String {
        guard step == .browser else { return "" }
        let r = Self.pasted(address, state: state)
        if !r.problem.isEmpty { return r.problem }
        auth?.expect(path: "")  // (the browser may still come back)
        complete(refusal: r.refusal, ["state": .string(state), "redirect": .string(address.trimmingCharacters(in: .whitespacesAndNewlines))], store)
        return ""
    }

    private func complete(refusal: String, _ body: [String: JSON], _ store: AppStore) {
        guard let c = client, let a = auth else { return }
        if refusal == "access_denied" {  // (nothing to exchange, so nothing to confirm)
            forget(state, c, declined: true)
            state = ""
            finish("You didn't allow Switchboard to use your ChatGPT plan, so nothing was connected.")
            return
        }
        step = .finishing
        Task {
            do {
                let (r, http) = try await c.callFull("POST", "/chatgpt-plan/connect", body: .object(body), timeout: 180, purpose: "Connect your ChatGPT plan")
                guard auth === a else { return }
                if http.statusCode == 202 { open(r); return }  // OpenAI wants its page passed once more
                state = ""  // (used up)
                finish("")
                error = r["warning"].string
                await store.loadProviders(); await store.loadModels()
                onConnected(r["provider"]["id"].string)
                if !r["provider"]["chatgpt_plan"]["consent"].bool { asksConsent = true }
            } catch let e as ConfirmRefused where e.reason == ConfirmRefused.cancelled.reason {
                if auth === a { finish("cancelled") }
            } catch { if auth === a { finish(error.localizedDescription) } }
        }
    }

    func cancel() { if auth != nil { finish("cancelled") } }

    private func finish(_ why: String) {
        if !why.isEmpty, let client { forget(state, client) }
        state = ""
        let a = auth
        auth = nil
        a?.cancel()
        step = .none
        if !why.isEmpty, why != "cancelled" { error = why }
    }

    private func forget(_ state: String, _ c: APIClient, declined: Bool = false) {
        guard !state.isEmpty, let s = state.addingPercentEncoding(withAllowedCharacters: .alphanumerics) else { return }
        Task { _ = try? await c.call("DELETE", "/chatgpt-plan/auth/\(s)", query: declined ? ["declined": "true"] : [:]) }
    }

    // MARK: Consent

    func consent(_ store: AppStore, use: Bool = false, automations: Bool) {
        guard let c = store.client, !saving else { return }
        saving = true
        Task {
            var body: [String: JSON] = ["automations": .bool(automations)]
            if use { body["use"] = true }
            do { _ = try await c.call("PUT", "/chatgpt-plan/consent", body: .object(body)); error = ""; asksConsent = false } catch { self.error = error.localizedDescription }
            saving = false
            await store.loadProviders()
        }
    }
}

/// Without a provider, the way in (Add a provider); with it, what its row holds: its state, what
/// the plan may be used for, and signing in again.
struct ChatGPTPlanView: View {
    @Environment(AppStore.self) private var store
    var provider: Provider? = nil
    var onConnected: (String) -> Void
    @State private var pasting = false
    @State private var address = ""
    @State private var pasteProblem = ""

    private var c: ChatGPTPlan { .shared }

    var body: some View {
        let plan = provider?.chatgptPlan ?? .null
        let reconnect = plan["state"].string == "reconnect"
        VStack(alignment: .leading, spacing: 10) {
            if provider == nil {
                Text("Run agents on your ChatGPT plan instead of an API key. Plus and Pro can share their usage with Switchboard; with another plan, OpenAI decides. The sign-in stays on the server, and agents never see it.")
                    .foregroundStyle(.secondary)
            } else if reconnect, c.step == .none {
                Text(plan["state_detail"].string.isEmpty ? "The sign-in ended. Sign in again to go on using your plan." : plan["state_detail"].string)
                    .foregroundStyle(.sbRed)
            } else if !reconnect, !plan["consent"].bool {
                Text("No chat uses your plan until you confirm it.")
            }
            if c.step != .none { waiting }
            if provider != nil, plan["consent"].bool {
                Toggle(isOn: Binding(get: { plan["automations"].bool }, set: { c.consent(store, automations: $0) })) {
                    Text("Allow automations")
                    Text("Scheduled automations and memory tidies may use your plan while you're away.")
                }
                .disabled(c.saving)
            }
            if c.step == .none {
                HStack {
                    if provider != nil, !reconnect, !plan["consent"].bool {
                        Button("Use my plan") { c.asksConsent = true }.buttonStyle(.borderedProminent)
                    }
                    if provider == nil || reconnect {
                        Button(provider == nil ? "Continue with ChatGPT" : "Reconnect", systemImage: "arrow.up.forward.square") { signIn(false) }
                            .buttonStyle(.borderedProminent)
                    }
                    if provider != nil {
                        Button("Manage usage", systemImage: "arrow.up.forward.square") { store.openExternal(plan["usage_url"].string) }
                    }
                    if provider != nil || c.tried { Button("Use a different account") { signIn(true) }.buttonStyle(.borderless) }
                }
            }
            ErrorLine(text: Binding(get: { c.error }, set: { c.error = $0 }))
        }
        .onChange(of: c.step) { pasting = false; address = "" }  // (it holds a sign-in's code)
    }

    private func signIn(_ other: Bool) { c.signIn(store, other: other, onConnected: onConnected) }

    private var waiting: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(c.step == .starting ? "Opening ChatGPT…" : c.step == .finishing ? "Connecting your plan…" : "Waiting for you in the browser…").fontWeight(.semibold)
            }
            if c.step == .browser {
                Text("Sign in and allow Switchboard to use your plan. This carries on by itself. If the browser can't come back, paste the address it ended on.")
                    .foregroundStyle(.secondary)
                HStack {
                    Button(pasting ? "Hide" : "Paste the address instead") { pasting.toggle(); address = "" }
                    Button("Cancel") { c.cancel() }.buttonStyle(.borderless)
                }
                if pasting {
                    HStack {
                        TextField("Address", text: $address, prompt: Text(verbatim: "http://127.0.0.1:…/callback?code=…"))
                            .labelsHidden().textFieldStyle(.roundedBorder)
                            .onSubmit(finish)
                            .onChange(of: address) { pasteProblem = "" }
                        Button("Finish", action: finish).disabled(address.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                    if !pasteProblem.isEmpty { Text(pasteProblem).font(.caption).foregroundStyle(.sbRed) }
                }
            }
        }
        .padding(12).frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 10))
    }

    private func finish() {
        if !address.trimmingCharacters(in: .whitespaces).isEmpty { pasteProblem = c.paste(address, store) }
    }
}

/// The user's yes to spending their ChatGPT plan, asked once after signing in: no chat uses the
/// plan before it, and automations only with their own.
struct ChatGPTPlanConsent: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var automations = false

    var body: some View {
        let c = ChatGPTPlan.shared
        VStack(alignment: .leading, spacing: 14) {
            Text("You're using your ChatGPT plan").font(.headline)
            Text("Chats on its models, and the agents they start, count towards your plan's usage limits. Switchboard's own calls, such as chat titles, never use it.")
                .fixedSize(horizontal: false, vertical: true)
            Toggle(isOn: $automations) {
                Text("Allow automations")
                Text("They use your plan while you're away. You can change this later.").font(.caption).foregroundStyle(.secondary)
            }
            if !c.error.isEmpty { Text(c.error).font(.callout).foregroundStyle(.sbRed) }
            HStack {
                Spacer()
                if c.saving { ProgressView().controlSize(.small) }
                Button("Not now") { dismiss() }.keyboardShortcut(.cancelAction).disabled(c.saving)
                Button("Got it") { c.consent(store, use: true, automations: automations) }
                    .keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent).disabled(c.saving)
            }
        }
        .padding(20).frame(width: 440)
    }
}
