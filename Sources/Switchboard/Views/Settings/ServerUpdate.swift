import CryptoKit
import Foundation
import Observation

// Updating the server to the release this app pins (switchboard-core: docs/site/how-to/update.md,
// rest-api.md "Server update and restart"). The release comes from GitHub, an untrusted source:
// its manifest must verify with a pinned release key, name the pinned version, and give for the
// server's CPU the very SHA-256 and size this app pins; the downloaded binary must match them.
// Nothing is uploaded unless all of that holds. The server checks the signature again itself.

/// Version order, as `swbctl version --compare` (switchboard-core: internal/release/semver.go).
enum SemVer {
    struct Parsed {
        var core: [Int64] = [0, 0, 0]
        var pre: [String] = []
        var legacy: Int64 = -1  // the r number of a 0.1.0.rN.gSHA build
    }

    private static func allDigits(_ s: Substring) -> Bool { !s.isEmpty && s.allSatisfy { $0 >= "0" && $0 <= "9" } }
    private static func numeric(_ s: Substring) -> Bool { allDigits(s) && (s.count == 1 || s.first != "0") }
    private static func identifiers(_ s: Substring, pre: Bool) -> Bool {
        for id in s.split(separator: ".", omittingEmptySubsequences: false) {
            if id.isEmpty { return false }
            for c in id where !((c >= "0" && c <= "9") || (c >= "a" && c <= "z") || c == "-") { return false }
            if pre && allDigits(id) && !numeric(id) { return false }
        }
        return true
    }

    static func parse(_ raw: String) -> Parsed? {
        var s = Substring(raw.trimmingCharacters(in: .whitespaces))
        if s.hasPrefix("v") { s = s.dropFirst() }
        if s.isEmpty { return nil }
        var v = Parsed()
        let parts = s.split(separator: ".", omittingEmptySubsequences: false)
        if parts.count >= 4, allDigits(parts[2]), parts[3].count > 1, parts[3].first == "r", allDigits(parts[3].dropFirst()) {
            guard let n = Int64(parts[3].dropFirst()) else { return nil }
            v.legacy = n
            s = Substring(parts[0..<3].joined(separator: "."))
        }
        if let plus = s.firstIndex(of: "+") {
            guard identifiers(s[s.index(after: plus)...], pre: false) else { return nil }
            s = s[..<plus]
        }
        var core = s
        if let dash = s.firstIndex(of: "-") {
            let pre = s[s.index(after: dash)...]
            guard identifiers(pre, pre: true) else { return nil }
            v.pre = pre.split(separator: ".").map(String.init)
            core = s[..<dash]
        }
        let nums = core.split(separator: ".", omittingEmptySubsequences: false)
        guard nums.count == 3 else { return nil }
        for i in 0..<3 {
            guard numeric(nums[i]), let n = Int64(nums[i]) else { return nil }
            v.core[i] = n
        }
        return v
    }

    private static func sign<T: Comparable & SignedNumeric>(_ x: T) -> Int { x < 0 ? -1 : x > 0 ? 1 : 0 }

    private static func comparePre(_ a: String, _ b: String) -> Int {
        let na = allDigits(Substring(a)), nb = allDigits(Substring(b))
        if na && nb {
            if a.count != b.count { return sign(a.count - b.count) }
            return a < b ? -1 : a > b ? 1 : 0
        }
        if na { return -1 }
        if nb { return 1 }
        return a < b ? -1 : a > b ? 1 : 0
    }

    /// -1 when a is older than b, 0 the same, 1 newer; nil when either can't be ordered.
    static func compare(_ a: String, _ b: String) -> Int? {
        guard let va = parse(a), let vb = parse(b) else { return nil }
        for i in 0..<3 where va.core[i] != vb.core[i] { return sign(va.core[i] - vb.core[i]) }
        if va.legacy >= 0 && vb.legacy >= 0 { return sign(va.legacy - vb.legacy) }
        if va.pre.isEmpty && vb.pre.isEmpty { return 0 }
        if va.pre.isEmpty { return 1 }
        if vb.pre.isEmpty { return -1 }
        for i in 0..<min(va.pre.count, vb.pre.count) {
            let c = comparePre(va.pre[i], vb.pre[i])
            if c != 0 { return c }
        }
        return sign(va.pre.count - vb.pre.count)
    }

    /// A release: SemVer without build metadata and without a "dev" pre-release identifier.
    static func isRelease(_ v: String) -> Bool {
        if v.isEmpty || v.hasPrefix("v") { return false }
        for c in v where !((c >= "0" && c <= "9") || (c >= "a" && c <= "z") || c == "." || c == "-") { return false }
        guard let p = parse(v), p.legacy < 0 else { return false }
        return !p.pre.contains("dev")
    }

