import CryptoKit
import Foundation

/// This device's token for one server (SRV-016): shown once at claim or pair, kept per server in
/// a file only this user can read (0600, as the desktop keeps it), never logged.
struct DeviceRecord: Codable, Equatable, Sendable {
    var token: String
    var id: String = ""
    var name: String = ""
    var scope: String = ""
    var caps: [String] = []

    /// `sbd_` and 64 hex digits: anything else isn't a device token and isn't sent.
    var valid: Bool { Self.wellFormed(token) }
    var isOwner: Bool { scope == "owner" }

    static func wellFormed(_ t: String) -> Bool {
        guard t.hasPrefix("sbd_") else { return false }
        let hex = t.dropFirst(4)
        return hex.count == 64 && hex.allSatisfy { $0.isHexDigit }
    }
}

enum DeviceTokenStore {
    /// The folder the tokens live in (Application Support/Switchboard/devices, 0700).
    nonisolated(unsafe) static var folder: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("Switchboard/devices", isDirectory: true)
    }()

    /// One server's key: scheme, host and port, lower-cased; the file is named by its SHA-256.
    static func key(_ server: URL) -> String {
        let scheme = (server.scheme ?? "http").lowercased()
        let host = (server.host(percentEncoded: false) ?? "").lowercased()
        let port = server.port ?? (scheme == "https" ? 443 : 80)
        return "\(scheme)://\(host):\(port)"
    }

    private static func file(_ server: URL) -> URL {
        let h = SHA256.hash(data: Data(key(server).utf8)).map { String(format: "%02x", $0) }.joined()
        return folder.appendingPathComponent(h + ".json")
    }

    static func load(_ server: URL) -> DeviceRecord? {
        guard let d = try? Data(contentsOf: file(server)), let r = try? JSONDecoder().decode(DeviceRecord.self, from: d), r.valid else { return nil }
        return r
    }

    @discardableResult
    static func save(_ r: DeviceRecord, for server: URL) -> Bool {
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let f = file(server)
            let data = try JSONEncoder().encode(r)
            // written 0600 from the start: never a moment where another user could read it
            let tmp = folder.appendingPathComponent(UUID().uuidString + ".tmp")
            guard fm.createFile(atPath: tmp.path, contents: data, attributes: [.posixPermissions: 0o600]) else { return false }
            _ = try? fm.removeItem(at: f)
            try fm.moveItem(at: tmp, to: f)
            return true
        } catch {
            return false
        }
    }

    static func remove(_ server: URL) {
        try? FileManager.default.removeItem(at: file(server))
    }
}

/// What the server says about device auth (`/whoami` → `security`).
struct SecurityState: Equatable {
    var mode = ""          // none, locked, optional, grace, enforced ("" from a server before it)
    var claimed = false
    var claimAvailable = false
    var graceUntil: Int64 = 0
    var graceExpired = false
    var device: JSON = .null   // the caller's own device, for a paired caller

    init() {}
    init(_ j: JSON) {
        mode = j["mode"].string
        claimed = j["claimed"].bool
        claimAvailable = j["claim_available"].bool
        graceUntil = j["grace_until"].int64
        graceExpired = j["grace_expired"].bool
        device = j["device"]
    }
    /// A server that checks devices at all.
    var checks: Bool { !mode.isEmpty && mode != "none" }
}

/// Which way in the gate offers, and its note.
enum SecurityGate: Equatable {
    case claim(String)
    case pair(String)

    var note: String {
        switch self { case .claim(let s), .pair(let s): return s }
    }

    static let signedOut = "This device was signed out. Pair this app with a code from an Owner device. If no Owner device is left, run swbctl auth recover on the server's computer."

    /// The desktop's applySecurity: the gate follows the server's mode alone. Locked and enforced
    /// refuse unpaired callers; optional and grace serve them (grace's planned end is a banner's
    /// date, never a cutoff). A device whose token was refused stays gated until it pairs again.
    static func decide(_ s: SecurityState, paired: Bool, revoked: Bool) -> SecurityGate? {
        guard s.checks else { return nil }
        let claimOpen = s.claimAvailable && !s.claimed
        if claimOpen && !paired && s.mode == "locked" {
            return .claim("This server has no device yet. Enter the bootstrap secret it printed at its first start.")
        }
        if !paired && revoked { return .pair(signedOut) }
        if !paired && (s.mode == "locked" || s.mode == "enforced") {
            return .pair(s.claimAvailable
                         ? "Pair this app with an Owner device, or enter the bootstrap secret."
                         : "Pair this app with a code from an Owner device. If no Owner device is left, run swbctl auth recover on the server's computer.")
        }
        return nil
    }
}

/// The request a confirmation is raised for: what the server binds a confirm token or card to.
struct ConfirmHold: Sendable {
    var method: String
    /// The canonical target (the escaped path as on the wire, the query re-encoded as Go does).
    var path: String
    var bodySha256: String
    var purpose: String
}

/// The credential a held request is sent with once: a confirm token (`sbd_…`) or an approved card id.
typealias ConfirmCredential = String

/// The app's side of a confirmation: shows the dialog and gives back a credential, or throws
/// (cancelled, denied, expired). Set on the APIClient by the store.
protocol Confirmer: AnyObject, Sendable {
    func confirm(_ hold: ConfirmHold, via client: APIClient) async throws -> ConfirmCredential
    /// The held request went with that credential and ended so (2xx or not): a card that didn't
    /// end in its change is cancelled.
    func finished(_ hold: ConfirmHold, credential: ConfirmCredential, ok: Bool, via client: APIClient) async
}

