import Markdown
import SwiftUI

/// Agent markdown, GitHub-flavoured, that loads nothing: raw HTML stays text, every image is a
/// link "▣ name" to its source, and links go through AppStore.openLink's rules.
struct MarkdownView: View {
    let text: String
    var size: CGFloat = NSFont.systemFontSize + 1
    var selectable = true
    /// Off for text that changes many times a second (a reply as it streams): each version would
    /// take a place in the cache.
    var cached = true
    /// Where a link goes instead of AppStore.openLink (Operator's: deep links, nothing outside the app).
    var onLink: ((URL) -> Void)? = nil

    var body: some View {
        let blocks = cached ? MarkdownCache.shared.blocks(text) : MarkdownCache.parse(text)
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, b in
                BlockView(block: b, size: size)
            }
        }
        .modifier(SelectableText(on: selectable))
        .environment(\.openURL, OpenURLAction { url in
            if let onLink { onLink(url) } else { AppStore.shared.openLink(url) }
            return .handled
        })
    }
}

struct SelectableText: ViewModifier {
    var on: Bool
    func body(content: Content) -> some View {
        if on { content.textSelection(.enabled) } else { content.textSelection(.disabled) }
    }
}

indirect enum MDBlock {
    case paragraph(AttributedString)
    case heading(Int, AttributedString)
    case code(String, String)
    case quote([MDBlock])
    case list(ordered: Bool, start: Int, items: [(check: Bool?, blocks: [MDBlock])])
    case table(head: [AttributedString], rows: [[AttributedString]], align: [HorizontalAlignment])
    case rule
}

final class MarkdownCache: @unchecked Sendable {
    static let shared = MarkdownCache()
    private var cache: [String: [MDBlock]] = [:]
    private var order: [String] = []
    private let lock = NSLock()

    func blocks(_ text: String) -> [MDBlock] {
        lock.lock()
        if let b = cache[text] { lock.unlock(); return b }
        lock.unlock()
        let b = Self.parse(text)
        lock.lock()
        cache[text] = b; order.append(text)
        if order.count > 600 { cache[order.removeFirst()] = nil }
        lock.unlock()
        return b
    }

    static func parse(_ text: String) -> [MDBlock] {
        MDConvert.blocks(Document(parsing: text, options: [.disableSmartOpts]).children)
    }
}

enum MDConvert {
    static func blocks(_ children: MarkupChildren) -> [MDBlock] {
        var out: [MDBlock] = []
        for c in children {
            switch c {
            case let p as Paragraph: out.append(.paragraph(inlineBlock(p.children)))
            case let h as Heading: out.append(.heading(h.level, inlineBlock(h.children)))
            case let cb as CodeBlock:
                var code = cb.code
                if code.hasSuffix("\n") { code.removeLast() }
                out.append(.code(cb.language ?? "", code))
            case let q as BlockQuote: out.append(.quote(blocks(q.children)))
            case let l as UnorderedList:
                out.append(.list(ordered: false, start: 1, items: l.listItems.map { item in
                    (item.checkbox.map { $0 == .checked }, blocks(item.children))
                }))
            case let l as OrderedList:
                out.append(.list(ordered: true, start: Int(l.startIndex), items: l.listItems.map { item in
                    (item.checkbox.map { $0 == .checked }, blocks(item.children))
                }))
            case let t as Markdown.Table:
                let head = t.head.cells.map { inlineBlock($0.children) }
                let rows = t.body.rows.map { r in r.cells.map { inlineBlock($0.children) } }
                let align: [HorizontalAlignment] = t.columnAlignments.map {
                    switch $0 { case .center: return .center; case .right: return .trailing; default: return .leading }
                }
                out.append(.table(head: Array(head), rows: Array(rows).map(Array.init), align: align))
            case is ThematicBreak: out.append(.rule)
            case let h as HTMLBlock: out.append(.paragraph(AttributedString(h.rawHTML.trimmingCharacters(in: .newlines))))
            default:
                out.append(.paragraph(AttributedString(c.format())))
            }
        }
        return out
    }

    static func inline(_ children: MarkupChildren, _ base: AttributeContainer = AttributeContainer()) -> AttributedString {
        var out = AttributedString()
        for c in children { out += inlineOne(c, base) }
        return out
    }

