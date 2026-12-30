import AVKit
import AppKit
import ImageIO
import SwiftUI
import Testing
import UniformTypeIdentifiers
@testable import Switchboard

/// The picture viewer (tests/media_tests.cpp: lightboxReadsALongPicture, lightboxTapFoldsTheBars).
struct PictureZoomTests {
    static func at(_ w: CGFloat, _ h: CGFloat, view: CGSize = CGSize(width: 1152, height: 696)) -> PictureZoom {
        var z = PictureZoom()
        z.resize(view)
        z.show(CGSize(width: w, height: h))
        return z
    }
    /// The picture's edges, from the view's middle.
    func top(_ z: PictureZoom) -> CGFloat { z.pan.height - z.shown.height / 2 }
    func bottom(_ z: PictureZoom) -> CGFloat { z.pan.height + z.shown.height / 2 }

    @Test func aLongPictureIsReadable() {
        var z = Self.at(1000, 12000)
        #expect(z.zoom == 1 && z.percent == 6 && abs(z.shown.height - 680) < 0.01)  // fitted, clear of the edges
        // a double-click beside the sliver it is at fit still means the picture, and shows its own size
        #expect(z.onPicture(CGPoint(x: 80, y: 0)) && !z.onPicture(CGPoint(x: 120, y: 0)))
        z.zoom(to: z.reading)
        #expect(z.percent == 100)
        // to its ends and never past them
        func press(_ code: UInt16, _ c: String = "") { let used = z.key(code, c); #expect(used) }
        press(119)
        #expect(abs(bottom(z) - 348) < 0.01)
        press(125); press(121)
        #expect(abs(bottom(z) - 348) < 0.01)
        press(116)
        #expect(abs(bottom(z) - 348 - 696 * 0.9) < 0.01)
        press(115)
        #expect(abs(top(z) + 348) < 0.01)
        z.pan(x: 500)
        #expect(z.pan.width == 0)  // (it is no wider than the view)
        press(18, "1")
        #expect(z.percent == 100)
        press(29, "0")
        #expect(z.zoom == 1 && z.pan == .zero)
        press(24, "+")
        #expect(z.zoom == 1.25)
        press(27, "-")
        #expect(z.zoom == 1)
        let others = [z.key(0, "a"), z.key(49, " ")]
        #expect(others == [false, false])
        // 400% of its own size at most
        for _ in 0..<40 { z.zoomIn() }
        #expect(z.percent == 400 && z.zoom == z.greatest)
        for _ in 0..<60 { z.zoomOut() }
        #expect(z.zoom == 1 && z.pan == .zero)
    }

    @Test func thePointStays() {
        var z = Self.at(2000, 1500)
        let p = CGPoint(x: 200, y: -100)
        func under(_ z: PictureZoom) -> CGPoint { CGPoint(x: (p.x - z.pan.width) / z.shown.width, y: (p.y - z.pan.height) / z.shown.height) }
        let before = under(z)
        z.zoom(to: 3, at: p)
        #expect(abs(under(z).x - before.x) < 1e-9 && abs(under(z).y - before.y) < 1e-9)
        z.zoom(to: 4.2, at: p)
        #expect(abs(under(z).x - before.x) < 1e-9)
        #expect(Self.at(2000, 1500).greatest == 6 || Self.at(2000, 1500).greatest == 4 * Self.at(2000, 1500).actual)
        #expect(z.reading == 2.5)  // (not a long one)
    }

    /// Another window size: the same size on screen, the same line in the middle.
    @Test func aResizeKeepsThePlace() {
        var z = Self.at(1000, 12000)
        z.zoom(to: z.actual)
        _ = z.key(121, "")
        let was = z.pan
        z.resize(CGSize(width: 1152, height: 896))
        #expect(z.percent == 100 && z.pan == was)
        // a view that grows past what is left under the middle: to the picture's end, no further
        z.resize(CGSize(width: 772, height: 456))
        _ = z.key(119, "")
        #expect(z.percent == 100 && abs(bottom(z) - 228) < 0.01)
        z.resize(CGSize(width: 772, height: 900))
        #expect(z.percent == 100 && abs(bottom(z) - 450) < 0.01)
        // one at fit stays at fit
        var f = Self.at(1000, 12000)
        f.resize(CGSize(width: 772, height: 456))
        #expect(f.zoom == 1)
    }

    @Test func aSmallPictureShrinksToItsOwnSize() {
        var z = Self.at(300, 200)
        #expect(z.fitScale > 1 && z.least < 1)
        z.zoom(to: z.actual)
        #expect(z.percent == 100 && z.zoom < 1)
        z.zoomOut()
        #expect(z.percent == 100)
        // nothing here yet: nothing zooms, and the middle counts as the picture
        var n = PictureZoom()
        n.resize(CGSize(width: 800, height: 600))
        n.zoomIn()
        #expect(!n.ready && n.zoom == 1 && n.onPicture(CGPoint(x: 90, y: 90)) && !n.onPicture(CGPoint(x: 90, y: 110)))
    }

    @Test func wheels() {
        #expect(abs(PictureZoom.wheel(10, precise: true) - pow(1.004, 10)) < 1e-9)
        #expect(PictureZoom.wheel(0.1, precise: false) == 1.2 && abs(PictureZoom.wheel(-0.1, precise: false) - 1 / 1.2) < 1e-9)
        #expect(PictureZoom.wheel(50, precise: false) == pow(1.2, 3) && PictureZoom.wheel(0, precise: false) == 1)
    }
}

@MainActor @Suite(.serialized) struct PictureViewerTests {
    /// Red above, blue below; its first and last rows green.
    nonisolated static func picture(_ w: Int, _ h: Int, type: UTType = .png, orientation: Int = 1) -> Data {
        let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                          bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue)!
        c.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 1, alpha: 1)); c.fill(CGRect(x: 0, y: 0, width: w, height: h / 2))
        c.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)); c.fill(CGRect(x: 0, y: h / 2, width: w, height: h - h / 2))
        let d = NSMutableData()
        let out = CGImageDestinationCreateWithData(d, type.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(out, c.makeImage()!, [kCGImagePropertyOrientation: orientation] as CFDictionary)
        CGImageDestinationFinalize(out)
        return d as Data
    }

    @Test func decodes() throws {
        let long = try #require(Pictures.decode(Self.picture(1000, 12000)))
        #expect(long.width == 1000 && long.height == 12000)  // (neither scaled down nor up)
        let tile = try #require(Pictures.decode(Self.picture(1000, 12000), side: 480))
        #expect(tile.width == 480 && tile.height == 5760)
        let small = try #require(Pictures.decode(Self.picture(300, 200), side: 480))
        #expect(small.width == 300 && small.height == 200)
        let turned = try #require(Pictures.decode(Self.picture(300, 200, type: .jpeg, orientation: 6)))
        #expect(turned.width == 200 && turned.height == 300)
        #expect(Pictures.decode(Data("not a picture".utf8)) == nil)
        // over 512 MB unpacked: refused by its head
        #expect(Pictures.fits(11585, 11585) && !Pictures.fits(11600, 11600) && !Pictures.fits(8300, 8300, depth: 16) && !Pictures.fits(Int.max, 2) && !Pictures.fits(0, 5))
    }

    /// A tile and the viewer share one download, kept on disk; a copy damaged here is fetched again, the
    /// server's own isn't.
    @Test func oneDownload() async throws {
        let t = TempCache(); defer { t.remove() }
        let s = try RangeServer(); defer { s.stop() }
        let d = BlobDownloads(waits: [0.05]), c = s.client
        let sha = s.add(Self.picture(700, 500))
        async let tile = Pictures.tile(sha, client: c, cache: t.cache, downloads: d)
        async let full = Pictures.full(sha, client: c, cache: t.cache, downloads: d)
        let got = try await (tile.size.height, full.width)
        #expect(got == (480, 700))
        #expect(s.asked.count == 1 && t.names() == ["\(sha)-picture"])
        #expect(Pictures.madeTile(sha) != nil)
        try Data("damaged".utf8).write(to: t.cache.path(sha: sha, name: "picture"))
        #expect(try await Pictures.full(sha, client: c, cache: t.cache, downloads: d).width == 700)
        #expect(s.asked.count == 2)
        let bad = s.add(Data("not a picture".utf8))
        for _ in 0..<2 { await #expect(throws: Pictures.Failure.self) { try await Pictures.full(bad, client: c, cache: t.cache, downloads: d) } }
        #expect(s.asked.count == 3)
    }

    @Test func theViewerSteps() async throws {
        let m = LightboxModel()
        let files = [Self.picture(1000, 12000), Self.picture(300, 200), Data("no picture".utf8)]
        m.zoom.resize(CGSize(width: 1152, height: 696))
        m.open(files.enumerated().map { LightboxItem(sha: "", name: "\($0).png", mime: "image/png", caption: "", local: nil, data: $1) }, at: 0)
        await m.load(m.current!, client: nil)
        #expect(m.shown && m.image?.height == 12000 && m.zoom.zoom == 1)
        #expect(m.key(24, "1") && m.zoom.percent == 100)
        #expect(m.key(123, "") && m.index == 0 && m.zoom.percent == 100)  // (the first: stays)
        #expect(m.key(124, "") && m.index == 1 && m.image == nil && m.zoom.zoom == 1)
        await m.load(m.current!, client: nil)
        #expect(m.image?.width == 300 && !m.failed)
        _ = m.key(124, "")
        await m.load(m.current!, client: nil)
        #expect(m.failed && m.image == nil && !m.key(0, "a"))
        _ = m.key(124, "")
        #expect(m.index == 2)
        _ = m.key(53, "")
        #expect(!m.shown && m.items.isEmpty)
    }

    /// The canvas: the picture the right way up, a click, a double click, a drag and the wheel.
    @Test func theCanvas() async throws {
        _ = NSApplication.shared
        let win = NSWindow(contentRect: CGRect(x: -4000, y: -4000, width: 800, height: 600), styleMask: [.borderless], backing: .buffered, defer: false)
        win.isReleasedWhenClosed = false
        defer { win.close() }
        let v = PictureCanvas.Canvas(frame: CGRect(x: 0, y: 0, width: 800, height: 600))
        win.contentView = v
        var z = PictureZoom(), picture = 0, background = 0
        v.changed = { $0(&z) }
        v.insets = NSEdgeInsets(top: 52, left: 0, bottom: 60, right: 0)
        v.onPicture = { picture += 1 }; v.onBackground = { background += 1 }
        let img = try #require(Pictures.decode(Self.picture(1000, 500)))
        v.show(img)
        v.layoutSubtreeIfNeeded()
        await eventually { z.view == CGSize(width: 672, height: 488) }
        z.show(CGSize(width: 1000, height: 500))
        v.state = z
        v.place()
        func shot() -> NSBitmapImageRep {
            let c = CGContext(data: nil, width: 800, height: 600, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            v.layer!.render(in: c)
            return NSBitmapImageRep(cgImage: c.makeImage()!)
        }
        // (a bitmap's rows count from the top)
        var s = shot()
        #expect(s.colorAt(x: 400, y: 200)!.redComponent > 0.9 && s.colorAt(x: 400, y: 400)!.blueComponent > 0.9)
        #expect(s.colorAt(x: 400, y: 100)!.alphaComponent == 0 && s.colorAt(x: 30, y: 296)!.alphaComponent == 0)

        func mouse(_ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat, clicks: Int = 1) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: CGPoint(x: x, y: 600 - y), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                               windowNumber: win.windowNumber, context: nil, eventNumber: 0, clickCount: clicks, pressure: 1)!
        }
        func click(_ x: CGFloat, _ y: CGFloat, clicks: Int = 1) { v.mouseDown(with: mouse(.leftMouseDown, x, y, clicks: clicks)); v.mouseUp(with: mouse(.leftMouseUp, x, y, clicks: clicks)) }
        click(400, 80)
        #expect(background == 1)
        click(400, 300)
        #expect(await eventually(3) { picture == 1 } && background == 1)
        // a double click is the zoom's: the first of its two never folds the bars
        click(400, 300); click(400, 300, clicks: 2)
        #expect(z.zoom == 2.5)
        let was = z.pan
        try await Task.sleep(for: .seconds(NSEvent.doubleClickInterval + 0.2))
        #expect(picture == 1)
        // a drag moves it down with the pointer: more of its top shows
        v.mouseDown(with: mouse(.leftMouseDown, 400, 300))
        v.mouseDragged(with: mouse(.leftMouseDragged, 400, 340)); v.mouseDragged(with: mouse(.leftMouseDragged, 420, 380))
        v.mouseUp(with: mouse(.leftMouseUp, 420, 380))
        #expect(z.pan.height == was.height + 80 && z.pan.width == was.width + 20 && picture == 1)
        s = shot()
        #expect(s.colorAt(x: 400, y: 340)!.redComponent > 0.9)
        // the wheel at the pointer; two fingers pan
        func wheel(_ dy: Int32, precise: Bool) -> NSEvent {
            let c = CGEvent(scrollWheelEvent2Source: nil, units: precise ? .pixel : .line, wheelCount: 1, wheel1: dy, wheel2: 0, wheel3: 0)!
            return NSEvent(cgEvent: c)!
        }
        let before = z.zoom
        v.scrollWheel(with: wheel(1, precise: false))
        #expect(z.zoom > before)
        let at = z
        v.scrollWheel(with: wheel(-10, precise: true))
        #expect(z.zoom == at.zoom && z.pan.height < at.pan.height)
        #expect(PictureCanvas.Canvas.pieces(1000, 20000).map(\.height) == [8192, 8192, 3616] && PictureCanvas.Canvas.pieces(100, 100).count == 1)
        // in pieces it is the same picture
        let tall = try #require(Pictures.decode(Self.picture(400, 20000)))
        v.show(tall)
        z.show(CGSize(width: 400, height: 20000)); z.zoom(to: 20); v.state = z; v.place()
        s = shot()
        #expect(v.layer!.sublayers![0].sublayers!.count == 3)
        #expect(s.colorAt(x: 400, y: 200)!.redComponent > 0.9 && s.colorAt(x: 400, y: 400)!.blueComponent > 0.9)
    }

    /// AppKit's player says when a frame shows: the poster gives way then, not before.
    @Test func thePosterGivesWay() async throws {
        _ = NSApplication.shared
        let t = TempCache(); defer { t.remove() }
        let s = try RangeServer(); defer { s.stop() }
        let sha = s.add(try await makeClip(seconds: 2, indexFirst: true))
        let win = NSWindow(contentRect: CGRect(x: -4000, y: -4000, width: 320, height: 240), styleMask: [.borderless], backing: .buffered, defer: false)
        win.isReleasedWhenClosed = false
        defer { win.close() }
        let blob = BlobPlayer(cache: t.cache, downloads: BlobDownloads(waits: [0.05]))
        blob.player.isMuted = true
        win.contentView = NSHostingView(rootView: BlobVideo(blob: blob))
        win.orderBack(nil)
        #expect(!blob.framed)
        blob.open(.init(sha: sha, name: "v.mp4"), client: s.client, play: true)
        #expect(await eventually { blob.framed && blob.state == .ready })
        blob.close()
        #expect(!blob.framed)
        // the review viewer's layer
        win.contentView = NSHostingView(rootView: PlayerLayerView(blob: blob))
        blob.open(.init(sha: sha, name: "v.mp4"), client: s.client, play: false)
        #expect(await eventually { blob.framed })
        blob.close()
    }
}
