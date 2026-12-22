import Foundation
import Network

/// Talks to one server. Every request:
/// - ignores the system proxy (plain http would reach the proxy in the clear),
/// - never follows a redirect,
/// - carries `Switchboard-Client-Api`,
/// - and, for plain http off this computer, goes only while the route is a mesh (MeshRoute).
/// No Origin or Sec-Fetch-Site header is sent (the server's cross-site guard).
final class APIClient: NSObject, URLSessionTaskDelegate, URLSessionDataDelegate, @unchecked Sendable {
    static let clientApi = 2
    static let clientApiMin = 1

    /// The address as the user typed it (saved, shown).
    let base: URL
    /// Where requests go: the typed address, or for a plain-http name, the checked IP.
    private(set) var dial: URL
    /// The typed host and port, sent as Host when dialing a checked IP.
    private(set) var hostHeader: String?
    /// For plain http off this computer: the address whose route must be a mesh.
    private(set) var routeAddress: IPAddress?

    private var _session: URLSession!
    private var session: URLSession { lock.lock(); defer { lock.unlock() }; return _session }
    /// The long-lived event stream: no overall time cap, only the idle timeout.
    private var _streamSession: URLSession!
    private var streamSession: URLSession { lock.lock(); defer { lock.unlock() }; return _streamSession }
    /// A plain-http name must be resolved and checked by prepare() before anything goes.
    private let needsPrepare: Bool
    private var prepared = false
    private let lock = NSLock()
    private var progress: [Int: (Double) -> Void] = [:]
    /// This device's token for the server (SRV-016): sent on every request, streams included.
    private var _device: DeviceRecord?
    /// Shows the confirm dialog for a guarded request's `409 confirm_required`.
    private weak var _confirmer: Confirmer?
    /// The device check refused a request: (`pair_required` or `device_revoked`, the token it carried).
    private var _onRefused: (@Sendable (String, String) -> Void)?

    var device: DeviceRecord? {
        get { lock.lock(); defer { lock.unlock() }; return _device }
        set { lock.lock(); _device = newValue; lock.unlock() }
    }
    var confirmer: Confirmer? {
        get { lock.lock(); defer { lock.unlock() }; return _confirmer }
        set { lock.lock(); _confirmer = newValue; lock.unlock() }
    }
    var onRefused: (@Sendable (String, String) -> Void)? {
        get { lock.lock(); defer { lock.unlock() }; return _onRefused }
        set { lock.lock(); _onRefused = newValue; lock.unlock() }
    }

    init(base: URL) {
        self.base = base
        self.dial = base
        if case .resolve = ServerAddress.check(base) { needsPrepare = true } else { needsPrepare = false }
        super.init()
        _session = makeSession()
        _streamSession = makeSession(stream: true)
        if base.scheme?.lowercased() == "http", let host = base.host(percentEncoded: false), let ip = ServerAddress.ip(host), !ip.isLoopback {
            routeAddress = ip
        }
    }

    private func makeSession(stream: Bool = false) -> URLSession {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.connectionProxyDictionary = [:]  // never through a proxy
        cfg.httpCookieStorage = nil
        cfg.httpShouldSetCookies = false
        cfg.urlCache = nil
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        cfg.timeoutIntervalForRequest = 60
        cfg.timeoutIntervalForResource = stream ? 60 * 60 * 24 * 365 : 900  // above the longest per-call wait (12 min)
        cfg.httpAdditionalHeaders = ["Switchboard-Client-Api": "\(Self.clientApi)", "Accept-Encoding": "gzip"]
        cfg.waitsForConnectivity = false
        return URLSession(configuration: cfg, delegate: self, delegateQueue: nil)
    }

    var displayHost: String { base.host(percentEncoded: false) ?? base.absoluteString }

