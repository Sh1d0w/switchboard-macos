import AppKit
import SwiftUI

/// The viewer's zoom and pan, as numbers (client contract, "The viewer"): 1 is fitted; the limits
/// come from the picture's own size, a long one being a few percent of it at fit.
struct PictureZoom: Equatable {
    /// The picture's own size, in pixels (zero while it isn't here): 100% is a point a pixel.
    private(set) var picture: CGSize = .zero
    /// The room it has: clear of the bars and the arrows.
    private(set) var view: CGSize = .zero
    private(set) var zoom: CGFloat = 1
    /// From the middle of the view, in points.
    private(set) var pan: CGSize = .zero

    static let margin: CGFloat = 8

    var ready: Bool { fitScale > 0 }
    /// The picture's own size at fit.
    var fitScale: CGFloat {
        guard picture.width > 0, picture.height > 0 else { return 0 }
        return max(0, min((view.width - 2 * Self.margin) / picture.width, (view.height - 2 * Self.margin) / picture.height))
    }
    var fitted: CGSize { CGSize(width: picture.width * fitScale, height: picture.height * fitScale) }
    /// The picture on screen.
    var shown: CGSize { CGSize(width: fitted.width * zoom, height: fitted.height * zoom) }
    var actual: CGFloat { ready ? 1 / fitScale : 1 }
    var least: CGFloat { min(1, actual) }
    var greatest: CGFloat { max(6, 4 * actual) }
    /// A double-click's: 2.5×, or for a long picture as far as fills the view across, at most its own size.
    var reading: CGFloat {
        ready ? max(2.5, min(actual, max(view.width / fitted.width, view.height / fitted.height))) : 1
    }
    /// Of its own size.
    var percent: Int { Int((zoom * fitScale * 100).rounded()) }

    mutating func show(_ picture: CGSize) { self.picture = picture; fit() }
    mutating func fit() { zoom = 1; pan = .zero }

    /// Another window size: a zoomed picture keeps its size on screen, so what was being read stays in the middle.
    mutating func resize(_ to: CGSize) {
        guard to != view else { return }
        let before = fitScale
        view = to
        if zoom != 1, before > 0, ready { zoom *= before / fitScale }
        zoom = max(least, min(greatest, zoom))
        clamp()
    }

    /// Zooms to `z`, the point `p` (from the view's middle) staying where it is.
    mutating func zoom(to z: CGFloat, at p: CGPoint = .zero) {
        guard ready else { return }
        let z = max(least, min(greatest, z)), k = 1 - z / zoom
        pan.width += (p.x - pan.width) * k
        pan.height += (p.y - pan.height) * k
        zoom = z
        clamp()
    }

    mutating func pan(x: CGFloat = 0, y: CGFloat = 0) {
        pan.width += x; pan.height += y
        clamp()
    }

    /// The picture never leaves more than the empty margin it had at fit.
    private mutating func clamp() {
        let mx = max(0, (shown.width - view.width) / 2), my = max(0, (shown.height - view.height) / 2)
        pan = CGSize(width: max(-mx, min(mx, pan.width)), height: max(-my, min(my, pan.height)))
    }

    /// Whether a point (from the view's middle) is on the picture; one still loading or a sliver at fit
    /// counts as at least 200 pt in the middle.
    func onPicture(_ p: CGPoint) -> Bool {
        abs(p.x - pan.width) <= max(shown.width, 200) / 2 && abs(p.y - pan.height) <= max(shown.height, 200) / 2
    }

    // MARK: The keys

    /// + − 0 1, the arrows up and down, Page Up and Down, Home and End; false for any other.
    mutating func key(_ code: UInt16, _ characters: String) -> Bool {
        switch code {
        case 126: pan(y: 80)
        case 125: pan(y: -80)
        case 116: pan(y: view.height * 0.9)
        case 121: pan(y: -view.height * 0.9)
        case 115: pan(y: .infinity)
        case 119: pan(y: -.infinity)
        default:
            switch characters {
            case "+", "=": zoomIn()
            case "-": zoomOut()
            case "0": fit()
            case "1": zoom(to: actual)
            default: return false
            }
        }
        return true
    }
    mutating func zoomIn() { zoom(to: zoom * 1.25) }
    mutating func zoomOut() { zoom(to: zoom / 1.25) }

