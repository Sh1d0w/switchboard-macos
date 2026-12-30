import AppKit
import SwiftUI

/// Selectable rich text whose links go through `AppStore.openLink`.
///
/// SwiftUI's selectable `Text` hands link clicks straight to the system (NSWorkspace), skipping
/// the `openURL` environment and with it the link rules (client contract: artifact:, thread:,
/// http(s)/mailto only, no userinfo) and the colour swatches' copy. Text that has links is drawn
/// by this view instead; text without links stays a plain `Text`.
struct LinkText: NSViewRepresentable {
    let text: AttributedString
    var size: CGFloat = NSFont.systemFontSize
    var weight: NSFont.Weight = .regular
    var secondary = false
    /// Whose text it is ("": the open project's): an artifact opens among that project's.
    var project = ""

    static func hasLinks(_ a: AttributedString) -> Bool { a.runs.contains { $0.link != nil } }

    func makeNSView(context: Context) -> SwatchTextView {
        let v = SwatchTextView(frame: .zero)
        v.isEditable = false
        v.isSelectable = true
        v.drawsBackground = false
        v.textContainerInset = .zero
        v.textContainer?.lineFragmentPadding = 0
        v.textContainer?.widthTracksTextView = false
        v.isVerticallyResizable = false
        v.isHorizontallyResizable = false
        v.linkTextAttributes = [.cursor: NSCursor.pointingHand]
        v.delegate = context.coordinator
        v.setAccessibilityRole(.staticText)
        return v
    }

    func updateNSView(_ v: SwatchTextView, context: Context) {
        context.coordinator.project = project
        let s = Self.convert(text, size: size, weight: weight, secondary: secondary)
        if v.textStorage?.isEqual(to: s) != true { v.textStorage?.setAttributedString(s) }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView v: SwatchTextView, context: Context) -> CGSize? {
        guard let lm = v.layoutManager, let tc = v.textContainer else { return nil }
        let width = proposal.width.map { $0.isFinite ? $0 : 100_000 } ?? 100_000
        tc.containerSize = CGSize(width: width, height: .greatestFiniteMagnitude)
        lm.ensureLayout(for: tc)
        let used = lm.usedRect(for: tc)
        return CGSize(width: min(width, ceil(used.width)), height: ceil(used.height))
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var project = ""
        func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
            let url = (link as? URL) ?? (link as? String).flatMap(URL.init(string:))
            if let url {
                MainActor.assumeIsolated {
                    if url.scheme?.lowercased() == "artifact" { AppStore.shared.selectProjectBehind(project) }
                    AppStore.shared.openLink(url)
                }
            }
            return true  // handled: never the system's default
        }
    }

    /// SwiftUI attributes (presentation intents, SwiftUI colours) as AppKit ones.
    static func convert(_ a: AttributedString, size: CGFloat, weight: NSFont.Weight, secondary: Bool) -> NSAttributedString {
        let out = NSMutableAttributedString()
        let fm = NSFontManager.shared
        for run in a.runs {
            let s = String(a[run.range].characters)
            let intent = run.inlinePresentationIntent ?? []
            var font: NSFont = intent.contains(.code)
                ? .monospacedSystemFont(ofSize: size * 0.92, weight: weight)
                : .systemFont(ofSize: size, weight: intent.contains(.stronglyEmphasized) ? .semibold : weight)
            if intent.contains(.emphasized) { font = fm.convert(font, toHaveTrait: .italicFontMask) }
            var attrs: [NSAttributedString.Key: Any] = [
                .font: font,
                .foregroundColor: run.foregroundColor.map { NSColor($0) } ?? (secondary ? NSColor.secondaryLabelColor : NSColor.labelColor),
            ]
            if let bg = run.backgroundColor { attrs[.backgroundColor] = NSColor(bg) }
            if run.strikethroughStyle != nil { attrs[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
            if let l = run.link { attrs[.link] = l }
            out.append(NSAttributedString(string: s, attributes: attrs))
        }
        return out
    }
}

/// Copies text as written: without the colour swatches' placeholders (contract: "Hex colours").
final class SwatchTextView: NSTextView {
    static let placeholder = "\u{2060}\u{00A0}■"

    override func copy(_ sender: Any?) {
        let ranges = selectedRanges.map(\.rangeValue).filter { $0.length > 0 }
        guard !ranges.isEmpty, let str = textStorage?.string as NSString? else { return super.copy(sender) }
        var s = ranges.map { str.substring(with: $0) }.joined(separator: "\n")
        s = s.replacingOccurrences(of: Self.placeholder, with: "")
        // a selection that ends inside a placeholder ends at the colour
        for tail in ["\u{2060}\u{00A0}", "\u{2060}"] where s.hasSuffix(tail) { s.removeLast(tail.count) }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(s, forType: .string)
    }

    override var acceptsFirstResponder: Bool { true }
}
