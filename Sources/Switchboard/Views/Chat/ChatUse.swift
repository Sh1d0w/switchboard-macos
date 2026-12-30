import SwiftUI

/// What a chat and the chats under it used, by model (GET /threads/{id}/usage/summary, on a server
/// that says `chat_usage`), and the chat's age: the context gauge's last part.
enum ChatUse {
    struct Line: Identifiable, Equatable {
        var id: String, name: String, agents: Int, tokens: Int
        /// "96 requests · $6.42", with its input, output and cache above it: a tooltip.
        var tip: String
    }

    /// A chat's age in its two largest units: "42s", "12m 5s", "3h 24m", "12d 4h".
    static func age(_ ms: Int64) -> String {
        let s = max(0, ms / 1000), m = s / 60, h = m / 60, d = h / 24
        return d > 0 ? "\(d)d \(h % 24)h" : h > 0 ? "\(h)h \(m % 60)m" : m > 0 ? "\(m)m \(s % 60)s" : "\(s)s"
    }

    static func tokens(_ n: Int) -> String {
        n >= 999_500_000 ? String(format: "%.2fB", locale: Locale(identifier: "en_US_POSIX"), Double(n) / 1e9) : Steps.tokens(n)
    }

    static func title(agents: Int) -> String {
        "Tokens by model" + (agents == 1 ? ", with 1 agent" : agents > 1 ? ", with \(agents) agents" : "")
    }

    /// At most six rows: from seven models on, the first five and the rest's sum.
    static func lines(_ summary: JSON, name: (String) -> String) -> [Line] {
        let all = summary["models"].array.enumerated().map { i, m in
            let id = m["model_id"].string, label = id.isEmpty ? "Unknown model" : name(id), n = m["requests"].int, cost = m["cost"].double
            let tip = [label, "Input \(m["input"].int.formatted()) · output \(m["output"].int.formatted())",
                       "Cache read \(m["cached"].int.formatted()) · cache write \(m["cache_write"].int.formatted())",
                       (n == 1 ? "1 request" : "\(n.formatted()) requests") + " · " + (cost > 0 ? Fmt.money(cost) : "no cost recorded")]
            return Line(id: "\(i) \(id)", name: label, agents: m["agents_tokens"].int, tokens: m["tokens"].int, tip: tip.joined(separator: "\n"))
        }
        guard all.count > 6 else { return all }
        let rest = all[5...]
        return all.prefix(5) + [Line(id: "more", name: "\(rest.count) more models", agents: rest.reduce(0) { $0 + $1.agents },
                                     tokens: rest.reduce(0) { $0 + $1.tokens }, tip: rest.map { "\($0.name): \(tokens($0.tokens))" }.joined(separator: "\n"))]
    }
}

struct ChatUseView: View {
    @Environment(AppStore.self) private var store
    let chat: ChatSession
    /// Above it there is something: a line apart.
    var divided = true
    @State private var summary: JSON = .null
    /// The server's clock less this Mac's (ms).
    @State private var offset: Int64? = nil

    var body: some View {
        let created = summary["created"].int64 > 0 ? summary["created"].int64 : chat.thread?.created ?? 0
        VStack(alignment: .leading, spacing: 8) {
            if divided { Divider() }
            TimelineView(.periodic(from: .now, by: 1)) { t in
                HStack {
                    let now = offset.map { Int64(t.date.timeIntervalSince1970 * 1000) + $0 } ?? chat.serverNow
                    Text("Elapsed since the chat started")
                    Spacer()
                    Text(created > 0 ? ChatUse.age(now - created) : "–").monospacedDigit()
                }
            }
            if summary.exists {
                let lines = ChatUse.lines(summary) { store.modelLabel($0) }
                HStack {
                    Text(ChatUse.title(agents: summary["agents"].int)).fontWeight(.medium)
                    Spacer()
                    Text(ChatUse.tokens(summary["models"].array.reduce(0) { $0 + $1["tokens"].int }) + " total").foregroundStyle(.secondary).monospacedDigit()
                }
                ForEach(lines) { l in
                    HStack(spacing: 8) {
                        Text(l.name).lineLimit(1)
                        if l.agents > 0 { Text("agents \(ChatUse.tokens(l.agents))").font(.caption).foregroundStyle(.secondary) }
                        Spacer()
                        Text(ChatUse.tokens(l.tokens)).monospacedDigit()
                    }
                    .contentShape(.rect).help(l.tip)
                }
                if summary["partial"].bool {
                    Text("Some requests older than 30 days were made before this server kept their tokens: they aren't counted.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .font(.callout)
        // read as it opens and after each step or turn, at most once in 5 seconds
        .task(id: store.connected) {
            var seen = -1
            while !Task.isCancelled {
                let mark = store.useMark
                if mark != seen { seen = mark; await read() }
                try? await Task.sleep(for: .seconds(5))
            }
        }
    }

    private func read() async {
        guard store.whoami["chat_usage"].bool, let c = store.client,
              let j = try? await c.get("/threads/\(chat.threadID)/usage/summary") else { return }  // (what's shown stays)
        summary = j
        if j["now"].int64 > 0 { offset = j["now"].int64 - Int64(Date().timeIntervalSince1970 * 1000) }
    }
}
