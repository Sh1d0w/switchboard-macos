import Foundation

/// One line of a unified diff, numbered on both sides (desktop: diffmodel.cpp).
struct DiffRow: Hashable, Sendable {
    enum Kind: String, Sendable { case hunk, ctx, add, del, meta }
    var kind: Kind
    var text: String
    /// 1-based line in the base's file (ctx, del), else 0.
    var old: Int
    /// 1-based line in the branch's file (ctx, add), else 0.
    var new: Int
    var hunk: Int = -1

    var commentable: Bool { kind == .ctx || kind == .add || kind == .del }
    /// The side a comment on this line takes: removed lines are on the base's side.
    var side: String { kind == .del ? "old" : "new" }
    /// The line number on `side`.
    func line(on side: String) -> Int { commentable ? (side == "old" ? old : new) : 0 }
}

/// Where a review comment attaches: one side, a run of consecutive lines, and their code.
struct DiffAnchor: Hashable, Sendable {
    var side: String
    var lineStart: Int
    var lineEnd: Int
    var snippet: String
    /// The row the comment box opens under.
    var row: Int
}

enum DiffParse {
    /// Lines added and removed over a list of `{added, removed}` files; binary files (-1) add none.
    static func counts(_ files: [JSON]) -> (Int, Int) {
        var add = 0, del = 0
        for f in files {
            let a = f["added"].int, r = f["removed"].int
            if a > 0 { add += a }
            if r > 0 { del += r }
        }
        return (add, del)
    }

    /// "3 files" / "1 file".
    static func filesLabel(_ n: Int) -> String { n == 1 ? "1 file" : "\(n) files" }

    /// A unified diff's patch, line by line with both sides' numbers. Lines outside a hunk
    /// (headers) are dropped; a "\ No newline at end of file" is kept as meta.
    static func parse(_ patch: String) -> [DiffRow] {
        var out: [DiffRow] = []
        if patch.isEmpty { return out }
        var o = 0, n = 0, inHunk = false, h = -1
        for sub in patch.split(separator: "\n", omittingEmptySubsequences: false) {
            let l = String(sub)
            if l.hasPrefix("@@") {
                guard let (os, ns) = hunkStarts(l) else { inHunk = false; continue }
                o = max(1, os); n = max(1, ns); inHunk = true; h += 1
                out.append(DiffRow(kind: .hunk, text: l, old: 0, new: 0, hunk: h))
                continue
            }
            if !inHunk || l.isEmpty { continue }
            let c = l.first!
            let text = String(l.dropFirst())
            switch c {
            case " ": out.append(DiffRow(kind: .ctx, text: text, old: o, new: n, hunk: h)); o += 1; n += 1
            case "-": out.append(DiffRow(kind: .del, text: text, old: o, new: 0, hunk: h)); o += 1
            case "+": out.append(DiffRow(kind: .add, text: text, old: 0, new: n, hunk: h)); n += 1
            case "\\": out.append(DiffRow(kind: .meta, text: String(l.dropFirst(2)), old: 0, new: 0, hunk: h))
            default: break
            }
        }
        return out
    }

    /// "@@ -12,3 +14,5 @@ func x()" → (12, 14).
    static func hunkStarts(_ l: String) -> (Int, Int)? {
        let parts = l.split(separator: " ", omittingEmptySubsequences: true)
        guard parts.count >= 4, parts[0] == "@@", parts[3] == "@@" || parts[3].hasPrefix("@@"),
              parts[1].hasPrefix("-"), parts[2].hasPrefix("+") else { return nil }
        func start(_ s: Substring) -> Int? {
            let body = s.dropFirst()
            let first = body.split(separator: ",", maxSplits: 1).first ?? body
            guard !first.isEmpty, first.allSatisfy(\.isNumber) else { return nil }
            if let comma = body.firstIndex(of: ",") {
                let count = body[body.index(after: comma)...]
                guard !count.isEmpty, count.allSatisfy(\.isNumber) else { return nil }
            }
            return Int(first)
        }
        guard let a = start(parts[1]), let b = start(parts[2]) else { return nil }
        return (a, b)
    }

    /// The comment anchor for rows `from…to`: the side of the last commentable row, and the
    /// side's consecutive lines up to it (across a gap between hunks it starts after the gap).
    static func anchor(_ rows: [DiffRow], from: Int, to: Int) -> DiffAnchor? {
        var a = from, b = to
        if a > b { swap(&a, &b) }
        a = max(0, a); b = min(b, rows.count - 1)
        guard a <= b else { return nil }
        var last = b
        while last >= a && !rows[last].commentable { last -= 1 }
        guard last >= a else { return nil }
        let side = rows[last].side
        let end = rows[last].line(on: side)
        var start = end
        var code = [rows[last].text]
        var i = last - 1
        while i >= a {
            let l = rows[i].line(on: side)
            if l != 0 {
                if l != start - 1 { break }
                start = l
                code.insert(rows[i].text, at: 0)
            }
            i -= 1
        }
        return DiffAnchor(side: side, lineStart: start, lineEnd: end, snippet: code.joined(separator: "\n"), row: last)
    }

    /// The line cursor's next stop: the next commentable row in `dir` from `from` (nil: from the
    /// first or the last), or where it was when there is none.
    static func step(_ rows: [DiffRow], from: Int?, _ dir: Int) -> Int? {
        var i = from ?? (dir > 0 ? -1 : rows.count)
        let start = from
        while true {
            i += dir
            guard i >= 0, i < rows.count else { return start }
            if rows[i].commentable { return i }
        }
    }

    /// N / P: the next or previous row with comments after the cursor, wrapping around.
    static func jump(_ threadRows: [Int], from cursor: Int?, _ dir: Int) -> Int? {
        let keys = threadRows.sorted()
        guard !keys.isEmpty else { return nil }
        let c = cursor ?? (dir > 0 ? -1 : Int.max)
        return dir > 0 ? (keys.first { $0 > c } ?? keys.first) : (keys.last { $0 < c } ?? keys.last)
    }

    /// The row showing `line` on `side`, or nil.
    static func row(_ rows: [DiffRow], side: String, line: Int) -> Int? {
        guard line > 0 else { return nil }
        return rows.firstIndex { (side == "old" ? $0.old : $0.new) == line && $0.commentable }
    }

    /// The code a comment keeps, under the server's 8 KB: whole lines, about 2600 characters.
    static func cutSnippet(_ s: String) -> String {
        if s.count <= 2600 { return s }
        var out: [Substring] = []
        var n = 0
        for l in s.split(separator: "\n", omittingEmptySubsequences: false) {
            if n + l.count + 1 > 2600 { break }
            out.append(l); n += l.count + 1
        }
        return out.isEmpty ? String(s.prefix(2600)) : out.joined(separator: "\n")
    }
}