    /// A block's inline text with colour swatches.
    static func inlineBlock(_ children: MarkupChildren, _ base: AttributeContainer = AttributeContainer()) -> AttributedString {
        Swatches.apply(inline(children, base))
    }

    static func inlineOne(_ c: Markup, _ base: AttributeContainer) -> AttributedString {
        switch c {
        case let t as Markdown.Text: return AttributedString(t.string, attributes: base)
        case is SoftBreak: return AttributedString(" ", attributes: base)
        case is LineBreak: return AttributedString("\n", attributes: base)
        case let e as Emphasis:
            var a = base; a.inlinePresentationIntent = (base.inlinePresentationIntent ?? []).union(.emphasized)
            return inline(e.children, a)
        case let s as Strong:
            var a = base; a.inlinePresentationIntent = (base.inlinePresentationIntent ?? []).union(.stronglyEmphasized)
            return inline(s.children, a)
        case let s as Strikethrough:
            var a = base; a.strikethroughStyle = .single
            return inline(s.children, a)
        case let code as InlineCode:
            var a = base
            a.inlinePresentationIntent = (base.inlinePresentationIntent ?? []).union(.code)
            a.backgroundColor = Color.secondary.opacity(0.15)
            return AttributedString(code.code, attributes: a)
        case let l as Markdown.Link:
            var a = base
            if let d = l.destination, let u = URL(string: d) { a.link = u }
            a.foregroundColor = .sbAccent
            return inline(l.children, a)
        case let img as Markdown.Image:
            // pictures in agent markdown are never fetched: a link to the source instead
            var a = base
            let src = img.source ?? ""
            if let u = URL(string: src) { a.link = u }
            a.foregroundColor = .sbAccent
            let name = URL(string: src)?.lastPathComponent ?? ""
            return AttributedString("▣ " + (name.isEmpty ? "image" : name), attributes: a)
        case let h as InlineHTML: return AttributedString(h.rawHTML, attributes: base)
        default:
            return AttributedString(c.format(), attributes: base)
        }
    }
}

struct BlockView: View {
    let block: MDBlock
    let size: CGFloat

    var body: some View {
        switch block {
        case .paragraph(let a):
            if LinkText.hasLinks(a) {
                LinkText(text: a, size: size)
            } else {
                Text(a).font(.system(size: size)).fixedSize(horizontal: false, vertical: true)
            }
        case .heading(let level, let a):
            let hs = size * [1.5, 1.3, 1.15, 1.05, 1, 1][min(level, 6) - 1]
            Group {
                if LinkText.hasLinks(a) {
                    LinkText(text: a, size: hs, weight: .semibold)
                } else {
                    Text(a).font(.system(size: hs, weight: .semibold))
                }
            }
            .padding(.top, level <= 2 ? 4 : 2)
        case .code(let lang, let code):
            CodeBlockView(language: lang, code: code)
        case .quote(let inner):
            HStack(alignment: .top, spacing: 10) {
                RoundedRectangle(cornerRadius: 1.5).fill(.quaternary).frame(width: 3)
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(Array(inner.enumerated()), id: \.offset) { _, b in BlockView(block: b, size: size) }
                }.foregroundStyle(.secondary)
            }
        case .list(let ordered, let start, let items):
            VStack(alignment: .leading, spacing: 4) {
                ForEach(Array(items.enumerated()), id: \.offset) { i, item in
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Group {
                            if let check = item.check {
                                Image(systemName: check ? "checkmark.square.fill" : "square").foregroundStyle(check ? Color.sbAccent : .secondary)
                            } else {
                                Text(ordered ? "\(start + i)." : "•").monospacedDigit().foregroundStyle(.secondary)
                            }
                        }.font(.system(size: size))
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(Array(item.blocks.enumerated()), id: \.offset) { _, b in BlockView(block: b, size: size) }
                        }
                    }
                }
            }
        case .table(let head, let rows, let align):
            TableBlockView(head: head, rows: rows, align: align, size: size)
        case .rule:
            Divider()
        }
    }
}

struct TableBlockView: View {
    let head: [AttributedString]
    let rows: [[AttributedString]]
    let align: [HorizontalAlignment]
    let size: CGFloat

