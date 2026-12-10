import Foundation
import Testing
@testable import Switchboard

/// A server for the chunked routes, scripted per test.
final class FakeUploads: UploadTransport, @unchecked Sendable {
    struct Call: Equatable { var method: String; var path: String; var offset: String?; var bytes: Int }
    private let lock = NSLock()
    private(set) var calls: [Call] = []
    /// The answer to a call, given the calls before it; nil: the server's normal answer.
    var script: (Call, Int) -> (Int, JSON)? = { _, _ in nil }
    var stored: Int64 = 0
    var size: Int64 = 0
    var uploadIDs = 0

    func send(_ method: String, _ path: String, query: [String: String], body: Data?, timeout: TimeInterval,
              progress: (@Sendable (Int64) -> Void)?) async throws -> (Int, JSON) {
        answer(method, path, query: query, body: body)
    }

    private func answer(_ method: String, _ path: String, query: [String: String], body: Data?) -> (Int, JSON) {
        lock.lock(); defer { lock.unlock() }
        let c = Call(method: method, path: path, offset: query["offset"], bytes: body?.count ?? 0)
        calls.append(c)
        if let r = script(c, calls.count) { return r }
        switch method {
        case "POST" where path.hasSuffix("/uploads"):
            uploadIDs += 1; stored = 0
            return (201, ["id": .string(Self.id(uploadIDs)), "offset": 0, "chunk": .number(256 * 1024)])
        case "PATCH":
            guard Int64(query["offset"] ?? "") == stored else { return (409, ["error": "offset mismatch", "offset": .number(Double(stored))]) }
            stored += Int64(c.bytes)
            return (200, ["offset": .number(Double(stored))])
        case "GET": return (200, ["offset": .number(Double(stored))])
        case "POST":
            if stored < size { return (409, ["error": "upload incomplete", "offset": .number(Double(stored))]) }
            return (201, ["sha": .string(String(repeating: "a", count: 64)), "name": "big.bin", "mime": "application/octet-stream", "size": .number(Double(size))])
        case "DELETE": return (204, .null)
        default: return (500, .null)
        }
    }

    static func id(_ n: Int) -> String { "up_" + String(format: "%032x", n) }
    var methods: [String] { lock.lock(); defer { lock.unlock() }; return calls.map(\.method) }
}

@MainActor @Suite struct ChunkedUploadTests {
    static func file(_ size: Int) throws -> URL {
        let u = FileManager.default.temporaryDirectory.appendingPathComponent("sb-up-\(UUID().uuidString).bin")
        try Data(repeating: 7, count: size).write(to: u)
        return u
    }

    func make(_ size: Int, _ server: FakeUploads) throws -> ChunkedUpload {
        server.size = Int64(size)
        let up = ChunkedUpload(threadID: "th_1", url: try Self.file(size), name: "big.bin", size: Int64(size),
                               limits: UploadLimits(maxFile: 4 << 30, maxMessage: 8 << 30, chunk: 256 * 1024, chunked: true)) { server }
        up.delays = [0, 0, 0, 0]; up.later = 0
        return up
    }

    @Test func sendsInChunksThenCompletes() async throws {
        let s = FakeUploads()
        let up = try make(600 * 1024, s)
        guard case .done(let j) = await up.run() else { Issue.record("not done"); return }
        #expect(j["size"].int == 600 * 1024)
        #expect(s.methods == ["POST", "PATCH", "PATCH", "PATCH", "POST"])
        #expect(s.calls.compactMap(\.offset) == ["0", "262144", "524288"])
        #expect(s.calls[3].bytes == 600 * 1024 - 2 * 262144)
        #expect(up.phase == .done)
    }

    @Test func aDropResumesFromTheServersOffset() async throws {
        let s = FakeUploads()
        s.script = { c, n in n == 3 ? (0, .null) : nil }  // the second chunk: no answer
        let up = try make(600 * 1024, s)
        guard case .done = await up.run() else { Issue.record("not done"); return }
        #expect(s.methods == ["POST", "PATCH", "PATCH", "GET", "PATCH", "PATCH", "POST"])
        #expect(s.calls[4].offset == "262144")
    }

    @Test func a503ResumesButA507IsFinal() async throws {
        let s = FakeUploads()
        s.script = { c, n in n == 2 ? (503, ["error": "the upload stalled: no bytes for 120 seconds"]) : nil }
        guard case .done = await (try make(300 * 1024, s)).run() else { Issue.record("not done"); return }

        let t = FakeUploads()
        t.script = { c, _ in c.method == "PATCH" && c.offset == "262144" ? (507, ["error": "not enough disk space on the server"]) : nil }
        let up = try make(600 * 1024, t)
        guard case .failed(let e) = await up.run() else { Issue.record("not failed"); return }
        #expect(e == "Not enough disk space on the server")
        try await Task.sleep(for: .milliseconds(50))
        #expect(t.calls.last == .init(method: "DELETE", path: "/uploads/\(FakeUploads.id(1))", offset: nil, bytes: 0))
        #expect(!t.methods.contains("GET"))
    }

