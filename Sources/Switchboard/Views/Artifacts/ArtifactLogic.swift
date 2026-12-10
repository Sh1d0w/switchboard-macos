import Foundation

/// An artifact as the server sends it (`GET /artifacts/{id}`, or a row of
/// `GET /projects/{id}/artifacts`). Read from the raw JSON here: the server's fields are
/// `author` and `versions`, and `canvas` decides whether a page may be hosted as a design canvas.
struct ArtifactDoc: Identifiable, Hashable, Sendable {
    var id: String
    var projectID: String
    var threadID: String
    var title: String
    var kind: String
    var version: Int
    var versions: Int
    var author: String
    var canvas: Int
    var created: Int64
    var updated: Int64
    var size: Int
    var snippet: String
    var content: String
    var page: String  // a plan's page, built by the server (empty from an older one)

    init(_ j: JSON) {
        id = j["id"].string; projectID = j["project_id"].string; threadID = j["thread_id"].string
        title = j["title"].string; kind = j["kind"].string; version = max(1, j["version"].int)
        versions = max(1, j["versions"].int); author = j["author"].string; canvas = j["canvas"].int
        created = j["created"].int64; updated = j["updated"].int64; size = j["size"].int
        snippet = j["snippet"].string; content = j["content"].string; page = j["page"].string
    }

    /// A plan shows as the page the server builds for it; an older server sends none.
    var planPage: Bool { kind == "plan" && !page.isEmpty }
    /// Rendered in the sandbox (with a source view).
    var previewable: Bool { kind == "html" || kind == "mermaid" || planPage }
    /// Rendered as markdown natively.
    var isMarkdown: Bool { kind == "markdown" || kind == "plan" }
}

enum ArtifactText {
    /// The browser's kind filters, as the desktop names them.
    static let kinds: [(key: String, label: String)] = [
        ("plan", "Plans"), ("markdown", "Docs"), ("code", "Code"), ("html", "Pages"), ("mermaid", "Diagrams"),
    ]
    static let sorts: [(key: String, label: String)] = [
        ("updated", "Last updated"), ("created", "Created"), ("title", "Title"), ("size", "Size"),
    ]

    static func ago(_ ms: Int64, now: Date = Date()) -> String {
        let s = (now.timeIntervalSince1970 * 1000 - Double(ms)) / 1000
        if s < 45 { return "just now" }
        if s < 3600 { return "\(max(1, Int((s / 60).rounded()))) min ago" }
        if s < 86400 { return "\(Int((s / 3600).rounded())) h ago" }
        if s < 172_800 { return "yesterday" }
        if s < 7 * 86400 { return "\(Int((s / 86400).rounded())) days ago" }
        return Date(timeIntervalSince1970: Double(ms) / 1000).formatted(date: .numeric, time: .omitted)
    }

    static func size(_ n: Int) -> String {
        if n >= 1_048_576 { return String(format: "%.1f MB", Double(n) / 1_048_576) }
        if n >= 1024 { return String(format: "%.1f KB", Double(n) / 1024) }
        return "\(n) B"
    }

