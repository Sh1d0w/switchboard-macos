import AVFoundation
import AppKit
import CoreVideo
import Foundation
import Testing
@testable import Switchboard

/// A small H.264 clip made on the spot: `seconds` of moving noise at 30 frames a second, its index at
/// the start (as an agent's tool makes them) or at the end.
func makeClip(seconds: Int = 6, indexFirst: Bool) async throws -> Data {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("clip-\(UUID().uuidString).mp4")
    defer { try? FileManager.default.removeItem(at: url) }
    let w = 320, h = 240
    let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
    writer.shouldOptimizeForNetworkUse = indexFirst
    let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
        AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: w, AVVideoHeightKey: h,
        AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 1_600_000, AVVideoMaxKeyFrameIntervalKey: 15] as [String: Any],
    ])
    input.expectsMediaDataInRealTime = false
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: w, kCVPixelBufferHeightKey as String: h,
    ])
    writer.add(input)
    guard writer.startWriting() else { throw writer.error ?? URLError(.cannotCreateFile) }
    writer.startSession(atSourceTime: .zero)
    var seed: UInt32 = 1
    for f in 0..<(seconds * 30) {
        while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(2)) }
        var pb: CVPixelBuffer?
        CVPixelBufferCreate(nil, w, h, kCVPixelFormatType_32BGRA, nil, &pb)
        let b = pb!
        CVPixelBufferLockBaseAddress(b, [])
        let base = CVPixelBufferGetBaseAddress(b)!.assumingMemoryBound(to: UInt32.self), row = CVPixelBufferGetBytesPerRow(b) / 4
        for y in 0..<h { for x in 0..<w {
            if x % 8 == 0 { seed = seed &* 1664525 &+ 1013904223 }
            base[y * row + x] = 0xFF00_0000 | (seed >> 8)
        } }
        CVPixelBufferUnlockBaseAddress(b, [])
        adaptor.append(b, withPresentationTime: CMTime(value: Int64(f), timescale: 30))
    }
    input.markAsFinished()
    await writer.finishWriting()
    return try Data(contentsOf: url)
}

/// Videos play from the bytes so far (tests/video_tests.cpp: blobPlayerPlaysWhileItComes,
/// blobPlayerPlaysWhatCameOfALostOne, blobPlayerSaysWhyItFailed).
@MainActor @Suite(.serialized) struct BlobPlayerTests {
    /// A player on a layer, as a view shows it (without one AVFoundation only runs its clock).
    struct Shown { let p: BlobPlayer, layer: AVPlayerLayer }
    func shown(_ t: TempCache, _ d: BlobDownloads = BlobDownloads(waits: [0.05])) -> Shown {
        let p = BlobPlayer(cache: t.cache, downloads: d)
        p.player.isMuted = true
        let l = AVPlayerLayer(player: p.player)
        l.frame = CGRect(x: 0, y: 0, width: 320, height: 240)
        return Shown(p: p, layer: l)
    }

    @Test(arguments: [true, false]) func playsWhileItComes(indexFirst: Bool) async throws {
        let clip = try await makeClip(indexFirst: indexFirst)
        let t = TempCache(); defer { t.remove() }
        let s = try RangeServer(); defer { s.stop() }
        let sha = s.add(clip), third = clip.count / 3
        // (its index at the end: a jump there, then on from where it was, held)
        if indexFirst { s.next(.hold(third)) } else { s.next(.hold(third), .whole, .hold(1000)) }
        let v = shown(t), p = v.p
        p.open(.init(sha: sha, name: "v.mp4"), client: s.client, play: true)
        #expect(await eventually { p.state == .ready && v.layer.isReadyForDisplay })
        #expect(p.total == Int64(clip.count) && p.received < Int64(clip.count))
        #expect(p.shape == CGSize(width: 320, height: 240))
        #expect((p.player.currentItem?.asset as? AVURLAsset)?.url.scheme == BlobStream.scheme)  // (never the server's)
        // it runs out, stands, and still means to play
        #expect(await eventually { p.waiting })
        let stood = p.player.currentTime().seconds
        #expect(stood > 0.5 && stood < 4, "stood at \(stood)")
        #expect(p.player.timeControlStatus == .waitingToPlayAtSpecifiedRate)
        // (and its index, when that is at the end)
        #expect(p.downloaded.first!.upperBound < 0.5 && p.downloaded.dropFirst().allSatisfy { $0.lowerBound > 0.95 }, "\(p.downloaded)")
        // it goes on from the frame that stood there, by itself
        s.letGo()
        #expect(await eventually { p.player.timeControlStatus == .playing })
        #expect(p.player.currentTime().seconds < stood + 0.6)
        #expect(await eventually { !p.waiting && t.names() == ["\(sha)-v.mp4"] })
        #expect(await eventually { p.downloaded == [0...1] && p.received == p.total })
        let e = p.player.currentTime().seconds
        #expect(await eventually { p.player.currentTime().seconds > min(5.8, e + 1) })  // (on from the renamed file)
        #expect(p.state == .ready && s.asked.count == (indexFirst ? 1 : 3))

        // again: from the file, nothing asked
        let again = shown(t), n = s.asked.count
        again.p.open(.init(sha: sha, name: "v.mp4"), client: s.client, at: 3, play: false)
        #expect(await eventually { again.p.state == .ready })
        #expect((again.p.player.currentItem?.asset as? AVURLAsset)?.url.isFileURL == true && again.p.downloaded == [0...1])
        #expect(await eventually { abs(again.p.player.currentTime().seconds - 3) < 0.05 } && again.p.player.timeControlStatus == .paused)
        #expect(s.asked.count == n)
    }

