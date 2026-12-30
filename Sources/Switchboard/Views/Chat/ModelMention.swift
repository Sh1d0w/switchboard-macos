import SwiftUI

/// `@model` mentions outside the chat's composer: a design canvas's comment (ART-014) and a
/// video's notes (ART-016). The rules are the composer's (COMP-006): the list opens only for an
/// `@` typed now, at the start, after white space or an opening bracket or quote, not in code;
/// every word typed after it filters the models; a token is kept whole.
enum ModelMention {
    /// A mention picked into a text: its token ("@Claude Opus 5.5") and the model's id.
    struct Token: Equatable, Codable, Hashable {
        var token: String
        var model: String
    }

    /// The `@` the list is for: the one nearest the end (the caret is at the end while typing).
    static func trigger(in t: String) -> (query: String, at: Int)? {
        guard let i = t.lastIndex(of: "@") else { return nil }
        let before = i == t.startIndex ? " " : t[t.index(before: i)]
        guard before.isWhitespace || "([{\"'“‘«".contains(before) else { return nil }
        let q = String(t[t.index(after: i)...])
        if q.count > 40 || q.contains("\n") || q.hasPrefix(" ") { return nil }
        if t[..<i].components(separatedBy: "```").count % 2 == 0 { return nil }
        if let line = t[..<i].split(separator: "\n", omittingEmptySubsequences: false).last,
           line.filter({ $0 == "`" }).count % 2 == 1 { return nil }
        return (q, t.distance(from: t.startIndex, to: i))
    }

    /// The models every typed word matches (label, name or account), by account.
    @MainActor static func matches(_ q: String, store: AppStore) -> [LLMModel] {
        let words = q.lowercased().split(separator: " ").map(String.init).filter { $0 != "·" }
        let found = store.models.filter { m in
            let hay = (m.label + " " + m.name + " " + store.providerName(m.providerID)).lowercased()
            return words.allSatisfy { hay.contains($0) }
        }
        // grouped by account, in the order the accounts first come
        var order: [String] = []
        for m in found where !order.contains(m.providerID) { order.append(m.providerID) }
        return Array(order.flatMap { p in found.filter { $0.providerID == p } }.prefix(50))
    }

    /// Why a model can't be mentioned, if it can't.
    static func disabled(_ m: LLMModel) -> String? { m.caps.tools == false ? "chat only: can't run an agent" : nil }

    /// The text with the `@query` at `at` replaced by the token and a space.
    static func insert(_ token: String, at: Int, in t: String) -> String {
        let start = t.index(t.startIndex, offsetBy: min(at, t.count))
        return String(t[..<start]) + token + " "
    }

    /// Backspace or Delete touching a token takes all of it out: when `new` is `old` with one
    /// character of a token gone, the text without that token.
    static func wholeTokenRemoved(old: String, new: String, tokens: [Token]) -> String? {
        guard new.count == old.count - 1 else { return nil }
        for tk in tokens {
            var from = old.startIndex
            while let r = old.range(of: tk.token, range: from..<old.endIndex) {
                var k = r.lowerBound
                while k < r.upperBound {
                    var o = old
                    o.remove(at: k)
                    if o == new { return old.replacingCharacters(in: r, with: "") }
                    k = old.index(after: k)
                }
                from = r.upperBound
            }
        }
        return nil
    }

    /// The tokens still whole in the text, each once: a message's `mentions`.
    static func payload(_ text: String, _ tokens: [Token]) -> [JSON] {
        var seen = Set<String>(), out: [JSON] = []
        for t in tokens where text.contains(t.token) && !seen.contains(t.token) {
            seen.insert(t.token)
            out.append(["model_id": .string(t.model), "text": .string(t.token)])
        }
        return out
    }

    /// A token whose model is gone since it was picked (nothing is gone before the models load).
    @MainActor static func gone(_ text: String, _ tokens: [Token], store: AppStore) -> Bool {
        !store.models.isEmpty && tokens.contains { t in text.contains(t.token) && !store.models.contains { $0.id == t.model } }
    }

    /// What a mention does in the chat it goes to.
    static func note(coordinator: Bool) -> String {
        coordinator ? "The coordinator starts an agent on each model you mention, on exactly that account."
            : "Sending asks the model you mention as a consult agent: it works in this chat's workspace, alongside it, and reports back."
    }
}