    /// Rules 4–6 before anything is sent (at every start and reconnect): a plain-http name is
    /// resolved and every address checked, the route to it must be a mesh.
    func prepare(confirmedName: Bool) async throws {
        switch ServerAddress.check(base) {
        case .fine:
            break
        case .refused:
            throw AppError.message(ServerAddress.refusedMessage(displayHost))
        case .resolve:
            let host = displayHost
            let addrs = try await ServerAddress.resolve(host)
            guard ServerAddress.allMesh(addrs) else { throw AppError.message(ServerAddress.refusedMessage(host)) }
            if !confirmedName { throw NeedsMeshConfirmation(host: host) }
            let ip = addrs[0]
            var c = URLComponents(url: base, resolvingAgainstBaseURL: false)!
            c.host = ip is IPv6Address ? "[\(ip)]" : "\(ip)"
            // URLComponents brackets IPv6 itself for percentEncodedHost; keep it simple.
            if ip is IPv6Address { c.percentEncodedHost = "[\(ip)]" }
            setDial(c.url ?? base, host: base.port.map { "\(host):\($0)" } ?? host, route: ip.isLoopback ? nil : ip)
        }
        try routeCheck()
    }

    private func setDial(_ u: URL, host: String, route: IPAddress?) {
        lock.lock(); defer { lock.unlock() }
        dial = u; hostHeader = host; routeAddress = route; prepared = true
    }

    struct NeedsMeshConfirmation: LocalizedError {
        let host: String
        var errorDescription: String? { ServerAddress.meshQuestion(host) }
    }

    /// Throws when plain http may not go now.
    func routeCheck() throws {
        lock.lock(); let addr = routeAddress; let unchecked = needsPrepare && !prepared; lock.unlock()
        if unchecked { throw AppError.message("Not connected to \(displayHost) yet.") }
        guard let a = addr else { return }
        if let why = MeshRoute.check(a) {
            throw AppError.message("Not sending anything to \(displayHost) over plain http: \(why). Is the mesh up on this computer?")
        }
    }

    /// The requests' session, for a download that streams into a file (BlobDownload).
    var blobSession: URLSession { session }

    var needsRouteWatch: Bool { lock.lock(); defer { lock.unlock() }; return routeAddress != nil }

    /// Aborts every open request (the stream, uploads) and drops kept-alive connections.
    func abortAll() {
        lock.lock()
        let old = [_session, _streamSession]
        _session = makeSession()
        _streamSession = makeSession(stream: true)
        lock.unlock()
        old.forEach { $0?.invalidateAndCancel() }
    }

    // MARK: - Requests

    func url(_ path: String, query: [String: String] = [:]) -> URL {
        lock.lock(); let d = dial; lock.unlock()
        var p = path
        if !p.hasPrefix("/api/") { p = "/api/v1" + (p.hasPrefix("/") ? p : "/" + p) }
        var c = URLComponents(url: d, resolvingAgainstBaseURL: false)!
        // The path may already carry a query (e.g. "?tree=1").
        if let q = p.firstIndex(of: "?") {
            c.percentEncodedPath = String(p[..<q])
            c.percentEncodedQuery = String(p[p.index(after: q)...])
        } else {
            c.percentEncodedPath = p
        }
        if !query.isEmpty {
            var items = c.queryItems ?? []
            for (k, v) in query.sorted(by: { $0.key < $1.key }) { items.append(URLQueryItem(name: k, value: v)) }
            c.queryItems = items
            c.percentEncodedQuery = c.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        }
        return c.url!
    }

    func makeRequest(_ method: String, _ path: String, query: [String: String] = [:], timeout: TimeInterval = 60) -> URLRequest {
        var r = URLRequest(url: url(path, query: query))
        r.httpMethod = method
        r.timeoutInterval = timeout
        lock.lock(); let h = hostHeader; let dev = _device; lock.unlock()
        if let h { r.setValue(h, forHTTPHeaderField: "Host") }
        if let dev, dev.valid { r.setValue("Bearer " + dev.token, forHTTPHeaderField: "Authorization") }
        return r
    }

    /// A 401 from the device check: its hook hears the code and which token the request carried
    /// (an answer about an older token is stale).
    private func noteRefusal(_ r: URLRequest, _ status: Int, _ data: Data) {
        guard status == 401, let code = (try? JSON(data: data))?["error"].stringOrNil,
              code == "pair_required" || code == "device_revoked" else { return }
        let sent = r.value(forHTTPHeaderField: "Authorization").map { String($0.dropFirst("Bearer ".count)) } ?? ""
        onRefused?(code, sent)
    }

    private static func isConfirmRequired(_ status: Int, _ data: Data) -> Bool {
        status == 409 && (try? JSON(data: data))?["error"].stringOrNil == "confirm_required"
    }

