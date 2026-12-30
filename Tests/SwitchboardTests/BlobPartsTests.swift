import CryptoKit
import Foundation
import Testing
@testable import Switchboard

/// Bytes that differ along the file.
func blobOf(_ size: Int) -> Data { Data((0..<size).map { UInt8(truncatingIfNeeded: $0 &* 7 &+ $0 / 300) }) }

/// A player's way with a file on its way: it reads on, waiting for what isn't here.
final class PartsReader: @unchecked Sendable {
    let parts: BlobParts
    init(_ p: BlobParts) { parts = p; p.attach(self) {} }
    func leave() { parts.unwait(self); parts.detach(self) }
    func read(_ at: Int64, _ n: Int, seconds: Double = 10) async -> Data {
        var got = Data()
        let until = Date().addingTimeInterval(seconds)
        while got.count < n, Date() < until {
            let here = at + Int64(got.count)
            if let t = parts.total, here >= t { break }
            if let d = parts.read(at: here, max: n - got.count) { parts.unwait(self); got += d } else {
                parts.wait(self, at: here)
                try? await Task.sleep(for: .milliseconds(5))
            }
        }
        parts.unwait(self)
        return got
    }
}

/// The desktop's BlobParts and the download that feeds it (tests/video_tests.cpp: blobFetchResumes,
/// blobStreamJumpsAhead, blobStreamSurvivesADrop, blobPutAsideKeepsItsStart, blobLostKeepsWhatAPlayerReads,
/// blobTriesRunOutWithoutProgress, blobServerWithoutRanges, attachmentCacheHasALimit).
struct BlobPartsTests {
    let quick = BlobDownloads(waits: [0.05, 0.05, 0.05, 0.05])

    @Test func spans() {
        var s = ByteSpans()
        s.insert(0..<100); s.insert(200..<300); s.insert(500..<600)
        #expect(s.spans == [0..<100, 200..<300, 500..<600] && s.count == 300)
        #expect(s.missing(0) == 100 && s.missing(150) == 150 && s.missing(250) == 300)
        #expect(s.next(50) == 50 && s.next(100) == 200 && s.next(600) == nil)
        s.insert(100..<200)                       // touching both
        #expect(s.spans == [0..<300, 500..<600])
        s.insert(250..<550)
        #expect(s.spans == [0..<600])
        s.insert(700..<700)
        #expect(s.spans.count == 1)
        // one under 1% of the file (its index at the end) isn't shown
        var t = ByteSpans()
        t.insert(0..<5000); t.insert(9950..<10000)
        #expect(t.fractions(of: 10000) == [0...0.5] && t.fractions(of: 0).isEmpty)
    }

    @Test func ranges() {
        #expect(BlobDownload.range("bytes 5-9/100")! == (5, 100))
        #expect(BlobDownload.range("bytes */100")! == (nil, 100))
        #expect(BlobDownload.range("bytes 5-/100") == nil && BlobDownload.range("5-9/100") == nil && BlobDownload.range("bytes 5-9/*") == nil && BlobDownload.range(nil) == nil)
    }

    @Test func progressText() {
        #expect(BlobDownload.progressText(1_258_291, of: 5_138_022) == "1.2 of 4.9 MB")
        #expect(BlobDownload.progressText(1 << 20, of: 40 << 20) == "1.0 of 40.0 MB")
        #expect(BlobDownload.progressText(300 << 20, of: 3 << 30) == "0.3 of 3.0 GB")
        #expect(BlobDownload.progressText(2048, of: 10240) == "2 of 10 KB")
        #expect(BlobDownload.progressText(9, of: 0) == "" && BlobDownload.progressText(20, of: 10) == "10 of 10 bytes")
    }

    private func stream(_ d: BlobDownloads, _ sha: String, _ t: TempCache, _ c: APIClient) async -> (parts: BlobParts, id: UUID, result: Box) {
        let id = UUID(), box = Box()
        let parts = await withCheckedContinuation { cont in
            d.fetch(sha: sha, to: t.cache.path(sha: sha, name: "v.mp4"), size: 0, client: c,
                    .init(id: id, streams: true, done: { box.set($0) }), streaming: { cont.resume(returning: $0) })
        }
        return (parts, id, box)
    }
    final class Box: @unchecked Sendable {
        private let lock = NSLock(); private var v: Result<URL, Error>?
        func set(_ r: Result<URL, Error>) { lock.withLock { v = r } }
        var value: Result<URL, Error>? { lock.withLock { v } }
        var file: URL? { try? value?.get() }
        var error: String? { if case .failure(let e) = value { return e.localizedDescription }; return nil }
    }