/// The `@` list: the models by account, the highlighted row, what a mention does.
struct ModelMentionList: View {
    @Environment(AppStore.self) private var store
    let models: [LLMModel]
    let highlight: Int
    let note: String
    let pick: (LLMModel) -> Void

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(models.enumerated()), id: \.element.id) { i, m in
                        if i == 0 || models[i - 1].providerID != m.providerID {
                            HStack(spacing: 6) {
                                Text(store.providerName(m.providerID))
                                Rectangle().fill(.quaternary).frame(height: 1)
                            }
                            .font(.caption).foregroundStyle(.secondary)
                            .padding(.horizontal, 8).padding(.top, i == 0 ? 2 : 6).padding(.bottom, 2)
                        }
                        let why = ModelMention.disabled(m)
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Image(systemName: "cpu").foregroundStyle(.secondary).frame(width: 16)
                            Text(ModelNames.shortName(m)).lineLimit(1)
                            if let why { Text(why).font(.caption).foregroundStyle(.sbOrange).lineLimit(1) }
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 8).padding(.vertical, 4)
                        .background(i == highlight ? Color.sbAccent.opacity(0.18) : .clear, in: RoundedRectangle(cornerRadius: 6))
                        .opacity(why == nil ? 1 : 0.5)
                        .contentShape(Rectangle())
                        .onTapGesture { if why == nil { pick(m) } }
                        .id(i)
                    }
                    Divider().padding(.vertical, 4)
                    Text(note).font(.caption).foregroundStyle(.secondary).padding(.horizontal, 8)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(5)
            }
            .frame(maxHeight: 200)
            .onChange(of: highlight) { proxy.scrollTo(highlight) }
        }
        .background(.background, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.quaternary))
    }
}

/// A text field's `@` handling, for a field that isn't the composer: the list's state and keys.
@MainActor @Observable final class MentionField {
    var typed = false        // an `@` typed in this editing session
    var dismissedAt: Int? = nil
    var highlight = 0
    /// When the list last took an Esc (the field and the window may both see one press).
    var escapedAt = Date.distantPast

    func open(_ text: String, store: AppStore) -> (query: String, at: Int, models: [LLMModel])? {
        guard typed, let t = ModelMention.trigger(in: text), dismissedAt != t.at else { return nil }
        let ms = ModelMention.matches(t.query, store: store)
        // a space with nothing matching closes it for that @
        if ms.isEmpty && t.query.hasSuffix(" ") { return nil }
        return ms.isEmpty ? nil : (t.query, t.at, ms)
    }

    /// A key in the field: ↑/↓ choose, Return or Tab put the token in, Esc closes the list only.
    /// `put` gets the text with the token and the token picked.
    func key(_ press: KeyPress, text: String, store: AppStore, put: (String, ModelMention.Token) -> Void) -> KeyPress.Result {
        if press.characters == "@" { typed = true; dismissedAt = nil; highlight = 0; return .ignored }
        guard let o = open(text, store: store) else { return .ignored }
        switch press.key {
        case .upArrow: highlight = (highlight - 1 + o.models.count) % o.models.count; return .handled
        case .downArrow: highlight = (highlight + 1) % o.models.count; return .handled
        case .escape: dismissedAt = o.at; escapedAt = Date(); return .handled
        case .return, .tab:
            let m = o.models[min(highlight, o.models.count - 1)]
            if ModelMention.disabled(m) == nil { choose(m, at: o.at, text: text, store: store, put: put) }
            return .handled
        default: return .ignored
        }
    }

    /// An Esc from outside the field (a window's cancel): closes the list if it's open, and
    /// counts as the list's when the field just took this press.
    func escape(_ text: String, store: AppStore) -> Bool {
        if let o = open(text, store: store) { dismissedAt = o.at; escapedAt = Date(); return true }
        return Date().timeIntervalSince(escapedAt) < 0.3
    }

    func choose(_ m: LLMModel, at: Int, text: String, store: AppStore, put: (String, ModelMention.Token) -> Void) {
        let token = "@" + store.mentionLabel(m)
        typed = false
        highlight = 0
        put(ModelMention.insert(token, at: at, in: text), .init(token: token, model: m.id))
    }
}
