import SwiftUI

/// One file in a changed-files list: path, +added −removed or "binary", and its comment count.
struct ChangedFileLabel: View {
    let file: JSON
    var comments = 0
    var openComments = 0

    var body: some View {
        let path = file["path"].string
        HStack(spacing: 6) {
            Image(systemName: "doc").foregroundStyle(.secondary).font(.caption)
            VStack(alignment: .leading, spacing: 0) {
                Text((path as NSString).lastPathComponent).lineLimit(1)
                let dir = (path as NSString).deletingLastPathComponent
                if !dir.isEmpty {
                    Text(dir).font(.caption2).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
            }
            Spacer(minLength: 4)
            if comments > 0 {
                Label("\(comments)", systemImage: "text.bubble")
                    .font(.caption2).labelStyle(.titleAndIcon)
                    .foregroundStyle(openComments > 0 ? Color.sbYellow : Color.secondary)
                    .help(openComments > 0 ? "\(openComments) open of \(comments) comments" : "\(comments) comments, all resolved")
            }
            DiffCounts(added: file["added"].int, removed: file["removed"].int)
        }
        .help(path)
    }
}

/// "+42 −7" in green and red (U+2212), monospaced; "binary" for -1.
struct DiffCounts: View {
    let added: Int
    let removed: Int
    var body: some View {
        if added < 0 {
            Text("binary").font(.caption).foregroundStyle(.secondary)
        } else {
            HStack(spacing: 4) {
                Text("+\(added)").foregroundStyle(.sbGreen)
                Text("\u{2212}\(removed)").foregroundStyle(.sbRed)
            }
            .font(.caption.monospaced())
        }
    }
}

/// One diff line: both sides' numbers, the marker and the code, tinted by kind.
struct DiffLineView: View {
    let row: DiffRow
    var selected = false
    var commented = false
    /// The keyboard's line cursor is here (a quiet outline).
    var cursor = false
    /// Comment on this line (shift: extend the selection). Nil: read only.
    var onComment: ((_ extend: Bool) -> Void)? = nil
    /// The review takes presses on the numbers itself (a drag across them selects lines).
    var gutterTaken = false
    @State private var hover = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            if row.kind == .hunk {
                Text(row.text)
                    .foregroundStyle(Color.sbAccent)
                    .padding(.leading, 6)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else if row.kind == .meta {
                Text(row.text).italic().foregroundStyle(.secondary)
                    .padding(.leading, 86)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                gutter
                Text(marker).foregroundStyle(markerColor).frame(width: 14)
                Text(row.text.isEmpty ? " " : row.text)
                    .foregroundStyle(row.kind == .ctx ? Color.primary : markerColor.opacity(0.95))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
            }
        }
        .font(.system(size: 11.5, design: .monospaced))
        .padding(.vertical, 1)
        .background(background)
        .overlay(alignment: .leading) {
            if commented { Rectangle().fill(Color.sbYellow).frame(width: 2) }
        }
        .overlay {
            if cursor { Rectangle().strokeBorder(Color.sbAccent.opacity(0.7), lineWidth: 1) }
        }
        .onHover { hover = $0 }
    }

    private var gutter: some View {
        ZStack(alignment: .leading) {
            HStack(spacing: 0) {
                Text(row.old > 0 ? "\(row.old)" : "").frame(width: 34, alignment: .trailing)
                Text(row.new > 0 ? "\(row.new)" : "").frame(width: 34, alignment: .trailing)
            }
            .foregroundStyle(.tertiary)
            if let onComment, hover || selected || cursor {
                Button {
                    onComment(NSEvent.modifierFlags.contains(.shift))
                } label: {
                    Image(systemName: "plus.bubble.fill").font(.system(size: 11))
                }
                .buttonStyle(.borderless)
                .foregroundStyle(Color.sbAccent)
                .help("Comment on this line (drag for several)")
                .accessibilityLabel("Comment on line \(row.line(on: row.side))")
                .padding(.leading, 2)
            }
        }
        .frame(width: 72, alignment: .leading)
        .padding(.trailing, 4)
        .contentShape(Rectangle())
        .onTapGesture {
            if let onComment, !gutterTaken { onComment(NSEvent.modifierFlags.contains(.shift)) }
        }
    }

    private var marker: String {
        switch row.kind {
        case .add: return "+"
        case .del: return "\u{2212}"
        default: return " "
        }
    }

    private var markerColor: Color {
        switch row.kind {
        case .add: return .sbGreen
        case .del: return .sbRed
        default: return .secondary
        }
    }

    private var background: Color {
        if selected { return Color.sbAccent.opacity(0.22) }
        switch row.kind {
        case .add: return Color.sbGreen.opacity(0.12)
        case .del: return Color.sbRed.opacity(0.12)
        case .hunk: return Color.sbAccent.opacity(0.08)
        default: return hover && onComment != nil ? Color.primary.opacity(0.04) : .clear
        }
    }
}

/// A file's patch, read-only (the approval card's staged diff).
struct DiffBody: View {
    let patch: String
    var truncated = false

    var body: some View {
        let rows = DiffParse.parse(patch)
        VStack(alignment: .leading, spacing: 0) {
            if rows.isEmpty {
                Text("No text changes: a binary file or a mode change.")
                    .font(.callout).foregroundStyle(.secondary).padding(8)
            } else {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(rows.enumerated()), id: \.offset) { _, r in DiffLineView(row: r) }
                }
            }
            if truncated {
                Text("The diff is long; it was cut short here.")
                    .font(.caption).foregroundStyle(.sbYellow).padding(8)
            }
        }
    }
}

/// The files of a diff, each opening to its patch. No scroll view of its own: it sits inside
/// the transcript (an approval card's "Show changes").
struct ReadOnlyDiffList: View {
    let files: [JSON]
    @State private var open: Set<String> = []

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(Array(files.enumerated()), id: \.offset) { _, f in
                let path = f["path"].string
                VStack(alignment: .leading, spacing: 0) {
                    Button {
                        if open.contains(path) { open.remove(path) } else { open.insert(path) }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: open.contains(path) ? "chevron.down" : "chevron.right")
                                .font(.caption2).foregroundStyle(.secondary).frame(width: 10)
                            ChangedFileLabel(file: f)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .padding(.vertical, 4).padding(.horizontal, 6)
                    .accessibilityLabel("\(path), \(open.contains(path) ? "hide" : "show") its changes")
                    if open.contains(path) {
                        DiffBody(patch: f["patch"].string)
                            .clipShape(RoundedRectangle(cornerRadius: 6))
                            .padding(.bottom, 4)
                    }
                }
                .background(.background.secondary, in: RoundedRectangle(cornerRadius: 8))
            }
        }
    }
}