    /// A development build: "dev", or SemVer with a "dev" pre-release identifier.
    static func isDev(_ v: String) -> Bool {
        if v == "dev" { return true }
        if v != v.trimmingCharacters(in: .whitespaces) || v.hasPrefix("v") { return false }
        guard let p = parse(v), p.legacy < 0 else { return false }
        return p.pre.contains("dev")
    }

    static func isPrerelease(_ v: String) -> Bool {
        guard let p = parse(v) else { return false }
        return p.legacy < 0 && !p.pre.isEmpty
    }

    /// A build from before the releases (0.1.0.r900.g…).
    static func isLegacy(_ v: String) -> Bool {
        v.range(of: #"^\d+\.\d+\.\d+\.r\d+\.g"#, options: .regularExpression) != nil
    }
}

/// The swbctl release this app installs on a server, pinned as the desktop app pins it
/// (Sh1d0w/switchboard:swbctl.lock), with the release keys switchboard-core trusts
/// (internal/release/keys.go; docs/release.pub).
enum ReleasePin {
    static let version = "1.14.0"
    static let repo = "Sh1d0w/switchboard-core"
    struct Asset: Equatable { var sha256: String; var size: Int64 }
    static let assets: [String: Asset] = [
        "swbctl-linux-amd64": Asset(sha256: "6d72ca4b711d3dd26f311df42a5e141eaf1e06312e8370af6fdee1e6a29cd927", size: 47_130_655),
        "swbctl-linux-arm64": Asset(sha256: "5f9bdb0cba436d57cfabb8541fca467f4dd747c0d7e6e4274523968d00e0d6c8", size: 44_322_239),
    ]
    /// Ed25519 public keys, raw 32 bytes in base64: the current key (id c738f503108f64c7) and
    /// the offline next key (id 3ecb92167769dfe8). Both verify any release.
    static let keys = [
        "E/vw5FCGSUD9PQXtSTVfZoA6eaherxgdeOXjEZGzE+0=",
        "O5HiSgHFbpEMAqr7YIHpZw0SWb/nx4P4zv/dslrZYlk=",
    ]
    static let arches = ["amd64", "arm64"]
    static func assetName(_ arch: String) -> String { "swbctl-linux-\(arch)" }
    static func url(_ file: String) -> URL {
        URL(string: "https://github.com/\(repo)/releases/download/v\(version)/\(file)")!
    }
}

enum ReleaseCheck {
    struct Failure: LocalizedError {
        var errorDescription: String?
        init(_ s: String) { errorDescription = s }
    }

    static let maxManifest = 1 << 20

    /// manifest.json against manifest.json.sig, the pinned version and the pinned asset for `asset`.
    /// Answers the asset's pinned SHA-256 and size.
    static func checkManifest(_ manifest: Data, sigLine: String, asset: String,
                              keys: [String] = ReleasePin.keys, pin: String = ReleasePin.version,
                              pinned: [String: ReleasePin.Asset] = ReleasePin.assets) throws -> ReleasePin.Asset {
        guard manifest.count <= maxManifest else { throw Failure("The release's manifest.json is too long.") }
        let line = sigLine.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !line.isEmpty, !line.contains("\n"), let sig = Data(base64Encoded: line), sig.count == 64 else {
            throw Failure("The release's manifest.json.sig isn't a signature (one line of base64, 64 bytes).")
        }
        let trusted = keys.compactMap { Data(base64Encoded: $0) }.compactMap { try? Curve25519.Signing.PublicKey(rawRepresentation: $0) }
        guard !trusted.isEmpty else { throw Failure("This app trusts no release key.") }
        guard trusted.contains(where: { $0.isValidSignature(sig, for: manifest) }) else {
            throw Failure("The release's signature doesn't verify with any release key this app trusts: the files were changed, or signed with another key.")
        }
        guard let j = try? JSON(data: manifest), case .object = j else { throw Failure("The release's manifest.json isn't a release manifest.") }
        guard j["version"].stringOrNil == pin else {
            throw Failure("The release's manifest is for version \(j["version"].string), not \(pin).")
        }
        let a = j["assets"][asset]
        guard let p = pinned[asset], a["sha256"].stringOrNil == p.sha256, case .number(let n) = a["size"], Int64(n) == p.size else {
            throw Failure("The release's manifest doesn't name the file this app pins for \(asset) (its SHA-256 or size differs).")
        }
        return p
    }

    static func sha256Hex(_ d: Data) -> String { SHA256.hash(data: d).map { String(format: "%02x", $0) }.joined() }

