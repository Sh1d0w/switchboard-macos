import Foundation
import Testing
@testable import Switchboard

@Suite struct VideoNotesTests {
    static func fixture(_ ext: String) throws -> Data {
        let u = try #require(Bundle.module.url(forResource: "video-notes", withExtension: ext, subdirectory: "Fixtures/video-notes"))
        return try Data(contentsOf: u)
    }

    static let meta = VideoReview.Meta(artifact: "ar_a7f3c210d4", version: 3, title: "Thank you, Wikimedia India",
                                       duration: 84.633, width: 1920, height: 1080, fps: 30)

    /// The fixture's notes as the viewer would have them: times off the frame grid, marks unrounded.
    static let notes: [VideoNote] = [
        VideoNote(at: 19.61, mark: "area", area: [0.8191, 0.0442, 0.15204, 0.1061], text: "  Circle this button when I say \"deploy button\"\n"),
        VideoNote(at: 38.004, to: 53, text: "Add the pricing slide here, keep me in the corner"),
        VideoNote(at: 34.6, mark: "point", point: [0.6104, 0.4], text: "Arrow to the status pill when it turns green"),
        VideoNote(at: 5.04, mark: "area", area: [0.05, 0.72, 0.4, 0.12], text: "The caption says Mehdad, it's Mehrdad.\r\nSame at 1:02."),
        VideoNote(at: 61.49, to: 62.37, mark: "point", point: [0.5, 0.3333], text: "Blur the café's sign here"),
        VideoNote(at: 70, text: "   "),  // empty: left out
    ]

    @Test func fileMatchesTheFixture() throws {
        let clean = VideoReview.clean(Self.notes, duration: Self.meta.duration, fps: Self.meta.fps)
        #expect(clean.count == 5)
        let mine = VideoReview.notesJSON(Self.meta, clean)
        let theirs = try Self.fixture("sbnotes.json")
        #expect(String(decoding: mine, as: UTF8.self) == String(decoding: theirs, as: UTF8.self))
        #expect(mine == theirs)
    }

    @Test func messageMatchesTheFixture() throws {
        let clean = VideoReview.clean(Self.notes, duration: Self.meta.duration, fps: Self.meta.fps)
        let mine = VideoReview.message(Self.meta, clean)
        let theirs = String(decoding: try Self.fixture("txt"), as: UTF8.self)
        #expect(mine == theirs)
    }

    @Test func clocksAndNames() {
        #expect(VideoReview.clock(5.033) == "0:05.0")
        #expect(VideoReview.clock(62.367) == "1:02.4")
        #expect(VideoReview.clock(3599.96) == "1:00:00")
        #expect(VideoReview.clock(3725.4) == "1:02:05")
        #expect(VideoReview.fileName("ar_a7f3c210d4", version: 3) == "review-a7f3c210-v3.sbnotes.json")
        #expect(VideoReview.num(38000) == "38" && VideoReview.num(44) == "0.044" && VideoReview.num(19600) == "19.6")
    }

    @Test func clampsAndDropsBadMarks() {
        let c = VideoReview.clean(VideoNote(at: 99, to: 5, mark: "area", area: [0.9, -0.2, 0.5, 2], text: "x"), n: 1, duration: 10, fps: 25)
        #expect(c.at == 10000 && c.to == nil && c.area == [900, 0, 100, 1000])
        let p = VideoReview.clean(VideoNote(at: 1, mark: "point", point: [Double.nan, 0.5], text: "x"), n: 1, duration: 10, fps: 25)
        #expect(p.mark == nil && p.point == nil)
        #expect(VideoReview.str("a\u{1}b") == "\"a\\u0001b\"")
        #expect(VideoReview.link(title: "A [draft]\n  title", id: "ar_1") == "[A (draft) title](artifact:ar_1)")
    }
}

@Suite struct VideoChipTests {
    @Test func readsTheReviewLine() throws {
        let clean = VideoReview.clean(VideoNotesTests.notes, duration: 84.633, fps: 30)
        let r = try #require(VideoReview.reviewLine(VideoReview.message(VideoNotesTests.meta, clean)))
        #expect(r.id == "ar_a7f3c210d4" && r.version == 3 && r.count == 5)
        #expect(VideoReview.isNotesFile("review-a7f3c210-v3.sbnotes.json", version: 3))
        #expect(!VideoReview.isNotesFile("review-a7f3c210-v2.sbnotes.json", version: 3))
        #expect(VideoReview.reviewLine("hello") == nil)
    }

