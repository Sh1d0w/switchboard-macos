import AVFoundation
import AppKit
import SwiftUI

/// The video itself, drawn by an AVPlayerLayer (never the server's URL: the review copy plays through
/// the app, BlobPlayer), with the marks over it. Marks are fractions of the picture, not of the view: the picture
/// is fitted inside, with bars around it.
struct VideoStage: View {
    @Bindable var model: VideoViewerModel

    var body: some View {
        GeometryReader { geo in
            let rect = Self.fit(CGSize(width: max(1, model.manifest.width), height: max(1, model.manifest.height)), in: geo.size)
            ZStack(alignment: .topLeading) {
                Color.black
                PlayerLayerView(blob: model.blob)
                    .allowsHitTesting(false)  // (clicks go to the marks layer and the tap over it)
                if !model.blob.framed {
                    // the poster until the preview's first frame shows
                    PosterImage(sha: model.manifest.poster.sha, failed: .constant(false))  // (strict: a damaged one stays black)
                        .frame(width: rect.width, height: rect.height).clipped()
                        .offset(x: rect.minX, y: rect.minY)
                }
                marks(rect)
                // clicks and drags on the video, taken in AppKit: the first click counts even when the
                // window isn't active (SwiftUI's gestures pass it by), and a drag tracks outside the view
                StageInput(crosshair: model.tool != .none) { from, to, ended in
                    if model.tool == .none {
                        if ended && hypot(to.x - from.x, to.y - from.y) < 6 { model.togglePlay() }
                    } else {
                        model.pause()
                        place(from: from, to: to, in: rect)
                    }
                }
                loadingOverlay
            }
            .clipped()
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("The video, \(VideoReview.clock(model.time)) of \(VideoReview.clock(model.duration))")
    }

    /// A click with Point (or with Area, no drag) places a point; a drag with Area a rectangle.
    private func place(from a: CGPoint, to b: CGPoint, in r: CGRect) {
        func fx(_ x: CGFloat) -> Double { Double(min(max((x - r.minX) / r.width, 0), 1)) }
        func fy(_ y: CGFloat) -> Double { Double(min(max((y - r.minY) / r.height, 0), 1)) }
        let dragged = hypot(b.x - a.x, b.y - a.y) > 6
        if model.tool == .area && dragged {
            let x0 = min(fx(a.x), fx(b.x)), y0 = min(fy(a.y), fy(b.y))
            model.area = [x0, y0, abs(fx(b.x) - fx(a.x)), abs(fy(b.y) - fy(a.y))]
            model.point = nil
        } else {
            model.point = [fx(b.x), fy(b.y)]
            model.area = nil
        }
    }

    @ViewBuilder private func marks(_ r: CGRect) -> some View {
        let shown = shownMark
        if let p = shown.point {
            Circle().strokeBorder(Color.sbYellow, lineWidth: 3)
                .background(Circle().fill(Color.sbYellow.opacity(0.25)))
                .frame(width: 26, height: 26)
                .position(x: r.minX + CGFloat(p[0]) * r.width, y: r.minY + CGFloat(p[1]) * r.height)
                .allowsHitTesting(false)
        }
        if let a = shown.area {
            Rectangle().strokeBorder(Color.sbYellow, lineWidth: 3)
                .background(Rectangle().fill(Color.sbYellow.opacity(0.12)))
                .frame(width: max(2, CGFloat(a[2]) * r.width), height: max(2, CGFloat(a[3]) * r.height))
                .position(x: r.minX + CGFloat(a[0] + a[2] / 2) * r.width, y: r.minY + CGFloat(a[1] + a[3] / 2) * r.height)
                .allowsHitTesting(false)
        }
    }

    /// The mark being placed, else the selected note's while the playhead is at its moment.
    private var shownMark: (point: [Double]?, area: [Double]?) {
        if model.hasMark { return (model.point, model.area) }
        if let id = model.selected, let n = model.drafts.first(where: { $0.id == id }), abs(n.at - model.time) < 0.6 {
            return (n.point, n.area)
        }
        return (nil, nil)
    }

    @ViewBuilder private var loadingOverlay: some View {
        switch model.load {
        case .loading(let done, let total):
            VideoProgress(received: done, total: total, text: model.loadLine)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .ready where model.blob.waiting:
            VideoProgress(received: model.blob.received, total: model.blob.total)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .allowsHitTesting(false)  // (a click still pauses)
        case .failed(let why):
            VStack(spacing: 10) {
                Text("Couldn't load the preview").font(.headline).foregroundStyle(.white)
                Text(why).font(.callout).foregroundStyle(.white.opacity(0.75)).multilineTextAlignment(.center)
                HStack {
                    Button("Try Again") { model.tryAgain() }
                    if let f = model.manifest.file {
                        Button("Download the file instead") { model.save(sha: f.sha, name: f.name, size: f.size) }
                    }
                }
            }
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(.black.opacity(0.7))
        default:
            EmptyView()
        }
    }

    static func fit(_ size: CGSize, in box: CGSize) -> CGRect {
        let s = min(box.width / size.width, box.height / size.height)
        let w = size.width * s, h = size.height * s
        return CGRect(x: (box.width - w) / 2, y: (box.height - h) / 2, width: w, height: h)
    }
}

/// A transparent view over the video that takes the mouse: `onDrag(from, to, ended)` in its own
/// points from its top-left, on the press, every move and the release.
struct StageInput: NSViewRepresentable {
    var crosshair: Bool
    var onDrag: (CGPoint, CGPoint, Bool) -> Void

