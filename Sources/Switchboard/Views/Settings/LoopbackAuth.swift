import Foundation
import Network

/// A one-use listener on this computer's loopback interface for a browser sign-in to come back
/// to (OpenRouter's and connected tools' OAuth). Only the sign-in's own path (and, for a tool
/// sign-in, its state) is answered; anything else gets a 404 and the listener keeps waiting.
@MainActor
final class LoopbackAuth {
    enum Outcome { case query([String: String], hasIss: Bool), failed(String) }

    private var listeners: [NWListener] = []
    private(set) var port: UInt16 = 0
    private var expectedPath = ""
    private var expectedState = ""
    private var done = false
    private var timeout: Task<Void, Never>?
    private var onDone: ((Outcome) -> Void)?
    /// It stays open after the browser came back, for a second round (`expect` arms it again),
    /// until it's cancelled or its time is up.
    var stays = false
    /// What the page says when the browser comes back (title, text).
    var okPage = ("Back to Switchboard", "You can close this tab: Switchboard finishes the sign-in.")

    var callbackBase: String { "http://localhost:\(port)/callback" }   // OpenRouter
    var callbackURL: String { "http://127.0.0.1:\(port)/callback" }    // connected tools

    /// Listens on 127.0.0.1 (and ::1 on the same port when it can), on `preferred` if free,
    /// else a free port.
    func listen(preferred: UInt16 = 0, timeoutSeconds: Int = 600, onDone: @escaping (Outcome) -> Void) async -> Bool {
        self.onDone = onDone
        var ports: [UInt16] = []
        if preferred != 0 { ports.append(preferred) }
        ports.append(0)
        for p in ports {
            if let (l, bound) = await start(host: .ipv4(.loopback), port: p) {
                listeners = [l]
                port = bound
                if let (l6, _) = await start(host: .ipv6(.loopback), port: bound) { listeners.append(l6) }
                timeout = Task { [weak self] in
                    try? await Task.sleep(for: .seconds(timeoutSeconds))
                    if Task.isCancelled { return }
                    self?.finish(.failed("The browser didn't come back in time. Connect again when you're ready."))
                }
                return true
            }
        }
        return false
    }

    func expect(path: String, state: String = "") {
        expectedPath = path
        expectedState = state
    }

    func cancel() { finish(.failed("cancelled")) }

    private func finish(_ o: Outcome) {
        if done { return }
        done = true
        timeout?.cancel()
        for l in listeners { l.cancel() }
        let cb = onDone
        onDone = nil
        cb?(o)
    }