    /// Read while it comes: what is here at once, a jump ahead fetched first, then the gap.
    @Test func aJumpGoesFirst() async throws {
        let t = TempCache(); defer { t.remove() }
        let s = try RangeServer(); defer { s.stop() }
        let body = blobOf(3 << 20), sha = s.add(body), path = t.cache.path(sha: sha, name: "v.mp4")
        try Data("junk".utf8).write(to: path.appendingPathExtension("sparse"))  // (the app ended in the middle of one)
        s.next(.hold(300 * 1024), .hold(100 * 1024))
        let (parts, _, got) = await stream(quick, sha, t, s.client)
        await eventually { parts.received == 300 * 1024 }
        #expect(parts.total == 3 << 20 && !FileManager.default.fileExists(atPath: path.path + ".sparse"))
        let r = PartsReader(parts)
        #expect(await r.read(0, 200 * 1024) == body.prefix(200 * 1024))
        #expect(s.asked == [""])
        #expect(await r.read(2_500_000, 1000) == body.subdata(in: 2_500_000..<2_501_000))
        #expect(s.asked == ["", "bytes=2500000-"])
        #expect(t.names() == ["\(sha)-v.mp4.sparse"])  // (it has a gap: nothing to go on from)
        await eventually { parts.received == 400 * 1024 }
        #expect(parts.fractions.count == 2)
        s.letGo()
        #expect(await eventually { got.file != nil })
        #expect(try Data(contentsOf: path) == body && t.names() == ["\(sha)-v.mp4"])
        // the gap alone was asked for afterwards
        #expect(s.asked.last == "bytes=\(300 * 1024)-2499999")
        #expect(await r.read(Int64(body.count) - 100, 1000) == body.suffix(100))  // (it reads on from the same file)
    }

    /// A drop while a video plays: the download goes on by itself. One the server refuses is final.
    @Test func aDropGoesOn() async throws {
        let t = TempCache(); defer { t.remove() }
        let s = try RangeServer(); defer { s.stop() }
        let body = blobOf(900 * 1024), sha = s.add(body)
        s.next(.cut(300 * 1024), .cut(200 * 1024))
        let (parts, _, got) = await stream(quick, sha, t, s.client)
        let r = PartsReader(parts)
        #expect(await r.read(400 * 1024, 1000) == body.subdata(in: 400 * 1024..<400 * 1024 + 1000))
        #expect(await eventually { got.file != nil })
        #expect(try Data(contentsOf: got.file!) == body)

        let before = s.asked.count
        let gone = await stream(quick, String(repeating: "f", count: 64), t, s.client)
        #expect(await eventually { gone.result.error != nil })
        #expect(gone.result.error == "The file is no longer on the server." && s.asked.count == before + 1)
    }

    /// Nobody waits any more, with a gap in what came: its first part is kept, and the next goes on from it.
    @Test func putAsideKeepsItsStart() async throws {
        let t = TempCache(); defer { t.remove() }
        let s = try RangeServer(); defer { s.stop() }
        let body = blobOf(2 << 20), sha = s.add(body), part = t.cache.path(sha: sha, name: "v.mp4").path + ".part"
        s.next(.hold(300 * 1024), .hold(50 * 1024))
        let (parts, id, got) = await stream(quick, sha, t, s.client)
        await eventually { parts.received == 300 * 1024 }
        let r = PartsReader(parts)
        _ = await r.read(1_500_000, 1000)
        await eventually { parts.received == 350 * 1024 }
        r.leave()
        quick.cancel(id)
        #expect(await eventually { got.value != nil })
        #expect(got.value.map { if case .failure(let e) = $0 { e is CancellationError } else { false } } == true)
        #expect(FileManager.default.contents(atPath: part) == body.prefix(300 * 1024) && t.names().count == 1)
        let file = try await BlobDownload.file(sha: sha, name: "v.mp4", client: s.client, cache: t.cache, downloads: quick)
        #expect(s.asked.last == "bytes=\(300 * 1024)-")
        #expect(try Data(contentsOf: file) == body)
    }

