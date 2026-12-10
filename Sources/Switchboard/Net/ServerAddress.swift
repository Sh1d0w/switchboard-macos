import Foundation
import Network

/// The client address rules (client contract §1, "Choosing the server"). Whoever reaches the
/// server controls it, and the app sends it everything, so plain http goes only where it can't
/// be read on the way: this computer, or a mesh (private, CGNAT or unique-local addresses,
/// which WireGuard and the like encrypt). Never in the clear to a public address.
enum ServerAddress {
    enum Plain { case fine, resolve, refused }

    /// Parses an IP literal (brackets removed), mapping IPv4-mapped IPv6 back to IPv4.
    static func ip(_ host: String) -> IPAddress? {
        var h = host
        if h.hasPrefix("["), h.hasSuffix("]") { h = String(h.dropFirst().dropLast()) }
        if let v4 = IPv4Address(h) { return v4 }
        if let v6 = IPv6Address(h) {
            if let mapped = v6.asIPv4 { return mapped }
            return v6
        }
        return nil
    }

    static func literal(_ host: String) -> Bool { host == "localhost" || ip(host) != nil }

    /// Plain http to this address is fine: loopback, private (incl. unique-local fc00::/7) or
    /// CGNAT 100.64.0.0/10. Link-local isn't.
    static func meshIP(_ a: IPAddress) -> Bool {
        if a.isLoopback { return true }
        return meshRange(a)
    }

    /// private (incl. unique-local) or CGNAT: where a mesh's addresses live
    static func meshRange(_ a: IPAddress) -> Bool {
        let b = [UInt8](a.rawValue)
        if b.count == 4 {
            if b[0] == 10 { return true }
            if b[0] == 172 && (b[1] & 0xF0) == 16 { return true }
            if b[0] == 192 && b[1] == 168 { return true }
            if b[0] == 100 && (b[1] & 0xC0) == 64 { return true }
            return false
        }
        if b.count == 16 { return (b[0] & 0xFE) == 0xFC }
        return false
    }

    static func allMesh(_ addrs: [IPAddress]) -> Bool { !addrs.isEmpty && addrs.allSatisfy(meshIP) }

    /// Trimmed, trailing slashes removed, a scheme added when none was typed (https for a
    /// dotted name, http for an IP address, localhost or a name with no dot); nil when it can't
    /// be a server's address.
    static func normalize(_ raw: String) -> String? {
        var url = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while url.hasSuffix("/") { url.removeLast() }
        if url.isEmpty { return nil }
        if !url.contains("://") {
            var host = String(url.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false).first ?? "")
            if host.hasPrefix("[") {
                host = String(host.dropFirst().split(separator: "]").first ?? "")
            } else if host.filter({ $0 == ":" }).count == 1 {
                host = String(host.split(separator: ":").first ?? "")
            }
            url = (literal(host) || !host.contains(".") ? "http://" : "https://") + url
        }
        guard let c = URLComponents(string: url), let scheme = c.scheme?.lowercased(),
            scheme == "http" || scheme == "https", let host = c.host, !host.isEmpty,
            c.path.isEmpty, c.user == nil, c.password == nil, c.query == nil, c.fragment == nil
        else { return nil }
        return scheme + url.dropFirst(c.scheme!.count)
    }

    /// https, or http to this computer or a mesh IP (fine); http to a name (resolve: fine only
    /// when every address it resolves to is a mesh one); http to a public IP (refused).
    static func check(_ u: URL) -> Plain {
        let host = u.host(percentEncoded: false) ?? ""
        if u.scheme?.lowercased() == "https" || host == "localhost" { return .fine }
        if let a = ip(host) { return meshIP(a) ? .fine : .refused }
        return .resolve
    }

    static let invalidMessage = "Enter the server's address, e.g. https://box.your-tailnet.ts.net or http://10.8.0.1:7777"

    static func refusedMessage(_ host: String) -> String {
        "Use https for \(host): plain http goes only to this computer or a mesh (WireGuard, Tailscale, NetBird, ZeroTier, Nebula), and that isn't one of its addresses."
    }

    static func meshQuestion(_ host: String) -> String {
        "\(host) is reached over plain http. That's safe only on a mesh that encrypts it (WireGuard, Tailscale, NetBird, ZeroTier, Nebula), never on a LAN. Connect anyway?"
    }

    /// Resolves a name to its addresses (IPv4 first), off the main thread.
    static func resolve(_ host: String) async throws -> [IPAddress] {
        try await Task.detached {
            var hints = addrinfo(ai_flags: 0, ai_family: AF_UNSPEC, ai_socktype: SOCK_STREAM, ai_protocol: 0,
                                 ai_addrlen: 0, ai_canonname: nil, ai_addr: nil, ai_next: nil)
            var res: UnsafeMutablePointer<addrinfo>?
            let rc = getaddrinfo(host, nil, &hints, &res)
            guard rc == 0 else {
                throw AppError.message("Couldn't find \(host): \(String(cString: gai_strerror(rc)))")
            }
            defer { freeaddrinfo(res) }
            var v4: [IPAddress] = [], v6: [IPAddress] = []
            var p = res
            while let ai = p {
                if let sa = ai.pointee.ai_addr {
                    if ai.pointee.ai_family == AF_INET {
                        var sin = sockaddr_in()
                        memcpy(&sin, sa, MemoryLayout<sockaddr_in>.size)
                        let d = withUnsafeBytes(of: &sin.sin_addr) { Data($0) }
                        if let a = IPv4Address(d), !v4.contains(where: { $0.rawValue == a.rawValue }) { v4.append(a) }
                    } else if ai.pointee.ai_family == AF_INET6 {
                        var sin6 = sockaddr_in6()
                        memcpy(&sin6, sa, MemoryLayout<sockaddr_in6>.size)
                        let d = withUnsafeBytes(of: &sin6.sin6_addr) { Data($0) }
                        if let a = IPv6Address(d) {
                            let x: IPAddress = a.asIPv4 ?? a
                            if !v6.contains(where: { $0.rawValue == x.rawValue }) { v6.append(x) }
                        }
                    }
                }
                p = ai.pointee.ai_next
            }
            return v4 + v6
        }.value
    }
}

extension IPAddress {
    var isLoopback: Bool {
        let b = [UInt8](rawValue)
        if b.count == 4 { return b[0] == 127 }
        if b.count == 16 { return b[0..<15].allSatisfy { $0 == 0 } && b[15] == 1 }
        return false
    }
    var isLinkLocalOrMulticast: Bool {
        let b = [UInt8](rawValue)
        if b.count == 4 { return (b[0] == 169 && b[1] == 254) || (b[0] & 0xF0) == 224 }
        if b.count == 16 { return (b[0] == 0xFE && (b[1] & 0xC0) == 0x80) || b[0] == 0xFF }
        return false
    }
    var urlHost: String {
        if self is IPv6Address { return "[\(self)]" }
        return "\(self)"
    }
}

enum AppError: LocalizedError {
    case message(String)
    case http(Int, String, JSON)
    var errorDescription: String? {
        switch self {
        case .message(let s): return s
        case .http(_, let s, _): return s
        }
    }
    var status: Int { if case .http(let c, _, _) = self { return c } else { return 0 } }
    var body: JSON { if case .http(_, _, let b) = self { return b } else { return .null } }
}