    private func start(host: NWEndpoint.Host, port: UInt16) async -> (NWListener, UInt16)? {
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = false
        params.requiredLocalEndpoint = .hostPort(host: host, port: NWEndpoint.Port(rawValue: port) ?? .any)
        guard let l = try? NWListener(using: params) else { return nil }
        l.newConnectionHandler = { [weak self] conn in
            Task { @MainActor in self?.accept(conn) }
        }
        return await withCheckedContinuation { cont in
            let once = Once()
            l.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if once.first() { cont.resume(returning: (l, l.port?.rawValue ?? 0)) }
                case .failed, .cancelled:
                    if once.first() { l.cancel(); cont.resume(returning: nil) }
                default: break
                }
            }
            l.start(queue: .main)
        }
    }

    private final class Once: @unchecked Sendable {
        private let lock = NSLock()
        private var done = false
        func first() -> Bool { lock.lock(); defer { lock.unlock() }; if done { return false }; done = true; return true }
    }

    private func accept(_ c: NWConnection) {
        if done { c.cancel(); return }
        c.start(queue: .main)
        let kill = Task {
            // (called off once the request is in: closing then would cut the reply short)
            guard (try? await Task.sleep(for: .seconds(10))) != nil else { return }
            c.cancel()
        }
        read(c, buf: Data(), kill: kill)
    }

    private func read(_ c: NWConnection, buf: Data, kill: Task<Void, Never>) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] data, _, isComplete, error in
            Task { @MainActor in
                guard let self else { c.cancel(); return }
                var b = buf
                if let data { b.append(data) }
                if b.count > 8192 || error != nil { c.cancel(); kill.cancel(); return }
                if b.range(of: Data("\r\n\r\n".utf8)) == nil {
                    if isComplete { c.cancel(); kill.cancel(); return }
                    self.read(c, buf: b, kill: kill)
                    return
                }
                kill.cancel()
                self.handle(c, head: b)
            }
        }
    }

    nonisolated static func sameSecret(_ a: String, _ b: String) -> Bool {
        let x = Array(a.utf8), y = Array(b.utf8)
        guard !x.isEmpty, x.count == y.count else { return false }
        var diff: UInt8 = 0
        for i in 0..<x.count { diff |= x[i] ^ y[i] }
        return diff == 0
    }

    /// The request line's method and target ("GET /callback/x?code=1 HTTP/1.1").
    nonisolated static func requestLine(_ head: Data) -> (String, String)? {
        let text = String(decoding: head, as: UTF8.self)
        guard let first = text.components(separatedBy: "\r\n").first else { return nil }
        let parts = first.split(separator: " ", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[2].hasPrefix("HTTP/1."), parts[1].hasPrefix("/") else { return nil }
        return (String(parts[0]), String(parts[1]))
    }

    private func handle(_ c: NWConnection, head: Data) {
        guard let (method, target) = Self.requestLine(head), method == "GET",
              let comps = URLComponents(string: "http://localhost" + target) else {
            respond(c, 400, "Not understood", ""); return
        }
        guard !done, !expectedPath.isEmpty, Self.sameSecret(comps.percentEncodedPath, expectedPath) else {
            respond(c, 404, "Not found", ""); return
        }
        var q: [String: String] = [:]
        for item in comps.queryItems ?? [] where q[item.name] == nil { q[item.name] = item.value ?? "" }
        if !expectedState.isEmpty && !Self.sameSecret(q["state"] ?? "", expectedState) {
            respond(c, 404, "Not found", ""); return
        }
        let hasIss = comps.queryItems?.contains { $0.name == "iss" } ?? false
        if expectedState.isEmpty && (q["code"] ?? "").isEmpty {
            respond(c, 400, "Not connected", "OpenRouter didn't connect your account. You can close this tab and try again in Switchboard.")
            finish(.failed("OpenRouter didn't connect the account (was it declined?). Try again when you're ready."))
            return
        }
        respond(c, 200, okPage.0, okPage.1)
        if stays { expectedPath = ""; onDone?(.query(q, hasIss: hasIss)); return }
        finish(.query(q, hasIss: hasIss))
    }

    private func respond(_ c: NWConnection, _ status: Int, _ title: String, _ text: String) {
        func esc(_ s: String) -> String {
            s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
                .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
        }
        let html = """
            <!doctype html><meta charset="utf-8"><meta name="viewport" content="width=device-width"><title>\(esc(title))</title>\
            <body style="margin:0;font:16px -apple-system,system-ui,sans-serif;display:grid;place-items:center;height:100vh">\
            <div style="max-width:460px;padding:32px;text-align:center"><h2 style="font-weight:600;margin:0 0 10px">\(esc(title))</h2>\
            <p style="opacity:.7;line-height:1.5;margin:0">\(esc(text))</p></div>
            """
        let body = Data(html.utf8)
        let reason = status == 200 ? "OK" : status == 404 ? "Not Found" : "Bad Request"
        var out = Data("HTTP/1.1 \(status) \(reason)\r\nContent-Type: text/html; charset=utf-8\r\nContent-Security-Policy: default-src 'none'; style-src 'unsafe-inline'\r\nCache-Control: no-store\r\nReferrer-Policy: no-referrer\r\nConnection: close\r\nContent-Length: \(body.count)\r\n\r\n".utf8)
        out.append(body)
        c.send(content: out, completion: .contentProcessed { _ in c.cancel() })
    }
}