    var body: some View {
        ScrollView(.horizontal, showsIndicators: true) {
            Grid(alignment: .leading, horizontalSpacing: 0, verticalSpacing: 0) {
                GridRow {
                    ForEach(Array(head.enumerated()), id: \.offset) { i, h in
                        cell(h, i, bold: true).font(.system(size: size - 1, weight: .semibold))
                    }
                }
                .background(.quaternary.opacity(0.5))
                ForEach(Array(rows.enumerated()), id: \.offset) { r, row in
                    Divider().gridCellUnsizedAxes(.horizontal)
                    GridRow {
                        ForEach(0..<head.count, id: \.self) { i in
                            cell(i < row.count ? row[i] : AttributedString(""), i).font(.system(size: size - 1))
                        }
                    }
                    .background(r % 2 == 1 ? Color.secondary.opacity(0.04) : .clear)
                }
            }
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.quaternary))
            .clipShape(RoundedRectangle(cornerRadius: 6))
        }
    }

    func cell(_ a: AttributedString, _ i: Int, bold: Bool = false) -> some View {
        Group {
            if LinkText.hasLinks(a) {
                LinkText(text: a, size: size - 1, weight: bold ? .semibold : .regular)
            } else {
                Text(a)
            }
        }
            .frame(maxWidth: 360, alignment: Alignment(horizontal: i < align.count ? align[i] : .leading, vertical: .center))
            .padding(.horizontal, 10).padding(.vertical, 6)
            .gridColumnAlignment(i < align.count ? align[i] : .leading)
    }
}

struct CodeBlockView: View {
    let language: String
    let code: String
    @State private var copied = false
    @State private var hover = false
    @State private var expanded = false

    static let foldLines = 20

    /// The header's word: the language in small caps, "text" when none, "c++" for cpp.
    var label: String {
        let l = language.lowercased()
        if l.isEmpty { return "text" }
        return l == "cpp" ? "c++" : l
    }

    var lines: [Substring] { code.split(separator: "\n", omittingEmptySubsequences: false) }

    /// What's shown: folded to the first 20 lines; a line over 2000 characters cut, with a note.
    var shown: AttributedString {
        var ls = lines
        if !expanded && ls.count > Self.foldLines { ls = Array(ls.prefix(Self.foldLines)) }
        if !ls.contains(where: { $0.count > 2000 }) {
            return Highlighter.highlight(ls.joined(separator: "\n"), language: language)
        }
        var out = AttributedString()
        for (i, l) in ls.enumerated() {
            if i > 0 { out += AttributedString("\n") }
            if l.count > 2000 {
                out += Highlighter.highlight(String(l.prefix(2000)), language: language)
                var more = AttributedString("  … \(l.count - 2000) more characters")
                more.foregroundColor = .secondary
                out += more
            } else {
                out += Highlighter.highlight(String(l), language: language)
            }
        }
        return out
    }

    var body: some View {
        let total = lines.count
        let folds = total > Self.foldLines
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(label).font(.caption.smallCaps()).foregroundStyle(.secondary)
                Spacer()
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(code, forType: .string)
                    copied = true
                    Task { try? await Task.sleep(for: .seconds(1.5)); copied = false }
                } label: {
                    Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc")
                        .font(.caption)
                }
                .buttonStyle(.borderless)
                .opacity(hover || copied ? 1 : 0.6)
                .accessibilityLabel("Copy code")
            }
            .padding(.horizontal, 10).padding(.vertical, 5)
            Divider()
            Text(shown)
                .font(.system(size: NSFont.systemFontSize - 1, design: .monospaced))
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
                .overlay(alignment: .bottom) {
                    if folds && !expanded {
                        LinearGradient(colors: [.clear, Color(nsColor: .windowBackgroundColor).opacity(0.85)], startPoint: .top, endPoint: .bottom)
                            .frame(height: 36).allowsHitTesting(false)
                    }
                }
            if folds {
                Button(expanded ? "Show less" : "Show all \(total) lines") { withAnimation(.snappy) { expanded.toggle() } }
                    .buttonStyle(.borderless).font(.caption)
                    .padding(.horizontal, 10).padding(.bottom, 8)
            }
        }
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.quaternary))
        .onHover { hover = $0 }
    }
}

