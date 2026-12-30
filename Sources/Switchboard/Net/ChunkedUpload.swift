import Foundation

/// What the server takes (`GET /uploads/limits`; switchboard-core: client-contract, "Large files").
/// A server without chunked uploads answers 404: 20 MB a file, 50 MB a message, 10 files.
struct UploadLimits: Equatable {
    static let small: Int64 = 20 * 1024 * 1024  // up to this, one POST
    var maxFile: Int64 = small
    var maxMessage: Int64 = 50 * 1024 * 1024
    var maxFiles = 10
    var chunk: Int64 = 8 * 1024 * 1024
    var chunked = false

    static let older = UploadLimits()

    /// The probe's answer; anything but a whole one is an older server's (its 404, or a proxy's page).
    static func from(status: Int, json: JSON) -> UploadLimits {
        guard status == 200, let file = json["max_file"].intOrNil.map(Int64.init), let message = json["max_message"].intOrNil.map(Int64.init),
              file >= small, message >= file else { return .older }
        let files = json["max_files"].int
        let chunk = json["chunk"].intOrNil.map(Int64.init) ?? 0
        return UploadLimits(maxFile: file, maxMessage: message, maxFiles: files > 0 ? files : 10,
                            chunk: chunk > 0 ? chunk : 8 * 1024 * 1024, chunked: true)
    }
}

/// A request for the chunked upload: (status, JSON); status 0 when the server wasn't reached.
/// Throws only CancellationError.
protocol UploadTransport: AnyObject, Sendable {
    func send(_ method: String, _ path: String, query: [String: String], body: Data?, timeout: TimeInterval,
              progress: (@Sendable (Int64) -> Void)?) async throws -> (Int, JSON)
}

/// The words a chip says.
enum UploadText {
    /// "412 MB", "1.2 GB": GB with one decimal (the contract's chip).
    static func fileSize(_ bytes: Int64) -> String {
        let b = Double(bytes)
        if bytes >= 1 << 30 { return String(format: "%.1f GB", b / Double(1 << 30)) }
        if bytes >= 1 << 20 { return "\(Int((b / Double(1 << 20)).rounded())) MB" }
        if bytes >= 1024 { return "\(Int((b / 1024).rounded())) KB" }
        return "\(bytes) bytes"
    }

    /// A limit as a sentence says it: "4 GB", "20 MB", "1.5 GB".
    static func limit(_ bytes: Int64) -> String {
        func one(_ v: Double) -> String {
            let s = String(format: "%.1f", v)
            return s.hasSuffix(".0") ? String(s.dropLast(2)) : s
        }
        return bytes >= 1 << 30 ? "\(one(Double(bytes) / Double(1 << 30))) GB" : "\(one(Double(bytes) / Double(1 << 20))) MB"
    }

    /// The time still needed, in words; "" when unknown (< 0).
    static func timeLeft(_ seconds: Double) -> String {
        guard seconds >= 0 else { return "" }
        if seconds < 60 { return "less than a minute left" }
        let min = Int((seconds / 60).rounded())
        if min < 60 { return "about \(min) min left" }
        let h = min / 60, m = min % 60
        return m == 0 ? "about \(h) h left" : "about \(h) h \(m) min left"
    }

    static func refusal(_ status: Int, maxFile: Int64) -> String {
        if status == 413 { return "Too large (max \(limit(maxFile)))" }
        if status == 507 { return "Not enough disk space on the server" }
        return "Upload failed"
    }

    /// The line under a large file's name while it goes.
    static func note(phase: ChunkedUpload.Phase, sent: Int64, size: Int64, eta: Double) -> String {
        switch phase {
        case .queued: return "Waiting"
        case .waiting: return "Waiting for the connection…"
        case .finishing: return "Finishing…"
        default:
            let pct = size > 0 ? Int(Double(sent) / Double(size) * 100) : 0
            var parts = ["Uploading… \(pct)%", "\(fileSize(sent)) of \(fileSize(size))"]
            let left = timeLeft(eta)
            if !left.isEmpty { parts.append(left) }
            return parts.joined(separator: " · ")
        }
    }
}

/// The time left from the last 10 s of sending, once it has sent for 5 s.
struct UploadRate {
    private(set) var samples: [(t: Double, sent: Int64)] = []
    var since: Double?

    mutating func reset() { samples = []; since = nil }

    mutating func sample(_ sent: Int64, at now: Double) {
        if since == nil { since = now }
        samples.append((now, sent))
        // a 10 s window, and the sample just before it as its start
        while samples.count > 2 && now - samples[1].t > 10 { samples.removeFirst() }
    }

    func secondsLeft(size: Int64, now: Double) -> Double {
        guard let since, now - since >= 5, samples.count >= 2, let first = samples.first, let last = samples.last else { return -1 }
        let secs = last.t - first.t, bytes = last.sent - first.sent
        guard secs > 0, bytes > 0 else { return -1 }
        return Double(size - last.sent) / (Double(bytes) / secs)
    }
}