enum ConfirmTarget {
    /// The target as it goes on the wire: the URL's percent-encoded path and query.
    static func wire(_ url: URL) -> String {
        let c = URLComponents(url: url, resolvingAgainstBaseURL: false)
        var p = c?.percentEncodedPath ?? url.path
        if p.isEmpty { p = "/" }
        if let q = c?.percentEncodedQuery { p += "?" + q }
        return p
    }

    /// The server's canonical form (core's TestCanonicalTarget): the path as sent; the query
    /// parsed as Go's url.ParseQuery and written as url.Values.Encode (keys sorted, every value
    /// kept in order, escaped). A query that doesn't parse is bound as sent; one that encodes to
    /// nothing is no query.
    static func canonical(_ target: String) -> String {
        guard let q = target.firstIndex(of: "?") else { return target }
        let path = String(target[..<q])
        let raw = target[target.index(after: q)...]
        if raw.isEmpty { return path }
        var pairs: [(key: [UInt8], value: [UInt8])] = []
        for seg in raw.split(separator: "&", omittingEmptySubsequences: true) {
            if seg.contains(";") { return target }
            let (k, v): (Substring, Substring)
            if let eq = seg.firstIndex(of: "=") { k = seg[..<eq]; v = seg[seg.index(after: eq)...] } else { k = seg; v = "" }
            guard let key = unescape(k), let val = unescape(v) else { return target }
            pairs.append((key, val))
        }
        if pairs.isEmpty { return path }
        // a stable sort on the key's bytes (UTF-8 byte order is code-point order)
        let sorted = pairs.enumerated().sorted { a, b in
            a.element.key.lexicographicallyPrecedes(b.element.key) || (a.element.key == b.element.key && a.offset < b.offset)
        }.map(\.element)
        return path + "?" + sorted.map { escape($0.key) + "=" + escape($0.value) }.joined(separator: "&")
    }

    /// Go's QueryUnescape: `+` is a space, `%XX` a byte; a bad escape is nil.
    private static func unescape(_ s: Substring) -> [UInt8]? {
        var out: [UInt8] = []
        let b = Array(s.utf8)
        var i = 0
        while i < b.count {
            let c = b[i]
            if c == UInt8(ascii: "%") {
                guard i + 2 < b.count, let h = hex(b[i + 1]), let l = hex(b[i + 2]) else { return nil }
                out.append(h << 4 | l); i += 3
            } else if c == UInt8(ascii: "+") {
                out.append(32); i += 1
            } else {
                out.append(c); i += 1
            }
        }
        return out
    }

    private static func hex(_ c: UInt8) -> UInt8? {
        switch c {
        case 48...57: return c - 48
        case 65...70: return c - 55
        case 97...102: return c - 87
        default: return nil
        }
    }

    /// Go's QueryEscape: unreserved bytes as they are, a space as `+`, the rest `%XX` (upper case).
    private static func escape(_ bytes: [UInt8]) -> String {
        var s = ""
        for c in bytes {
            switch c {
            case 65...90, 97...122, 48...57, UInt8(ascii: "-"), UInt8(ascii: "_"), UInt8(ascii: "."), UInt8(ascii: "~"):
                s.append(Character(UnicodeScalar(c)))
            case 32:
                s.append("+")
            default:
                s += String(format: "%%%02X", c)
            }
        }
        return s
    }

    static func sha256Hex(_ d: Data) -> String {
        SHA256.hash(data: d).map { String(format: "%02x", $0) }.joined()
    }

    /// The purpose a card shows for a guarded request, from its method and path.
    static func purpose(_ method: String, _ path: String) -> String {
        let p = path.split(separator: "?").first.map(String.init) ?? path
        func has(_ s: String) -> Bool { p.contains(s) }
        if has("/restore") { return "Restore a backup into this server" }
        if has("/backup") { return "Change the backups" }
        if has("/vault/export") { return "Export the vault key" }
        if has("/vault/rotate") { return "Rotate the vault key" }
        if has("/vault/retired-keys") { return "Forget retired vault keys" }
        // (a server from before update_one_confirm takes three cards: the Owner's list says which is which)
        if p.hasSuffix("/server/update/swbctl.sig") { return "Update the server: the binary's signature" }
        if p.hasSuffix("/server/update/swbctl") { return "Update the server: the binary" }
        if has("/server/update") { return "Update the server" }
        if has("/server/restart") { return "Restart the server" }
        if has("/auth/pair/code") { return "Create an Owner pairing code" }
        if has("/auth/devices") { return method == "POST" ? "Revoke an Owner device" : "Change an Owner device's access" }
        if has("/providers") { return method == "DELETE" ? "Remove a model provider" : "Change a model provider" }
        if has("/openrouter") { return "Connect OpenRouter" }
        if has("/mcp") { return "Change a connected tool server" }
        if has("/connections") { return method == "DELETE" ? "Remove a Git connection" : "Change a Git connection" }
        if has("/machines") { return method == "DELETE" ? "Remove a machine" : "Change a machine" }
        if has("/projects") { return method == "DELETE" ? "Delete a project" : "Change a project" }
        if has("/registry") { return "Change a registry login" }
        if has("/secrets") || has("/settings") { return "Change the server's settings" }
        return "\(method) \(p.replacingOccurrences(of: "/api/v1", with: ""))"
    }
}

/// A confirmation was cancelled, denied or ran out: the held request didn't go.
struct ConfirmRefused: LocalizedError {
    let reason: String
    var errorDescription: String? { reason }
    static let cancelled = ConfirmRefused(reason: "Cancelled: the change wasn't made.")
}