    /// The downloaded binary is the pinned one.
    static func checkBinary(_ d: Data, _ a: ReleasePin.Asset) -> Bool {
        Int64(d.count) == a.size && sha256Hex(d) == a.sha256
    }

    /// The body of `PUT /server/update/swbctl.sig`.
    static func updateSig(manifest: Data, sigLine: String) -> Data {
        let o: JSON = ["manifest": .string(manifest.base64EncodedString()),
                       "signature": .string(sigLine.trimmingCharacters(in: .whitespacesAndNewlines))]
        var d = o.data()
        d.append(0x0A)
        return d
    }

    /// The server's refusal of an update, in the app's words (by its code; a server from before
    /// the codes by its words). A code the app doesn't know gets a general sentence.
    /// POST /server/update's body: the version, the staged files' SHA-256s, and `prerelease` only
    /// when the pin is one (a release server moves to a pre-release only on purpose).
    static func updateBody(pin: String, binary: Data, sig: Data) -> JSON {
        var b: [String: JSON] = ["version": .string(pin), "binary_sha256": .string(ConfirmTarget.sha256Hex(binary))]
        if !sig.isEmpty { b["sig_sha256"] = .string(ConfirmTarget.sha256Hex(sig)) }
        if SemVer.isPrerelease(pin) { b["prerelease"] = true }
        return .object(b)
    }

    static func refusal(_ err: String, code: String, serverVersion: String, pin: String = ReleasePin.version) -> String {
        let log = "look at its log on the server: journalctl --user -u switchboard"
        let kind = !code.isEmpty ? code
            : err.contains("hasn't proven itself yet") ? "trial_open"
            : err.contains("older than this server") ? "older_than_server"
            : err.contains("can't be ordered") ? "unordered_version" : ""
        switch kind {
        case "trial_open":
            return "The server's last update hasn't proven itself yet: it hasn't answered since it was installed. Wait a minute and try again; if it stays like this, \(log)"
        case "older_than_server":
            return "The server runs a newer release (\(serverVersion)) than the one this app installs (\(pin)), and a server never goes back to an older release through the app. Update this app instead."
        case "unordered_version":
            return "The server's version (\(serverVersion)) is from before Switchboard's releases, so it takes no update through the app: update it on its computer (see the docs: Update the server and app)."
        case "untrusted_key":
            return "The server doesn't trust the key Switchboard \(pin) is signed with, so it didn't install it: update the server on its computer (see the docs: Update the server and app)."
        case "unsigned", "bad_sig", "bad_manifest", "manifest_mismatch", "version_mismatch":
            return "The server checked Switchboard \(pin) against its signature and refused it, so nothing was installed. Try again; if it keeps refusing, update the server on its computer."
        case "doesnt_run":
            return "Switchboard \(pin) doesn't run on the server, so nothing was installed. Try again; if it keeps failing, \(log)"
        case "package":
            return "A package installed this server: update the package on the server, then restart it."
        case "app_older":
            return "The server is newer than this app: update the app."
        case "not_restartable":
            return "This server can't restart itself into an update: update it on its computer."
        case "already_running":
            return "The server already runs Switchboard \(pin): nothing to install."
        case "upload_busy":
            return "Another upload to the server is under way: try again once it's done."
        default:
            if err.contains("this app is older than the server") { return "The server is newer than this app: update the app." }
            return code.isEmpty ? err : "The server refused the update. Try again; if it keeps refusing, \(log)"
        }
    }
}

/// What Settings → Server (and the foot of the sidebar) offers for the server's version.
enum ServerUpdate {
    enum Offer { case none, update, byHand, package, appOlder, tooOld }

    /// The update offer alone ("" none): to the pinned release, when the server runs an older
    /// release; never to an older one, never from or to a development build.
    nonisolated static func updateOffer(version: String, updatable: Bool, pin: String = ReleasePin.version) -> Offer {
        guard SemVer.isRelease(pin), !SemVer.isDev(version), let c = SemVer.compare(version, pin), c < 0 else { return .none }
        if SemVer.isLegacy(version) { return .byHand }
        return updatable ? .update : .package
    }

    @MainActor static func offer(_ store: AppStore) -> Offer {
        guard store.whoami.exists else { return .none }
        if store.compat.blocked { return .tooOld }
        let o = updateOffer(version: store.whoami["version"].string, updatable: store.whoami["updatable"].bool)
        if o != .none { return o }
        return store.compat == .appOlder ? .appOlder : .none
    }

