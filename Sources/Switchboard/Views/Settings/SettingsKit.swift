import AppKit
import SwiftUI

// Small pieces the settings panes share.

enum Fmt {
    static func bytes(_ n: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: n, countStyle: .file)
    }
    /// Tokens as the desktop shows them: 950, 12k, 1.2M, 1.25B.
    static func tokens(_ n: Int64) -> String {
        if n >= 999_500_000 { return String(format: "%.2fB", Double(n) / 1e9) }
        if n >= 999_500 { return String(format: "%.1fM", Double(n) / 1e6) }
        if n >= 1000 { return "\(Int((Double(n) / 1e3).rounded()))k" }
        return "\(n)"
    }
    static func money(_ v: Double) -> String {
        if v > 0 && v < 0.01 { return "<$0.01" }
        return String(format: "$%.2f", v)
    }
    /// "just now", "5 minutes ago", "3 hours ago", "2 days ago" from unix ms.
    static func ago(_ ms: Int64, now: Date = Date()) -> String {
        let m = Int((now.timeIntervalSince1970 * 1000 - Double(ms)) / 60000)
        let h = m / 60, d = h / 24
        if m < 1 { return "just now" }
        if m == 1 { return "a minute ago" }
        if m < 60 { return "\(m) minutes ago" }
        if h == 1 { return "an hour ago" }
        if m < 48 * 60 { return "\(h) hours ago" }
        return "\(d) days ago"
    }
    static func when(_ ms: Int64) -> String {
        Date(timeIntervalSince1970: Double(ms) / 1000).formatted(date: .abbreviated, time: .shortened)
    }
    /// Names: trimmed, inner whitespace collapsed.
    static func cleanName(_ s: String) -> String {
        s.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }
    /// Why a name can't be used ("" when it can): required, ≤ 60 characters, unique (any case).
    static func nameProblem(_ name: String, taken: [String], what: String) -> String {
        let n = cleanName(name)
        if n.isEmpty { return "Give it a name, like “Work” or “Personal”." }
        if n.count > 60 { return "Keep it to 60 characters." }
        if taken.contains(where: { cleanName($0).lowercased() == n.lowercased() }) { return "Another \(what) is already called that." }
        return ""
    }
    /// A price or number typed with a comma or a point.
    static func number(_ s: String) -> Double { numberOrNil(s) ?? 0 }
    /// A typed number ("1,5" too); nil when it isn't one.
    static func numberOrNil(_ s: String) -> Double? {
        guard let d = Double(s.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")), d.isFinite else { return nil }
        return d
    }
    /// What's wrong with a typed price: nil when it's empty (free) or a number of 0 or more.
    static func priceProblem(_ s: String) -> String? {
        if s.trimmingCharacters(in: .whitespaces).isEmpty { return nil }
        guard let d = numberOrNil(s) else { return "Type a number, like 0.40, or leave it empty." }
        return d < 0 ? "A price can't be below 0." : nil
    }
}

/// An error line under a form, dismissable.
struct ErrorLine: View {
    @Binding var text: String
    var body: some View {
        if !text.isEmpty {
            HStack(alignment: .firstTextBaseline) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.sbRed)
                Text(text).foregroundStyle(.sbRed).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                Button { text = "" } label: { Image(systemName: "xmark") }
                    .buttonStyle(.borderless).accessibilityLabel("Dismiss").help("Dismiss")
            }
            .font(.callout)
        }
    }
}

/// A destructive button that arms on the first click ("Delete?" in red) and acts on a second
/// within 3 s; a second click within 500 ms of the first is ignored.
struct ArmedButton: View {
    let title: String
    var armed: String = ""
    var systemImage: String? = nil
    let action: () -> Void
    @State private var armedAt: Date? = nil

    var body: some View {
        Button(role: .destructive) {
            let now = Date()
            if let a = armedAt {
                if now.timeIntervalSince(a) < 0.5 { return }
                armedAt = nil
                action()
            } else {
                armedAt = now
                Task { try? await Task.sleep(for: .seconds(3)); if armedAt == now { armedAt = nil } }
            }
        } label: {
            if armedAt != nil {
                Text(armed.isEmpty ? "\(title)?" : armed).foregroundStyle(.sbRed)
            } else if let systemImage {
                Label(title, systemImage: systemImage)
            } else {
                Text(title)
            }
        }
    }
}

/// A row with a value and a copy button.
struct CopyRow: View {
    let label: String
    let value: String
    var mono = true
    @State private var copied = false
    var body: some View {
        LabeledContent(label) {
            HStack {
                Text(value).font(mono ? .body.monospaced() : .body).textSelection(.enabled).lineLimit(3)
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(value, forType: .string)
                    copied = true
                    Task { try? await Task.sleep(for: .seconds(1.5)); copied = false }
                } label: { Image(systemName: copied ? "checkmark" : "doc.on.doc") }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Copy \(label)").help("Copy")
            }
        }
    }
}

/// A small coloured capsule.
struct Tag: View {
    let text: String
    var color: Color = .secondary
    var symbol: String? = nil
    var body: some View {
        HStack(spacing: 2) {
            if let symbol { Image(systemName: symbol) }
            Text(text)
        }
        .font(.caption2).padding(.horizontal, 6).padding(.vertical, 1)
        .background(color.opacity(0.15), in: .capsule)
        .foregroundStyle(color == .secondary ? Color.secondary : color)
    }
}

/// A pane's header text: the section blurb.
struct PaneBlurb: View {
    let text: String
    var body: some View {
        Text(text).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}

extension AppStore {
    /// Opens an external https link in the browser (never anything else).
    func openExternal(_ s: String) {
        guard let u = URL(string: s), u.scheme == "https" || u.scheme == "http" else { return }
        NSWorkspace.shared.open(u)
    }
}
