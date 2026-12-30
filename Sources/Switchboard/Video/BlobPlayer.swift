import AVFoundation
import Foundation

/// A video from the server's blobs, playing while it downloads into the cache (client contract,
/// "Playing while it downloads"): from the file when it's here, else from the bytes so far. When
/// they run out the picture stands until about 2 s more are here, then goes on by itself; when the
/// rest won't come it plays what it has, then says why, and another try goes on from there.
@MainActor @Observable
final class BlobPlayer {
    struct Video: Equatable {
        var sha: String, name: String, mime = "video/mp4"
        var size: Int64 = 0
    }
    enum State: Equatable { case idle, loading, ready, failed(String) }

    @ObservationIgnored let player: AVPlayer
    private(set) var state: State = .idle
    /// The picture waits for bytes on their way.
    private(set) var waiting = false
    private(set) var received: Int64 = 0
    private(set) var total: Int64 = 0  // (0: not known yet)
    /// The stretches here, as fractions of the file.
    private(set) var downloaded: [ClosedRange<Double>] = []
    /// The picture's size, once the video is known.
    private(set) var shape: CGSize?
    /// A frame of it is on screen (told by the view that draws it).
    var framed = false

    @ObservationIgnored private let cache: BlobCache
    @ObservationIgnored private let downloads: BlobDownloads
    @ObservationIgnored private var video: Video?
    @ObservationIgnored private var client: APIClient?
    @ObservationIgnored private var handle: UUID?
    @ObservationIgnored private var stream: BlobStream?
    @ObservationIgnored private var statusWatch: NSKeyValueObservation?
    @ObservationIgnored private var ticker: Task<Void, Never>?
    @ObservationIgnored private var lost: Error?  // why the rest won't come: said once playing gets there
    @ObservationIgnored private var wanted = false  // to play as soon as it can
    @ObservationIgnored private var resumeAt: Double?
    @ObservationIgnored private var started = false
    @ObservationIgnored private var dry = 0  // looks in a row that found no picture to go on with
    @ObservationIgnored private var stalled = false
    @ObservationIgnored private var rate: Float = 1
    @ObservationIgnored private var checkedCopy = false

    init(player: AVPlayer = AVPlayer(), cache: BlobCache = .shared, downloads: BlobDownloads = .shared) {
        self.player = player; self.cache = cache; self.downloads = downloads
    }

    isolated deinit { release() }

    /// The view that draws it tells when a frame shows (from then on the poster gives way).
    func watchFrames<V: NSObject>(_ view: V, _ ready: KeyPath<V, Bool>) -> NSKeyValueObservation {
        view.observe(ready, options: [.initial, .new]) { [weak self] v, c in
            let on = c.newValue ?? false
            Task { @MainActor in if let self, on, self.player.currentItem != nil { self.framed = true } }
        }
    }

    /// Loads a video, from `at`; `play`: as soon as its first frame can be shown.
    func open(_ v: Video, client: APIClient, at: Double? = nil, play: Bool) {
        release()
        video = v; self.client = client
        resumeAt = at; wanted = play
        received = 0; total = v.size; downloaded = []; shape = nil
        checkedCopy = false
        load()
    }

    /// Another try, from where it stopped (its partial copy is kept): it plays on if it was playing.
    func tryAgain() {
        guard case .failed = state, video != nil else { return }
        load()
    }

    /// Lets go of the video: its download stops when nobody else waits for it.
    func close() { release(); video = nil; state = .idle }

    /// Plays at `rate`; one still loading, once it can.
    func play(atRate r: Float = 1) {
        rate = r
        if state == .ready { started = true; player.playImmediately(atRate: r); watch() } else { wanted = true }
    }

    func pause() { wanted = false; player.pause() }

    private func release() {
        ticker?.cancel(); ticker = nil
        statusWatch = nil
        if let handle { downloads.cancel(handle) }
        handle = nil
        if stream != nil || player.currentItem != nil { player.pause(); player.replaceCurrentItem(with: nil) }
        stream?.close(); stream = nil
        lost = nil; waiting = false; framed = false; started = false; stalled = false; dry = 0
    }

    // MARK: Loading

    private func load() {
        guard let v = video, let client else { return }
        state = .loading
        guard APIClient.validSha(v.sha) else { state = .failed("Not a file of this server"); return }
        let dest = cache.path(sha: v.sha, name: v.name)
        if cache.touch(dest) { return playFile(dest) }
        let id = UUID()
        handle = id
        downloads.fetch(sha: v.sha, to: dest, size: v.size, client: client, .init(id: id, streams: true, progress: { [weak self] got, all in
            Task { @MainActor in
                guard let self, self.handle == id else { return }
                self.received = got; self.total = all
                if let parts = self.stream?.parts { self.progress(parts) }
                self.startStream()
            }
        }, done: { [weak self] result in
            Task { @MainActor in
                guard let self, self.handle == id else { return }
                self.handle = nil
                switch result {
                case .success(let file):
                    if let parts = self.stream?.parts, self.player.currentItem != nil {  // (it plays on from the same file)
                        self.received = parts.total ?? self.received
                        self.downloaded = [0...1]
                    } else {
                        self.stream?.close(); self.stream = nil
                        self.playFile(file)
                    }
                case .failure(let e):
                    if self.stream == nil || (e as? BlobDownload.Failure)?.damaged == true { self.giveUp(e.localizedDescription) } else { self.lost = e; self.watch() }
                }
            }
        }), streaming: { [weak self] parts in
            Task { @MainActor in
                guard let self, self.handle == id, self.stream == nil else { return }
                self.stream = BlobStream(parts: parts, mime: v.mime, name: v.name)
                self.startStream()
            }
        })
    }

