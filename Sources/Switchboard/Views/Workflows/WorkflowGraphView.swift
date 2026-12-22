import SwiftUI

/// A workflow's graph: blocks at their x, y, outcome edges between them, loops back drawn under
/// the row with how often they were taken. With a run's steps each block takes its latest pass's
/// colour and opens its chat; editable, blocks drag (snapped to 10) and a click selects one.
struct WorkflowGraphView: View {
    @Environment(AppStore.self) private var store
    let graph: WFGraph
    var steps: [JSON] = []
    var loops: JSON = .null
    var editable = false
    var selected = ""
    var problemBlocks: Set<String> = []
    var onPick: (String) -> Void = { _ in }
    var onMove: (String, Double, Double) -> Void = { _, _, _ in }
    var onOpenStep: (JSON) -> Void = { _ in }

    @State private var drag: (id: String, d: CGSize)? = nil

    static let bw: CGFloat = 156
    static func bh(_ b: [String: JSON]) -> CGFloat { b["kind"]?.string == "agent" ? 78 : 46 }

    private func id(_ b: [String: JSON]) -> String { b["id"]?.string ?? "" }

    private func rect(_ b: [String: JSON]) -> CGRect {
        var x = CGFloat(b["x"]?.double ?? 0), y = CGFloat(b["y"]?.double ?? 0)
        if let d = drag, d.id == id(b) { x = max(0, x + d.d.width); y = max(0, y + d.d.height) }
        return CGRect(x: x, y: y, width: Self.bw, height: Self.bh(b))
    }

    private var extent: CGSize {
        var w: CGFloat = 0, h: CGFloat = 0
        for b in graph.blocks { let r = rect(b); w = max(w, r.maxX); h = max(h, r.maxY) }
        return CGSize(width: w + 80, height: h + 110)
    }

    var body: some View {
        let latest = WorkflowLogic.latest(steps)
        GeometryReader { geo in
            ScrollViewReader { proxy in
                ScrollView([.horizontal, .vertical]) {
                    ZStack(alignment: .topLeading) {
                        Color.clear.contentShape(Rectangle())
                            .onTapGesture { if editable { onPick("") } }
                        Canvas { ctx, _ in drawEdges(ctx, latest: latest) }
                            .allowsHitTesting(false)
                        ForEach(graph.blocks.indices, id: \.self) { i in
                            let b = graph.blocks[i]
                            let r = rect(b)
                            node(b, step: latest[id(b)])
                                .frame(width: r.width, height: r.height)
                                .offset(x: r.minX, y: r.minY)
                        }
                        // where the view opens: the graph's top left, not 0, 0
                        let x0 = graph.blocks.map { CGFloat($0["x"]?.double ?? 0) }.min() ?? 0
                        let y0 = graph.blocks.map { CGFloat($0["y"]?.double ?? 0) }.min() ?? 0
                        Color.clear.frame(width: 1, height: 1).offset(x: max(0, x0 - 24), y: max(0, y0 - 24)).id("frame")
                    }
                    .frame(width: max(geo.size.width, extent.width), height: max(geo.size.height, extent.height), alignment: .topLeading)
                }
                .onAppear { proxy.scrollTo("frame", anchor: .topLeading) }
            }
        }
    }

    // MARK: Blocks

