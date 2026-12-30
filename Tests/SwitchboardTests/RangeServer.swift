import CryptoKit
import Foundation
import Network
@testable import Switchboard

/// The server's blobs on 127.0.0.1, as a download meets them: ranges honoured (or ignored), and each
/// request in turn answered whole, cut off part-way, or held part-way until `letGo`.
final class RangeServer: @unchecked Sendable {
    enum Step { case whole, cut(Int), hold(Int), status(Int) }
    private let listener: NWListener
    private let queue = DispatchQueue(label: "test-range-server")
    private let lock = NSLock()
    private var blobs: [String: Data] = [:]
    private var steps: [Step] = []
    private var _asked: [String] = []
    private var held: [(NWConnection, Data)] = []
    private var connections: [NWConnection] = []
    private let ranges: Bool, sized: Bool

    init(ranges: Bool = true, sized: Bool = true) throws {
        self.ranges = ranges; self.sized = sized
        listener = try NWListener(using: .tcp, on: .any)
        listener.newConnectionHandler = { [weak self] c in self?.accept(c) }
        let ready = DispatchSemaphore(value: 0)
        listener.stateUpdateHandler = { if case .ready = $0 { ready.signal() } }
        listener.start(queue: queue)
        _ = ready.wait(timeout: .now() + 5)
    }
    deinit { listener.cancel() }

    var client: APIClient { APIClient(base: URL(string: "http://127.0.0.1:\(listener.port?.rawValue ?? 0)/api/v1")!) }
    /// Each request's Range header ("" without one).
    var asked: [String] { lock.withLock { _asked } }

    func add(_ d: Data) -> String {
        let sha = SHA256.hash(data: d).map { String(format: "%02x", $0) }.joined()
        put(sha, d)
        return sha
    }
    func put(_ sha: String, _ d: Data) { lock.withLock { blobs[sha] = d } }
    /// What the next requests get, in turn (then whole answers).
    func next(_ s: Step...) { lock.withLock { steps = s } }
    /// The next `n` bytes of the held answers.
    func feed(_ n: Int) {
        let h = lock.withLock { let h = held; held = h.map { ($0.0, $0.1.dropFirst(n)) }; return h }
        for (c, d) in h { c.send(content: d.prefix(n), completion: .contentProcessed { _ in }) }
    }
    /// The rest of the held answers; the next ones come whole.
    func letGo() {
        let h = lock.withLock { let h = held; held = []; steps = []; return h }
        for (c, d) in h { c.send(content: d, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in }) }
    }
    func stop() {
        listener.cancel()
        lock.withLock { connections }.forEach { $0.cancel() }
    }

    private func accept(_ c: NWConnection) {
        lock.withLock { connections.append(c) }
        c.start(queue: queue)
        read(c, Data())
    }

    private func read(_ c: NWConnection, _ have: Data) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] d, _, done, err in
            guard let self else { return }
            let buf = have + (d ?? Data())
            guard let end = buf.range(of: Data("\r\n\r\n".utf8)) else {
                if !done && err == nil { self.read(c, buf) }
                return
            }
            self.answer(c, String(decoding: buf[..<end.lowerBound], as: UTF8.self).components(separatedBy: "\r\n"))
        }
    }

    private func answer(_ c: NWConnection, _ head: [String]) {
        let sha = String((head[0].split(separator: " ")[1]).split(separator: "/").last ?? "")
        let range = head.first { $0.lowercased().hasPrefix("range: ") }.map { String($0.dropFirst(7)) } ?? ""
        let (blob, step): (Data?, Step) = lock.withLock {
            _asked.append(range)
            return (blobs[sha], steps.isEmpty ? .whole : steps.removeFirst())
        }
        func send(_ status: Int, _ headers: [String], _ d: Data) {
            c.send(content: Data(("HTTP/1.1 \(status) X\r\nConnection: close\r\n" + headers.map { $0 + "\r\n" }.joined() + "\r\n").utf8) + d,
                   completion: .contentProcessed { _ in c.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in }) })
        }
        if case .status(let s) = step { return send(s, ["Content-Length: 0"], Data()) }
        guard let blob else { return send(404, ["Content-Length: 0"], Data()) }
        var body = blob, line = "HTTP/1.1 200 OK\r\n"
        if ranges, range.hasPrefix("bytes=") {
            let p = range.dropFirst(6).split(separator: "-", omittingEmptySubsequences: false)
            let from = Int(p[0]) ?? 0, to = min(blob.count - 1, Int(p[1]) ?? blob.count - 1)
            guard from < blob.count else { return send(416, ["Content-Length: 0", "Content-Range: bytes */\(blob.count)"], Data()) }
            body = blob.subdata(in: from..<to + 1)
            line = "HTTP/1.1 206 Partial\r\nContent-Range: bytes \(from)-\(to)/\(blob.count)\r\n"
        }
        if sized { line += "Content-Length: \(body.count)\r\n" }
        let out = Data((line + "Content-Type: video/mp4\r\nCache-Control: private, no-store\r\nConnection: close\r\n\r\n").utf8)
        switch step {
        case .cut(let n):
            c.send(content: out + body.prefix(n), completion: .contentProcessed { _ in self.queue.asyncAfter(deadline: .now() + 0.1) { c.cancel() } })
        case .hold(let n):
            c.send(content: out + body.prefix(n), completion: .contentProcessed { _ in })
            lock.withLock { held.append((c, body.dropFirst(n))) }
        default:
            c.send(content: out + body, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in })
        }
    }
}

/// A cache in a folder of its own, gone with the test.
struct TempCache {
    let cache = BlobCache(dir: FileManager.default.temporaryDirectory.appendingPathComponent("sb-blobs-\(UUID().uuidString)/attachments", isDirectory: true))
    var dir: URL { cache.dir }
    func names() -> [String] { ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).sorted() }
    func remove() { try? FileManager.default.removeItem(at: dir.deletingLastPathComponent()) }
}

/// Waits (at most `seconds`) until it's so.
@discardableResult
func eventually(_ seconds: Double = 10, isolation: isolated (any Actor)? = #isolation, _ so: () async throws -> Bool) async rethrows -> Bool {
    let until = Date().addingTimeInterval(seconds)
    while Date() < until {
        if try await so() { return true }
        try? await Task.sleep(for: .milliseconds(10))
    }
    return try await so()
}
