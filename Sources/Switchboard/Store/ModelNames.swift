import Foundation

/// How models read in the pickers (client contract §4, "Model picker"): pure functions on
/// GET /models and GET /providers, with the desktop's rules and test cases.
enum ModelNames {
    struct Name: Equatable, Sendable {
        var name: String      // "Opus 5.6"
        var account: String   // the provider's name
        var shared = false    // another account has a model of this name: the account has to show
        /// The closed form: "Opus 5.6", or "Opus 5.6 · Work" when another account has it too.
        var text: String { shared && !account.isEmpty ? name + " · " + account : name }
    }

    // MARK: Names

    private static func capitalized(_ s: Substring) -> String { s.prefix(1).uppercased() + s.dropFirst() }
    private static func version(_ major: Substring, _ minor: Substring?) -> String { minor.map { "\(major).\($0)" } ?? String(major) }

    /// "claude-opus-5-6", "claude-opus-5.5", "claude-3-5-sonnet-20241022" → "Opus 5.6"…; "" for any other.
    static func claudeName(_ id: String) -> String {
        if let m = id.wholeMatch(of: #/claude-([a-z]+)-([0-9]{1,2})(?:[-.]([0-9]{1,2}))?(?:-[0-9]{8}|-latest)?/#) {
            return capitalized(m.1) + " " + version(m.2, m.3)
        }
        if let m = id.wholeMatch(of: #/claude-([0-9]{1,2})(?:[-.]([0-9]{1,2}))?-([a-z]+)(?:-[0-9]{8}|-latest)?/#) {
            return capitalized(m.3) + " " + version(m.1, m.2)
        }
        return ""
    }

    /// The user's own name as it is, else a Claude id tidied, else the vendor's label, else the
    /// id after its last "/".
    static func shortName(id name: String, label: String, own: String) -> String {
        let own = own.trimmingCharacters(in: .whitespaces)
        if !own.isEmpty { return own }
        let id = name.split(separator: "/", omittingEmptySubsequences: false).last.map(String.init) ?? name
        let claude = claudeName(id)
        if !claude.isEmpty { return claude }
        var l = label
        if let r = l.range(of: ": ", options: .backwards) { l = String(l[r.upperBound...]) }
        l = l.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        if l.hasPrefix("Claude ") { l = String(l.dropFirst(7)) }
        return l.isEmpty ? id : l
    }

    static func shortName(_ m: LLMModel) -> String { shortName(id: m.name, label: m.caps.label, own: m.caps.labelUser) }