    @ViewBuilder private func node(_ b: [String: JSON], step: JSON?) -> some View {
        let st = WorkflowLogic.state(step)
        let agent = b["kind"]?.string == "agent"
        let on = selected == id(b)
        let bad = problemBlocks.contains(id(b))
        let tint = WorkflowLogic.tint(st)
        let shape = RoundedRectangle(cornerRadius: agent ? 9 : 23)
        let iconTint: Color = !st.isEmpty ? tint : b["kind"]?.string == "gate" ? .sbGreen : b["kind"]?.string == "join" ? .sbYellow : agent ? .accentColor : .secondary
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Image(systemName: WorkflowLogic.symbol(b)).font(.system(size: 12, weight: .semibold)).foregroundStyle(iconTint)
                Text(b["title"]?.string.isEmpty == false ? b["title"]!.string : id(b)).font(.callout.weight(.semibold)).lineLimit(1)
                if st == "running" { Spacer(minLength: 0); ProgressView().controlSize(.mini) }
            }
            if agent {
                let model = b["model"]?.string ?? ""
                Text(model.isEmpty ? "no model" : store.modelLabel(model)).font(.caption).foregroundStyle(model.isEmpty ? Color.sbYellow : .secondary).lineLimit(1)
                Text(stepLine(b, step)).font(.caption).foregroundStyle(step != nil ? .primary : .tertiary).lineLimit(1)
            }
        }
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: agent ? .topLeading : .leading)
        .padding(.top, agent ? 10 : 0)
        .background(st == "running" ? Color.sbAccent.opacity(0.10) : st == "needs_you" ? Color.sbYellow.opacity(0.10) : Color(nsColor: .controlBackgroundColor), in: shape)
        .overlay(shape.strokeBorder(on ? Color.accentColor : bad ? .sbYellow : !st.isEmpty && st != "outdated" ? tint.opacity(0.7) : Color.secondary.opacity(0.3),
                                    lineWidth: on ? 2 : 1))
        .overlay(alignment: .topTrailing) {
            if let s = step, s["pass"].int > 1 {
                Text("×\(s["pass"].int)").font(.system(size: 10, weight: .bold)).foregroundStyle(.black.opacity(0.8))
                    .padding(.horizontal, 5).frame(height: 16).background(Color.sbYellow, in: Capsule()).offset(x: 7, y: -7)
            }
        }
        .opacity(st == "outdated" || st == "cancelled" ? 0.55 : 1)
        .contentShape(shape)
        .onTapGesture {
            if editable { onPick(id(b)) } else if let s = step { onOpenStep(s) }
        }
        .gesture(editable ? DragGesture(minimumDistance: 3)
            .onChanged { v in
                if drag?.id != id(b) { onPick(id(b)) }
                drag = (id(b), v.translation)
            }
            .onEnded { v in
                let x = max(0, (b["x"]?.double ?? 0) + v.translation.width), y = max(0, (b["y"]?.double ?? 0) + v.translation.height)
                drag = nil
                onMove(id(b), (x / 10).rounded() * 10, (y / 10).rounded() * 10)
            } : nil)
        .help(!editable && step?["thread_id"].string.isEmpty == false ? "Open this pass's chat" : "")
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }

    private func stepLine(_ b: [String: JSON], _ s: JSON?) -> String {
        guard let s else { return (b["outcomes"]?.array ?? []).map { $0["label"].string.isEmpty ? $0["id"].string : $0["label"].string }.joined(separator: " · ") }
        if !s["headline"].string.isEmpty { return s["headline"].string }
        switch s["status"].string {
        case "running": return "Working · pass \(s["pass"].int)"
        case "waiting": return "Waits for the writer"
        case "needs_you": return "Needs you"
        case "failed": return "Failed"
        case "cancelled": return "Cancelled"
        default: return s["outcome"].string
        }
    }

    // MARK: Edges

    private func drawEdges(_ ctx: GraphicsContext, latest: [String: JSON]) {
        for e in graph.edges {
            guard let fb = graph.block(e["from"]?.string ?? ""), let tb = graph.block(e["to"]?.string ?? "") else { continue }
            let a = rect(fb), b = rect(tb)
            let outcome = e["outcome"]?.string ?? ""
            if e["back"]?.bool == true {
                let taken = loops[e["id"]?.string ?? ""].int
                let x1 = a.midX, y1 = a.maxY, x2 = b.midX, y2 = b.maxY
                let dip = max(y1, y2) + 46
                var p = Path()
                p.move(to: CGPoint(x: x1, y: y1))
                p.addCurve(to: CGPoint(x: x2, y: y2 + 2), control1: CGPoint(x: x1, y: dip), control2: CGPoint(x: x2, y: dip))
                let color: Color = taken > 0 ? .sbYellow : .secondary.opacity(0.8)
                ctx.stroke(p, with: .color(color), style: StrokeStyle(lineWidth: 1.4, dash: [5, 4]))
                var arrow = Path()
                arrow.move(to: CGPoint(x: x2, y: y2 + 1)); arrow.addLine(to: CGPoint(x: x2 - 4, y: y2 + 8)); arrow.addLine(to: CGPoint(x: x2 + 4, y: y2 + 8)); arrow.closeSubpath()
                ctx.fill(arrow, with: .color(color))
                label(ctx, "\(outcome) · \(taken)/\(e["max"]?.int ?? 3)", at: CGPoint(x: (x1 + x2) / 2, y: dip - 8), color: taken > 0 ? .sbYellow : .secondary)
            } else {
                let x1 = a.maxX, y1 = a.midY, x2 = b.minX, y2 = b.midY
                let dx = max(24, (x2 - x1) / 2)
                let lit = !WorkflowLogic.state(latest[tb["id"]?.string ?? ""]).isEmpty && WorkflowLogic.state(latest[fb["id"]?.string ?? ""]) == "done"
                let color: Color = lit ? .sbGreen.opacity(0.8) : .secondary.opacity(0.45)
                var p = Path()
                p.move(to: CGPoint(x: x1, y: y1))
                p.addCurve(to: CGPoint(x: x2 - 3, y: y2), control1: CGPoint(x: x1 + dx, y: y1), control2: CGPoint(x: x2 - dx, y: y2))
                ctx.stroke(p, with: .color(color), lineWidth: 1.4)
                var arrow = Path()
                arrow.move(to: CGPoint(x: x2, y: y2)); arrow.addLine(to: CGPoint(x: x2 - 7, y: y2 - 4)); arrow.addLine(to: CGPoint(x: x2 - 7, y: y2 + 4)); arrow.closeSubpath()
                ctx.fill(arrow, with: .color(color))
                if WFGraph.outcomes(fb).count > 1 {
                    label(ctx, outcome, at: CGPoint(x: (x1 + x2) / 2, y: (y1 + y2) / 2), color: .secondary)
                }
            }
        }
    }

    private func label(_ ctx: GraphicsContext, _ s: String, at p: CGPoint, color: Color) {
        let t = ctx.resolve(Text(s).font(.system(size: 11)).foregroundStyle(color))
        let size = t.measure(in: CGSize(width: 400, height: 40))
        let bg = CGRect(x: p.x - size.width / 2 - 4, y: p.y - size.height / 2 - 1, width: size.width + 8, height: size.height + 2)
        ctx.fill(Path(roundedRect: bg, cornerRadius: 3), with: .color(Color(nsColor: .textBackgroundColor)))
        ctx.draw(t, at: p)
    }
}
