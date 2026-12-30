import CryptoKit
import Foundation

/// A blob into a file of the cache, streamed (never all of it in memory), with progress, and resumed
/// with `Range` after a drop: a picture, a video, its poster, a document (client contract, "Blobs").
/// Bytes come only from the server's own `/api/v1/blobs/<sha>` through the app's guarded client, and
/// the file gets its name only once it matches its hash. A video plays from it meanwhile (BlobPlayer).
enum BlobDownload {
    struct Failure: LocalizedError {
        var errorDescription: String?
        /// What came isn't the file asked for: nothing of it may be used.
        var damaged = false
        init(_ s: String, damaged: Bool = false) { errorDescription = s; self.damaged = damaged }
    }

    /// The cached file for a blob, downloaded first when it isn't there (`.part` kept between tries).
    /// `progress(done, total)` comes from any thread (total 0: not known).
    static func file(sha: String, name: String, size: Int64 = 0, client: APIClient, cache: BlobCache = .shared,
                     downloads: BlobDownloads = .shared,
                     progress: @escaping @Sendable (Int64, Int64) -> Void = { _, _ in }) async throws -> URL {
        guard APIClient.validSha(sha) else { throw Failure("Not a file of this server") }
        let dest = cache.path(sha: sha, name: name)
        if cache.touch(dest) { return dest }
        // one download a file at a time: a later caller joins it (a tile and the viewer, the player and a
        // save), with its own progress; it stops only when every caller has gone
        let id = UUID()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { cont in
                downloads.fetch(sha: sha, to: dest, size: size, client: client,
                                .init(id: id, streams: false, progress: progress) { cont.resume(with: $0) })
            }
        } onCancel: { downloads.cancel(id) }
    }

    static func hash(_ url: URL) throws -> String {
        let h = try FileHandle(forReadingFrom: url)
        defer { try? h.close() }
        var sha = SHA256()
        while let d = try h.read(upToCount: 4 << 20), !d.isEmpty { sha.update(data: d) }
        return sha.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// `Content-Range: bytes <from>-<to>/<size>`; a refused range's is `bytes */<size>` (from nil).
    static func range(_ header: String?) -> (from: Int64?, total: Int64)? {
        guard let h = header, h.hasPrefix("bytes "), let slash = h.firstIndex(of: "/"),
              let total = Int64(h[h.index(after: slash)...]) else { return nil }
        let span = h[h.index(h.startIndex, offsetBy: 6)..<slash]
        if span == "*" { return (nil, total) }
        guard let dash = span.firstIndex(of: "-"), let from = Int64(span[..<dash]), Int64(span[span.index(after: dash)...]) != nil else { return nil }
        return (from, total)
    }

    /// How much of a download is here, in its size's own unit: "1.2 of 4.9 MB" ("" while its size isn't known).
    static func progressText(_ received: Int64, of total: Int64) -> String {
        guard total > 0 else { return "" }
        let (unit, name): (Int64, String) = total >= 1 << 30 ? (1 << 30, "GB") : total >= 1 << 20 ? (1 << 20, "MB") : total >= 1024 ? (1024, "KB") : (1, "bytes")
        let digits = unit > 1024 ? 1 : 0
        func say(_ b: Int64) -> String { String(format: "%.\(digits)f", Double(b) / Double(unit)) }
        return "\(say(min(received, total))) of \(say(total)) \(name)"
    }
}

/// The downloads under way, by the file they make.
final class BlobDownloads: @unchecked Sendable {
    static let shared = BlobDownloads()

    /// One caller of a download.
    struct Waiter {
        let id: UUID
        /// A player: it reads the file on its way (`streaming`).
        var streams: Bool
        var progress: @Sendable (Int64, Int64) -> Void = { _, _ in }
        /// Once, unless it never comes: the file, why not, or CancellationError.
        var done: @Sendable (Result<URL, Error>) -> Void
    }