    func makeNSView(context: Context) -> InputView { InputView() }
    func updateNSView(_ v: InputView, context: Context) {
        v.onDrag = onDrag
        if v.crosshair != crosshair { v.crosshair = crosshair; v.window?.invalidateCursorRects(for: v) }
    }

    final class InputView: NSView {
        var onDrag: (CGPoint, CGPoint, Bool) -> Void = { _, _, _ in }
        var crosshair = false
        private var from: CGPoint?
        override var isFlipped: Bool { true }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func resetCursorRects() { if crosshair { addCursorRect(bounds, cursor: .crosshair) } }
        private func at(_ e: NSEvent) -> CGPoint { convert(e.locationInWindow, from: nil) }
        override func mouseDown(with e: NSEvent) {
            let p = at(e); from = p
            onDrag(p, p, false)
        }
        override func mouseDragged(with e: NSEvent) { if let f = from { onDrag(f, at(e), false) } }
        override func mouseUp(with e: NSEvent) {
            if let f = from { onDrag(f, at(e), true) }
            from = nil
        }
    }
}

/// An AVPlayerLayer in a view; it tells the player when a frame shows.
struct PlayerLayerView: NSViewRepresentable {
    let blob: BlobPlayer
    func makeNSView(context: Context) -> LayerHost { LayerHost() }
    func updateNSView(_ v: LayerHost, context: Context) {
        guard v.playerLayer.player !== blob.player else { return }
        v.playerLayer.player = blob.player
        v.shows = blob.watchFrames(v.playerLayer, \.isReadyForDisplay)
    }

    final class LayerHost: NSView {
        let playerLayer = AVPlayerLayer()
        var shows: NSKeyValueObservation?
        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            playerLayer.videoGravity = .resizeAspect
            playerLayer.backgroundColor = .black
            layer?.addSublayer(playerLayer)
        }
        required init?(coder: NSCoder) { fatalError() }
        override func layout() {
            super.layout()
            CATransaction.begin(); CATransaction.setDisableActions(true)
            playerLayer.frame = bounds
            CATransaction.commit()
        }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }  // (clicks go to the SwiftUI layer over it)
    }
}

/// Play, frame steps, the time, the scrubber with the notes as dots, speed, volume.
struct VideoTransport: View {
    @Bindable var model: VideoViewerModel

