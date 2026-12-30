import SwiftUI

/// `[title](artifact:ar_…)` in plain text (a question, the user's own message): it reads as the
/// artifact's title now, else as it was written, and a click opens it (NOTIF-003).
enum ArtifactLinks {
    private static func matches(_ s: String) -> [(range: Range<String.Index>, title: String, id: String)] {
        guard s.range(of: "](artifact:", options: .caseInsensitive) != nil else { return [] }
        return s.matches(of: #/\[([^\]\n]{0,300})\]\(artifact:(?:\/\/)?(ar_[0-9a-f]{10})\/?\)/#.ignoresCase())
            .map { ($0.range, String($0.output.1), $0.output.2.lowercased()) }
    }

    private static func flat(_ s: String) -> String { s.split(whereSeparator: \.isWhitespace).joined(separator: " ") }

    static func name(_ id: String, written: String, _ artifacts: [ArtifactSummary]) -> String {
        let now = flat(artifacts.first { $0.id == id }?.title ?? "")
        return now.isEmpty ? (flat(written).isEmpty ? id : flat(written)) : now
    }

    /// As plain text, for one-line previews and notifications.
    static func named(_ s: String, _ artifacts: [ArtifactSummary]) -> String {
        var out = "", at = s.startIndex
        for m in matches(s) { out += s[at..<m.range.lowerBound] + name(m.id, written: m.title, artifacts); at = m.range.upperBound }
        return out + s[at...]
    }

    /// The titles as links; `plain` makes the text between them.
    static func linked(_ s: String, _ artifacts: [ArtifactSummary], plain: (String) -> AttributedString = { AttributedString($0) }) -> AttributedString {
        var out = AttributedString(), at = s.startIndex
        for m in matches(s) {
            out += plain(String(s[at..<m.range.lowerBound]))
            var t = AttributedString(name(m.id, written: m.title, artifacts))
            t.link = URL(string: "artifact:" + m.id)
            t.foregroundColor = .sbAccent
            out += t
            at = m.range.upperBound
        }
        return out + plain(String(s[at...]))
    }
}

/// A question's words, whole.
struct QuestionText: View {
    @Environment(AppStore.self) private var store
    let text: String
    /// The question's project: an artifact opens among its own project's.
    var project = ""
    var weight = Font.Weight.medium

    var body: some View {
        let a = ArtifactLinks.linked(text, store.artifacts)
        if LinkText.hasLinks(a) {
            LinkText(text: a, weight: weight == .semibold ? .semibold : .medium, project: project)
        } else {
            Text(a).fontWeight(weight).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }
    }
}