    /// (touched on the queue alone)
    private final class Job: @unchecked Sendable {
        let sha: String, client: APIClient, parts: BlobParts
        var size: Int64
        var waiters: [Waiter] = []
        var task: URLSessionDataTask?   // nil between two tries
        var asked: Int64 = 0            // where the request starts
        var at: Int64 = 0               // where its next byte goes,
        var until: Int64?               // and where it stops (nil: the end)
        var got: Int64 = 0              // what this request brought
        var had: Int64 = 0              // the most that was here before it
        var shownAt = DispatchTime(uptimeNanoseconds: 1)  // (long ago: 0 means now)
        var fresh = false               // started again from 0 once (a range that didn't fit)
        var restart = false             // this answer isn't what was asked
        var ranges = true               // the server sends the part asked for
        var tries = 0                   // drops in a row that brought nothing new
        var turns = 0                   // times it was sent elsewhere, lately
        var turnedAt = DispatchTime(uptimeNanoseconds: 1)
        var failure: Error?             // final, whatever the request says as it ends
        var refusal = Data()
        var checking = false            // all of it is here: its hash is being read
        init(sha: String, client: APIClient, parts: BlobParts, size: Int64) {
            self.sha = sha; self.client = client; self.parts = parts; self.size = size
        }
    }

    private let queue = DispatchQueue(label: "app.switchboard.blobs")
    private var jobs: [URL: Job] = [:]
    /// Ended early, perhaps still open in a player.
    private var lost: [URL: BlobParts] = [:]
    /// Callers gone before their download was asked for (a task cancelled as it starts).
    private var gone: Set<UUID> = []
    private let waits: [Double]

    init(waits: [Double] = [1, 2, 5, 10]) { self.waits = waits }

    /// The download of a blob to `dest` for `waiter`, started when there's none. `streaming` gets the
    /// file on its way, before anything of it need be here.
    func fetch(sha: String, to dest: URL, size: Int64, client: APIClient, _ waiter: Waiter,
               streaming: (@Sendable (BlobParts) -> Void)? = nil) {
        queue.async { [self] in
            if gone.remove(waiter.id) != nil { return waiter.done(.failure(CancellationError())) }
            if let job = jobs[dest] {
                job.waiters.append(waiter)
                if job.parts.received > 0 { waiter.progress(job.parts.received, job.parts.total ?? job.size) }
                streaming?(job.parts)
                return
            }
            // (one that finished while this one waited for its turn)
            if FileManager.default.fileExists(atPath: dest.path) { return waiter.done(.success(dest)) }
            lost.removeValue(forKey: dest)?.giveWay()
            let job = Job(sha: sha, client: client, parts: BlobParts(path: dest), size: size)
            job.waiters = [waiter]
            jobs[dest] = job
            guard job.parts.start() else { return end(dest, job, BlobDownload.Failure("Couldn't save the file.")) }
            job.parts.onWanted = { [weak self, weak job] in
                self?.queue.async { if let self, let job { self.steer(dest, job) } }
            }
            streaming?(job.parts)
            ask(dest, job)
        }
    }

    /// A caller is gone: it hears a cancel, and the download stops when it was the last.
    func cancel(_ id: UUID) {
        queue.async { [self] in
            for (dest, job) in jobs {
                guard let i = job.waiters.firstIndex(where: { $0.id == id }) else { continue }
                let w = job.waiters.remove(at: i)
                if job.waiters.isEmpty {
                    jobs[dest] = nil
                    let t = job.task
                    job.task = nil
                    putAside(dest, job)
                    t?.cancel()
                }
                return w.done(.failure(CancellationError()))
            }
            gone.insert(id)
            // (one that has its answer already is never asked for again)
            queue.asyncAfter(deadline: .now() + 5) { self.gone.remove(id) }
        }
    }

    // MARK: Asking