    /// The rest won't come, with a gap in what did, while a player has it: it reads on past the gap, and
    /// another download goes on from the first part beside it.
    @Test func aLostOneIsStillRead() async throws {
        let t = TempCache(); defer { t.remove() }
        let s = try RangeServer(); defer { s.stop() }
        let body = blobOf(2 << 20), sha = s.add(body), path = t.cache.path(sha: sha, name: "v.mp4")
        s.next(.hold(300 * 1024), .hold(50 * 1024))
        let (parts, _, got) = await stream(quick, sha, t, s.client)
        await eventually { parts.received == 300 * 1024 }
        let r = PartsReader(parts)
        _ = await r.read(1_500_000, 1000)
        await eventually { parts.received == 350 * 1024 }
        quick.lose(path, BlobDownload.Failure("lost"))
        #expect(got.error == "lost")
        let past = body.subdata(in: 1_520_000..<1_521_000)
        #expect(await r.read(1_520_000, 1000) == past)
        let file = try await BlobDownload.file(sha: sha, name: "v.mp4", client: s.client, cache: t.cache, downloads: quick)
        #expect(s.asked.last == "bytes=\(300 * 1024)-")
        #expect(try Data(contentsOf: file) == body)
        #expect(await r.read(1_520_000, 1000) == past)
        r.leave()
        #expect(t.names() == ["\(sha)-v.mp4"])
    }

