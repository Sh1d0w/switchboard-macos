import SwiftUI

// The app's shared look: tinted icon tiles (as in System Settings), one card surface with
// depth, status capsules, and a soft accent backdrop for the big screens. Decoration lives in
// backgrounds and overlays and is hidden from accessibility, so layout and the AX tree are
// what the content alone makes them.

/// A white symbol on a rounded square of colour, like System Settings' sidebar icons.
struct IconTile: View {
    let symbol: String
    let color: Color
    var size: CGFloat = 22

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.52, weight: .semibold))
            .foregroundStyle(.white)
            .symbolRenderingMode(.hierarchical)
            .frame(width: size, height: size)
            .background(color.gradient, in: RoundedRectangle(cornerRadius: size * 0.27, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: size * 0.27, style: .continuous).strokeBorder(.white.opacity(0.18), lineWidth: 0.5))
            .shadow(color: color.opacity(0.28), radius: 1.5, y: 0.5)
            .accessibilityHidden(true)
    }
}

/// A symbol on a soft circle of its colour: lighter than a tile, for rows and empty states.
struct SoftIcon: View {
    let symbol: String
    let color: Color
    var size: CGFloat = 28

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.46, weight: .semibold))
            .foregroundStyle(color)
            .frame(width: size, height: size)
            .background(color.opacity(0.14), in: Circle())
            .accessibilityHidden(true)
    }
}

/// A small coloured capsule: a state ("Needs you", "Done") or a tag.
struct StatusCapsule: View {
    let text: String
    let color: Color
    var symbol: String? = nil
    var filled = false

    var body: some View {
        HStack(spacing: 3) {
            if let symbol { Image(systemName: symbol).imageScale(.small) }
            Text(text)
        }
        .font(.caption2.weight(.semibold))
        .foregroundStyle(filled ? .white : color)
        .padding(.horizontal, 6).padding(.vertical, 2)
        .background(filled ? AnyShapeStyle(color.gradient) : AnyShapeStyle(color.opacity(0.14)), in: .capsule)
    }
}

/// A big screen's empty state: a glowing tile, a title and a line.
struct EmptyHero: View {
    let symbol: String
    let color: Color
    let title: String
    var message: String = ""

    var body: some View {
        VStack(spacing: 10) {
            IconTile(symbol: symbol, color: color, size: 44)
                .background(Circle().fill(color.opacity(0.22)).blur(radius: 18).frame(width: 90, height: 90))
            Text(title).font(.headline)
            if !message.isEmpty {
                Text(message).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding()
    }
}

extension View {
    /// The card surface: the content colour, a hairline and a soft shadow, optionally tinted.
    func cardSurface(radius: CGFloat = 14, tint: Color? = nil, stroke: Color? = nil) -> some View {
        modifier(CardSurface(radius: radius, tint: tint, stroke: stroke))
    }

    /// A soft wash of colour from the top, behind a big screen.
    func accentBackdrop(_ color: Color = .accentColor, height: CGFloat = 320) -> some View {
        background(alignment: .top) {
            ZStack(alignment: .topLeading) {
                LinearGradient(colors: [color.opacity(0.10), color.opacity(0.03), .clear], startPoint: .top, endPoint: .bottom)
                RadialGradient(colors: [Color.purple.opacity(0.08), .clear], center: .topTrailing, startRadius: 0, endRadius: 420)
            }
            .frame(height: height)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}

private struct CardSurface: ViewModifier {
    let radius: CGFloat
    let tint: Color?
    let stroke: Color?
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        content
            .background {
                ZStack {
                    shape.fill(scheme == .dark ? AnyShapeStyle(Color.white.opacity(0.05)) : AnyShapeStyle(.background))
                    if let tint { shape.fill(tint.opacity(scheme == .dark ? 0.12 : 0.07)) }
                }
                .shadow(color: .black.opacity(scheme == .dark ? 0 : 0.05), radius: 8, y: 2)
                .accessibilityHidden(true)
            }
            .overlay(shape.strokeBorder(stroke ?? Color.primary.opacity(scheme == .dark ? 0.10 : 0.08), lineWidth: stroke == nil ? 0.5 : 1))
    }
}

/// Stable colours: the same name always gets the same hue.
enum Palette {
    static func hue(_ s: String) -> Double {
        var h: UInt32 = 2166136261
        for b in s.utf8 { h = (h ^ UInt32(b)) &* 16777619 }
        return Double(h % 360) / 360
    }

    static func color(for name: String) -> Color { Color(hue: hue(name), saturation: 0.58, brightness: 0.80) }

    /// An agent's role keeps one colour everywhere it shows.
    static func role(_ role: String) -> Color {
        switch role.lowercased() {
        case "frontend", "ui", "design": return .pink
        case "backend", "api", "server": return .indigo
        case "tests", "qa", "testing": return .green
        case "ios", "android", "mobile": return .orange
        case "infra", "devops", "ops": return .teal
        case "docs", "writer": return .brown
        case "": return .secondary
        default: return color(for: role)
        }
    }
}