    /// Update server may be pressed (also while the server is too old for the app).
    @MainActor static func canUpdate(_ store: AppStore) -> Bool {
        store.whoami.exists && store.compat != .appTooOld
            && updateOffer(version: store.whoami["version"].string, updatable: store.whoami["updatable"].bool) == .update
    }
}

/// Runs one update: fetch and verify the pinned release, upload it, install, wait for it.
@MainActor @Observable
final class ServerUpdater {
    static let shared = ServerUpdater()
    var progress = ""       // what's happening now ("" when idle)
    var canStop = false     // until the upload starts
    var error = ""
    var done = ""
    @ObservationIgnored private var task: Task<Void, Never>?
    var running: Bool { !progress.isEmpty }

    func start(_ store: AppStore) {
        guard task == nil, let c = store.client else { return }
        error = ""; done = ""
        let arch = store.whoami["arch"].string
        let was = store.whoami["version"].string
        task = Task {
            defer { self.task = nil; self.progress = ""; self.canStop = false }
            do {
                try await self.run(client: c, arch: arch, was: was)
                self.done = "The server runs Switchboard \(ReleasePin.version) now."
                await store.checkWhoami()
                await store.loadAll()
                store.startStream()
            } catch is CancellationError {
                self.error = "Stopped."
            } catch {
                self.error = error.localizedDescription
                await store.checkWhoami()
            }
        }
    }

    func stop() { if canStop { task?.cancel() } }

    /// Restarts the server into what's installed now (after a package update there).
    func restart(_ store: AppStore) {
        guard task == nil, let c = store.client else { return }
        error = ""; done = ""
        let was = store.whoami["version"].string
        task = Task {
            defer { self.task = nil; self.progress = "" }
            progress = "Restarting the server…"
            do {
                _ = try await c.call("POST", "/server/restart", timeout: 30)
                try? await Task.sleep(for: .seconds(2))  // (it answers just before it goes)
                for _ in 0..<90 {
                    try? await Task.sleep(for: .seconds(1))
                    if let h = try? await c.call("GET", "/health", timeout: 3) {
                        let v = h["version"].string
                        done = v == was ? "The server restarted; it still runs \(v)." : "The server runs Switchboard \(v) now."
                        await store.checkWhoami()
                        return
                    }
                }
                error = "The server didn't come back in time. On it: journalctl --user -u switchboard"
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    /// The whole update against one server (also used by the end-to-end test).
    func run(client c: APIClient, arch: String, was: String) async throws {
        let pin = ReleasePin.version
        guard ReleasePin.arches.contains(arch) else {
            throw ReleaseCheck.Failure("The server says its CPU is \(arch.isEmpty ? "unknown" : arch): there is no Switchboard release for it.")
        }
        let asset = ReleasePin.assetName(arch)
        canStop = true
        progress = "Getting Switchboard \(pin) for the server…"
        let manifest = try await ReleaseDownload.fetch(ReleasePin.url("manifest.json"), limit: ReleaseCheck.maxManifest)
        let sigData = try await ReleaseDownload.fetch(ReleasePin.url("manifest.json.sig"), limit: 4096)
        let sigLine = String(decoding: sigData, as: UTF8.self)
        let pinned = try ReleaseCheck.checkManifest(manifest, sigLine: sigLine, asset: asset)
        let binary = try await ReleaseDownload.binary(asset: asset, pinned: pinned) { [weak self] done, total in
            self?.progress = String(format: "Downloading Switchboard %@ for the server: %.1f of %.1f MB", pin, Double(done) / 1_048_576, Double(total) / 1_048_576)
        }
        guard ReleaseCheck.checkBinary(binary, pinned) else {
            throw ReleaseCheck.Failure("The Switchboard \(pin) downloaded for the server isn't the file this app pins (its SHA-256 or size differs): nothing was uploaded.")
        }
        try Task.checkCancellation()
        canStop = false
        progress = "Uploading the new version…"
        do {
            _ = try await c.upload("PUT", "/server/update/swbctl", data: binary, timeout: 1800) { [weak self] p in
                Task { @MainActor in self?.progress = "Uploading the new version… \(Int(p * 100))%" }
            }
            let sig = ReleaseCheck.updateSig(manifest: manifest, sigLine: sigLine)
            _ = try await c.upload("PUT", "/server/update/swbctl.sig", data: sig, timeout: 120)
            progress = "Installing it…"
            // the one confirmed request of an update: the staged files' hashes bind it to these bytes
            _ = try await c.callFull("POST", "/server/update", body: ReleaseCheck.updateBody(pin: pin, binary: binary, sig: sig), timeout: 300, purpose: "Update the server")
        } catch let e as AppError where e.status >= 400 {
            throw ReleaseCheck.Failure(ReleaseCheck.refusal(e.localizedDescription, code: e.body["code"].string, serverVersion: was))
        }
        progress = "Restarting the server…"
        for i in 0..<90 {
            try? await Task.sleep(for: .seconds(1))
            if let h = try? await c.call("GET", "/health", timeout: 3) {
                let got = h["version"].string
                if got == pin { return }
                if i == 89, got == was { throw ReleaseCheck.Failure("The server still runs \(was): the update didn't take. On it: journalctl --user -u switchboard") }
            }
        }
        throw ReleaseCheck.Failure("The server didn't come back in time. On it: journalctl --user -u switchboard")
    }
}

/// Downloads from GitHub's public release paths: https only (redirects too), no proxy, no
/// cookies, no credentials. The files are checked against the signed manifest afterwards.
enum ReleaseDownload {
    final class Guard: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(request.url?.scheme == "https" ? request : nil)
        }
    }

    static let session: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.httpCookieStorage = nil
        cfg.httpShouldSetCookies = false
        cfg.urlCredentialStorage = nil
        cfg.urlCache = nil
        cfg.timeoutIntervalForRequest = 60
        cfg.timeoutIntervalForResource = 30 * 60
        return URLSession(configuration: cfg, delegate: Guard(), delegateQueue: nil)
    }()

