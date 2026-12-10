import CryptoKit
import Foundation

/// A blob into a file, streamed (never all of it in memory), with progress, and resumed with
/// `Range` after a drop: a video's review copy, poster or full-quality file (client contract,
/// "Videos and review notes": "Playing"). Bytes come only from the server's own
/// `/api/v1/blobs/<sha>` through the app's guarded client, and the file is checked against its
/// hash before it's used.
enum BlobDownload {
    struct Failure: LocalizedError {
        var errorDescription: String?
        init(_ s: String) { errorDescription = s }
    }

    /// The cached file for a blob, downloaded first when it isn't there (`.part` kept between tries).
    /// `progress(done, total)` comes from any thread.
    static func file(sha: String, name: String, size: Int64, client: APIClient,
                     progress: @escaping @Sendable (Int64, Int64) -> Void = { _, _ in }) async throws -> URL {
        guard APIClient.validSha(sha) else { throw Failure("Not a file of this server") }
        let dir = await BlobCache.shared.dir
        let dest = dir.appendingPathComponent("\(sha)-\(BlobCache.safeName(name))")
        let fm = FileManager.default
        if fm.fileExists(atPath: dest.path) {
            try? fm.setAttributes([.modificationDate: Date()], ofItemAtPath: dest.path)
            return dest
        }
        let part = dest.appendingPathExtension("part")
        // one download a file at a time: a later caller joins it (the viewer and a save), with its own
        // progress; it's cancelled only when every caller has gone
        let id = UUID()
        let task = Inflight.shared.join(sha, id, progress) { fanout, previous in
            Task {
                _ = try? await previous?.value  // (a cancelled one stops writing the part file first)
                return try await fetch(sha: sha, part: part, dest: dest, size: size, client: client, progress: fanout)
            }
        }
        defer { Inflight.shared.leave(sha, id, cancel: false) }
        return try await withTaskCancellationHandler { try await task.value } onCancel: { Inflight.shared.leave(sha, id, cancel: true) }
    }

    private static func fetch(sha: String, part: URL, dest: URL, size: Int64, client: APIClient,
                              progress: @escaping @Sendable (Int64, Int64) -> Void) async throws -> URL {
        let fm = FileManager.default
        // (a download that finished while this one waited for it to stop)
        if fm.fileExists(atPath: dest.path) { return dest }
        var tries = 0
        func have() -> Int64 { (try? fm.attributesOfItem(atPath: part.path)[.size] as? Int64) ?? 0 }
        var before = have()
        while true {
            try Task.checkCancellation()
            do {
                try await client.fetchBlob(sha, to: part, size: size, progress: progress)
                break
            } catch is CancellationError {
                throw CancellationError()
            } catch let f as Failure {
                throw f
            } catch {
                // a drop: wait and go on from what's there (1, 2, 5 s), then let the user try again
                // (a try that got further starts the count again)
                if have() > before { tries = 0; before = have() }
                if tries >= 3 { throw error }
                try await Task.sleep(for: .seconds([1.0, 2, 5][tries]))
                tries += 1
            }
        }
        guard try hash(part) == sha else {
            try? fm.removeItem(at: part)
            throw Failure("The downloaded file doesn't match: try again.")
        }
        try? fm.removeItem(at: dest)
        try fm.moveItem(at: part, to: dest)
        Quarantine.mark(dest)
        return dest
    }

    /// The downloads under way, by blob: their callers and their progress.
    final class Inflight: @unchecked Sendable {
        static let shared = Inflight()
        typealias Progress = @Sendable (Int64, Int64) -> Void
        private final class Job {
            var task: Task<URL, Error>?
            var observers: [UUID: Progress] = [:]
        }
        private let lock = NSLock()
        private var jobs: [String: Job] = [:]
        /// Cancelled downloads still finishing (a new one waits for it before it writes).
        private var draining: [String: Task<URL, Error>] = [:]

        /// The download of `sha`, started with `start` when there's none (or the last ended).
        func join(_ sha: String, _ id: UUID, _ progress: @escaping Progress,
                  start: (@escaping Progress, Task<URL, Error>?) -> Task<URL, Error>) -> Task<URL, Error> {
            lock.lock(); defer { lock.unlock() }
            if let j = jobs[sha], let t = j.task {
                j.observers[id] = progress
                return t
            }
            let j = Job()
            j.observers[id] = progress
            jobs[sha] = j
            let fanout: Progress = { [weak self] d, t in self?.report(sha, j, d, t) }
            let inner = start(fanout, draining[sha])
            // the entry goes as the download ends, before any caller hears of it
            let t = Task<URL, Error> {
                defer { self.finished(sha, j) }
                return try await withTaskCancellationHandler { try await inner.value } onCancel: { inner.cancel() }
            }
            j.task = t
            return t
        }

        /// A caller is done (cancel: it went away): the last one to go cancels the download.
        func leave(_ sha: String, _ id: UUID, cancel: Bool) {
            lock.lock(); defer { lock.unlock() }
            guard let j = jobs[sha], j.observers.removeValue(forKey: id) != nil else { return }
            if cancel, j.observers.isEmpty, let t = j.task {
                jobs[sha] = nil
                draining[sha] = t
                t.cancel()
            }
        }