    /// Asks for what isn't here: where a player waits, else after what it read last, else from the start.
    private func ask(_ dest: URL, _ job: Job) {
        guard jobs[dest] === job else { return }
        let parts = job.parts, total = parts.total
        if parts.complete { return check(dest, job) }
        // (all of it was here when the app ended)
        if total == nil, job.size > 0, parts.missing(from: 0) == job.size { parts.setTotal(job.size); return check(dest, job) }
        var from = parts.missing(from: 0)
        if job.ranges, let total {
            let next = parts.wantedAt ?? parts.missing(from: parts.readTo)
            if next < total { from = next }
        }
        let until = parts.next(from: from)
        do { try job.client.routeCheck() } catch { return drop(dest, job, error, retry: job.tries > 0) }
        var r = job.client.makeRequest("GET", "/blobs/\(job.sha)", timeout: 60)  // (between bytes: a large file takes as long as it takes)
        r.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        if from > 0 || until != nil { r.setValue("bytes=\(from)-" + (until.map { "\($0 - 1)" } ?? ""), forHTTPHeaderField: "Range") }
        job.asked = from; job.at = from; job.until = until
        job.got = 0; job.restart = false; job.refusal = Data()
        job.had = max(job.had, parts.received)
        let task = job.client.blobSession.dataTask(with: r)
        task.delegate = Sink(
            head: { [weak self] t, http in self?.queue.sync { self!.head(dest, job, t, http) } ?? false },
            bytes: { [weak self] t, d in self?.queue.sync { self!.take(dest, job, t, d) } },
            end: { [weak self] t, e in self?.queue.async { self?.ended(dest, job, t, e) } })
        job.task = task
        task.resume()
    }

    private func current(_ dest: URL, _ job: Job, _ t: URLSessionTask) -> Bool { jobs[dest] === job && job.task === t }

    /// The answer's head: false drops it.
    private func head(_ dest: URL, _ job: Job, _ t: URLSessionTask, _ http: HTTPURLResponse) -> Bool {
        guard current(dest, job, t) else { return false }
        let range = BlobDownload.range(http.value(forHTTPHeaderField: "Content-Range"))
        switch http.statusCode {
        case 206:
            guard let range, range.from == job.asked else { job.restart = true; return false }  // not what was asked: from the start
            job.parts.setTotal(range.total)
            return true
        case 200:  // the whole file, whatever was asked
            if job.asked > 0 || job.until != nil {
                job.ranges = false
                job.parts.restart()
                job.asked = 0; job.at = 0; job.until = nil
            }
            if http.expectedContentLength > 0 { job.parts.setTotal(http.expectedContentLength) }
            return true
        case 416:
            // (a part that is the whole file already: only its end was never heard)
            if let range, range.from == nil, range.total == job.parts.missing(from: 0), range.total > 0 {
                job.parts.setTotal(range.total)
            } else { job.restart = true }
            return false
        case 404:
            job.parts.restart()  // (the file is gone: so is the use of its part)
            job.failure = BlobDownload.Failure("The file is no longer on the server.")
            return false
        default:
            job.failure = BlobDownload.Failure("Couldn't load the file (HTTP \(http.statusCode))")
            return http.statusCode == 401  // (its words say whether this Mac is still paired)
        }
    }

    private func take(_ dest: URL, _ job: Job, _ t: URLSessionTask, _ d: Data) {
        guard current(dest, job, t) else { return }
        if job.failure != nil {
            if job.refusal.count < 65536 { job.refusal.append(d) }
            return
        }
        guard job.parts.write(d, at: job.at) else {
            job.failure = BlobDownload.Failure("Couldn't save the file.")
            t.cancel()
            return
        }
        job.at += Int64(d.count); job.got += Int64(d.count)
        let received = job.parts.received, total = job.parts.total ?? job.size
        let now = DispatchTime.now()
        if now > job.shownAt + 0.1 || received >= total {
            job.shownAt = now
            for w in job.waiters { w.progress(received, max(total, received)) }
        }
        steer(dest, job)
    }

    private func ended(_ dest: URL, _ job: Job, _ t: URLSessionTask, _ error: Error?) {
        guard current(dest, job, t) else { return }  // (dropped, or asking elsewhere already)
        job.task = nil
        if let f = job.failure {
            if let r = t.originalRequest, let http = t.response as? HTTPURLResponse { job.client.noteRefusal(r, http.statusCode, job.refusal) }
            return end(dest, job, f)
        }
        if job.restart {
            // the part doesn't fit the file: once more from 0
            job.parts.restart()
            job.ranges = false
            if job.fresh { return drop(dest, job, URLError(.badServerResponse), retry: true) }
            job.fresh = true
            return ask(dest, job)
        }
        if job.parts.received > job.had { job.tries = 0 }  // (not each time it starts over)
        if job.parts.complete { return check(dest, job) }
        if let error { return drop(dest, job, error, retry: true) }
        if job.parts.total == nil { job.parts.setTotal(job.at); return check(dest, job) }  // (a server that didn't say: this is all of it)
        if job.at < job.until ?? job.parts.total ?? 0 { return drop(dest, job, URLError(.networkConnectionLost), retry: true) }  // (cut short)
        ask(dest, job)
    }