    /// Every model's name, by id. Two of one account that read the same show their ids instead.
    static func names(_ models: [LLMModel], _ providers: [Provider]) -> [String: Name] {
        let accounts = Dictionary(providers.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
        var having: [String: [String: Int]] = [:]  // name → account → how many
        for m in models { having[shortName(m).lowercased(), default: [:]][m.providerID, default: 0] += 1 }
        var out: [String: Name] = [:]
        for m in models {
            let short = shortName(m), same = having[short.lowercased()] ?? [:]
            let twice = (same[m.providerID] ?? 0) > 1 && m.caps.labelUser.isEmpty
            out[m.id] = Name(name: twice ? m.name : short, account: accounts[m.providerID] ?? "", shared: same.count > 1)
        }
        return out
    }

    /// Below 1M in thousands ("400k"), else in millions ("1M", "1.5M"); "" when unknown.
    static func contextText(_ tokens: Int) -> String {
        if tokens <= 0 { return "" }
        if tokens < 999_500 { return "\(Int((Double(tokens) / 1000).rounded()))k" }
        let m = Double(tokens) / 1e6
        return (abs(m - m.rounded()) < 0.05 ? "\(Int(m.rounded()))" : String(format: "%.1f", m)) + "M"
    }

    // MARK: Older versions

    struct Family: Equatable {
        var key = ""
        var version: [Int] = []
        var stamp = 0  // mistral-large-2411's: it tells apart only what has the same version
    }

    /// claude-opus-4-6 and claude-opus-5-5 are one family, gpt-5 and gpt-5-mini two; a date is no version.
    static func family(_ name: String) -> Family {
        var f = Family(), words: [String] = []
        let digits = { (s: Substring) in !s.isEmpty && s.allSatisfy { $0.isASCII && $0.isNumber } }
        for t in name.lowercased().replacing(#/-[0-9]{4}-[0-9]{2}-[0-9]{2}(?![0-9])/#, with: "")
            .split(omittingEmptySubsequences: false, whereSeparator: { "-_.:/".contains($0) }) {
            if digits(t), t.count <= 3 { f.version.append(Int(t) ?? 0) }
            else if digits(t), t.count == 4 { f.stamp = Int(t) ?? 0 }
            else if !(digits(t) && t.count >= 6) { words.append(String(t)) }
        }
        f.key = words.joined(separator: "-")
        return f
    }

    static func newer(_ a: Family, _ b: Family) -> Bool {
        for i in 0..<max(a.version.count, b.version.count) {
            let x = i < a.version.count ? a.version[i] : 0, y = i < b.version.count ? b.version[i] : 0
            if x != y { return x > y }
        }
        return a.version == b.version && a.stamp > b.stamp
    }

    /// Sorted, equal ones in the order they came.
    private static func stable<T>(_ list: [T], _ before: (T, T) -> Bool) -> [T] {
        list.enumerated().sorted { a, b in
            before(a.element, b.element) || (!before(b.element, a.element) && a.offset < b.offset)
        }.map(\.element)
    }

    /// One account's models as its list shows them: Claude accounts newest first, others as given.
    static func ordered(_ models: [LLMModel], kind: String) -> [LLMModel] {
        guard kind == "anthropic" || kind == "claude-subscription" else { return models }
        return stable(models.map { (family($0.name), $0) }) { newer($0.0, $1.0) }.map(\.1)
    }

    /// The ids that fold as older: a family's versions below its highest (never one in `keep`,
    /// nor a name without a version).
    static func olderIDs(_ models: [(id: String, name: String)], keep: Set<String>) -> Set<String> {
        let all = models.map { ($0.id, family($0.name)) }
        var newest: [String: Family] = [:]
        for (_, f) in all { if let n = newest[f.key], !newer(f, n) { continue }; newest[f.key] = f }
        var out: Set<String> = []
        for (id, f) in all {
            guard let top = newest[f.key], !f.key.isEmpty, !f.version.isEmpty || f.stamp > 0, !keep.contains(id) else { continue }
            let latest = f.stamp == 0 && f.version == top.version  // (gpt-4 beside gpt-4-0613)
            if !latest, newer(top, f) { out.insert(id) }
        }
        return out
    }

    // MARK: The picker's rows

    enum Row: Identifiable, Equatable {
        case model(LLMModel, name: Name)
        case older(group: String, count: Int, open: Bool)
        var id: String {
            switch self {
            case .model(let m, _): return "m " + m.id
            case .older(let g, _, _): return "o " + g
            }
        }
        var modelID: String? { if case .model(let m, _) = self { return m.id }; return nil }
    }
    struct Group: Identifiable, Equatable {
        var id: String  // the provider's; "" for a search's flat list
        var rows: [Row]
    }

    static func words(_ query: String) -> [String] { query.lowercased().split(whereSeparator: \.isWhitespace).map(String.init) }

    /// No query: by account, its older ones folded at its end (listed when `unfolded` has it).
    /// With one: a flat list of what has every word in its name, id or account, the best first.
    static func rows(_ models: [LLMModel], _ providers: [Provider], names: [String: Name], query: String = "",
                     keep: Set<String> = [], unfolded: Set<String> = []) -> [Group] {
        var order = providers.map(\.id)
        let kinds = Dictionary(providers.map { ($0.id, $0.kind) }, uniquingKeysWith: { a, _ in a })
        var groups: [String: [LLMModel]] = [:]
        for m in models {
            if groups[m.providerID] == nil, !order.contains(m.providerID) { order.append(m.providerID) }
            groups[m.providerID, default: []].append(m)
        }
        func row(_ m: LLMModel) -> Row { .model(m, name: names[m.id] ?? Name(name: shortName(m), account: "")) }
        let words = words(query)
        if words.isEmpty {
            return order.compactMap { g in
                guard let own = groups[g] else { return nil }
                let all = ordered(own, kind: kinds[g] ?? "")
                let older = olderIDs(all.map { ($0.id, $0.name) }, keep: keep)
                var out = all.filter { !older.contains($0.id) }.map(row)
                if !older.isEmpty {
                    let open = unfolded.contains(g)
                    out.append(.older(group: g, count: older.count, open: open))
                    if open { out += all.filter { older.contains($0.id) }.map(row) }
                }
                return Group(id: g, rows: out)
            }
        }
        var found: [(inName: Int, family: Family, row: Row)] = []
        for m in order.flatMap({ groups[$0] ?? [] }) {
            let n = names[m.id] ?? Name(name: shortName(m), account: "")
            let name = (n.name + " " + m.name).lowercased(), account = n.account.lowercased()
            guard words.allSatisfy({ name.contains($0) || account.contains($0) }) else { continue }
            found.append((words.count { name.contains($0) }, family(m.name), row(m)))
        }
        let sorted = stable(found) { $0.inName != $1.inName ? $0.inName > $1.inName : newer($0.family, $1.family) }
        return sorted.isEmpty ? [] : [Group(id: "", rows: sorted.map(\.row))]
    }

    /// The effort after picking a model: it stays when that model has it.
    static func keptEffort(_ effort: String, for model: LLMModel?) -> String {
        model?.caps.efforts?.contains(effort) == true ? effort : ""
    }
}
