import AppKit
import SwiftUI

/// The `@color` picker (client contract §4, "Hex colours"): a colour well, the hex, a preview and
/// the colours picked lately. Insert replaces the `@color…` typed with the colour.
struct ColorPickerPopover: View {
    let onInsert: (String) -> Void
    let onCancel: () -> Void
    @State private var hex = Prefs.recentColors.first ?? "#3b82f6"
    @State private var color: Color = Swatches.color(Prefs.recentColors.first ?? "#3b82f6") ?? .blue
    @State private var recent = Prefs.recentColors
    @FocusState private var hexFocused: Bool

    private var parsed: String { HexColors.parse(hex) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                RoundedRectangle(cornerRadius: 8)
                    .fill(Swatches.color(parsed) ?? .clear)
                    .background(Checkerboard().clipShape(RoundedRectangle(cornerRadius: 8)))
                    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.primary.opacity(0.4), lineWidth: 0.5))
                    .frame(width: 44, height: 44)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 6) {
                    TextField("Hex", text: $hex)
                        .textFieldStyle(.roundedBorder)
                        .font(.body.monospaced())
                        .frame(width: 130)
                        .focused($hexFocused)
                        .onSubmit(insert)
                        .onChange(of: hex) { _, v in
                            if let c = Swatches.color(HexColors.parse(v)) { color = c }
                        }
                        .accessibilityLabel("Hex colour")
                    Text(parsed.isEmpty ? "Not a colour" : HexColors.css(parsed))
                        .font(.caption).foregroundStyle(parsed.isEmpty ? .red : .secondary)
                }
                ColorPicker("Pick", selection: Binding(get: { color }, set: { c in
                    color = c
                    if let h = Self.hex(of: c) { hex = h }
                }), supportsOpacity: true)
                .labelsHidden()
                .help("Open the colour panel")
            }
            if !recent.isEmpty {
                Text("Recent").font(.caption).foregroundStyle(.secondary)
                HStack(spacing: 6) {
                    ForEach(recent, id: \.self) { r in
                        Button { hex = r } label: {
                            RoundedRectangle(cornerRadius: 5).fill(Swatches.color(r) ?? .clear)
                                .background(Checkerboard().clipShape(RoundedRectangle(cornerRadius: 5)))
                                .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(.primary.opacity(0.4), lineWidth: 0.5))
                                .frame(width: 22, height: 22)
                        }
                        .buttonStyle(.plain)
                        .help(r)
                        .accessibilityLabel(r)
                    }
                }
            }
            HStack {
                Spacer()
                Button("Cancel", action: onCancel).keyboardShortcut(.cancelAction)
                Button("Insert", action: insert).keyboardShortcut(.defaultAction).disabled(parsed.isEmpty)
            }
        }
        .padding(14)
        .frame(width: 300)
        .onAppear { hexFocused = true }
    }

    private func insert() {
        guard !parsed.isEmpty else { return }
        Prefs.recentColors = HexColors.remembered(Prefs.recentColors, parsed)
        onInsert(parsed)
    }

    /// `#rrggbb`, or `#rrggbbaa` when it isn't opaque.
    static func hex(of c: Color) -> String? {
        guard let n = NSColor(c).usingColorSpace(.sRGB) else { return nil }
        func b(_ v: CGFloat) -> Int { Int((min(1, max(0, v)) * 255).rounded()) }
        var s = String(format: "#%02x%02x%02x", b(n.redComponent), b(n.greenComponent), b(n.blueComponent))
        if b(n.alphaComponent) < 255 { s += String(format: "%02x", b(n.alphaComponent)) }
        return s
    }
}

/// The checkerboard under a see-through colour.
struct Checkerboard: View {
    var body: some View {
        Canvas { ctx, size in
            let n = 6.0
            for y in stride(from: 0.0, to: size.height, by: n) {
                for x in stride(from: 0.0, to: size.width, by: n) where (Int(x / n) + Int(y / n)) % 2 == 0 {
                    ctx.fill(Path(CGRect(x: x, y: y, width: n, height: n)), with: .color(.gray.opacity(0.35)))
                }
            }
        }
    }
}