    /// Asks for the part a player waits for, unless it comes soon or the player goes back and forth.
    private func steer(_ dest: URL, _ job: Job) {
        guard jobs[dest] === job, let task = job.task, job.ranges, job.failure == nil, job.parts.total != nil,
              let wanted = job.parts.wantedAt, !(wanted >= job.at && wanted - job.at < 256 * 1024) else { return }
        let now = DispatchTime.now()
        if now > job.turnedAt + 2 { job.turns = 0 }
        if job.turns >= 6 && job.got < 1 << 20 { return }
        job.turns += 1; job.turnedAt = now
        job.task = nil
        task.cancel()
        ask(dest, job)
    }

    /// A drop: wait and go on from what's here (1, 2, 5, 10 s), then let the user try again.
    private func drop(_ dest: URL, _ job: Job, _ why: Error, retry: Bool) {
        guard retry, job.tries < waits.count else { return end(dest, job, why) }
        let wait = waits[job.tries]
        job.tries += 1
        queue.asyncAfter(deadline: .now() + wait) { [weak self] in
            guard let self, self.jobs[dest] === job, job.task == nil, !job.checking else { return }
            self.ask(dest, job)
        }
    }

    /// All of it is here: the file gets its name once it matches its hash.
    private func check(_ dest: URL, _ job: Job) {
        guard !job.checking else { return }
        job.checking = true
        let file = job.parts.file, sha = job.sha
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            let same = (try? BlobDownload.hash(file)) == sha
            queue.async { [self] in
                guard jobs[dest] === job else { return }
                guard same else {
                    job.parts.restart()
                    return end(dest, job, BlobDownload.Failure("The downloaded file doesn't match: try again.", damaged: true))
                }
                guard job.parts.finish() else { return end(dest, job, BlobDownload.Failure("Couldn't save the file.")) }
                Quarantine.mark(dest)
                end(dest, job, nil)
            }
        }
    }

    private func end(_ dest: URL, _ job: Job, _ error: Error?) {
        guard jobs[dest] === job else { return }
        jobs[dest] = nil
        if error != nil { putAside(dest, job) }
        for w in job.waiters { w.done(error.map { .failure($0) } ?? .success(dest)) }
    }

    private func putAside(_ dest: URL, _ job: Job) {
        job.parts.putAside()
        lost = lost.filter { $0.value.kept }
        if job.parts.kept { lost[dest] = job.parts }
    }

    /// (tests) A download under way ends as if its last try had failed.
    func lose(_ dest: URL, _ why: Error) {
        queue.sync {
            guard let job = jobs[dest] else { return }
            let t = job.task
            job.task = nil
            t?.cancel()
            end(dest, job, why)
        }
    }
}

/// A request's answer, handed on as it comes.
private final class Sink: NSObject, URLSessionDataDelegate, Sendable {
    let head: @Sendable (URLSessionTask, HTTPURLResponse) -> Bool
    let bytes: @Sendable (URLSessionTask, Data) -> Void
    let end: @Sendable (URLSessionTask, Error?) -> Void

    init(head: @escaping @Sendable (URLSessionTask, HTTPURLResponse) -> Bool, bytes: @escaping @Sendable (URLSessionTask, Data) -> Void,
         end: @escaping @Sendable (URLSessionTask, Error?) -> Void) {
        self.head = head; self.bytes = bytes; self.end = end
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        completionHandler((response as? HTTPURLResponse).map { head(dataTask, $0) } == true ? .allow : .cancel)
    }
    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) { bytes(dataTask, data) }
    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) { end(task, error) }
    /// No redirects, ever (as the client's own).
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
}