    /// A guarded request answered `409 confirm_required`: the confirmer gets a credential (the
    /// dialog), then the request goes once more with it.
    private func confirmAndResend(_ r: URLRequest, body: Data?, purpose: String?,
                                  send: (URLRequest) async throws -> (Data, HTTPURLResponse)) async throws -> (Data, HTTPURLResponse) {
        guard let c = confirmer, let u = r.url else {
            throw AppError.message("This change needs a confirmation, and this app can't ask for one here.")
        }
        let method = r.httpMethod ?? "GET"
        let hold = ConfirmHold(method: method, path: ConfirmTarget.canonical(ConfirmTarget.wire(u)),
                               bodySha256: ConfirmTarget.sha256Hex(body ?? Data()),
                               purpose: purpose ?? ConfirmTarget.purpose(method, u.path))
        let cred = try await c.confirm(hold, via: self)
        var again = r
        again.setValue(cred, forHTTPHeaderField: "X-Switchboard-Confirm")
        do {
            let (d, http) = try await send(again)
            await c.finished(hold, credential: cred, ok: (200..<300).contains(http.statusCode), via: self)
            return (d, http)
        } catch {
            await c.finished(hold, credential: cred, ok: false, via: self)
            throw error
        }
    }

    @discardableResult
    func call(_ method: String, _ path: String, body: JSON? = nil, query: [String: String] = [:], timeout: TimeInterval = 60) async throws -> JSON {
        try await callFull(method, path, body: body, query: query, timeout: timeout).0
    }

    /// Raw bytes of a GET (a skill's file, say).
    func raw(_ path: String, query: [String: String] = [:]) async throws -> (Data, HTTPURLResponse) {
        try routeCheck()
        let (d, r) = try await perform(makeRequest("GET", path, query: query))
        guard (200..<300).contains(r.statusCode) else { throw AppError.http(r.statusCode, "HTTP \(r.statusCode)", .null) }
        return (d, r)
    }

    /// The server's answer as it is (status, headers, bytes): a pull request's media for its
    /// preview, with the byte range the page's player asks for.
    func media(_ pathAndQuery: String, range: String?) async throws -> (Data, HTTPURLResponse) {
        try routeCheck()
        var r = makeRequest("GET", pathAndQuery)
        if let range { r.setValue(range, forHTTPHeaderField: "Range") }
        return try await perform(r)
    }

    func get(_ path: String, query: [String: String] = [:]) async throws -> JSON {
        try await call("GET", path, query: query)
    }

