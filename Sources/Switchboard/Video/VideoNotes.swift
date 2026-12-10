import Foundation

/// One review note on a video, as the viewer keeps it (a draft or a sent one): a moment (or a
/// range), an optional mark and the user's words. Marks are fractions of the frame.
struct VideoNote: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    var at: Double
    var to: Double? = nil
    /// "point", "area" or nil
    var mark: String? = nil
    /// [x, y, w, h]
    var area: [Double]? = nil
    /// [x, y]
    var point: [Double]? = nil
    var text: String
    /// The `@` mentions picked while writing it (the composer's mention objects, as JSON text).
    var mentions: [String] = []
}

/// Review notes on a video artifact (switchboard-core: client-contract, "Videos and review
/// notes"): the file the agent's switchboard_video reads (*.sbnotes.json) and the message that
/// carries it, written byte for byte as the shared fixture has them (Tests/…/Fixtures/video-notes,
/// a copy of switchboard-core: docs/site/reference/fixtures/video-notes.*; the desktop's
/// src/videoreview.cpp writes the same).
///
/// Numbers: times are seconds rounded to the millisecond, fractions of the frame to three
/// decimals, written without trailing zeros (19.6, 38, 0.044). Percentages and tenths come from
/// those thousandths by integer arithmetic, half up, so every client rounds alike.
enum VideoReview {
    static let maxNotes = 50
    static let maxNoteChars = 2000
    static let maxFileBytes = 256 * 1024
    static let maxMentions = 10

    /// What the file and the message say about the version reviewed (from its manifest).
    struct Meta: Equatable {
        var artifact: String
        var version: Int
        var title: String
        var duration: Double
        var width: Int
        var height: Int
        var fps: Double
    }

    /// A note made exact: its place, times in milliseconds, thousandths for the mark.
    struct Clean: Equatable {
        var n: Int
        var at: Int64
        var to: Int64?
        var mark: String?
        var area: [Int64]?
        var point: [Int64]?
        var text: String
    }

    static func milli(_ v: Double) -> Int64 { v.isFinite ? Int64((v * 1000).rounded()) : 0 }

    /// Thousandths as the file writes a number: no trailing zeros, no point for a whole one.
    static func num(_ m: Int64) -> String {
        let a = m < 0 ? -m : m
        var s = String(a / 1000)
        let frac = a % 1000
        if frac != 0 {
            var f = String(format: "%03lld", frac)
            while f.hasSuffix("0") { f.removeLast() }
            s += "." + f
        }
        return m < 0 ? "-" + s : s
    }

    /// A time as the viewer and the message write it: m:ss.t under an hour, h:mm:ss from one.
    static func clock(_ seconds: Double) -> String {
        let ms = max(0, milli(seconds))
        let tenths = (ms + 50) / 100
        if tenths < 36000 {
            return "\(tenths / 600):" + String(format: "%02lld", tenths % 600 / 10) + ".\(tenths % 10)"
        }
        let s = (ms + 500) / 1000
        return "\(s / 3600):" + String(format: "%02lld", s % 3600 / 60) + ":" + String(format: "%02lld", s % 60)
    }

    /// A note made safe and exact: `n` its place (1-based), times on the frame grid (fps > 0) and the
    /// millisecond, in 0…duration (`to` only after `at`), the mark clamped into the frame on three
    /// decimals, the text trimmed to maxNoteChars.
    static func clean(_ note: VideoNote, n: Int, duration: Double, fps: Double) -> Clean {
        let end = max(0, milli(duration))
        func grid(_ t: Double) -> Int64 { fps > 0 && t.isFinite ? milli((t * fps).rounded() / fps) : milli(t) }
        let at = min(max(grid(note.at), 0), end)
        var to: Int64? = nil
        if let t = note.to, t.isFinite {
            let tm = min(max(grid(t), 0), end)
            if tm > at { to = tm }
        }
        func frac(_ v: Double) -> Int64 { min(max(milli(v), 0), 1000) }
        var mark = note.mark
        var area: [Int64]? = nil, point: [Int64]? = nil
        if mark == "area", let b = note.area, b.count == 4, b.allSatisfy(\.isFinite) {
            let x = frac(b[0]), y = frac(b[1])
            area = [x, y, min(max(milli(b[2]), 0), 1000 - x), min(max(milli(b[3]), 0), 1000 - y)]
        } else if mark == "point", let p = note.point, p.count == 2, p.allSatisfy(\.isFinite) {
            point = [frac(p[0]), frac(p[1])]
        } else {
            mark = nil
        }
        var text = note.text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if text.utf16.count > maxNoteChars { text = ArtifactText.cut(text, maxNoteChars) }
        return Clean(n: n, at: at, to: to, mark: mark, area: area, point: point, text: text)
    }

    /// The notes to send: cleaned, numbered, empty ones left out, at most maxNotes.
    static func clean(_ notes: [VideoNote], duration: Double, fps: Double) -> [Clean] {
        var out: [Clean] = []
        for note in notes where out.count < maxNotes {
            let c = clean(note, n: out.count + 1, duration: duration, fps: fps)
            if !c.text.isEmpty { out.append(c) }
        }
        return out
    }

