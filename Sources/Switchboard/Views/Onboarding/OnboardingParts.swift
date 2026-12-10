import SwiftUI

// Small pieces the project editor and Automations share (prefixed: one module, five authors).

/// Lays its children out in rows, wrapping at the width offered.
struct OnbFlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, row: CGFloat = 0, widest: CGFloat = 0
        for s in subviews {
            let z = s.sizeThatFits(.unspecified)
            if x > 0 && x + z.width > width { y += row + spacing; x = 0; row = 0 }
            x += z.width + spacing
            row = max(row, z.height)
            widest = max(widest, x - spacing)
        }
        return CGSize(width: proposal.width ?? widest, height: y + row)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, row: CGFloat = 0
        for s in subviews {
            let z = s.sizeThatFits(.unspecified)
            if x > bounds.minX && x + z.width > bounds.maxX { y += row + spacing; x = bounds.minX; row = 0 }
            s.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(z))
            x += z.width + spacing
            row = max(row, z.height)
        }
    }
}

/// A small capsule label.
struct OnbChip: View {
    let text: String
    var symbol: String? = nil
    var tint: Color = .secondary
    var filled = false

    var body: some View {
        HStack(spacing: 3) {
            if let symbol { Image(systemName: symbol).imageScale(.small) }
            Text(text).lineLimit(1)
        }
        .font(.caption.weight(.medium))
        .padding(.horizontal, 7).padding(.vertical, 2)
        .foregroundStyle(filled ? AnyShapeStyle(.white) : AnyShapeStyle(tint))
        .background(filled ? AnyShapeStyle(tint) : AnyShapeStyle(tint.opacity(0.14)), in: Capsule())
    }
}

/// One of a few choices, as a card: an icon, a name and what it means; the picked one is lit.
struct OnbChoiceCard: View {
    let symbol: String
    let title: String
    let text: String
    let on: Bool
    var tint: Color = .accentColor
    let pick: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: pick) {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Image(systemName: symbol)
                        .font(.title3)
                        .foregroundStyle(on ? tint : .secondary)
                        .frame(width: 30, height: 30)
                        .background((on ? tint : Color.secondary).opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
                    Spacer()
                    Image(systemName: on ? "largecircle.fill.circle" : "circle")
                        .foregroundStyle(on ? tint : .secondary)
                }
                Text(title).font(.headline)
                Text(text).font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .padding(12)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(on ? AnyShapeStyle(tint.opacity(0.09)) : AnyShapeStyle(.background.secondary), in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(on ? tint.opacity(0.6) : Color.secondary.opacity(hover ? 0.35 : 0.15)))
            .contentShape(RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .accessibilityAddTraits(on ? .isSelected : [])
        .animation(.easeOut(duration: 0.15), value: on)
    }
}

/// A destructive button that arms on the first click ("Delete?" in red) and acts on a second
/// within `window` seconds; a second click within 0.5 s (a double click) is ignored.
struct OnbConfirmButton: View {
    let title: String
    let armedTitle: String
    var symbol = "trash"
    var window: Double = 3
    let action: () -> Void
    @State private var armedAt: Date? = nil

    var body: some View {
        Button(role: .destructive) {
            tapped()
        } label: {
            Label(armedAt == nil ? title : armedTitle, systemImage: symbol)
        }
        .tint(armedAt == nil ? nil : .red)
        .buttonStyle(.bordered)
        .foregroundStyle(armedAt == nil ? AnyShapeStyle(.primary) : AnyShapeStyle(.red))
        .animation(.easeOut(duration: 0.15), value: armedAt)
    }

    private func tapped() {
        if let at = armedAt {
            let dt = Date().timeIntervalSince(at)
            if dt < 0.5 { return }
            armedAt = nil
            if dt <= window { action() }
            return
        }
        let at = Date()
        armedAt = at
        Task {
            try? await Task.sleep(for: .seconds(window))
            if armedAt == at { armedAt = nil }
        }
    }
}

/// A monospaced multi-line editor with a placeholder.
struct OnbCodeEditor: View {
    @Binding var text: String
    var placeholder = ""
    var minHeight: CGFloat = 100

    var body: some View {
        TextEditor(text: $text)
            .font(.system(.body, design: .monospaced))
            .scrollContentBackground(.hidden)
            .padding(6)
            .frame(minHeight: minHeight)
            .background(.background, in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.quaternary))
            .overlay(alignment: .topLeading) {
                if text.isEmpty {
                    Text(placeholder)
                        .font(.system(.body, design: .monospaced))
                        .foregroundStyle(.tertiary)
                        .padding(.horizontal, 11).padding(.vertical, 6)
                        .allowsHitTesting(false)
                }
            }
    }
}

/// Which automation Automations opens on (set by the project editor's "Open in Automations").
@MainActor @Observable
final class OnbAutomationsFocus {
    static let shared = OnbAutomationsFocus()
    var selectID: String? = nil
    var projectFilter: String? = nil
}