/// One large file into a chat by the chunked routes: create, then the file in chunks read one at a
/// time (never all of it in memory), then complete. A dropped connection or a restarted server waits
/// (1, 2, 5, 10 s, then every 30 s) and goes on from the offset the server has; an upload the server
/// no longer knows starts again once under a new id. A 507 is final. Cancel stops the request under
/// way and deletes the partial upload on the server.
@MainActor final class ChunkedUpload {
    enum Phase: String { case queued, sending, waiting, finishing, done, failed, cancelled }
    enum Outcome { case done(JSON), failed(String), cancelled }

    let threadID: String
    /// Where the server keeps the files: the chat, or an Operator conversation.
    let holder: String
    let url: URL
    let name: String
    let size: Int64
    let maxFile: Int64
    private let transport: () -> UploadTransport?

    private(set) var phase: Phase = .queued
    private(set) var offset: Int64 = 0
    private(set) var id = ""
    /// Bytes sent by now, the chunk under way included.
    private(set) var sent: Int64 = 0
    var onChange: () -> Void = {}

    /// The waits before each try after a failure, in seconds (tests shorten them).
    var delays: [Double] = [1, 2, 5, 10]
    var later: Double = 30
    var clock: () -> Double = { ProcessInfo.processInfo.systemUptime }

    private var chunk: Int64
    private var tries = 0
    private var restarted = false
    private var rate = UploadRate()
    private var shown: Double = 0
    private var task: Task<Outcome, Never>?

    init(threadID: String, url: URL, name: String, size: Int64, limits: UploadLimits, holder: String? = nil, transport: @escaping () -> UploadTransport?) {
        self.holder = holder ?? "/threads/\(threadID)"
        self.threadID = threadID; self.url = url; self.name = name; self.size = size
        self.maxFile = limits.maxFile; self.chunk = limits.chunk; self.transport = transport
    }

    var secondsLeft: Double { phase == .sending ? rate.secondsLeft(size: size, now: clock()) : -1 }
    var note: String { UploadText.note(phase: phase, sent: min(max(sent, offset), size), size: size, eta: secondsLeft) }

    /// Runs it to the end: the attachment (`sha`, `name`, `mime`, `size`, …), a refusal, or cancelled.
    func run() async -> Outcome {
        let t = Task { await body() }
        task = t
        return await t.value
    }

    func cancel() {
        guard phase != .done && phase != .failed && phase != .cancelled else { return }
        set(.cancelled)
        task?.cancel()
        // (the partial file goes at once; the sweep would take a day)
        if !id.isEmpty { delete(id) }
    }

    // MARK: -

    private enum Step { case create, chunk, complete, ask }

    private func body() async -> Outcome {
        guard let fh = try? FileHandle(forReadingFrom: url),
              let end = try? fh.seekToEnd(), Int64(end) == size else { return fail("Can't read this file.") }
        defer { try? fh.close() }
        set(.sending)
        var step = Step.create
        while true {
            if phase == .cancelled || Task.isCancelled { return .cancelled }
            switch step {
            case .create:
                let body = JSON.object(["name": .string(name), "size": .number(Double(size))]).data()
                // not stopped by a cancel: the server may have made the upload already, and only its answer names it
                let path = holder + "/uploads", tr = transport()
                let (status, j) = await Task { (try? await tr?.send("POST", path, query: [:], body: body, timeout: 60, progress: nil)) ?? (0, .null) }.value
                let made = j["id"].string
                if phase == .cancelled {
                    if status == 200 || status == 201, Self.validID(made) { delete(made) }
                    return .cancelled
                }
                if status == 507 { return fail(UploadText.refusal(status, maxFile: maxFile)) }
                if status == 0 || status >= 500 { if await !wait() { return .cancelled }; continue }
                if status != 200 && status != 201 { return fail(UploadText.refusal(status, maxFile: maxFile)) }
                guard Self.validID(made) else { return fail("Upload failed") }
                id = made
                offset = clamp(j["offset"].intOrNil.map(Int64.init) ?? 0)
                if let c = j["chunk"].intOrNil.map(Int64.init), c > 0 { chunk = min(max(c, 256 * 1024), 32 * 1024 * 1024) }
                tries = 0
                set(.sending); changed()
                step = .chunk

            case .chunk:
                if offset >= size { step = .complete; continue }
                let at = offset, n = Int(min(chunk, size - offset))
                guard (try? fh.seek(toOffset: UInt64(at))) != nil, let bytes = try? fh.read(upToCount: n), bytes.count == n else {
                    return fail("Can't read this file.")
                }
                let (status, j) = await send("PATCH", "/uploads/\(id)", query: ["offset": "\(at)"], body: bytes, timeout: 120) { [weak self] s in
                    Task { @MainActor in self?.progress(at: at, s) }
                }
                if phase == .cancelled { return .cancelled }
                if status == 200 {
                    offset = clamp(j["offset"].intOrNil.map(Int64.init) ?? at + Int64(n)); tries = 0
                    set(.sending); rate.sample(offset, at: clock()); sent = offset; changed()
                    continue
                }
                if status == 409, let theirs = j["offset"].intOrNil.map(Int64.init) {
                    // where this chunk began: another request still writes the upload: wait, then ask
                    if clamp(theirs) == at { if await !wait() { return .cancelled }; step = .ask; continue }
                    offset = clamp(theirs); sent = offset; changed()
                    continue
                }
                if status == 404 { if let o = restartOnce() { return o }; step = .create; continue }
                if status == 507 { return fail(UploadText.refusal(status, maxFile: maxFile)) }
                if status == 0 || status >= 500 || status == 409 { if await !wait() { return .cancelled }; step = .ask; continue }
                return fail(UploadText.refusal(status, maxFile: maxFile))

            case .complete:
                set(.finishing)
                // the server hashes the whole file before it answers: seconds for gigabytes
                let (status, j) = await send("POST", "/uploads/\(id)/complete", body: nil, timeout: 120)
                if phase == .cancelled { return .cancelled }
                if status == 200 || status == 201 {
                    offset = size; sent = size; set(.done)
                    return .done(j)
                }
                if status == 409, let o = j["offset"].intOrNil.map(Int64.init), o < size {
                    offset = clamp(o); sent = offset; set(.sending); step = .chunk; continue
                }
                if status == 507 { return fail(UploadText.refusal(status, maxFile: maxFile)) }
                if status == 0 || status >= 500 || status == 409 { if await !wait() { return .cancelled }; step = .ask; continue }
                return fail(UploadText.refusal(status, maxFile: maxFile))

            case .ask:
                let (status, j) = await send("GET", "/uploads/\(id)", body: nil, timeout: 30)
                if phase == .cancelled { return .cancelled }
                if status == 404 { if let o = restartOnce() { return o }; step = .create; continue }
                if status != 200 { if await !wait() { return .cancelled }; continue }
                offset = clamp(j["offset"].intOrNil.map(Int64.init) ?? 0); sent = offset
                set(.sending); changed()
                step = .chunk
            }
        }
    }