    /// The attachment's name: review-<the id's first 8, without "ar_">-v<N>.sbnotes.json.
    static func fileName(_ artifactID: String, version: Int) -> String {
        var id = artifactID.hasPrefix("ar_") ? String(artifactID.dropFirst(3)) : artifactID
        id = String(id.unicodeScalars.filter { ("a"..."z").contains($0) || ("A"..."Z").contains($0) || ("0"..."9").contains($0) }
            .map(Character.init))
        return "review-\(String(id.prefix(8)))-v\(max(1, version)).sbnotes.json"
    }

    /// A JSON string as the desktop writes one.
    static func str(_ s: String) -> String {
        var out = "\""
        for u in s.unicodeScalars {
            switch u {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            case "\u{08}": out += "\\b"
            case "\u{0C}": out += "\\f"
            default:
                if u.value < 0x20 { out += String(format: "\\u%04x", u.value) } else { out.unicodeScalars.append(u) }
            }
        }
        return out + "\""
    }

    private static func list(_ v: [Int64]?) -> String {
        guard let v else { return "null" }
        return "[" + v.map(num).joined(separator: ",") + "]"
    }

    /// The file (format 2), compact JSON in the contract's key order.
    static func notesJSON(_ meta: Meta, _ notes: [Clean]) -> Data {
        var out = "{\"sbnotes\":2,\"artifact\":" + str(meta.artifact) + ",\"version\":\(meta.version),\"title\":" + str(meta.title)
            + ",\"duration\":" + num(milli(meta.duration)) + ",\"width\":\(meta.width),\"height\":\(meta.height),\"fps\":" + num(milli(meta.fps))
            + ",\"notes\":["
        out += notes.map { n in
            "{\"n\":\(n.n),\"at\":" + num(n.at) + ",\"to\":" + (n.to.map(num) ?? "null")
                + ",\"mark\":" + (n.mark.map(str) ?? "null") + ",\"area\":" + list(n.area) + ",\"point\":" + list(n.point)
                + ",\"text\":" + str(n.text) + "}"
        }.joined(separator: ",")
        out += "]}"
        return Data(out.utf8)
    }

    /// A percentage of the frame from thousandths, half up.
    private static func pct(_ m: Int64) -> Int64 { (m + 5) / 10 }

    /// Where the note's mark is, never a shape ("" for no mark).
    static func markWords(_ n: Clean) -> String {
        if n.mark == "area", let b = n.area {
            let x = b[0], y = b[1], w = b[2], h = b[3]
            return "the user marked an area \(pct(x))\u{2013}\(pct(min(1000, x + w)))% from the left, "
                + "\(pct(y))\u{2013}\(pct(min(1000, y + h)))% from the top"
        }
        if n.mark == "point", let p = n.point {
            return "the user pointed at \(pct(p[0]))% from the left, \(pct(p[1]))% from the top"
        }
        return ""
    }

    /// `[Title](artifact:id)`, the title written as for a `#` reference (the desktop's Mentions::linkFor).
    static func link(title: String, id: String) -> String {
        var t = ArtifactText.flatten(title.replacingOccurrences(of: "[", with: "(").replacingOccurrences(of: "]", with: ")"))
        if t.utf16.count > 120 {
            t = ArtifactText.cut(t, 119).trimmingCharacters(in: .whitespacesAndNewlines) + "…"
        }
        return "[" + (t.isEmpty ? id : t) + "](artifact:" + id + ")"
    }

    /// The message's text, readable without the file.
    static func message(_ meta: Meta, _ notes: [Clean]) -> String {
        let version = max(1, meta.version)
        var lines = ["Review of " + link(title: meta.title, id: meta.artifact) + " v\(version): \(notes.count) "
            + (notes.count == 1 ? "change" : "changes"), ""]
        for n in notes {
            let number = "\(n.n). "
            var head = n.to.map { "From " + clock(Double(n.at) / 1000) + " to " + clock(Double($0) / 1000) } ?? "At " + clock(Double(n.at) / 1000)
            let words = markWords(n)
            if !words.isEmpty { head += ", " + words }
            lines.append(number + head + ":")
            let indent = String(repeating: " ", count: number.count)
            for l in n.text.split(separator: "\n", omittingEmptySubsequences: false) {
                lines.append(l.isEmpty ? "" : indent + l)
            }
        }
        lines.append("")
        lines.append("Marks show where; each note's words say what to do. A change starts at its note's moment (or covers its range) unless the words say otherwise.")
        lines.append("The notes are in the attached " + fileName(meta.artifact, version: version)
            + ": switchboard_video with action \"notes\" reads it and shows each frame.")
        return lines.joined(separator: "\n")
    }

    /// A review message's first line, "Review of [title](artifact:id) vN: K changes": what its notes chip says.
    static func reviewLine(_ text: String) -> (id: String, version: Int, count: Int)? {
        let first = text.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? ""
        guard let m = first.wholeMatch(of: #/Review of \[[^\n]*\]\(artifact:(ar_[0-9a-f]+)\) v(\d+): (\d+) changes?/#),
              let v = Int(m.2), let n = Int(m.3) else { return nil }
        return (String(m.1), v, n)
    }

    /// A notes file of that version (review-<id8>-vN.sbnotes.json).
    static func isNotesFile(_ name: String, version: Int) -> Bool {
        name.wholeMatch(of: #/review-[A-Za-z0-9]{1,8}-v(\d+)\.sbnotes\.json/#).map { Int($0.1) == version } ?? false
    }
}