    static func fetch(_ url: URL, limit: Int) async throws -> Data {
        let (d, resp) = try await session.data(from: url)
        guard let h = resp as? HTTPURLResponse else { throw ReleaseCheck.Failure("No answer from GitHub.") }
        guard h.statusCode == 200 else {
            throw ReleaseCheck.Failure("Couldn't get \(url.lastPathComponent) of Switchboard \(ReleasePin.version) (HTTP \(h.statusCode)).")
        }
        guard d.count <= limit else { throw ReleaseCheck.Failure("\(url.lastPathComponent) is too long.") }
        return d
    }

    static var cacheDir: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Switchboard/releases", isDirectory: true)
    }

    /// The pinned binary: from the cache when it's still the pinned file, else downloaded.
    @MainActor static func binary(asset: String, pinned: ReleasePin.Asset, progress: @escaping @MainActor (Int64, Int64) -> Void) async throws -> Data {
        let cached = cacheDir.appendingPathComponent("\(asset)-\(ReleasePin.version)")
        if let d = try? Data(contentsOf: cached), ReleaseCheck.checkBinary(d, pinned) { return d }
        try? FileManager.default.removeItem(at: cached)
        let url = ReleasePin.url(asset)
        let watcher = Task { @MainActor in
            while !Task.isCancelled {
                if let p = progressTask.progress { progress(p.completedUnitCount, max(p.totalUnitCount, pinned.size)) }
                try? await Task.sleep(for: .milliseconds(300))
            }
        }
        defer { watcher.cancel() }
        let file: URL = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { cont in
                let t = session.downloadTask(with: url) { loc, resp, err in
                    if let err { cont.resume(throwing: err); return }
                    guard let loc, let h = resp as? HTTPURLResponse, h.statusCode == 200 else {
                        cont.resume(throwing: ReleaseCheck.Failure("Couldn't download Switchboard \(ReleasePin.version) for the server (HTTP \((resp as? HTTPURLResponse)?.statusCode ?? 0)).")); return
                    }
                    // (the file goes when this returns: keep it)
                    let keep = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                    do { try FileManager.default.moveItem(at: loc, to: keep); cont.resume(returning: keep) } catch { cont.resume(throwing: error) }
                }
                progressTask.set(t)
                t.resume()
            }
        } onCancel: { progressTask.cancel() }
        defer { try? FileManager.default.removeItem(at: file) }
        let d = try Data(contentsOf: file)
        guard ReleaseCheck.checkBinary(d, pinned) else {
            throw ReleaseCheck.Failure("The Switchboard \(ReleasePin.version) downloaded for the server isn't the file this app pins (its SHA-256 or size differs): nothing was uploaded.")
        }
        try? FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        try? d.write(to: cached, options: .atomic)
        return d
    }

    /// The download under way (for its progress and cancelling).
    final class Current: @unchecked Sendable {
        private let lock = NSLock()
        private var t: URLSessionDownloadTask?
        func set(_ t: URLSessionDownloadTask) { lock.lock(); self.t = t; lock.unlock() }
        func cancel() { lock.lock(); t?.cancel(); lock.unlock() }
        var progress: Progress? { lock.lock(); defer { lock.unlock() }; return t?.progress }
    }
    static let progressTask = Current()
}