/// A light, fast syntax colouring for code blocks: comments, strings, numbers and keywords.
enum Highlighter {
    static let keywords: Set<String> = [
        "func", "let", "var", "if", "else", "for", "while", "return", "import", "from", "class", "struct", "enum",
        "def", "fn", "pub", "const", "static", "async", "await", "try", "catch", "throw", "throws", "new", "this", "self",
        "true", "false", "nil", "null", "None", "True", "False", "in", "of", "switch", "case", "default", "break",
        "continue", "package", "type", "interface", "impl", "use", "mod", "match", "export", "function", "extends",
        "public", "private", "protected", "void", "int", "string", "bool", "go", "defer", "select", "range", "elif",
        "lambda", "with", "as", "yield", "do", "then", "fi", "done", "echo", "local", "readonly", "guard", "where",
    ]

    /// SQL's words, matched in any case.
    static let sqlKeywords: Set<String> = [
        "select", "from", "where", "and", "or", "not", "null", "is", "in", "as", "on", "join", "left", "right",
        "inner", "outer", "full", "cross", "group", "by", "order", "having", "limit", "offset", "insert", "into",
        "values", "update", "set", "delete", "create", "alter", "drop", "table", "index", "view", "if", "exists",
        "primary", "key", "foreign", "references", "unique", "default", "distinct", "union", "all", "case", "when",
        "then", "else", "end", "asc", "desc", "like", "between", "with", "returning", "concurrently", "interval",
        "true", "false", "begin", "commit", "rollback", "trigger", "using", "count", "sum", "avg", "min", "max",
    ]

    static func highlight(_ code: String, language: String) -> AttributedString {
        if code.count > 60_000 { return AttributedString(code) }
        var out = AttributedString()
        let lang = language.lowercased()
        let hashComments = ["python", "py", "sh", "bash", "zsh", "shell", "ruby", "rb", "yaml", "yml", "toml", "perl", "r", "dockerfile", "make", "makefile"].contains(lang)
        let sql = ["sql", "psql", "postgres", "postgresql", "mysql", "sqlite", "plsql"].contains(lang)
        let dashComments = sql || ["lua", "haskell", "hs", "elm"].contains(lang)
        let chars = Array(code)
        var i = 0
        var plain = ""
        func flush() { if !plain.isEmpty { out += AttributedString(plain); plain = "" } }
        func add(_ s: String, _ color: Color) {
            flush()
            var a = AttributedString(s); a.foregroundColor = color; out += a
        }
        while i < chars.count {
            let c = chars[i]
            if (c == "/" && i + 1 < chars.count && chars[i + 1] == "/" && !hashComments && !dashComments)
                || (c == "#" && hashComments)
                || (c == "-" && i + 1 < chars.count && chars[i + 1] == "-" && dashComments) {
                var j = i; while j < chars.count && chars[j] != "\n" { j += 1 }
                add(String(chars[i..<j]), .secondary); i = j; continue
            }
            if c == "/" && i + 1 < chars.count && chars[i + 1] == "*" {
                var j = i + 2
                while j + 1 < chars.count && !(chars[j] == "*" && chars[j + 1] == "/") { j += 1 }
                j = min(chars.count, j + 2)
                add(String(chars[i..<j]), .secondary); i = j; continue
            }
            if c == "\"" || c == "'" || c == "`" {
                var j = i + 1
                while j < chars.count && chars[j] != c && chars[j] != "\n" { if chars[j] == "\\" { j += 1 }; j += 1 }
                j = min(chars.count, j + 1)
                add(String(chars[i..<j]), Color.sbRed); i = j; continue
            }
            if c.isASCII && c.isNumber && (i == 0 || !(chars[i - 1].isLetter || chars[i - 1] == "_")) {
                var j = i + 1; while j < chars.count && (chars[j].isHexDigit || chars[j] == "." || chars[j] == "x" || chars[j] == "_") { j += 1 }
                add(String(chars[i..<j]), .sbPurple); i = j; continue
            }
            if c.isLetter || c == "_" {
                var j = i; while j < chars.count && (chars[j].isLetter || chars[j].isNumber || chars[j] == "_") { j += 1 }
                let w = String(chars[i..<j])
                if sql ? sqlKeywords.contains(w.lowercased()) : keywords.contains(w) { add(w, .sbPink) } else { plain += w }
                i = j; continue
            }
            plain.append(c); i += 1
        }
        flush()
        return out
    }
}
