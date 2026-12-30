import Charts
import SwiftUI

/// The accounts' colours on the Usage page: the app's own, in an order whose neighbours stay apart
/// for colour-blind readers too; the accounts after them share grey.
enum UsageColors {
    static let tints: [Color] = [.sbAccent, .sbYellow, .sbPurple, .sbGreen]
    static func color(_ account: String, _ order: [String]) -> Color {
        guard let i = order.firstIndex(of: account), i < tints.count else { return .gray }
        return tints[i]
    }
}

/// Usage over time as bars, one per bucket, each stacked by account. `ghost`: the total stands
/// faintly behind what a filter shows. A bar's figure stands on it where there's room; pointing at
/// a bar names what's in it.
struct UsageChart: View {
    let series: [UsageLogic.Bar]
    let peak: Double
    let ghost: Bool
    let unit: String
    let days: Int
    let metric: UsageLogic.Metric
    let color: (String) -> Color
    let name: (String) -> String
    @State private var hovered: Int? = nil

    struct Segment: Identifiable {
        var id: String { "\(bar)|\(account)" }
        var bar: Int, account: String, from: Double, to: Double
    }
    /// Each bar's accounts one on the other, the first at the bottom.
    static func segments(_ series: [UsageLogic.Bar]) -> [Segment] {
        series.enumerated().flatMap { i, b in
            var at = 0.0
            return b.parts.map { p in defer { at += p.value }; return Segment(bar: i, account: p.account, from: at, to: at + p.value) }
        }
    }
    /// The bars whose label shows: those that would touch are skipped, today's end kept when there are many.
    static func labelled(_ n: Int, slot: CGFloat) -> [Int] {
        let every = max(1, Int((46 / max(1, slot)).rounded(.up)))
        return (0..<n).filter { n > 24 ? (n - 1 - $0) % every == 0 : $0 % every == 0 }
    }

    private func figure(_ v: Double) -> String { UsageLogic.figure(v, metric) }

    var body: some View {
        GeometryReader { g in chart(slot: g.size.width / CGFloat(max(1, series.count)), width: g.size.width) }
            .frame(height: 190)
    }

    private func chart(slot: CGFloat, width: CGFloat) -> some View {
        let bar = min(56, max(2, (slot * 0.62).rounded(.down)))
        let shown = Self.labelled(series.count, slot: slot).map { String($0) }
        return Chart {
            if let h = hovered, series.indices.contains(h) {
                RectangleMark(x: .value("Time", String(h)), width: .fixed(slot)).foregroundStyle(Color.primary.opacity(0.06))
                    .accessibilityHidden(true)
            }
            if ghost {
                ForEach(Array(series.enumerated()), id: \.offset) { i, b in
                    BarMark(x: .value("Time", String(i)), yStart: .value("Everything", 0), yEnd: .value("Everything", b.all), width: .fixed(bar))
                        .foregroundStyle(Color.secondary.opacity(0.2)).cornerRadius(min(4, bar / 3))
                        .accessibilityHidden(true)
                }
            }
            ForEach(Self.segments(series)) { s in
                BarMark(x: .value("Time", String(s.bar)), yStart: .value("Used", s.from), yEnd: .value("Used", s.to), width: .fixed(bar))
                    .foregroundStyle(color(s.account)).cornerRadius(min(2, bar / 3))
                    .accessibilityLabel("\(UsageLogic.title(series[s.bar], unit: unit)), \(name(s.account))")
                    .accessibilityValue(figure(s.to - s.from))
            }
            if slot >= 52 {
                ForEach(Array(series.enumerated()).filter { $0.element.value > 0 }, id: \.offset) { i, b in
                    PointMark(x: .value("Time", String(i)), y: .value("Used", b.value)).symbolSize(0)
                        .annotation(position: .top, spacing: 2) {
                            Text(figure(b.value)).font(.caption2.weight(b.now ? .semibold : .regular)).monospacedDigit()
                                .foregroundStyle(b.now ? .primary : .secondary)
                        }
                        .accessibilityHidden(true)
                }
            }
        }
        .chartXScale(domain: series.indices.map { String($0) })
        .chartYScale(domain: 0...max(peak * 1.12, 0.000001))
        .chartXAxis {
            AxisMarks(values: series.indices.map { String($0) }) { v in
                AxisValueLabel(centered: true, collisionResolution: .disabled) {
                    if let id = v.as(String.self), shown.contains(id), let i = Int(id) {  // (the axis draws a mark for every bar, whatever it's given)
                        let b = series[i]
                        Text(UsageLogic.label(b, unit: unit, days: days)).fixedSize()
                            .font(.caption2.weight(b.now ? .semibold : .regular))
                            .foregroundStyle(b.now ? Color.primary : Color.secondary.opacity(b.future ? 0.6 : 1))
                    }
                }
            }
        }
        // (the figures on the bars say it where they fit)
        .chartYAxis {
            if slot < 52 {
                AxisMarks(position: .trailing, values: .automatic(desiredCount: 3)) { v in
                    AxisGridLine().foregroundStyle(Color.secondary.opacity(0.15))
                    AxisValueLabel { if let d = v.as(Double.self) { Text(figure(d)).font(.caption2) } }
                }
            }
        }
        .chartLegend(.hidden)
        .chartOverlay { proxy in
            GeometryReader { g in
                let frame = proxy.plotFrame.map { g[$0] } ?? .zero
                Rectangle().fill(.clear).contentShape(Rectangle())
                    .onContinuousHover { phase in
                        guard case .active(let p) = phase, frame.width > 0, !series.isEmpty, frame.minX...frame.maxX ~= p.x else { hovered = nil; return }
                        hovered = min(series.count - 1, Int((p.x - frame.minX) / frame.width * CGFloat(series.count)))
                    }
                if let h = hovered, series.indices.contains(h), !series[h].future {
                    let slot = frame.width / CGFloat(series.count), middle = frame.minX + (CGFloat(h) + 0.5) * slot
                    let right = middle < frame.midX
                    tip(series[h]).fixedSize().allowsHitTesting(false)
                        .frame(maxWidth: .infinity, alignment: right ? .leading : .trailing)
                        .padding(right ? .leading : .trailing, right ? middle + bar / 2 + 8 : max(0, g.size.width - middle + bar / 2 + 8))
                        .allowsHitTesting(false)
                }
            }
        }
    }

    /// The bar pointed at, account by account.
    private func tip(_ b: UsageLogic.Bar) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 12) { Text(UsageLogic.title(b, unit: unit)); Spacer(minLength: 0); Text(figure(b.value)) }.fontWeight(.semibold)
            ForEach(b.parts, id: \.account) { p in
                HStack(spacing: 6) {
                    Circle().fill(color(p.account)).frame(width: 8, height: 8)
                    Text(name(p.account))
                    Spacer(minLength: 12)
                    Text(figure(p.value))
                }
            }
            if ghost { Text("Everything: \(figure(b.all))").foregroundStyle(.secondary) }
        }
        .font(.caption).monospacedDigit()
        .padding(8)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.separator))
    }
}

/// A share as one bar, its accounts side by side.
struct UsageBar: View {
    let parts: [UsageLogic.Part]
    let of: Double
    var height: CGFloat = 5
    let color: (String) -> Color
    var body: some View {
        GeometryReader { g in
            HStack(spacing: 1) {
                ForEach(parts, id: \.account) { p in
                    Rectangle().fill(color(p.account)).frame(width: max(2, of > 0 ? (g.size.width - CGFloat(parts.count)) * p.value / of : 0))
                }
            }
            .clipShape(.capsule)
        }
        .frame(height: height)
        .accessibilityHidden(true)
    }
}
