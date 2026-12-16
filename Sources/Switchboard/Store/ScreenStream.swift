import AppKit
import Foundation
import ImageIO

/// A chat's live screen (RES-018; the desktop's DeviceScreen): reads `GET /threads/{id}/resources/
/// {kind}/screen` while `active`, keeps the last M, the newest frame (decoded off the main
/// thread; frames that came while one decoded are skipped for the newest), the browser's action
/// log and its last click, and feeds the browser's control. A connection lost without an E is
/// tried again three times (1, 2, 4 s). Nothing is ever sent to the device or page from here.
@MainActor @Observable
final class ScreenStream {
    let threadID: String
    let kind: String
    let control = BrowserControl()

    /// idle (not watching), connecting, live, reconnecting, ended (`message` its reason), error
    private(set) var state = "idle"
    private(set) var message = ""
    private(set) var endedBy = ""
    private(set) var status = 0
    private(set) var meta: JSON = .null
    private(set) var image: CGImage?
    private(set) var frames = 0
    private(set) var actions: [ScreenAction] = []
    /// the last click on the page shown (frame pixels), while its frame is the newest
    private(set) var lastClick: ScreenAction?

    static let actionsCap = 500
    static let clickShownMs: Int64 = 5000
    static let retryDelays = [1, 2, 4]

    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var retries = 0
    @ObservationIgnored private var gotRecord = false
    @ObservationIgnored private var frameAt: Int64 = 0
    @ObservationIgnored private var metaN: Int64 = -1
    @ObservationIgnored private var shownN: Int64 = -1
    @ObservationIgnored private var decoding = false
    @ObservationIgnored private var pending: (Data, Int64)?
    @ObservationIgnored private var actionSeq = 0
    @ObservationIgnored var client: () -> APIClient? = { AppStore.shared.client }

    var active = false {
        didSet {
            guard active != oldValue else { return }
            if active { retries = 0; open() } else { stop(); state = "idle" }
        }
    }
    var viewers: Int { meta["viewers"].int }

    init(threadID: String, kind: String) {
        self.threadID = threadID
        self.kind = kind == "browser" ? "browser" : "android"
        control.send = { [weak self] route, body in
            guard let self, let c = self.client() else { return (0, .null) }
            do {
                let (j, r) = try await c.callFull("POST", "/threads/\(self.threadID)/resources/browser/\(route)", body: body, timeout: 20)
                return (r.statusCode, j)
            } catch let e as AppError {
                return (e.status, e.status == 0 ? .null : (e.body.isNull ? ["error": .string(e.localizedDescription)] : e.body))
            } catch { return (0, .null) }
        }
    }

    func restart() {
        retries = 0
        stop()
        if active { open() }
    }

    private func stop() {
        task?.cancel(); task = nil
    }

    private func open() {
        stop()
        gotRecord = false
        control.streamOpening()
        state = retries > 0 ? "reconnecting" : "connecting"
        guard let c = client() else { return fail(0, "Not connected to a server.") }
        let stream = c.screen("/threads/\(threadID)/resources/\(kind)/screen")
        task = Task { [weak self] in
            var ended = false
            do {
                for try await rec in stream {
                    guard let self else { return }
                    if self.take(rec) { ended = true; break }
                }
                guard let self, !Task.isCancelled else { return }
                if !ended { self.lostConnection() }
            } catch {
                guard let self, !Task.isCancelled else { return }
                let e = error as? AppError
                if let e, e.status != 0 {
                    self.control.streamEnded("the browser's page can't be watched now")
                    self.fail(e.status, Res.screenRefusal(e.status, e.body["error"].string, kind: self.kind))
                } else if e?.localizedDescription == "broken" {
                    self.control.streamEnded("the page's stream was broken")
                    self.fail(0, self.kind == "browser" ? "The page's stream was broken." : "The screen's stream was broken.")
                } else {
                    self.lostConnection()
                }
            }
        }
    }

    private func fail(_ status: Int, _ msg: String) {
        stop()
        self.status = status
        message = msg
        endedBy = ""
        state = "error"
    }