    /// More comes by little: it holds until about 2 s of it are here, then goes on with the rest still to come.
    @Test func holdsForTwoSeconds() async throws {
        let clip = try await makeClip(indexFirst: true), second = clip.count / 6
        let t = TempCache(); defer { t.remove() }
        let s = try RangeServer(); defer { s.stop() }
        let sha = s.add(clip)
        s.next(.hold(second * 3 / 2))
        let v = shown(t), p = v.p
        p.open(.init(sha: sha, name: "v.mp4"), client: s.client, play: true)
        #expect(await eventually { p.waiting })
        let stood = p.player.currentTime().seconds
        s.feed(second)
        try await Task.sleep(for: .milliseconds(700))
        #expect(p.waiting && p.player.currentTime().seconds < stood + 0.1)
        s.feed(second * 2)
        #expect(await eventually { p.player.timeControlStatus == .playing && !p.waiting })
        #expect(p.received < p.total)
        p.close()
    }

    /// A jump past what is here goes there first; the stretches show apart, and the gap comes after.
    @Test func jumpsAhead() async throws {
        let clip = try await makeClip(indexFirst: true)
        let t = TempCache(); defer { t.remove() }
        let s = try RangeServer(); defer { s.stop() }
        let sha = s.add(clip)
        // (the player asks for two places there, in either order)
        s.next(.hold(clip.count / 5), .hold(clip.count / 10), .hold(clip.count / 10))
        let v = shown(t), p = v.p
        p.open(.init(sha: sha, name: "v.mp4"), client: s.client, play: false)
        #expect(await eventually { p.state == .ready && s.asked.count == 1 })
        #expect(p.player.timeControlStatus == .paused && !p.waiting)
        p.player.seek(to: CMTime(value: 4, timescale: 1), toleranceBefore: .zero, toleranceAfter: .zero) { _ in }  // (it lands once its frame is here)
        #expect(await eventually { s.asked.count >= 2 })
        let from = Int(s.asked[1].dropFirst(6).dropLast()) ?? 0
        #expect(from > clip.count / 2 && from < clip.count * 3 / 4, "asked \(s.asked)")
        #expect(await eventually { p.downloaded.count >= 2 })
        s.letGo()
        #expect(await eventually { p.downloaded == [0...1] && t.names() == ["\(sha)-v.mp4"] })
        #expect(try Data(contentsOf: t.dir.appendingPathComponent("\(sha)-v.mp4")) == clip)
        #expect(abs(p.player.currentTime().seconds - 4) < 0.05 && p.player.timeControlStatus == .paused)
        #expect(await eventually { !p.waiting })
    }