    /// (its size first: the player asks for it, and a file without one is played once it's whole)
    private func startStream() {
        guard let stream, player.currentItem == nil, stream.parts.total != nil else { return }
        play(item: AVPlayerItem(asset: stream.asset()))
        watch()
    }

    private func playFile(_ file: URL) {
        downloaded = [0...1]
        if let n = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize { received = Int64(n); total = Int64(n) }
        play(item: AVPlayerItem(asset: AVURLAsset(url: file, options: [AVURLAssetOverrideMIMETypeKey: Media.base(video?.mime ?? "")])))
    }

    private func play(item: AVPlayerItem) {
        item.audioTimePitchAlgorithm = .spectral  // (slower and faster keep the pitch)
        player.replaceCurrentItem(with: item)
        statusWatch = item.observe(\.status) { [weak self] item, _ in
            Task { @MainActor in
                guard let self, item === self.player.currentItem else { return }
                switch item.status {
                case .readyToPlay: self.ready(item)
                case .failed: self.unplayable(item.error?.localizedDescription ?? "The video can't be played.")
                default: break
                }
            }
        }
    }

    private func ready(_ item: AVPlayerItem) {
        guard state == .loading else { return }
        let size = item.presentationSize
        if size.width > 0, size.height > 0 { shape = size }
        state = .ready
        if let t = resumeAt, t > 0 { player.seek(to: CMTime(seconds: t, preferredTimescale: 600_000), toleranceBefore: .zero, toleranceAfter: .zero) }
        resumeAt = nil
        if wanted { wanted = false; play(atRate: rate) }
        watch()
    }

    /// The player can't take the file: a copy damaged on this Mac is fetched again, once.
    private func unplayable(_ why: String) {
        guard stream == nil, !checkedCopy, let v = video else { return giveUp(why) }
        checkedCopy = true
        let file = cache.path(sha: v.sha, name: v.name), cache = cache
        let play = wanted
        statusWatch = nil
        Task { [weak self] in
            let dropped = await Task.detached { cache.dropDamaged(file) }.value
            guard let self, self.video == v, self.state != .idle else { return }
            guard dropped else { return self.giveUp(why) }
            self.release()
            self.wanted = play
            self.load()
        }
    }

    private func giveUp(_ why: String) {
        let t = player.currentTime().seconds
        if state == .ready {
            if t.isFinite, t > 0 { resumeAt = t }
            wanted = player.timeControlStatus != .paused
        }
        release()
        state = .failed(why)
    }

    private func progress(_ parts: BlobParts) {
        let n = parts.received, f = parts.fractions
        if n != received { received = n }
        if f != downloaded { downloaded = f }
    }

    // MARK: Holding

    /// The seconds here from the playhead on.
    private func ahead(_ item: AVPlayerItem) -> Double {
        let now = item.currentTime().seconds
        for r in item.loadedTimeRanges.map(\.timeRangeValue) where r.start.seconds - 0.1 <= now && now < r.end.seconds { return r.end.seconds - now }
        return 0
    }

    /// While the video is on its way: a few looks a second.
    private func watch() {
        guard stream != nil, ticker == nil else { return }
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(100))
                guard !Task.isCancelled, let self, self.tick() else { break }
            }
            if !Task.isCancelled { self?.ticker = nil }
        }
    }

    /// false once there's nothing more to wait for.
    private func tick() -> Bool {
        guard let parts = stream?.parts, let item = player.currentItem else { return lost != nil && stream != nil ? gone() : true }
        progress(parts)
        let left = item.duration.seconds - item.currentTime().seconds
        let ahead = ahead(item), atEnd = left.isFinite && left < 0.1
        let held = player.timeControlStatus == .waitingToPlayAtSpecifiedRate
        if player.timeControlStatus == .playing { started = true }
        // (told to play on with nothing here, AVFoundation may run its clock over a picture that stands)
        let out = !atEnd && (held || ahead <= 0 && (player.timeControlStatus == .paused || item.isPlaybackBufferEmpty))
        // (a moment without a frame, such as a jump to what is here, isn't a wait)
        dry = out ? dry + 1 : 0
        if held, state == .ready {
            let speed = Double(max(1, player.rate))
            // it ran out: what comes is kept back until it is about 2 s (AVFoundation goes on with less, and stops again)
            if started && !stalled {
                stalled = true
                if ahead < 2 * speed, item.duration.seconds > 0 {
                    stream?.hold(max(64 * 1024, Int64(2 * speed * Double(parts.total ?? 0) / item.duration.seconds)))
                }
            }
            let enough = !started || parts.complete || ahead > 0.3 && (stream?.holding != true || lost != nil)
            if ahead > 0.05, enough { player.playImmediately(atRate: player.rate > 0 ? player.rate : rate) }
        } else if stalled { stalled = false; stream?.hold(nil) }
        if lost != nil { stream?.hold(nil) }
        // (it stops a frame or two short of the last bytes it has)
        if lost != nil, parts.wantedAt != nil, dry >= 4, item.isPlaybackBufferEmpty || ahead <= 0.15 || state != .ready || dry >= 20 { return gone() }
        if parts.complete && handle == nil {
            waiting = false
            return held  // (the player takes what is here by itself; one held is let go above)
        }
        waiting = state == .ready && dry >= 4
        return true
    }

    private func gone() -> Bool {
        giveUp(lost?.localizedDescription ?? "The download stopped.")
        return false
    }
}