    /// How much a wheel's turn or two fingers' move zooms.
    static func wheel(_ delta: CGFloat, precise: Bool) -> CGFloat {
        if precise { return pow(1.004, delta) }
        // (a wheel's notch says anything from 0.1 up, by how fast it turns)
        return delta == 0 ? 1 : pow(1.2, (delta < 0 ? -1 : 1) * max(1, min(3, abs(delta))))
    }
}

/// The picture, drawn on layers (the GPU scales it, so a zoom or a pan never decodes again), and the
/// mouse on it: the wheel and a pinch zoom at the pointer, two fingers and a drag pan, a double-click
/// zooms to a readable size and back.
struct PictureCanvas: NSViewRepresentable {
    var image: CGImage?
    @Binding var zoom: PictureZoom
    /// What the bars take, at the top and the bottom.
    var insets: NSEdgeInsets
    /// A click on the picture (a double one is the zoom's), and one beside it.
    var onPicture: () -> Void
    var onBackground: () -> Void

    static let side: CGFloat = 64  // clear of the arrows

    func makeNSView(context: Context) -> Canvas { Canvas() }
    func updateNSView(_ v: Canvas, context: Context) {
        v.insets = insets
        v.changed = { f in f(&zoom) }
        v.state = zoom
        v.onPicture = onPicture; v.onBackground = onBackground
        v.show(image)
        v.needsLayout = true
    }

    final class Canvas: NSView {
        var state = PictureZoom()
        var changed: ((inout PictureZoom) -> Void) -> Void = { _ in }
        var insets = NSEdgeInsets()
        var onPicture: () -> Void = {}, onBackground: () -> Void = {}
        private let picture = CALayer()
        private var image: CGImage?
        private var from: CGPoint?, dragged = false
        private var tap: DispatchWorkItem?
        private var panning = false
        /// The largest piece a layer takes (a longer picture is drawn in several).
        static let piece = 8192

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            layer?.masksToBounds = true
            layer?.addSublayer(picture)
        }
        required init?(coder: NSCoder) { fatalError() }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        /// Where the picture may be (from the bottom left, as AppKit counts; the pan is from the top).
        var room: CGRect {
            CGRect(x: PictureCanvas.side, y: insets.bottom, width: max(0, bounds.width - 2 * PictureCanvas.side), height: max(0, bounds.height - insets.top - insets.bottom))
        }

        func show(_ i: CGImage?) {
            guard i !== image else { return }
            image = i
            picture.sublayers = nil
            guard let i else { return }
            for r in Self.pieces(i.width, i.height) {
                let l = CALayer()
                l.contents = r.size == CGSize(width: i.width, height: i.height) ? i : i.cropping(to: r)
                l.minificationFilter = .trilinear  // (a long picture at fit is far below its own size)
                l.edgeAntialiasingMask = []        // (no seam between two pieces)
                picture.addSublayer(l)
            }
        }

        static func pieces(_ w: Int, _ h: Int) -> [CGRect] {
            stride(from: 0, to: h, by: piece).flatMap { y in
                stride(from: 0, to: w, by: piece).map { x in CGRect(x: x, y: y, width: min(piece, w - x), height: min(piece, h - y)) }
            }
        }

        override func layout() {
            super.layout()
            let size = room.size
            if size != state.view {
                state.resize(size)
                // (not while SwiftUI is updating)
                DispatchQueue.main.async { [self] in changed { $0.resize(size) } }
            }
            place()
        }

        func place() {
            CATransaction.begin(); CATransaction.setDisableActions(true)
            defer { CATransaction.commit() }
            guard let image, state.ready else { picture.isHidden = true; return }
            picture.isHidden = false
            let s = state.shown, r = room
            picture.frame = CGRect(x: r.midX + state.pan.width - s.width / 2, y: r.midY - state.pan.height - s.height / 2, width: s.width, height: s.height)
            let kx = s.width / CGFloat(image.width), ky = s.height / CGFloat(image.height)
            for (l, p) in zip(picture.sublayers ?? [], Self.pieces(image.width, image.height)) {
                l.frame = CGRect(x: p.minX * kx, y: s.height - p.maxY * ky, width: p.width * kx, height: p.height * ky)
            }
        }

