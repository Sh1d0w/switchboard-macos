import Foundation

/// Settings → Models, the parts that are rules rather than views (as the desktop's ModelsPane).
enum ModelsLogic {
    static let setupTokenPrefix = "sk-ant-oat01-"

    /// A key as it's sent: trimmed; a setup-token also loses the line breaks and spaces a
    /// terminal's wrapped line puts in when it's copied (it has none of its own).
    static func keyText(_ kind: String, _ key: String) -> String {
        kind == "claude-subscription" ? key.filter { !$0.isWhitespace } : key.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// What's wrong with a pasted key, by its form, before it goes through a confirmation the
    /// server would then refuse (the server checks the same). "" when nothing.
    static func keyProblem(_ kind: String, _ key: String) -> String {
        let k = keyText(kind, key)
        if k.isEmpty { return "" }
        let isToken = k.hasPrefix(setupTokenPrefix)
        if kind == "claude-subscription" {
            return isToken && k.count > setupTokenPrefix.count ? "" : "That isn't a setup-token: the one claude setup-token prints starts sk-ant-oat01-."
        }
        return isToken ? "That's a Claude setup-token: add it with Anthropic → Claude subscription, not as an API key." : ""
    }

    /// A server from before the kind refuses it as unknown: say what to do.
    static func addError(_ kind: String, _ e: String) -> String {
        if kind == "claude-subscription" && e.range(of: "unknown provider kind", options: .caseInsensitive) != nil {
            return "This server doesn't offer Claude subscriptions yet: update it, then add it again."
        }
        return e.replacingOccurrences(of: "`", with: "")
    }

    enum TokenState: Equatable { case none, ok, soon, expired }
    /// How near a subscription's token's end is (soon: within 30 days).
    static func tokenState(_ p: Provider, now: Int64) -> TokenState {
        guard p.subscription, p.expires > 0 else { return .none }
        let left = p.expires - now
        return left <= 0 ? .expired : left < 30 * 86_400_000 ? .soon : .ok
    }

    static func date(_ ms: Int64) -> String {
        let f = DateFormatter()
        f.setLocalizedDateFormatFromTemplate("d MMM yyyy")
        return f.string(from: Date(timeIntervalSince1970: Double(ms) / 1000))
    }

    /// The provider's second line: its address or API, and a subscription's token's end when near.
    static func providerLine(_ p: Provider, kindName: String, now: Int64) -> String {
        if p.kind == "openai-compatible" { return p.baseURL }
        if !p.subscription { return "\(kindName) API" }
        switch tokenState(p, now: now) {
        case .expired: return "Claude subscription · token expired on \(date(p.expires))"
        case .soon: return "Claude subscription · token valid until \(date(p.expires))"
        default: return "Claude subscription"
        }
    }

    static func keyTag(_ p: Provider, now: Int64) -> (text: String, tip: String) {
        guard p.subscription else { return (p.hasKey ? "key set" : "no key", "") }
        switch tokenState(p, now: now) {
        case .expired: return ("token expired", "Agents on this subscription stopped working: run claude setup-token again and use Replace token.")
        case .soon: return ("token ends soon", "Run claude setup-token again and use Replace token: agents on this subscription stop working when it runs out.")
        case .ok: return ("token set", "Token valid until \(date(p.expires))")
        case .none: return (p.hasKey ? "token set" : "no token", "")
        }
    }

    // MARK: What a provider's models share

    struct Shared: Equatable { var tools = false, vision = false, reasoning = false, ctx = 0 }

    /// What every model of a provider has: said once, in its header; a row shows only what differs.
    static func shared(_ ms: [LLMModel]) -> Shared {
        guard !ms.isEmpty else { return Shared() }
        let ctxs = ms.map(\.caps.effectiveContext)
        return Shared(tools: ms.allSatisfy { $0.caps.tools == true }, vision: ms.allSatisfy { $0.caps.vision == true },
                      reasoning: ms.allSatisfy { $0.caps.reasoning == true },
                      ctx: ctxs.allSatisfy { $0 > 0 } ? ctxs.min() ?? 0 : 0)
    }

    static func sharedText(_ s: Shared) -> String {
        var parts: [String] = []
        if s.tools { parts.append("tools") }
        if s.vision { parts.append("vision") }
        if s.reasoning { parts.append("reasoning") }
        if s.ctx > 0 { parts.append(ctxText(s.ctx)) }
        return parts.isEmpty ? "" : parts.joined(separator: ", ") + " on all"
    }

    static func ctxText(_ n: Int) -> String {
        if n < 1_000_000 { return "\(Int((Double(n) / 1000).rounded()))k" }
        let m = Double(n) / 1e6
        return abs(m - m.rounded()) < 0.05 ? "\(Int(m.rounded()))M" : String(format: "%.1fM", m)
    }

    /// A test that failed, in a few words ("" when none): this session's, unless a test passed
    /// since, or the server's note on a model its background test couldn't reach.
    static func failure(_ m: LLMModel, session: (why: String, at: Int64)?) -> String {
        if let f = session, !(m.tested > f.at) { return f.why }
        let note = m.caps.note
        guard m.tested == 0, note.hasPrefix("not tested yet:") else { return "" }
        var s = String(note.dropFirst("not tested yet:".count)).trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("model call failed:") { s = String(s.dropFirst("model call failed:".count)).trimmingCharacters(in: .whitespaces) }
        return s
    }

    static func testedText(_ ms: Int64, now: Int64) -> String {
        guard ms > 1_000_000_000 else { return "tested" }
        let s = max(0, (now - ms) / 1000)
        return s < 3600 ? "tested now" : s < 86400 ? "tested \(s / 3600) h" : "tested \(s / 86400) d"
    }

    // MARK: Older models fold

    /// A model's family: its name without version numbers (claude-opus-4-6 and claude-opus-5-5 are
    /// one; gpt-5 and gpt-5-mini two), and its version. A date is no version.
    static func family(_ name: String) -> (key: String, ver: [Int]) {
        var fam: [String] = [], ver: [Int] = []
        for t in name.lowercased().split(whereSeparator: { "-_.:/".contains($0) }).map(String.init) {
            if t.count <= 4, t.allSatisfy(\.isNumber) { ver.append(Int(t) ?? 0) }
            else if !(t.count >= 6 && t.allSatisfy(\.isNumber)) { fam.append(t) }
        }
        return (fam.joined(separator: "-"), ver)
    }

    static func newer(_ a: [Int], _ b: [Int]) -> Bool {
        for i in 0..<max(a.count, b.count) {
            let x = i < a.count ? a[i] : 0, y = i < b.count ? b[i] : 0
            if x != y { return x > y }
        }
        return false
    }

    /// Within a family all but the highest version fold, unless kept in sight (the advisor, or
    /// one whose test failed). A name with no version never folds.
    static func olderIDs(_ ms: [LLMModel], keep: (LLMModel) -> Bool) -> Set<String> {
        let fams = ms.map { family($0.name) }
        var out = Set<String>()
        for (i, m) in ms.enumerated() {
            let f = fams[i]
            if f.key.isEmpty || f.ver.isEmpty || keep(m) { continue }
            if fams.indices.contains(where: { $0 != i && fams[$0].key == f.key && newer(fams[$0].ver, f.ver) }) { out.insert(m.id) }
        }
        return out
    }
}
