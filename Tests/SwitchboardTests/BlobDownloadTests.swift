import CryptoKit
import Foundation
import Network
import Testing
@testable import Switchboard

/// A tiny HTTP server on 127.0.0.1 for the blob download: each request gets the answer `reply`
/// picks (by its number and its Range start).
final class TestBlobServer: @unchecked Sendable {
    enum Reply { case hang, send(status: Int, headers: [String: String], body: Data, cutAfter: Int?) }
    let listener: NWListener
    let queue = DispatchQueue(label: "test-blob-server")
    private let lock = NSLock()
    private var _requests: [Int64?] = []  // each request's Range start
    var requests: [Int64?] { lock.lock(); defer { lock.unlock() }; return _requests }
    let reply: @Sendable (Int, Int64?) -> Reply
    private var connections: [NWConnection] = []

    init(reply: @escaping @Sendable (Int, Int64?) -> Reply) throws {
        self.reply = reply
        listener = try NWListener(using: .tcp, on: .any)
        listener.newConnectionHandler = { [weak self] c in self?.accept(c) }
        let ready = DispatchSemaphore(value: 0)
        listener.stateUpdateHandler = { if case .ready = $0 { ready.signal() } }
        listener.start(queue: queue)
        _ = ready.wait(timeout: .now() + 5)
    }

    var port: Int { Int(listener.port?.rawValue ?? 0) }
    var base: URL { URL(string: "http://127.0.0.1:\(port)/api/v1")! }

    func stop() {
        listener.cancel()
        lock.lock(); let cs = connections; lock.unlock()
        cs.forEach { $0.cancel() }
    }

    private func accept(_ c: NWConnection) {
        lock.lock(); connections.append(c); lock.unlock()
        c.start(queue: queue)
        read(c, Data())
    }

    private func read(_ c: NWConnection, _ have: Data) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] d, _, done, err in
            guard let self else { return }
            var buf = have
            if let d { buf.append(d) }
            guard let end = buf.range(of: Data("\r\n\r\n".utf8)) else {
                if !done && err == nil { self.read(c, buf) }
                return
            }
            let head = String(decoding: buf[..<end.lowerBound], as: UTF8.self)
            var start: Int64? = nil
            for line in head.split(separator: "\r\n") where line.lowercased().hasPrefix("range: bytes=") {
                start = Int64(line.dropFirst("range: bytes=".count).split(separator: "-").first ?? "")
            }
            self.lock.lock(); self._requests.append(start); let n = self._requests.count; self.lock.unlock()
            switch self.reply(n, start) {
            case .hang: break
            case .send(let status, let headers, let body, let cut):
                var h = "HTTP/1.1 \(status) X\r\nContent-Length: \(body.count)\r\nConnection: close\r\n"
                for (k, v) in headers { h += "\(k): \(v)\r\n" }
                h += "\r\n"
                var out = Data(h.utf8)
                out.append(body.prefix(cut ?? body.count))
                c.send(content: out, completion: .contentProcessed { _ in
                    if cut != nil { c.cancel() }  // the connection drops part-way
                })
            }
        }
    }
}

@Suite(.serialized) struct BlobDownloadTests {
    static let body: Data = Data((0..<300_000).map { UInt8($0 % 251) })
    static var sha: String { SHA256.hash(data: body).map { String(format: "%02x", $0) }.joined() }

    static func part() -> URL { FileManager.default.temporaryDirectory.appendingPathComponent("blob-\(UUID().uuidString).part") }

    /// The app dropping its requests (a route change) is a drop: the caller hears a lost
    /// connection, never a cancel it didn't ask for.
    @Test func theAppsOwnCancelIsADrop() async throws {
        let server = try TestBlobServer { _, _ in .hang }
        defer { server.stop() }
        let client = APIClient(base: server.base)
        let part = Self.part()
        defer { try? FileManager.default.removeItem(at: part) }
        let t = Task { try await client.fetchBlob(Self.sha, to: part, size: Int64(Self.body.count)) { _, _ in } }
        for _ in 0..<100 where server.requests.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        #expect(server.requests.count == 1)
        client.abortAll()
        do {
            try await t.value
            Issue.record("it should have failed")
        } catch is CancellationError {
            Issue.record("an app-side abort came back as a cancel")
        } catch let e as URLError {
            #expect(e.code == .networkConnectionLost)
        }
    }

    /// A caller already gone when the request would start: nothing is asked.
    @Test func aCancelBeforeTheRequestStartsHolds() async throws {
        let server = try TestBlobServer { _, _ in .hang }
        defer { server.stop() }
        let client = APIClient(base: server.base)
        let part = Self.part()
        defer { try? FileManager.default.removeItem(at: part) }
        let t = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            try await client.fetchBlob(Self.sha, to: part, size: Int64(Self.body.count)) { _, _ in }
        }
        await #expect(throws: CancellationError.self) { try await t.value }
        try await Task.sleep(for: .milliseconds(300))
        #expect(server.requests.isEmpty)
    }

    /// A drop part-way: the next try asks from the offset and the file comes out whole.
    @Test func aDropResumesFromTheOffset() async throws {
        let body = Self.body
        let server = try TestBlobServer { n, start in
            if n == 1 { return .send(status: 200, headers: [:], body: body, cutAfter: 120_000) }
            let from = Int(start ?? 0)
            return .send(status: 206, headers: ["Content-Range": "bytes \(from)-\(body.count - 1)/\(body.count)"],
                         body: body.subdata(in: from..<body.count), cutAfter: nil)
        }
        defer { server.stop() }
        let client = APIClient(base: server.base)
        let name = "test-\(UUID().uuidString).bin"
        let url = try await BlobDownload.file(sha: Self.sha, name: name, size: Int64(body.count), client: client)
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(try Data(contentsOf: url) == body)
        #expect(server.requests.count == 2)
        let resumedFrom = try #require(server.requests[1])
        #expect(resumedFrom > 0 && resumedFrom <= 120_000)
    }

    /// A server that ignores Range (200 again) starts the file over, and it still comes out whole.
    @Test func aTwoHundredStartsOver() async throws {
        let body = Self.body
        let server = try TestBlobServer { n, _ in
            .send(status: 200, headers: [:], body: body, cutAfter: n == 1 ? 50_000 : nil)
        }
        defer { server.stop() }
        let client = APIClient(base: server.base)
        let url = try await BlobDownload.file(sha: Self.sha, name: "test-\(UUID().uuidString).bin", size: Int64(body.count), client: client)
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(try Data(contentsOf: url) == body)
    }
}