        private func change(_ f: (inout PictureZoom) -> Void) {
            f(&state)
            changed(f)
            place()
            window?.invalidateCursorRects(for: self)
        }

        // MARK: The mouse

        /// From the middle of the picture's room.
        private func at(_ e: NSEvent) -> CGPoint {
            let p = convert(e.locationInWindow, from: nil)
            return CGPoint(x: p.x - room.midX, y: room.midY - p.y)
        }

        override func resetCursorRects() { if state.zoom > 1 { addCursorRect(bounds, cursor: .openHand) } }

        override func mouseDown(with e: NSEvent) { from = e.locationInWindow; dragged = false }
        override func mouseDragged(with e: NSEvent) {
            guard let f = from else { return }
            if !dragged, hypot(e.locationInWindow.x - f.x, e.locationInWindow.y - f.y) < 4 { return }
            if !dragged, state.zoom > 1 { NSCursor.closedHand.push(); panning = true }
            dragged = true
            if panning { change { $0.pan(x: e.locationInWindow.x - f.x, y: f.y - e.locationInWindow.y) } }
            from = e.locationInWindow
        }
        override func mouseUp(with e: NSEvent) {
            from = nil
            if panning { NSCursor.pop(); panning = false }
            if dragged { return }
            let p = at(e)
            guard state.onPicture(p) else { if e.clickCount == 1 { onBackground() }; return }
            tap?.cancel(); tap = nil
            if e.clickCount == 2 { read(at: p) } else if e.clickCount == 1 {
                // (a lone click, once the double click's time is over)
                let t = DispatchWorkItem { [weak self] in self?.onPicture() }
                tap = t
                DispatchQueue.main.asyncAfter(deadline: .now() + NSEvent.doubleClickInterval, execute: t)
            }
        }
        override func viewWillMove(toWindow w: NSWindow?) {
            super.viewWillMove(toWindow: w)
            if w == nil { tap?.cancel(); if panning { NSCursor.pop(); panning = false } }
        }

        private func read(at p: CGPoint) { change { if $0.zoom > 1 { $0.fit() } else { $0.zoom(to: $0.reading, at: p) } } }
        override func smartMagnify(with e: NSEvent) { read(at: at(e)) }
        override func magnify(with e: NSEvent) { let p = at(e); change { $0.zoom(to: $0.zoom * (1 + e.magnification), at: p) } }

        /// A mouse's wheel zooms, as does ⌘ with two fingers; two fingers alone pan, as in Preview.
        override func scrollWheel(with e: NSEvent) {
            let p = at(e)
            if !e.hasPreciseScrollingDeltas || e.modifierFlags.contains(.command) {
                change { $0.zoom(to: $0.zoom * PictureZoom.wheel(e.scrollingDeltaY, precise: e.hasPreciseScrollingDeltas), at: p) }
            } else {
                change { $0.pan(x: e.scrollingDeltaX, y: e.scrollingDeltaY) }
            }
        }
    }
}

/// Keys for what lies over the window, whatever has the focus under it (the composer would keep them).
struct WindowKeys: NSViewRepresentable {
    /// True when the key was used.
    var onKey: (NSEvent) -> Bool

    func makeNSView(context: Context) -> Catcher { Catcher() }
    func updateNSView(_ v: Catcher, context: Context) { v.onKey = onKey }

    final class Catcher: NSView {
        var onKey: (NSEvent) -> Bool = { _ in false }
        private var monitor: Any?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let m = monitor { NSEvent.removeMonitor(m); monitor = nil }
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
                guard let self, let w = self.window, e.window === w, w.attachedSheet == nil,
                      e.modifierFlags.intersection([.command, .control, .option]).isEmpty else { return e }
                // (typing never reaches a field under it)
                return self.onKey(e) || w.firstResponder is NSText ? nil : e
            }
        }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}
