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
        // one download a file at a time: a second caller waits for the first (the viewer and a save)
        let (task, owner) = await Inflight.shared.join(sha) {
            Task { try await fetch(sha: sha, part: part, dest: dest, size: size, client: client, progress: progress) }
        }
        if owner { defer { Task { await Inflight.shared.end(sha) } } ; return try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() } }
        return try await task.value
    }

    private static func fetch(sha: String, part: URL, dest: URL, size: Int64, client: APIClient,
                              progress: @escaping @Sendable (Int64, Int64) -> Void) async throws -> URL {
        let fm = FileManager.default
        var tries = 0
        while true {
            do {
                try await client.fetchBlob(sha, to: part, size: size, progress: progress)
                break
            } catch is CancellationError {
                throw CancellationError()
            } catch let f as Failure {
                throw f
            } catch {
                // a drop: wait and go on from what's there (1, 2, 5 s), then let the user try again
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

    private actor Inflight {
        static let shared = Inflight()
        private var tasks: [String: Task<URL, Error>] = [:]
        func join(_ sha: String, _ make: () -> Task<URL, Error>) -> (Task<URL, Error>, Bool) {
            if let t = tasks[sha] { return (t, false) }
            let t = make()
            tasks[sha] = t
            return (t, true)
        }
        func end(_ sha: String) { tasks[sha] = nil }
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
                sink.task = task
                task.resume()
            }
        } onCancel: { sink.task?.cancel() }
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
    var task: URLSessionTask?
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
        if let e = error as? URLError, e.code == .cancelled { done?(CancellationError()); return }
        done?(error)
    }
}