    func callFull(_ method: String, _ path: String, body: JSON? = nil, query: [String: String] = [:], timeout: TimeInterval = 60,
                  purpose: String? = nil) async throws -> (JSON, HTTPURLResponse) {
        try routeCheck()
        var r = makeRequest(method, path, query: query, timeout: timeout)
        if let body {
            r.httpBody = body.data()
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        var (data, resp) = try await perform(r)
        if Self.isConfirmRequired(resp.statusCode, data) {
            (data, resp) = try await confirmAndResend(r, body: r.httpBody, purpose: purpose) { try await self.perform($0) }
        }
        return (try decode(data, resp), resp)
    }

    /// A request that may need a confirmation, with the purpose its card shows.
    @discardableResult
    func confirmed(_ method: String, _ path: String, body: JSON? = nil, purpose: String, timeout: TimeInterval = 60) async throws -> JSON {
        try await callFull(method, path, body: body, timeout: timeout, purpose: purpose).0
    }

    /// Raw bytes up (an attachment, a server update), with progress 0…1.
    func upload(_ method: String, _ path: String, data: Data, contentType: String = "application/octet-stream",
                query: [String: String] = [:], timeout: TimeInterval = 600, progress: ((Double) -> Void)? = nil) async throws -> JSON {
        try routeCheck()
        var r = makeRequest(method, path, query: query, timeout: timeout)
        r.setValue(contentType, forHTTPHeaderField: "Content-Type")
        var (d, http) = try await uploadOnce(r, data: data, progress: progress)
        if Self.isConfirmRequired(http.statusCode, d) {
            (d, http) = try await confirmAndResend(r, body: data, purpose: nil) { try await self.uploadOnce($0, data: data, progress: progress) }
        }
        return try decode(d, http)
    }

    private func uploadOnce(_ r: URLRequest, data: Data, progress: ((Double) -> Void)?) async throws -> (Data, HTTPURLResponse) {
        let s = session
        let (d, resp): (Data, URLResponse) = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { cont in
                let task = s.uploadTask(with: r, from: data) { d, resp, err in
                    if let err { cont.resume(throwing: self.mapError(err)) } else { cont.resume(returning: (d ?? Data(), resp!)) }
                }
                if let progress {
                    self.lock.lock(); self.progress[task.taskIdentifier] = progress; self.lock.unlock()
                }
                task.resume()
            }
        } onCancel: {}
        guard let http = resp as? HTTPURLResponse else { throw AppError.message("No answer") }
        noteRefusal(r, http.statusCode, d)
        return (d, http)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64, totalBytesSent: Int64, totalBytesExpectedToSend: Int64) {
        lock.lock(); let p = progress[task.taskIdentifier]; lock.unlock()
        if totalBytesExpectedToSend > 0 { p?(Double(totalBytesSent) / Double(totalBytesExpectedToSend)) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock(); progress[task.taskIdentifier] = nil; lock.unlock()
    }

    /// No redirects, ever.
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    private func perform(_ r: URLRequest) async throws -> (Data, HTTPURLResponse) {
        do {
            let (data, resp) = try await session.data(for: r)
            guard let http = resp as? HTTPURLResponse else { throw AppError.message("No answer") }
            noteRefusal(r, http.statusCode, data)
            return (data, http)
        } catch {
            throw mapError(error)
        }
    }

    func mapError(_ error: Error) -> Error {
        if error is AppError || error is CancellationError { return error }
        let ns = error as NSError
        if ns.domain == NSURLErrorDomain {
            switch ns.code {
            case NSURLErrorCancelled: return CancellationError()
            case NSURLErrorTimedOut: return AppError.message("The server didn't answer in time.")
            default: return AppError.message("Can't reach Switchboard at \(base.absoluteString). Is the server running?")
            }
        }
        return error
    }

    private func decode(_ data: Data, _ resp: HTTPURLResponse) throws -> JSON {
        let j = (try? JSON(data: data)) ?? .null
        if (200..<300).contains(resp.statusCode) { return j }
        if (300..<400).contains(resp.statusCode) {
            throw AppError.http(resp.statusCode, "The server answered with a redirect, which the app doesn't follow.", j)
        }
        let msg = j["error"].stringOrNil ?? (String(data: data, encoding: .utf8).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) } ?? "")
        throw AppError.http(resp.statusCode, msg.isEmpty ? "HTTP \(resp.statusCode)" : msg, j)
    }

    // MARK: - Blobs: only the server's own /api/v1/blobs/<sha>

    static func validSha(_ sha: String) -> Bool {
        sha.count == 64 && sha.allSatisfy { ("0"..."9").contains($0) || ("a"..."f").contains($0) }
    }

    func blob(_ sha: String) async throws -> Data {
        guard Self.validSha(sha) else { throw AppError.message("Not a file of this server") }
        try routeCheck()
        let r = makeRequest("GET", "/blobs/\(sha)", timeout: 600)
        let (data, resp) = try await perform(r)
        guard (200..<300).contains(resp.statusCode) else { throw AppError.message("Couldn't load the file (HTTP \(resp.statusCode))") }
        return data
    }

    // MARK: - The event stream

    struct Frame: Sendable {
        var event: String
        var data: String
    }

    /// Opens `GET /stream?since=`, yielding frames split on blank lines. The request times out
    /// after 45 s of silence (the server pings every 20 s).
    func stream(since: Int64, path: String = "/stream") -> AsyncThrowingStream<Frame, Error> {
        AsyncThrowingStream { cont in
            let task = Task {
                do {
                    try self.routeCheck()
                    var r = self.makeRequest("GET", path, query: ["since": "\(since)"], timeout: 45)
                    r.setValue("text/event-stream", forHTTPHeaderField: "Accept")
                    let (bytes, resp) = try await self.streamSession.bytes(for: r)
                    guard let http = resp as? HTTPURLResponse else { throw AppError.message("No answer") }
                    guard http.statusCode == 200 else {
                        var d = Data()
                        for try await b in bytes { d.append(b); if d.count > 65536 { break } }
                        self.noteRefusal(r, http.statusCode, d)
                        _ = try self.decode(d, http)
                        throw AppError.http(http.statusCode, "HTTP \(http.statusCode)", .null)
                    }
                    var buf = [UInt8]()
                    buf.reserveCapacity(65536)
                    for try await b in bytes {
                        if b == 13 { continue }  // CR
                        buf.append(b)
                        let n = buf.count
                        if n >= 2 && buf[n - 1] == 10 && buf[n - 2] == 10 {
                            if let f = Self.parseBlock(buf) { cont.yield(f) }
                            buf.removeAll(keepingCapacity: true)
                        }
                    }
                    cont.finish()
                } catch {
                    cont.finish(throwing: self.mapError(error))
                }
            }
            cont.onTermination = { _ in task.cancel() }
        }
    }

    /// Opens a live screen (`GET …/resources/{kind}/screen`), yielding its records as they complete.
    /// A refusal before the stream throws AppError.http with the server's words; a stream that
    /// breaks (a record past 16 MB) ends with an error. 30 s of silence ends it (keep-alives come every 5 s).
    func screen(_ path: String) -> AsyncThrowingStream<ScreenRecords.Record, Error> {
        AsyncThrowingStream { cont in
            let task = Task {
                do {
                    try self.routeCheck()
                    let r = self.makeRequest("GET", path, timeout: 30)
                    let (bytes, resp) = try await self.streamSession.bytes(for: r)
                    guard let http = resp as? HTTPURLResponse else { throw AppError.message("No answer") }
                    guard http.statusCode == 200 else {
                        var d = Data()
                        for try await b in bytes { d.append(b); if d.count > 65536 { break } }
                        self.noteRefusal(r, http.statusCode, d)
                        _ = try self.decode(d, http)
                        throw AppError.http(http.statusCode, "HTTP \(http.statusCode)", .null)
                    }
                    var rec = ScreenRecords()
                    for try await b in bytes {
                        if let r = rec.push(b) { cont.yield(r) }
                        if rec.broken { throw AppError.message("broken") }
                    }
                    cont.finish()
                } catch {
                    cont.finish(throwing: self.mapError(error))
                }
            }
            cont.onTermination = { _ in task.cancel() }
        }
    }

    static func parseBlock(_ bytes: [UInt8]) -> Frame? {
        let text = String(decoding: bytes, as: UTF8.self)
        var event = "", data: [Substring] = []
        for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
            if line.hasPrefix(":") { continue }
            if line.hasPrefix("event:") {
                event = line.dropFirst(6).trimmingCharacters(in: .whitespaces)
            } else if line.hasPrefix("data:") {
                var d = line.dropFirst(5)
                if d.hasPrefix(" ") { d = d.dropFirst() }
                data.append(d)
            }
        }
        if event.isEmpty && data.isEmpty { return nil }
        return Frame(event: event, data: data.joined(separator: "\n"))
    }
}