    private func lostConnection() {
        guard active else { return }
        if retries < Self.retryDelays.count {
            control.streamGone()
            let wait = Self.retryDelays[retries]
            retries += 1
            state = "reconnecting"
            task = Task { [weak self] in
                try? await Task.sleep(for: .seconds(wait))
                guard let self, !Task.isCancelled, self.active else { return }
                self.open()
            }
            return
        }
        control.streamEnded("the connection to the browser's page was lost")
        fail(0, kind == "browser" ? "Lost the connection to the browser's page." : "Lost the connection to the device's screen.")
    }

    /// One record; true once it was the end.
    @discardableResult
    func take(_ rec: ScreenRecords.Record) -> Bool {
        if !gotRecord {
            // (a new connection: the server sends the log's last 200 again)
            gotRecord = true
            retries = 0
            actions = []
            lastClick = nil
        }
        switch rec.type {
        case UInt8(ascii: "M"):
            guard let m = try? JSON(data: rec.payload), case .object = m else { break }
            if kind == "browser" {
                metaN = Int64(m["n"].int)
                if image == nil || shownN < 0 { control.setFrame(metaN) }
                if m["viewer"].exists { control.setViewer(m["viewer"].string) }
            }
            if m != meta {
                if m["url"].string != meta["url"].string { lastClick = nil }
                meta = m
            }
        case UInt8(ascii: "F"):
            guard rec.payload.count > 8 else { break }
            let t = rec.payload.prefix(8).reduce(Int64(0)) { $0 << 8 | Int64($1) }
            frameAt = t
            if let c = lastClick, t - c.t > Self.clickShownMs { lastClick = nil }
            show(rec.payload.dropFirst(8), n: metaN)
        case UInt8(ascii: "A"):
            guard var a = ScreenAction.parse(rec.payload) else { break }
            actionSeq += 1
            a.id = actionSeq
            actions.append(a)
            if actions.count > Self.actionsCap { actions.removeFirst(actions.count - Self.actionsCap) }
            if a.kind == "click" && a.hasPoint && !(frameAt > 0 && frameAt - a.t > Self.clickShownMs) { lastClick = a }
        case UInt8(ascii: "C"):
            if kind == "browser", let c = try? JSON(data: rec.payload), case .object = c { control.takeC(c) }
        case UInt8(ascii: "E"):
            let e = (try? JSON(data: rec.payload)) ?? .null
            control.streamEnded(e["reason"].string)
            stop()
            status = 0
            message = Res.screenEndWords(e["reason"].string, by: e["by"].string, kind: kind)
            endedBy = e["by"].string
            state = "ended"
            return true
        default: break  // (K, and a record a later server adds)
        }
        if state != "live" && state != "ended" { state = "live" }
        return false
    }

    private func show(_ jpeg: Data, n: Int64) {
        if decoding { pending = (jpeg, n); return }
        decoding = true
        Task.detached(priority: .userInitiated) { [weak self] in
            let img = Self.decodeFrame(jpeg)
            await MainActor.run {
                guard let self else { return }
                if let img {
                    self.image = img
                    self.frames += 1
                    if self.kind == "browser" { self.shownN = n; self.control.setFrame(n) }
                }
                self.decoding = false
                if let (d, pn) = self.pending { self.pending = nil; self.show(d, n: pn) }
            }
        }
    }

    /// A frame's picture, or none: not a JPEG, or one that says it's larger than any screen
    /// (its size is read before its pixels).
    nonisolated static func decodeFrame(_ jpeg: Data) -> CGImage? {
        guard let src = CGImageSourceCreateWithData(jpeg as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetType(src) as String? == "public.jpeg",
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int,
              w > 0, h > 0, w <= 8192, h <= 8192 else { return nil }
        return CGImageSourceCreateImageAtIndex(src, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
    }

    /// (tests) feeds records as if the server sent them
    func feedForTests(_ recs: [ScreenRecords.Record]) { for r in recs { take(r) } }
}
