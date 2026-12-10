import SwiftUI

/// Colour swatches after hex colours in rendered text (client contract §4, "Hex colours").
enum Swatches {
    static func color(_ hex: String) -> Color? {
        guard let (r, g, b, a) = HexColors.components(hex) else { return nil }
        return Color(.sRGB, red: Double(r) / 255, green: Double(g) / 255, blue: Double(b) / 255, opacity: Double(a) / 255)
    }

    /// The swatch itself: a word joiner keeps it on the colour's line; a click copies the colour.
    static func swatch(_ hex: String, base: AttributeContainer = AttributeContainer()) -> AttributedString {
        var a = AttributedString("\u{2060}\u{00A0}■", attributes: base)
        a.inlinePresentationIntent = nil
        a.backgroundColor = nil
        a.foregroundColor = color(hex)
        a.link = URL(string: "sbcolor:" + hex.dropFirst())
        return a
    }

    /// Agent markdown, after rendering: colours in prose and inline code, never in a link.
    static func apply(_ a: AttributedString) -> AttributedString {
        let s = String(a.characters)
        guard s.contains("#") else { return a }
        let u = Array(s.utf16)
        var hits: [HexColors.Hit] = []
        var offset = 0
        for run in a.runs {
            let n = String(a[run.range].characters).utf16.count
            defer { offset += n }
            if run.link != nil { continue }
            let code = run.inlinePresentationIntent?.contains(.code) ?? false
            hits += HexColors.find(u, offset..<(offset + n), code ? .code : .prose)
        }
        return insert(hits, into: a, text: s)
    }

    /// Plain text as typed (the user's bubble).
    static func plain(_ text: String, base: AttributeContainer = AttributeContainer()) -> AttributedString {
        let a = AttributedString(text, attributes: base)
        guard text.contains("#") else { return a }
        return insert(HexColors.inPlainText(text), into: a, text: text)
    }

    private static func insert(_ hits: [HexColors.Hit], into a: AttributedString, text s: String) -> AttributedString {
        guard !hits.isEmpty else { return a }
        var out = a
        for h in hits.reversed() {
            guard let si = s.utf16.index(s.startIndex, offsetBy: h.end, limitedBy: s.endIndex) else { continue }
            let chars = s.distance(from: s.startIndex, to: si)
            let ai = out.characters.index(out.startIndex, offsetBy: chars)
            var base = AttributeContainer()
            if ai > out.startIndex, let r = out[out.characters.index(before: ai)..<ai].runs.first { base = r.attributes }
            out.insert(swatch(h.color, base: base), at: ai)
        }
        return out
    }
}