// MARK: - The chunked upload's requests

extension APIClient: UploadTransport {
    /// (status, JSON); status 0 when the server wasn't reached (a network error, a timeout, the
    /// route not allowed now). A cancel stops the request under way and throws CancellationError.
    func send(_ method: String, _ path: String, query: [String: String], body: Data?, timeout: TimeInterval,
              progress: (@Sendable (Int64) -> Void)?) async throws -> (Int, JSON) {
        guard (try? routeCheck()) != nil else { return (0, .null) }
        var r = makeRequest(method, path, query: query, timeout: timeout)
        do {
            let (d, resp): (Data, URLResponse)
            if let body {
                r.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
                (d, resp) = try await session.upload(for: r, from: body, delegate: progress.map(SentBytes.init))
            } else {
                (d, resp) = try await session.data(for: r)
            }
            guard let http = resp as? HTTPURLResponse else { return (0, .null) }
            noteRefusal(r, http.statusCode, d)
            return (http.statusCode, (try? JSON(data: d)) ?? .null)
        } catch {
            if error is CancellationError || (error as? URLError)?.code == .cancelled || Task.isCancelled { throw CancellationError() }
            return (0, .null)
        }
    }
}

/// A request's bytes sent by now, as they go.
private final class SentBytes: NSObject, URLSessionTaskDelegate, Sendable {
    let report: @Sendable (Int64) -> Void
    init(_ report: @escaping @Sendable (Int64) -> Void) { self.report = report }
    func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64,
                    totalBytesSent: Int64, totalBytesExpectedToSend: Int64) {
        report(totalBytesSent)
    }
}