    /// A snippet as plain text: the markdown the server's excerpt can leave behind (a cut-off
    /// `**`, backticks, a heading's or quote's marker) taken out.
    static func plainSnippet(_ s: String) -> String {
        var t = s
        for m in ["**", "__", "`"] { t = t.replacingOccurrences(of: m, with: "") }
        t = t.replacingOccurrences(of: #"(^|\s)(#{1,6}|>)\s+"#, with: "$1", options: .regularExpression)
        return t.trimmingCharacters(in: .whitespaces)
    }

    /// The search's words lit in a snippet: ranges of `text` to highlight (case-insensitive).
    static func highlights(_ text: String, query: String) -> [Range<String.Index>] {
        let words = query.lowercased().split(whereSeparator: \.isWhitespace).map(String.init).filter { !$0.isEmpty }
        guard !words.isEmpty else { return [] }
        var out: [Range<String.Index>] = []
        for w in words {
            var from = text.startIndex
            while from < text.endIndex, let r = text.range(of: w, options: [.caseInsensitive], range: from..<text.endIndex) {
                out.append(r)
                from = r.upperBound
            }
        }
        return out.sorted { $0.lowerBound < $1.lowerBound }
    }

    /// JavaScript's `\s` (white space and line terminators, NBSP, U+2028, U+FEFF…) collapsed.
    static func flatten(_ s: String) -> String {
        var out = ""
        var space = false
        for u in s.unicodeScalars {
            if isJSSpace(u) { space = true; continue }
            if space, !out.isEmpty { out.append(" ") }
            space = false
            out.unicodeScalars.append(u)
        }
        return out
    }

    static func isJSSpace(_ u: Unicode.Scalar) -> Bool {
        switch u.value {
        case 0x09...0x0D, 0x20, 0xA0, 0x1680, 0x2000...0x200A, 0x2028, 0x2029, 0x202F, 0x205F, 0x3000, 0xFEFF: return true
        default: return false
        }
    }

    /// At most `n` UTF-16 units, never half a surrogate pair (as the desktop's `slice`).
    static func cut(_ s: String, _ n: Int) -> String {
        let u = Array(s.utf16)
        guard u.count > n else { return s }
        var end = n
        if end > 0, UTF16.isLeadSurrogate(u[end - 1]) { end -= 1 }
        return String(decoding: u[0..<end], as: UTF16.self)
    }

    /// One canvas comment as its message (CanvasComposer.compose): `Feedback on [Title](artifact:id) vN,
    /// A3 "Label":`, a blank line, the comment trimmed.
    static func compose(title: String, artifactID: String, version: Int, part: String, label: String, note: String) -> String {
        var name = flatten(label)
        name.removeAll { "\"[]`".contains($0) }
        name = cut(name.trimmingCharacters(in: .whitespaces), 80)
        let isBoard = part.count == 1
        let what = (isBoard ? "artboard " + part : part) + (name.isEmpty ? "" : " \"" + name + "\"")
        var t = flatten(title.replacingOccurrences(of: "[", with: "(").replacingOccurrences(of: "]", with: ")"))
            .trimmingCharacters(in: .whitespaces)
        if t.utf16.count > 120 {
            let u = Array(t.utf16)
            let keep = UTF16.isLeadSurrogate(u[118]) ? 118 : 119
            t = String(decoding: u[0..<keep], as: UTF16.self).trimmingCharacters(in: .whitespaces) + "…"
        }
        return "Feedback on [" + (t.isEmpty ? artifactID : t) + "](artifact:" + artifactID + ") v\(max(1, version))"
            + ", " + what + ":\n\n" + note.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

// MARK: - File names (Backend::artifactFileName, the same rule as Android's FileNames.kt)

enum ArtifactFiles {
    static let codeExtensions: Set<String> = [
        "py", "pyi", "js", "mjs", "cjs", "ts", "mts", "cts", "tsx", "jsx", "java", "kt", "kts", "gradle", "groovy",
        "c", "h", "cc", "cpp", "cxx", "hpp", "hh", "hxx", "cs", "fs", "go", "rs", "rb", "php", "swift", "m", "mm",
        "scala", "clj", "ex", "exs", "erl", "hs", "lua", "pl", "pm", "r", "jl", "dart", "zig", "nim", "ml", "mli",
        "sh", "bash", "zsh", "fish", "sql", "graphql", "gql", "proto", "json", "jsonc", "json5", "yaml", "yml",
        "toml", "ini", "cfg", "conf", "xml", "csv", "tsv", "txt", "md", "markdown", "rst", "tex", "css", "scss",
        "sass", "less", "vue", "svelte", "cmake", "mk", "tf", "hcl", "nix", "diff", "patch", "log", "qml", "glsl",
        "wgsl", "hlsl", "vim", "el", "lisp", "scm", "sol", "asm", "s", "v", "sv", "vhd", "elm", "purs", "astro",
    ]

    static func tidy(_ s: String) -> String {
        var s = Substring(s)
        while s.first == "." || s.first == " " { s.removeFirst() }
        while s.last == "." || s.last == " " { s.removeLast() }
        return String(s)
    }

    static func clean(_ title: String) -> String {
        var out = ""
        var space = false
        for u in title.unicodeScalars {
            let v = u.value
            // marks that turn the text's direction around
            if v == 0x061C || v == 0x200E || v == 0x200F || (0x202A...0x202E).contains(v) || (0x2066...0x2069).contains(v) { continue }
            let isBad = "\\/:*?\"<>|".unicodeScalars.contains(u) || v < 0x20 || v == 0x7F
            let isSpace = [0x09, 0x0A, 0x0B, 0x0C, 0x0D, 0x20, 0x85, 0xA0, 0x1680, 0x2028, 0x2029, 0x202F, 0x205F, 0x3000, 0xFEFF].contains(v)
                || (0x2000...0x200B).contains(v)
            if isBad || isSpace {
                if !space { out.append(" ") }
                space = isSpace  // (a bad character is one space; runs of spaces are one)
                if isBad { space = false }
                continue
            }
            space = false
            out.unicodeScalars.append(u)
        }
        return tidy(out)
    }

    /// A name's own extension: a letter first ("v1.2" has none), at most 8 characters.
    static func ownExtension(_ name: String) -> String {
        guard let m = name.range(of: #"\.([A-Za-z][A-Za-z0-9+]{0,7})$"#, options: .regularExpression) else { return "" }
        return String(name[m].dropFirst())
    }

    static func safeName(_ title: String, ext e: String, version: Int, fallback: String) -> String {
        var name = clean(title)
        if name.lowercased().hasSuffix("." + e.lowercased()) { name = String(name.dropLast(e.count + 1)) }
        name = tidy(name)
        let suffix = version > 0 ? " v\(version)" : ""
        let room = 200 - suffix.utf8.count
        var bytes = 0
        var kept = ""
        for ch in name {
            let b = String(ch).utf8.count
            if bytes + b > room { break }
            bytes += b
            kept.append(ch)
        }
        name = tidy(kept)
        if name.isEmpty { name = fallback }
        name += suffix
        if let r = name.range(of: #"^(CON|PRN|AUX|NUL|COM[0-9]|LPT[0-9])(?= *(\.|$))"#, options: [.regularExpression, .caseInsensitive]) {
            name.replaceSubrange(r, with: name[r] + "_")
        }
        return name + "." + e
    }

    /// The artifact's file name: `ext` empty means code (its title's extension when that is a
    /// source or text type, else txt); version > 0 goes before the extension.
    static func fileName(title: String, ext: String, version: Int = 0) -> String {
        var e = ext
        if e.isEmpty {
            let own = ownExtension(clean(title))
            e = !own.isEmpty && codeExtensions.contains(own.lowercased()) ? own : "txt"
        }
        return safeName(title, ext: e, version: version, fallback: "artifact")
    }

    /// `url` as it is when nothing is there, else "name (2).ext", "name (3).ext"…
    static func unique(_ url: URL, exists: (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.path) }) -> URL {
        guard exists(url) else { return url }
        let ext = url.pathExtension
        let base = url.deletingPathExtension().lastPathComponent
        let dir = url.deletingLastPathComponent()
        for n in 2..<10000 {
            let next = dir.appendingPathComponent("\(base) (\(n))" + (ext.isEmpty ? "" : "." + ext))
            if !exists(next) { return next }
        }
        return url
    }

    struct Format: Hashable {
        var label: String
        var ext: String
        var from: String  // content | page | svg
    }

    static func formats(for a: ArtifactDoc, diagramDrawn: Bool) -> [Format] {
        let html = Format(label: "Web page (.html)", ext: "html", from: "content")
        let md = Format(label: "Markdown (.md)", ext: "md", from: "content")
        switch a.kind {
        case "html": return [html]
        case "plan": return (a.page.isEmpty ? [] : [Format(label: html.label, ext: "html", from: "page")]) + [md]
        case "mermaid":
            return (diagramDrawn ? [Format(label: "SVG picture (.svg)", ext: "svg", from: "svg")] : [])
                + [Format(label: "Mermaid diagram (.mmd)", ext: "mmd", from: "content")]
        case "markdown": return [md]
        default:
            let name = fileName(title: a.title, ext: "")
            let ext = (name as NSString).pathExtension
            return [Format(label: "\(ext.uppercased()) file (.\(ext))", ext: ext, from: "content")]
        }
    }
}

// MARK: - The design canvas bridge (page → app lines, checked)

enum CanvasLine: Equatable {
    struct Board: Equatable { var id: String; var title: String }
    case ready(version: Int, boards: [Board], image: Bool)
    case pick(id: String, label: String, r: [Double]?, vp: [Double]?)
    case at(id: String, r: [Double]?, vp: [Double]?)
    case dismiss
    case tool(String)

    static func partOK(_ s: String) -> Bool { s.range(of: #"^[A-Z]([0-9]{1,3})?$"#, options: .regularExpression) != nil }

    static func box(_ j: JSON) -> [Double]? {
        guard case .array(let a) = j, a.count == 4 else { return nil }
        var out: [Double] = []
        for x in a {
            guard case .number(let n) = x, n.isFinite else { return nil }
            out.append(min(100_000, max(-100_000, n)))
        }
        return out
    }

    /// A console line from the page: `sb-canvas {json}`, at most 20,000 characters, checked.
    static func parse(_ line: String) -> CanvasLine? {
        guard line.hasPrefix("sb-canvas "), line.utf16.count <= 20000,
              let data = line.dropFirst(10).data(using: .utf8), let j = try? JSON(data: data),
              case .object = j else { return nil }
        switch j["t"].string {
        case "ready":
            guard case .number(let v) = j["v"] else { return .ready(version: 1, boards: [], image: false) }
            var boards: [Board] = []
            for b in j["boards"].array.prefix(26) {
                let id = b["id"].string
                guard id.range(of: "^[A-Z]$", options: .regularExpression) != nil else { continue }
                let t = ArtifactText.cut(b["title"].stringOrNil ?? "", 60)
                boards.append(Board(id: id, title: t.isEmpty ? id : t))
            }
            let image = j["can"].array.contains { $0.stringOrNil == "image" }
            return .ready(version: v.isFinite ? JSON.clampInt(v) : 1, boards: boards, image: image)
        case "pick":
            let id = j["id"].string
            guard partOK(id) else { return nil }
            return .pick(id: id, label: ArtifactText.cut(j["label"].stringOrNil ?? "", 400), r: box(j["r"]), vp: box(j["vp"]))
        case "at":
            let id = j["id"].string
            guard partOK(id) else { return nil }
            return .at(id: id, r: box(j["r"]), vp: box(j["vp"]))
        case "dismiss": return .dismiss
        case "tool": return .tool(j["tool"].string == "comment" ? "comment" : "pan")
        default: return nil
        }
    }

    /// A part's name, one line of at most 80 characters: a region's as the page gave it, a
    /// whole artboard's its title (without the letter it usually starts with: "A · Sign-up").
    static func partLabel(id: String, label: String, boards: [Board]) -> String {
        var l = label
        if id.count == 1 {
            l = boards.first { $0.id == id }?.title ?? ""
            if let r = l.range(of: "^" + id + #"\s*[·:\-–—]\s*"#, options: .regularExpression) { l.removeSubrange(r) }
            if l == id { l = "" }
        }
        return ArtifactText.cut(ArtifactText.flatten(l).trimmingCharacters(in: .whitespaces), 80)
    }

    /// The calls the app may make into the page, with JSON arguments only.
    static let calls: Set<String> = ["hosted", "focus", "pick", "unpick", "mark", "tool", "inView", "snapshot", "snapshotResult"]

    static func script(_ fn: String, _ args: [JSON] = []) -> String? {
        guard calls.contains(fn) else { return nil }
        let a = args.map { $0.text() }.joined(separator: ",")
        return "window.sbCanvas && window.sbCanvas.\(fn) ? window.sbCanvas.\(fn)(\(a)) : null"
    }

    /// A snapshot's picture, checked before it reaches the clipboard: a PNG data URL of at most
    /// 64 MB whose bytes are a PNG.
    static func pngData(_ url: String) -> Data? {
        let prefix = "data:image/png;base64,"
        guard url.hasPrefix(prefix), url.utf8.count <= 64 * 1024 * 1024 * 4 / 3 + 64,
              let d = Data(base64Encoded: String(url.dropFirst(prefix.count))), d.count <= 64 * 1024 * 1024,
              d.starts(with: [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) else { return nil }
        return d
    }
}
