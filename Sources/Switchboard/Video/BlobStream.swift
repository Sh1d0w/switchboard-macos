import AVFoundation
import UniformTypeIdentifiers

/// Feeds AVFoundation a blob on its way from the bytes the app has so far: the player asks this for
/// a made-up address (`switchboard-video:`), and never learns the server's. What it asks for that
/// isn't here steers the download (BlobParts.wantedAt); it is answered as the bytes come.
final class BlobStream: NSObject, AVAssetResourceLoaderDelegate, @unchecked Sendable {
    static let scheme = "switchboard-video"
    private static let piece = 512 * 1024

    let parts: BlobParts
    private let type: String
    private let queue = DispatchQueue(label: "app.switchboard.video-stream")
    private var pending: [AVAssetResourceLoadingRequest] = []  // (on the queue)
    private var pumping = false
    private var closed = false
    private let lock = NSLock()
    private var kept: Int64?

    /// `mime` and `name` say what kind of file it is (the player asks for a type, not a mime).
    init(parts: BlobParts, mime: String, name: String) {
        self.parts = parts
        type = Self.type(mime: mime, name: name)
        super.init()
        parts.attach(self) { [weak self] in self?.pump() }
    }

    static func type(mime: String, name: String) -> String {
        (UTType(mimeType: Media.base(mime)) ?? UTType(filenameExtension: (name as NSString).pathExtension) ?? .mpeg4Movie).identifier
    }

    func asset() -> AVURLAsset {
        let a = AVURLAsset(url: URL(string: "\(Self.scheme):///video")!)
        a.resourceLoader.setDelegate(self, queue: queue)
        return a
    }

    /// The player lets go: what it still waits for fails at once.
    func close() {
        queue.async { [self] in
            guard !closed else { return }
            closed = true
            for r in pending { parts.unwait(r); if !r.isCancelled { r.finishLoading(with: URLError(.cancelled)) } }
            pending = []
            parts.detach(self)
        }
    }

    /// The player ran out: a long read gets nothing until this much more of it is here (or all there is).
    func hold(_ bytes: Int64?) {
        guard lock.withLock({ let was = kept; kept = bytes; return was != bytes }) else { return }
        pump()
    }
    var holding: Bool { lock.withLock { kept != nil } }

    func resourceLoader(_ loader: AVAssetResourceLoader, shouldWaitForLoadingOfRequestedResource r: AVAssetResourceLoadingRequest) -> Bool {
        guard !closed, r.request.url?.scheme == Self.scheme else { return false }
        pending.append(r)
        pump()
        return true
    }

    func resourceLoader(_ loader: AVAssetResourceLoader, didCancel r: AVAssetResourceLoadingRequest) {
        pending.removeAll { $0 === r }
        parts.unwait(r)
    }

    private func pump() {
        queue.async { [self] in
            guard !pumping else { return }
            pumping = true
            queue.async { [self] in pumping = false; turn() }
        }
    }

    /// Each request gets its next piece (one at a time, so a cancel is heard between them).
    private func turn() {
        guard !closed else { return }
        var more = false
        for r in pending where !r.isCancelled && !r.isFinished {
            guard let total = parts.total else { continue }  // (its size first)
            if let info = r.contentInformationRequest {
                info.contentType = type
                info.contentLength = total
                info.isByteRangeAccessSupported = true
            }
            guard let d = r.dataRequest else { finish(r); continue }
            let end = d.requestsAllDataToEndOfResource ? total : min(total, d.requestedOffset + Int64(d.requestedLength))
            let at = d.currentOffset
            if at >= end { finish(r); continue }
            if d.requestsAllDataToEndOfResource, let kept = lock.withLock({ kept }) {
                let front = parts.missing(from: at)
                if front < min(end, at + kept) { parts.wait(r, at: front); continue }
                hold(nil)
            }
            if let bytes = parts.read(at: at, max: Int(min(Int64(Self.piece), end - at))) {
                parts.unwait(r)
                d.respond(with: bytes)
                if at + Int64(bytes.count) >= end { finish(r) } else { more = true }
            } else {
                parts.wait(r, at: at)
            }
        }
        pending.removeAll { $0.isFinished || $0.isCancelled }
        if more { pump() }
    }

    private func finish(_ r: AVAssetResourceLoadingRequest) {
        parts.unwait(r)
        r.finishLoading()
    }
}