    @Test func manifestParses() throws {
        let sha = String(repeating: "a", count: 64)
        let m = try #require(VideoManifest.parse(#"{"sbvideo":1,"duration":12,"width":1920,"height":1080,"fps":30,"review":{"sha":"\#(sha)","size":10,"width":1280,"height":720},"poster":{"sha":"\#(sha)","w":1280,"h":720,"at":1},"changes":[{"n":1,"status":"done","at":2,"text":"x"}]}"#))
        #expect(m.fps == 30 && m.changes.count == 1 && m.file == nil)
        #expect(VideoManifest.parse(#"{"sbvideo":1,"duration":0}"#) == nil)
        #expect(VideoManifest.parse("not json") == nil)
        #expect(VideoManifest.length(84.6) == "1:25" && VideoManifest.length(3725) == "1:02:05")
    }
}

@Suite struct BlobDownloadSharingTests {
    final class Box: @unchecked Sendable { var n = 0; var seen: [Int64] = []; let lock = NSLock()
        func add(_ v: Int64) { lock.lock(); seen.append(v); lock.unlock() } }

    /// A download that reports once and then waits to be cancelled (or for `gate`).
    static func slow(_ started: Box, _ gate: AsyncStream<Void>) -> (@escaping BlobDownload.Inflight.Progress, Task<URL, Error>?) -> Task<URL, Error> {
        { fanout, _ in
            started.n += 1
            return Task {
                fanout(5, 10)
                for await _ in gate { break }
                try Task.checkCancellation()
                return URL(fileURLWithPath: "/tmp/x")
            }
        }
    }

    @Test func oneCallerLeavingDoesNotCancelTheOther() async throws {
        let inflight = BlobDownload.Inflight()
        let started = Box(), a = Box(), b = Box()
        let (gate, open) = AsyncStream<Void>.makeStream()
        let ida = UUID(), idb = UUID()
        let t1 = inflight.join("s", ida, { d, _ in a.add(d) }, start: Self.slow(started, gate))
        let t2 = inflight.join("s", idb, { d, _ in b.add(d) }, start: Self.slow(started, gate))
        #expect(t1 == t2 && started.n == 1)
        inflight.leave("s", ida, cancel: true)  // the viewer closes
        #expect(!t1.isCancelled)
        open.yield(())
        let u = try await t2.value
        #expect(u.path == "/tmp/x")
    }

    @Test func lastCallerLeavingCancelsAndANewOneStartsAfresh() async throws {
        let inflight = BlobDownload.Inflight()
        let started = Box()
        let (gate, _) = AsyncStream<Void>.makeStream()
        let id = UUID()
        let t1 = inflight.join("s", id, { _, _ in }, start: Self.slow(started, gate))
        inflight.leave("s", id, cancel: true)
        #expect(t1.isCancelled)
        let (gate2, open2) = AsyncStream<Void>.makeStream()
        let t2 = inflight.join("s", UUID(), { _, _ in }, start: Self.slow(started, gate2))
        #expect(t2 != t1 && started.n == 2)
        open2.yield(())
        _ = try await t2.value
    }

    @Test func everyCallerHearsProgress() async throws {
        let inflight = BlobDownload.Inflight()
        let a = Box(), b = Box()
        let (gate, open) = AsyncStream<Void>.makeStream()
        let start: (@escaping BlobDownload.Inflight.Progress, Task<URL, Error>?) -> Task<URL, Error> = { fanout, _ in
            Task {
                for await _ in gate { break }  // reports only once both have joined
                fanout(7, 10)
                return URL(fileURLWithPath: "/tmp/x")
            }
        }
        let t = inflight.join("s", UUID(), { d, _ in a.add(d) }, start: start)
        _ = inflight.join("s", UUID(), { d, _ in b.add(d) }, start: start)
        open.yield(())
        _ = try await t.value
        #expect(a.seen == [7] && b.seen == [7])
    }
}

@MainActor @Suite struct VideoNotesStoreTests {
    @Test func notesAddedDuringASendStay() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("vn-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = VideoNotesStore(dir: dir)
        let a = VideoNote(at: 1, text: "a"), b = VideoNote(at: 2, text: "b")
        store.setDrafts("ar_1", version: 3, [a, b])
        let sending = store.drafts("ar_1", version: 3)
        // meanwhile: b changed, c added
        var b2 = b; b2.text = "b, better"
        let c = VideoNote(at: 3, text: "c")
        store.setDrafts("ar_1", version: 3, [a, b2, c])
        store.markSent("ar_1", version: 3, notes: sending)
        #expect(store.drafts("ar_1", version: 3).map(\.text) == ["b, better", "c"])
        #expect(store.entry("ar_1").sent.count == 1 && store.entry("ar_1").sent[0].notes.map(\.text) == ["a", "b"])
        // kept on disk
        let again = VideoNotesStore(dir: dir)
        #expect(again.drafts("ar_1", version: 3).count == 2)
        // typing kept per version, gone with the artifact
        store.setTyping("ar_1", version: 3, "half")
        #expect(VideoNotesStore(dir: dir).typing("ar_1", version: 3) == "half")
        store.forget("ar_1")
        #expect(VideoNotesStore(dir: dir).waiting("ar_1") == 0)
    }
}