        private func report(_ sha: String, _ j: Job, _ done: Int64, _ total: Int64) {
            lock.lock(); let obs = Array(j.observers.values); lock.unlock()
            for o in obs { o(done, total) }
        }

        private func finished(_ sha: String, _ j: Job) {
            lock.lock(); defer { lock.unlock() }
            if jobs[sha] === j { jobs[sha] = nil }
            if let t = j.task, draining[sha] == t { draining[sha] = nil }
        }
    }

    static func hash(_ url: URL) throws -> String {
        let h = try FileHandle(forReadingFrom: url)
        defer { try? h.close() }
        var sha = SHA256()
        while let d = try h.read(upToCount: 4 << 20), !d.isEmpty { sha.update(data: d) }
        return sha.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// The offset a resumed answer starts at, from `Content-Range: bytes <from>-<to>/<size>`.
    static func rangeStart(_ header: String?) -> Int64? {
        guard let h = header, h.hasPrefix("bytes "), let dash = h.firstIndex(of: "-") else { return nil }
        return Int64(h[h.index(h.startIndex, offsetBy: 6)..<dash])
    }
}

extension APIClient {
    /// `GET /blobs/<sha>` into `part`, from the bytes it already holds (`Range`); a server that answers
    /// 200, or a 206 from elsewhere, starts the file again.
    func fetchBlob(_ sha: String, to part: URL, size: Int64, progress: @escaping @Sendable (Int64, Int64) -> Void) async throws {
        try routeCheck()
        let fm = FileManager.default
        if !fm.fileExists(atPath: part.path) { fm.createFile(atPath: part.path, contents: nil) }
        let have = (try? fm.attributesOfItem(atPath: part.path)[.size] as? Int64) ?? 0
        if size > 0 && have >= size { return }
        var r = makeRequest("GET", "/blobs/\(sha)", timeout: 120)
        if have > 0 { r.setValue("bytes=\(have)-", forHTTPHeaderField: "Range") }
        let sink = try BlobSink(part: part, have: have, size: size, progress: progress)
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                sink.done = { err in if let err { cont.resume(throwing: err) } else { cont.resume() } }
                let task = blobSession.dataTask(with: r)
                task.delegate = sink
                // (a cancel that came before the request had started cancels it as it starts)
                if sink.attach(task) { task.resume() } else { task.cancel() }
            }
        } onCancel: { sink.cancelByCaller() }
    }
}

/// Writes a blob's answer into its part file as it comes.
private final class BlobSink: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    let handle: FileHandle
    var written: Int64
    let have: Int64
    var total: Int64
    let progress: @Sendable (Int64, Int64) -> Void
    var done: ((Error?) -> Void)?
    private let lock = NSLock()
    private var task: URLSessionTask?
    /// The caller went away (else a cancel is the app's own: its requests dropped on a route change).
    private var byCaller = false

    /// The request, unless the caller has gone already (false: cancel it).
    func attach(_ t: URLSessionTask) -> Bool {
        lock.lock(); defer { lock.unlock() }
        task = t
        return !byCaller
    }

    func cancelByCaller() {
        lock.lock(); byCaller = true; let t = task; lock.unlock()
        t?.cancel()
    }
    private var failure: Error?
    private var finished = false

    init(part: URL, have: Int64, size: Int64, progress: @escaping @Sendable (Int64, Int64) -> Void) throws {
        handle = try FileHandle(forWritingTo: part)
        self.have = have; written = have; total = size; self.progress = progress
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard let http = response as? HTTPURLResponse else { failure = BlobDownload.Failure("No answer"); completionHandler(.cancel); return }
        do {
            if http.statusCode == 206, BlobDownload.rangeStart(http.value(forHTTPHeaderField: "Content-Range")) == have {
                try handle.seek(toOffset: UInt64(have))
            } else if http.statusCode == 200 {
                try handle.truncate(atOffset: 0); written = 0
                if http.expectedContentLength > 0 { total = http.expectedContentLength }
            } else if http.statusCode == 206 || http.statusCode == 416 {
                // a range that doesn't fit what's here: start again next try
                try handle.truncate(atOffset: 0); written = 0
                failure = URLError(.networkConnectionLost); completionHandler(.cancel); return
            } else {
                failure = BlobDownload.Failure(http.statusCode == 404 ? "The file is no longer on the server." : "Couldn't load the file (HTTP \(http.statusCode))")
                completionHandler(.cancel); return
            }
            completionHandler(.allow)
        } catch {
            failure = error; completionHandler(.cancel)
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        do {
            try handle.write(contentsOf: data)
            written += Int64(data.count)
            progress(written, max(total, written))
        } catch {
            failure = error; dataTask.cancel()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard !finished else { return }
        finished = true
        try? handle.close()
        if let failure { done?(failure); return }
        if let e = error as? URLError, e.code == .cancelled {
            lock.lock(); let mine = byCaller; lock.unlock()
            // the app dropped its requests (a route change): a drop, tried again from the offset
            done?(mine ? CancellationError() : URLError(.networkConnectionLost)); return
        }
        done?(error)
    }
}