    /// A server that knows no ranges (or doesn't say the size): the jump to an index at the end gets the
    /// whole file from its start, under a player that is reading already, and it isn't asked again.
    @Test(arguments: [true, false]) func playsWithoutRanges(sized: Bool) async throws {
        let clip = try await makeClip(seconds: 2, indexFirst: false)
        let t = TempCache(); defer { t.remove() }
        let s = try RangeServer(ranges: false, sized: sized); defer { s.stop() }
        let sha = s.add(clip)
        s.next(.hold(clip.count / 3), .hold(clip.count / 2))
        let v = shown(t), p = v.p
        p.open(.init(sha: sha, name: "v.mp4"), client: s.client, play: true)
        if sized {
            #expect(await eventually { s.asked.count == 2 })
            try await Task.sleep(for: .milliseconds(300))
            #expect(p.state == .loading)
        } else {
            #expect(await eventually { p.received > 0 })
        }
        s.letGo()
        #expect(await eventually { p.state == .ready && v.layer.isReadyForDisplay && p.player.currentTime().seconds > 0.5 })
        #expect(await eventually { p.downloaded == [0...1] && t.names() == ["\(sha)-v.mp4"] })
        #expect(try Data(contentsOf: t.dir.appendingPathComponent("\(sha)-v.mp4")) == clip)
        #expect(s.asked.count == (sized ? 2 : 1) && s.asked[0] == "", "asked \(s.asked)")
        p.close()
    }

    /// Taken away while it waits: nothing is left running, and its start is kept.
    @Test func closedWhileItWaits() async throws {
        let clip = try await makeClip(indexFirst: true)
        let t = TempCache(); defer { t.remove() }
        let s = try RangeServer(); defer { s.stop() }
        let sha = s.add(clip)
        s.next(.hold(clip.count / 3))
        let v = shown(t), p = v.p
        p.open(.init(sha: sha, name: "v.mp4"), client: s.client, play: true)
        #expect(await eventually { p.waiting })
        p.pause()
        #expect(p.player.timeControlStatus == .paused)
        p.close()
        #expect(p.state == .idle && !p.waiting && p.player.currentItem == nil)
        #expect(await eventually { t.names() == ["\(sha)-v.mp4.part"] })
        #expect(try Data(contentsOf: t.dir.appendingPathComponent("\(sha)-v.mp4.part")) == clip.prefix(clip.count / 3))
    }

    /// The rest won't come: what is here plays first, then it says why; another try goes on from there.
    @Test func playsWhatCameOfALostOne() async throws {
        let clip = try await makeClip(indexFirst: true)
        let t = TempCache(); defer { t.remove() }
        let s = try RangeServer(); defer { s.stop() }
        let d = BlobDownloads(waits: [0.05])
        let sha = s.add(clip), third = clip.count / 3
        s.next(.hold(third))
        let v = shown(t, d), p = v.p
        p.open(.init(sha: sha, name: "v.mp4"), client: s.client, play: true)
        #expect(await eventually { p.state == .ready })
        d.lose(t.cache.path(sha: sha, name: "v.mp4"), BlobDownload.Failure("lost"))
        var last = 0.0
        #expect(await eventually { if p.state == .ready { last = max(last, p.player.currentTime().seconds) }; return p.state == .failed("lost") })
        #expect(last > 0.8 && last < 2.2, "it stopped at \(last)")  // (all that is here, and no clock running on past it)
        #expect(p.player.currentItem == nil && !p.waiting)
        p.tryAgain()
        #expect(await eventually { p.state == .ready && p.player.currentTime().seconds >= last - 0.2 })
        #expect(s.asked == ["", "bytes=\(third)-"])
        p.close()
    }

    @Test func saysWhyItFailed() async throws {
        let t = TempCache(); defer { t.remove() }
        let s = try RangeServer(); defer { s.stop() }
        let v = shown(t), p = v.p
        p.open(.init(sha: String(repeating: "e", count: 64), name: "gone.mp4"), client: s.client, play: true)
        #expect(await eventually { p.state == .failed("The file is no longer on the server.") })
        // one that is no video
        p.open(.init(sha: s.add(blobOf(50_000)), name: "x.mp4"), client: s.client, play: true)
        #expect(await eventually { if case .failed = p.state { true } else { false } })
        #expect(t.names().filter { $0.hasSuffix("x.mp4") }.count == 1)  // (the server's own: kept)
        // a copy damaged on this Mac is fetched again
        let clip = try await makeClip(seconds: 2, indexFirst: true), sha = s.add(clip)
        try blobOf(5000).write(to: t.cache.path(sha: sha, name: "v.mp4"))
        p.open(.init(sha: sha, name: "v.mp4"), client: s.client, play: true)
        #expect(await eventually { p.state == .ready && p.player.currentTime().seconds > 0.5 })
        #expect(try Data(contentsOf: t.cache.path(sha: sha, name: "v.mp4")) == clip)
    }
}