    /// A server that ignores Range and a line that drops at the same place: the tries run out, though
    /// each brings bytes (the same ones).
    @Test func triesRunOutWithoutProgress() async throws {
        let t = TempCache(); defer { t.remove() }
        let s = try RangeServer(ranges: false); defer { s.stop() }
        let sha = s.add(blobOf(900 * 1024))
        s.next(.cut(300 * 1024), .cut(300 * 1024), .cut(300 * 1024), .cut(300 * 1024), .cut(300 * 1024), .whole)
        await #expect(throws: (any Error).self) {
            try await BlobDownload.file(sha: sha, name: "v.mp4", client: s.client, cache: t.cache, downloads: quick)
        }
        #expect(s.asked.count == 5)
    }

    /// A server without ranges: the file comes whole, from its start; a read far ahead waits for it.
    @Test func noRanges() async throws {
        let t = TempCache(); defer { t.remove() }
        let s = try RangeServer(ranges: false); defer { s.stop() }
        let body = blobOf(2 << 20), sha = s.add(body)
        s.next(.hold(300 * 1024))
        let (parts, _, got) = await stream(quick, sha, t, s.client)
        await eventually { parts.received == 300 * 1024 }
        let r = PartsReader(parts)
        #expect(await r.read(1_500_000, 1000) == body.subdata(in: 1_500_000..<1_501_000))
        #expect(await eventually { got.file != nil })
        #expect(try Data(contentsOf: got.file!) == body && s.asked.count == 2)
    }

    /// A server that never says the size, and a part that was whole already when the app ended.
    @Test func sizeUnknownAndWholePart() async throws {
        let t = TempCache(); defer { t.remove() }
        let body = blobOf(100 * 1024)
        let quiet = try RangeServer(ranges: false, sized: false); defer { quiet.stop() }
        let file = try await BlobDownload.file(sha: quiet.add(body), name: "a", client: quiet.client, cache: t.cache, downloads: quick)
        #expect(try Data(contentsOf: file) == body)
        let s = try RangeServer(); defer { s.stop() }
        let sha = s.add(body), path = t.cache.path(sha: sha, name: "b")
        try body.write(to: path.appendingPathExtension("part"))
        #expect(try await BlobDownload.file(sha: sha, name: "b", client: s.client, cache: t.cache, downloads: quick) == path)
        #expect(s.asked == ["bytes=\(body.count)-"])
        // a longer one than the file, or another file's: from the start
        let c = t.cache.path(sha: sha, name: "c")
        try (body + body).write(to: c.appendingPathExtension("part"))
        #expect(try Data(contentsOf: await BlobDownload.file(sha: sha, name: "c", client: s.client, cache: t.cache, downloads: quick)) == body)
    }

    /// What came isn't the file asked for: nothing of it stays.
    @Test func damagedOnItsWay() async throws {
        let t = TempCache(); defer { t.remove() }
        let s = try RangeServer(); defer { s.stop() }
        let sha = String(repeating: "a", count: 64)
        s.put(sha, blobOf(5000))
        await #expect(throws: BlobDownload.Failure.self) {
            try await BlobDownload.file(sha: sha, name: "x", client: s.client, cache: t.cache, downloads: quick)
        }
        #expect(t.names().isEmpty)
        await #expect(throws: BlobDownload.Failure.self) { try await BlobDownload.file(sha: "../x", name: "x", client: s.client, cache: t.cache, downloads: quick) }
        #expect(s.asked.count == 1)
    }

    /// The last to go stops it; a new one starts afresh, from what came. Each hears how far it is.
    @Test func theLastOneStopsIt() async throws {
        let t = TempCache(); defer { t.remove() }
        let s = try RangeServer(); defer { s.stop() }
        let body = blobOf(900 * 1024), sha = s.add(body), client = s.client, cache = t.cache, quick = quick
        s.next(.hold(300 * 1024))
        let a = Seen(), b = Seen()
        let one = Task { try await BlobDownload.file(sha: sha, name: "x", client: client, cache: cache, downloads: quick) { d, _ in a.add(d) } }
        #expect(await eventually { a.last > 0 })
        try await Task.sleep(for: .milliseconds(200))
        one.cancel()
        await #expect(throws: CancellationError.self) { try await one.value }
        let two = Task { try await BlobDownload.file(sha: sha, name: "x", client: client, cache: cache, downloads: quick) { d, _ in a.add(d) } }
        let three = Task { try await BlobDownload.file(sha: sha, name: "x", client: client, cache: cache, downloads: quick) { d, _ in b.add(d) } }
        #expect(try Data(contentsOf: await two.value) == body)
        _ = try await three.value
        #expect(s.asked == ["", "bytes=\(300 * 1024)-"] && a.last == Int64(body.count))
    }
    final class Seen: @unchecked Sendable {
        private let lock = NSLock(); private var v: Int64 = 0
        func add(_ d: Int64) { lock.withLock { v = d } }
        var last: Int64 { lock.withLock { v } }
    }

    /// Everyone who asks meanwhile shares one download, and one who goes doesn't stop the others'.
    @Test func oneDownloadForAll() async throws {
        let t = TempCache(); defer { t.remove() }
        let s = try RangeServer(); defer { s.stop() }
        let body = blobOf(900 * 1024), sha = s.add(body), client = s.client
        s.next(.hold(300 * 1024))
        let cache = t.cache, quick = quick
        let ask = { @Sendable in try await BlobDownload.file(sha: sha, name: "picture", client: client, cache: cache, downloads: quick) }
        let one = Task { try await ask() }, two = Task { try await ask() }, three = Task { try await ask() }
        await eventually { s.asked.count == 1 }
        try await Task.sleep(for: .milliseconds(100))
        two.cancel()
        await #expect(throws: CancellationError.self) { try await two.value }
        s.letGo()
        #expect(try await one.value == three.value)
        #expect(s.asked.count == 1)
        #expect(try await ask() == one.value && s.asked.count == 1)  // (from the cache)
    }

    // MARK: The cache

    @Test func cacheRules() async throws {
        let t = TempCache(); defer { t.remove() }
        let mode = try FileManager.default.attributesOfItem(atPath: t.dir.path)[.posixPermissions] as? Int
        #expect(mode == 0o700)
        let sha = String(repeating: "b", count: 64)
        #expect(t.cache.path(sha: sha, name: "a b/ü.png").lastPathComponent == sha + "-a_b__.png")
        #expect(t.cache.path(sha: sha, name: String(repeating: "x", count: 200) + ".mp4").lastPathComponent.count == 65 + 80)
        func put(_ name: String, _ days: Double) throws {
            var u = t.dir.appendingPathComponent(name)
            try Data(repeating: 1, count: 1000).write(to: u)
            var v = URLResourceValues()
            v.contentAccessDate = Date().addingTimeInterval(-days * 86400)
            v.contentModificationDate = v.contentAccessDate
            try u.setResourceValues(v)
        }
        try put("old", 20); try put("third", 3); try put("first", 1); try put("second", 2)
        await t.cache.prune()
        #expect(t.names() == ["first", "second", "third"])
        await t.cache.prune(most: 2500)
        #expect(t.names() == ["first", "second"])
        // used again: kept
        try put("old", 20)
        #expect(t.cache.touch(t.dir.appendingPathComponent("old")) && !t.cache.touch(t.dir.appendingPathComponent("none")))
        await t.cache.prune()
        #expect(t.names().contains("old"))
    }

    /// A copy damaged on this Mac goes; the server's own damaged file stays.
    @Test func damagedCopies() throws {
        let t = TempCache(); defer { t.remove() }
        let d = blobOf(3000)
        let real = t.cache.path(sha: SHA256.hash(data: d).map { String(format: "%02x", $0) }.joined(), name: "picture")
        try d.write(to: real)
        #expect(!t.cache.dropDamaged(real) && FileManager.default.fileExists(atPath: real.path))
        try d.prefix(100).write(to: real)
        #expect(t.cache.dropDamaged(real) && !FileManager.default.fileExists(atPath: real.path))
    }
}