    var body: some View {
        VStack(spacing: 6) {
            VideoScrubber(model: model)
            HStack(spacing: 12) {
                Button { model.step(-1) } label: { Image(systemName: "backward.frame.fill") }
                    .help("One frame back (,)").accessibilityLabel("One frame back")
                Button { model.togglePlay() } label: { Image(systemName: model.playing ? "pause.fill" : "play.fill").frame(width: 18) }
                    .help(model.playing ? "Pause (Space)" : "Play (Space)").accessibilityLabel(model.playing ? "Pause" : "Play")
                Button { model.step(1) } label: { Image(systemName: "forward.frame.fill") }
                    .help("One frame forward (.)").accessibilityLabel("One frame forward")
                Text("\(VideoReview.clock(model.time)) / \(VideoReview.clock(model.duration))")
                    .font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                Text("frame \(model.frame)").font(.caption.monospacedDigit()).foregroundStyle(.tertiary)
                Spacer()
                Menu {
                    ForEach(VideoViewerModel.rates, id: \.self) { r in
                        Button { model.setRate(r) } label: {
                            if r == model.rate { Label(Self.rateText(r), systemImage: "checkmark") } else { Text(Self.rateText(r)) }
                        }
                    }
                } label: { Text(Self.rateText(model.rate)).monospacedDigit() }
                    .menuStyle(.borderlessButton).fixedSize()
                    .help("Speed (J slower, L faster)")
                Button { model.muted.toggle() } label: {
                    Image(systemName: model.muted || model.volume == 0 ? "speaker.slash.fill" : "speaker.wave.2.fill").frame(width: 20)
                }
                .help(model.muted ? "Sound on (M)" : "Mute (M)").accessibilityLabel(model.muted ? "Sound on" : "Mute")
                Slider(value: $model.volume, in: 0...1).frame(width: 80).controlSize(.small)
                    .accessibilityLabel("Volume")
            }
            .buttonStyle(.borderless)
        }
    }

    static func rateText(_ r: Float) -> String {
        r == r.rounded() ? "\(Int(r))×" : "\(String(format: "%g", r))×"
    }
}

/// The timeline: the playhead, the notes as dots, chapters as ticks, the range.
struct VideoScrubber: View {
    @Bindable var model: VideoViewerModel
    @State private var dragging = false

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let x = { (t: Double) -> CGFloat in model.duration > 0 ? CGFloat(t / model.duration) * w : 0 }
            ZStack(alignment: .leading) {
                Capsule().fill(.quaternary).frame(height: 6)
                // what is downloaded, lighter (once all of it is, the plain bar)
                if model.blob.downloaded != [0...1] {
                    ForEach(model.blob.downloaded, id: \.lowerBound) { r in
                        Capsule().fill(.quaternary).frame(width: CGFloat(r.upperBound - r.lowerBound) * w, height: 6)
                            .offset(x: CGFloat(r.lowerBound) * w)
                    }
                }
                Capsule().fill(Color.sbAccent).frame(width: max(0, x(model.time)), height: 6)
                if let a = model.rangeIn {
                    let b = model.rangeOut ?? model.time
                    Rectangle().fill(Color.sbYellow.opacity(0.45))
                        .frame(width: max(2, abs(x(b) - x(a))), height: 10)
                        .offset(x: min(x(a), x(b)))
                }
                ForEach(model.manifest.chapters, id: \.t) { c in
                    Rectangle().fill(.secondary).frame(width: 1, height: 12).offset(x: x(c.t)).help(c.title)
                }
                ForEach(model.drafts) { n in
                    Circle().fill(n.id == model.selected ? Color.sbYellow : Color.sbOrange)
                        .frame(width: 9, height: 9)
                        .offset(x: x(n.at) - 4.5)
                        .help(VideoReview.clock(n.at) + " · " + n.text)
                }
                Circle().fill(.white).shadow(radius: 1).frame(width: 14, height: 14).offset(x: x(model.time) - 7)
                    .allowsHitTesting(false)
                // the mouse, in AppKit (the first click counts in a window that isn't active): a click on
                // a note's dot goes to the note, anything else moves the playhead, a drag scrubs
                StageInput(crosshair: false) { from, to, ended in
                    if !dragging { dragging = true; model.pause() }
                    let clicked = hypot(to.x - from.x, to.y - from.y) < 4
                    if clicked, let n = model.drafts.first(where: { abs(x($0.at) - to.x) <= 6 }) {
                        if ended { model.goTo(n) }
                    } else {
                        model.seek(Double(min(max(to.x / max(w, 1), 0), 1)) * model.duration)
                    }
                    if ended { dragging = false }
                }
            }
            .frame(height: 18)
        }
        .frame(height: 18)
        .accessibilityElement()
        .accessibilityLabel("Position")
        .accessibilityValue(VideoReview.clock(model.time))
        .accessibilityAdjustableAction { d in model.jump(d == .increment ? 5 : -5) }
    }
}
