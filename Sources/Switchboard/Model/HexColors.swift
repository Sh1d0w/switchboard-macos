import Foundation

/// Hex colours in message text (client contract §4, "Hex colours"). Positions are UTF-16 offsets.
enum HexColors {
    struct Hit: Equatable {
        var start: Int
        var end: Int
        var color: String  // canonical: #rrggbb or #rrggbbaa, lower case
    }

    enum Mode { case prose, code }

    private static let hash: UInt16 = 35, backtick: UInt16 = 96, tilde: UInt16 = 126, space: UInt16 = 32

    private static func isHex(_ c: UInt16) -> Bool {
        (c >= 48 && c <= 57) || (c >= 65 && c <= 70) || (c >= 97 && c <= 102)
    }

    private static func isSpace(_ c: UInt16) -> Bool {
        c == 32 || c == 9 || c == 10 || c == 13 || c == 12 || c == 11 || c == 0xA0 || c == 0x2028 || c == 0x2029
            || (c >= 0x2000 && c <= 0x200A) || c == 0x3000
    }

    /// A letter, a digit or `_` (any script).
    private static func isWord(_ c: UInt16) -> Bool {
        if (c >= 48 && c <= 57) || (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || c == 95 { return true }
        if c < 0x80 { return false }
        if c >= 0xD800 && c <= 0xDFFF { return true }  // (a surrogate: most are letters or symbols; keep it plain)
        guard let u = Unicode.Scalar(c) else { return false }
        return u.properties.isAlphabetic || u.properties.numericType != nil
    }

    /// `#abc` → `#aabbcc`, `#abcd` → `#aabbccdd`, else lower case.
    static func canonical(_ digits: Substring) -> String {
        let d = digits.lowercased()
        if d.count == 3 || d.count == 4 { return "#" + d.map { "\($0)\($0)" }.joined() }
        return "#" + d
    }

    /// The colours in a run of text of one kind (no fences or code spans inside it).
    static func find(_ s: String, _ mode: Mode) -> [Hit] {
        let u = Array(s.utf16)
        return find(u, 0..<u.count, mode)
    }

    static func find(_ u: [UInt16], _ range: Range<Int>, _ mode: Mode) -> [Hit] {
        var out: [Hit] = []
        var tokenStart = range.lowerBound
        var urlish = false  // this run of non-space characters holds "://" or starts with "www."
        var i = range.lowerBound
        func startsWWW(_ at: Int) -> Bool {
            at + 4 <= range.upperBound && (u[at] | 0x20) == 119 && (u[at + 1] | 0x20) == 119 && (u[at + 2] | 0x20) == 119 && u[at + 3] == 46
        }
        urlish = startsWWW(tokenStart)
        while i < range.upperBound {
            let c = u[i]
            if isSpace(c) {
                tokenStart = i + 1
                urlish = startsWWW(tokenStart)
                i += 1
                continue
            }
            if c == 58, i + 2 < range.upperBound, u[i + 1] == 47, u[i + 2] == 47 { urlish = true }
            if c == hash {
                let prev: UInt16? = i > 0 ? u[i - 1] : nil
                var j = i + 1
                while j < u.count, isHex(u[j]) { j += 1 }
                let n = j - i - 1
                let next: UInt16? = j < u.count ? u[j] : nil
                let lengths: Set<Int> = mode == .prose ? [6, 8] : [3, 4, 6, 8]
                let badPrev = prev.map { isWord($0) || $0 == 47 || $0 == 38 || $0 == hash } ?? false
                let badNext = next.map(isWord) ?? false
                if !badPrev && !badNext && lengths.contains(n) && !urlish && j <= range.upperBound {
                    let digits = String(utf16CodeUnits: Array(u[(i + 1)..<j]), count: n)
                    out.append(Hit(start: i, end: j, color: canonical(Substring(digits))))
                }
                i = max(i + 1, j)
                continue
            }
            i += 1
        }
        return out
    }

    /// Plain text as typed (the composer, the user's bubble): fences and code spans as CommonMark reads them.
    static func inPlainText(_ s: String) -> [Hit] {
        let u = Array(s.utf16)
        var out: [Hit] = []
        // 1. split into lines; drop fenced blocks
        var chunks: [Range<Int>] = []  // text outside fences
        var lineStart = 0
        var fence: (ch: UInt16, n: Int)? = nil
        var chunkStart = 0
        while lineStart <= u.count {
            var lineEnd = lineStart
            while lineEnd < u.count, u[lineEnd] != 10 { lineEnd += 1 }
            // the fence marker at this line, if any
            var k = lineStart, indent = 0
            while k < lineEnd, u[k] == space, indent < 4 { k += 1; indent += 1 }
            var marker: (ch: UInt16, n: Int, rest: Range<Int>)? = nil
            if indent <= 3, k < lineEnd, u[k] == backtick || u[k] == tilde {
                let ch = u[k]
                var m = k
                while m < lineEnd, u[m] == ch { m += 1 }
                if m - k >= 3 { marker = (ch, m - k, m..<lineEnd) }
            }
            if let f = fence {
                if let mk = marker, mk.ch == f.ch, mk.n >= f.n, u[mk.rest].allSatisfy({ $0 == space || $0 == 9 || $0 == 13 }) {
                    fence = nil
                    chunkStart = min(u.count, lineEnd + 1)
                }
            } else if let mk = marker, !(mk.ch == backtick && u[mk.rest].contains(backtick)) {
                if lineStart > chunkStart { chunks.append(chunkStart..<lineStart) }
                fence = (mk.ch, mk.n)
            }
            if lineEnd >= u.count { break }
            lineStart = lineEnd + 1
        }
        if fence == nil, chunkStart < u.count { chunks.append(chunkStart..<u.count) }
        // 2. code spans inside each chunk
        for r in chunks {
            var i = r.lowerBound
            var proseStart = r.lowerBound
            while i < r.upperBound {
                guard u[i] == backtick else { i += 1; continue }
                var j = i
                while j < r.upperBound, u[j] == backtick { j += 1 }
                let n = j - i
                // the closing run: exactly n backticks
                var k = j
                var close: Int? = nil
                while k < r.upperBound {
                    if u[k] == backtick {
                        var m = k
                        while m < r.upperBound, u[m] == backtick { m += 1 }
                        if m - k == n { close = k; break }
                        k = m
                    } else { k += 1 }
                }
                if let c = close {
                    out += find(u, proseStart..<i, .prose)
                    out += find(u, j..<c, .code)
                    i = c + n
                    proseStart = i
                } else {
                    i = j  // an unclosed run is literal text
                }
            }
            out += find(u, proseStart..<r.upperBound, .prose)
        }
        return out
    }

    /// The picker's field: `#rgb`, `#rgba`, `#rrggbb`, `#rrggbbaa`, with or without `#`; "" when it isn't one.
    static func parse(_ typed: String) -> String {
        var t = typed.trimmingCharacters(in: .whitespaces)
        if t.hasPrefix("#") { t.removeFirst() }
        guard [3, 4, 6, 8].contains(t.count), t.utf16.allSatisfy(isHex) else { return "" }
        return canonical(Substring(t))
    }

    /// (r, g, b, a) in 0...255.
    static func components(_ hex: String) -> (Int, Int, Int, Int)? {
        let c = parse(hex)
        guard !c.isEmpty, let v = UInt64(c.dropFirst(), radix: 16) else { return nil }
        if c.count == 7 { return (Int(v >> 16 & 255), Int(v >> 8 & 255), Int(v & 255), 255) }
        return (Int(v >> 24 & 255), Int(v >> 16 & 255), Int(v >> 8 & 255), Int(v & 255))
    }

    static func css(_ hex: String) -> String {
        guard let (r, g, b, a) = components(hex) else { return "" }
        if a == 255 { return "rgb(\(r), \(g), \(b))" }
        var alpha = String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), Double(a) / 255)
        while alpha.contains(".") && (alpha.hasSuffix("0") || alpha.hasSuffix(".")) { alpha.removeLast() }
        return "rgba(\(r), \(g), \(b), \(alpha))"
    }

    /// The recent colours: the new one first, each once, colours only, at most 8.
    static func remembered(_ list: [String], _ new: String) -> [String] {
        var out: [String] = []
        for c in [new] + list {
            let p = parse(c)
            if !p.isEmpty && !out.contains(p) { out.append(p) }
        }
        return Array(out.prefix(8))
    }
}