    private func send(_ method: String, _ path: String, query: [String: String] = [:], body: Data?, timeout: TimeInterval,
                      progress: (@Sendable (Int64) -> Void)? = nil) async -> (Int, JSON) {
        guard let tr = transport() else { return (0, .null) }
        do { return try await tr.send(method, path, query: query, body: body, timeout: timeout, progress: progress) } catch { return (0, .null) }
    }

    /// Waits before the next try; false when cancelled meanwhile.
    private func wait() async -> Bool {
        set(.waiting)
        let d = tries < delays.count ? delays[tries] : later
        tries += 1
        try? await Task.sleep(for: .seconds(d))
        return phase != .cancelled && !Task.isCancelled
    }

    /// A 404 on PATCH or GET: once, again from 0 under a new id.
    private func restartOnce() -> Outcome? {
        if restarted { return fail("Upload failed") }
        restarted = true
        id = ""; offset = 0; sent = 0
        changed()
        return nil
    }

    private func fail(_ error: String) -> Outcome {
        set(.failed)
        // a final no: the partial file goes now (a 507 mid-way above all: its room is what ran out)
        if !id.isEmpty { delete(id) }
        return .failed(error)
    }

    private func delete(_ upload: String) {
        let tr = transport()
        Task { _ = try? await tr?.send("DELETE", "/uploads/\(upload)", query: [:], body: nil, timeout: 30, progress: nil) }
    }

    private func progress(at: Int64, _ bytes: Int64) {
        guard phase == .sending, offset == at else { return }
        sent = at + bytes
        let now = clock()
        rate.sample(sent, at: now)
        if now - shown >= 0.1 { shown = now; changed() }  // (a few times a second)
    }

    private func set(_ p: Phase) {
        if p == .waiting { rate.reset() }  // (the time left starts again with the connection)
        if p != phase { phase = p; changed() }
    }

    private func changed() { onChange() }
    private func clamp(_ v: Int64) -> Int64 { min(max(v, 0), size) }

    static func validID(_ s: String) -> Bool {
        s.count == 35 && s.hasPrefix("up_") && s.dropFirst(3).allSatisfy { ("0"..."9").contains($0) || ("a"..."f").contains($0) }
    }
}

/// One chunked upload at a time, across chats: a home line's uplink isn't split between files.
@MainActor final class UploadLine {
    static let shared = UploadLine()
    private var queue: [ChunkedUpload] = []
    private var running: ChunkedUpload?

    /// Waits its turn, then runs it.
    func run(_ up: ChunkedUpload) async -> ChunkedUpload.Outcome {
        queue.append(up)
        while running != nil || queue.first !== up {
            if up.phase == .cancelled { queue.removeAll { $0 === up }; return .cancelled }
            try? await Task.sleep(for: .milliseconds(200))
        }
        queue.removeFirst()
        running = up
        defer { running = nil }
        if up.phase == .cancelled { return .cancelled }
        return await up.run()
    }
}