    @Test func a409GoesOnFromTheServersOffset() async throws {
        let s = FakeUploads()
        // the server already has the first chunk (a reply lost on the way)
        s.script = { c, n in
            if n == 2 { s.stored = 262144; return (409, ["error": "offset mismatch", "offset": 262144]) }
            return nil
        }
        guard case .done = await (try make(300 * 1024, s)).run() else { Issue.record("not done"); return }
        #expect(s.methods == ["POST", "PATCH", "PATCH", "POST"])
        #expect(s.calls[2].offset == "262144")
    }

    @Test func a404StartsAgainOnceThenGivesUp() async throws {
        let s = FakeUploads()
        s.script = { c, n in n == 3 ? (404, ["error": "unknown upload"]) : nil }
        guard case .done = await (try make(300 * 1024, s)).run() else { Issue.record("not done"); return }
        #expect(s.methods == ["POST", "PATCH", "PATCH", "POST", "PATCH", "PATCH", "POST"])
        #expect(s.uploadIDs == 2)

        let t = FakeUploads()
        t.script = { c, _ in c.method == "PATCH" ? (404, ["error": "unknown upload"]) : nil }
        guard case .failed(let e) = await (try make(300 * 1024, t)).run() else { Issue.record("not failed"); return }
        #expect(e == "Upload failed")
        #expect(t.uploadIDs == 2)
    }

    @Test func refusalsOnCreate() async throws {
        let s = FakeUploads()
        s.script = { c, _ in c.method == "POST" ? (413, ["error": "file too large (max 4 GB)"]) : nil }
        guard case .failed(let e) = await (try make(1024, s)).run() else { Issue.record("not failed"); return }
        #expect(e == "Too large (max 4 GB)")
        #expect(s.methods == ["POST"])
    }

    @Test func cancelDeletesThePartialUpload() async throws {
        let s = FakeUploads()
        let up = try make(600 * 1024, s)
        s.script = { c, n in
            if n == 3 { Task { @MainActor in up.cancel() } ; return (0, .null) }
            return nil
        }
        guard case .cancelled = await up.run() else { Issue.record("not cancelled"); return }
        try await Task.sleep(for: .milliseconds(50))
        #expect(s.methods.last == "DELETE")
        #expect(!s.methods.contains("GET"))
    }

    @Test func limitsFromTheProbe() {
        #expect(UploadLimits.from(status: 404, json: .null) == .older)
        let l = UploadLimits.from(status: 200, json: ["max_file": 4294967296, "max_message": 8589934592, "max_files": 10, "chunk": 8388608])
        #expect(l.chunked && l.maxFile == 4 << 30 && l.maxMessage == 8 << 30 && l.chunk == 8 << 20)
        #expect(UploadLimits.from(status: 200, json: ["max_file": 100, "max_message": 200]) == .older)  // (below 20 MB: not a real answer)
    }

    @Test func words() {
        #expect(UploadText.limit(4 << 30) == "4 GB")
        #expect(UploadText.limit(20 << 20) == "20 MB")
        #expect(UploadText.fileSize(412 << 20) == "412 MB")
        #expect(UploadText.fileSize(Int64(1.2 * Double(1 << 30))) == "1.2 GB")
        #expect(UploadText.timeLeft(-1) == "")
        #expect(UploadText.timeLeft(30) == "less than a minute left")
        #expect(UploadText.timeLeft(125) == "about 2 min left")
        #expect(UploadText.timeLeft(3600 + 600) == "about 1 h 10 min left")
        #expect(UploadText.note(phase: .sending, sent: 412 << 20, size: Int64(1.2 * Double(1 << 30)), eta: 120)
            == "Uploading… 33% · 412 MB of 1.2 GB · about 2 min left")
        #expect(UploadText.note(phase: .waiting, sent: 0, size: 1, eta: -1) == "Waiting for the connection…")
    }

    @Test func timeLeftAfterFiveSeconds() {
        var r = UploadRate()
        r.sample(0, at: 0)
        r.sample(10 << 20, at: 2)
        #expect(r.secondsLeft(size: 100 << 20, now: 2) == -1)
        r.sample(30 << 20, at: 6)
        #expect(r.secondsLeft(size: 100 << 20, now: 6) == 14)  // 70 MB at 5 MB/s
    }

    @Test func refusalsWhenAdding() {
        let older = UploadLimits.older
        #expect(ChatSession.refusal(size: 21 << 20, others: [], limits: older) == "This server takes files up to 20 MB. Update the server to send larger ones.")
        let big = UploadLimits(maxFile: 4 << 30, maxMessage: 8 << 30, chunked: true)
        #expect(ChatSession.refusal(size: 21 << 20, others: [], limits: big) == "")
        #expect(ChatSession.refusal(size: 5 << 30, others: [], limits: big) == "Too large (max 4 GB)")
        let other = PendingFile(name: "a", path: nil, size: 4 << 30, mime: "")
        #expect(ChatSession.refusal(size: (4 << 30) + 1, others: [other], limits: UploadLimits(maxFile: 5 << 30, maxMessage: 8 << 30, chunked: true))
            == "Too much for one message (max 8 GB in all)")
        #expect(ChatSession.refusal(size: 0, others: [], limits: big) == "The file is empty")
    }
}
