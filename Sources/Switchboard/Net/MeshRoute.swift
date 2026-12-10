import Darwin
import Foundation
import Network

/// Plain http to the server leaves this Mac only through a mesh (VPN) interface (client
/// contract §1, rule 6). The kernel's route to the address must go out of a tunnel device
/// (`utun*`, as Tailscale, WireGuard and NetBird make on macOS; `tun*`, `tap*`, `wg*`,
/// `ipsec*`) that has no public address and routes no internet addresses (no default route:
/// a full-tunnel VPN would carry the traffic to its provider). While the mesh is down, or when
/// a LAN uses the same range, nothing is sent.
enum MeshRoute {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var cache: [String: (at: Date, why: String?)] = [:]

    /// nil when plain http to `addr` is safe now; otherwise why not. Loopback is always fine.
    /// Cached for about a second, as the contract allows.
    static func check(_ addr: IPAddress) -> String? {
        if addr.isLoopback { return nil }
        let key = "\(addr)"
        lock.lock()
        if let c = cache[key], Date().timeIntervalSince(c.at) < 1 { lock.unlock(); return c.why }
        lock.unlock()
        let why = evaluate(addr)
        lock.lock(); cache[key] = (Date(), why); lock.unlock()
        return why
    }

    static func evaluate(_ addr: IPAddress) -> String? {
        guard let ifIndex = routeInterface(addr) else { return "this computer has no route to it" }
        var nameBuf = [CChar](repeating: 0, count: Int(IF_NAMESIZE) + 1)
        guard if_indextoname(UInt32(ifIndex), &nameBuf) != nil else { return "its route's interface can't be told" }
        let name = String(cString: nameBuf)
        let tunnelPrefixes = ["utun", "tun", "tap", "wg", "ipsec", "ppp", "zt", "nebula"]
        guard tunnelPrefixes.contains(where: { name.hasPrefix($0) }) else {
            return "the route goes through \(name), which isn't a mesh (VPN) interface"
        }
        if let pub = publicAddress(on: name) { return "\(name) has a public address (\(pub))" }
        if let wide = wideRoute(ifIndex: ifIndex) {
            return "\(name) also routes \(wide), so it may carry traffic outside the mesh"
        }
        return nil
    }

    // MARK: - The interface the kernel routes an address through (PF_ROUTE RTM_GET)

    private static func roundup(_ a: Int) -> Int { a > 0 ? (1 + ((a - 1) | (MemoryLayout<UInt32>.size - 1))) : MemoryLayout<UInt32>.size }

    static func routeInterface(_ addr: IPAddress) -> Int? {
        let fd = socket(PF_ROUTE, SOCK_RAW, AF_UNSPEC)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var tv = timeval(tv_sec: 1, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

        let raw = [UInt8](addr.rawValue)
        var sa = [UInt8]()
        if raw.count == 4 {
            var sin = sockaddr_in()
            sin.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            sin.sin_family = sa_family_t(AF_INET)
            withUnsafeMutableBytes(of: &sin.sin_addr) { $0.copyBytes(from: raw) }
            sa = withUnsafeBytes(of: &sin) { [UInt8]($0) }
        } else {
            var sin6 = sockaddr_in6()
            sin6.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
            sin6.sin6_family = sa_family_t(AF_INET6)
            withUnsafeMutableBytes(of: &sin6.sin6_addr) { $0.copyBytes(from: raw) }
            sa = withUnsafeBytes(of: &sin6) { [UInt8]($0) }
        }
        // RTA_IFP asks the kernel to name the interface in the answer.
        var dl = sockaddr_dl()
        dl.sdl_len = UInt8(MemoryLayout<sockaddr_dl>.size)
        dl.sdl_family = sa_family_t(AF_LINK)
        let dlBytes = withUnsafeBytes(of: &dl) { [UInt8]($0) }

        let hdrSize = MemoryLayout<rt_msghdr>.size
        let total = hdrSize + roundup(sa.count) + roundup(dlBytes.count)
        var msg = [UInt8](repeating: 0, count: total)
        let seq = Int32.random(in: 1..<Int32.max)
        var hdr = rt_msghdr()
        hdr.rtm_msglen = UInt16(total)
        hdr.rtm_version = UInt8(RTM_VERSION)
        hdr.rtm_type = UInt8(RTM_GET)
        hdr.rtm_addrs = RTA_DST | RTA_IFP
        hdr.rtm_pid = getpid()
        hdr.rtm_seq = seq
        hdr.rtm_flags = RTF_UP | RTF_HOST
        withUnsafeBytes(of: &hdr) { msg.replaceSubrange(0..<hdrSize, with: $0) }
        msg.replaceSubrange(hdrSize..<(hdrSize + sa.count), with: sa)
        let off = hdrSize + roundup(sa.count)
        msg.replaceSubrange(off..<(off + dlBytes.count), with: dlBytes)

        guard write(fd, msg, total) == total else { return nil }
        var buf = [UInt8](repeating: 0, count: 2048)
        for _ in 0..<20 {
            let n = read(fd, &buf, buf.count)
            if n <= 0 { return nil }
            let reply = buf.withUnsafeBytes { $0.load(as: rt_msghdr.self) }
            if reply.rtm_seq == seq && reply.rtm_pid == getpid() {
                if reply.rtm_errno != 0 { return nil }
                return Int(reply.rtm_index)
            }
        }
        return nil
    }

    // MARK: - The interface's own addresses

    static func publicAddress(on ifname: String) -> String? {
        var ifap: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifap) == 0 else { return nil }
        defer { freeifaddrs(ifap) }
        var p = ifap
        while let ifa = p {
            defer { p = ifa.pointee.ifa_next }
            guard String(cString: ifa.pointee.ifa_name) == ifname, let sa = ifa.pointee.ifa_addr else { continue }
            if let a = ipAddress(sa), !(ServerAddress.meshRange(a) || a.isLinkLocalOrMulticast || a.isLoopback) {
                return "\(a)"
            }
        }
        return nil
    }

    static func ipAddress(_ sa: UnsafePointer<sockaddr>) -> IPAddress? {
        switch Int32(sa.pointee.sa_family) {
        case AF_INET:
            return sa.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { p in
                var a = p.pointee.sin_addr
                return IPv4Address(withUnsafeBytes(of: &a) { Data($0) })
            }
        case AF_INET6:
            return sa.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { p in
                var a = p.pointee.sin6_addr
                guard let v6 = IPv6Address(withUnsafeBytes(of: &a) { Data($0) }) else { return nil }
                return v6.asIPv4 ?? v6
            }
        default: return nil
        }
    }

    // MARK: - Routes through the interface (sysctl NET_RT_DUMP)

    /// A destination the interface routes that lies outside the mesh ranges (a default route
    /// included), or nil. Interface-scoped routes (RTF_IFSCOPE) only carry traffic bound to that
    /// interface and are left out.
    static func wideRoute(ifIndex: Int) -> String? {
        for family in [AF_INET, AF_INET6] {
            var mib: [Int32] = [CTL_NET, PF_ROUTE, 0, family, NET_RT_DUMP, 0]
            var len = 0
            guard sysctl(&mib, 6, nil, &len, nil, 0) == 0, len > 0 else { continue }
            var buf = [UInt8](repeating: 0, count: len)
            guard sysctl(&mib, 6, &buf, &len, nil, 0) == 0 else { continue }
            var off = 0
            while off + MemoryLayout<rt_msghdr>.size <= len {
                let hdr = buf.withUnsafeBytes { $0.load(fromByteOffset: off, as: rt_msghdr.self) }
                let msgLen = Int(hdr.rtm_msglen)
                if msgLen <= 0 { break }
                defer { off += msgLen }
                guard Int(hdr.rtm_index) == ifIndex else { continue }
                if hdr.rtm_flags & RTF_IFSCOPE != 0 { continue }
                if hdr.rtm_flags & (RTF_BLACKHOLE | RTF_REJECT) != 0 { continue }
                var p = off + MemoryLayout<rt_msghdr>.size
                var dst: [UInt8]? = nil, mask: [UInt8]? = nil, dstFamily: Int32 = 0
                for bit in 0..<Int(RTAX_MAX) {
                    guard hdr.rtm_addrs & (1 << bit) != 0, p < off + msgLen else { continue }
                    let saLen = Int(buf[p])
                    let fam = Int32(buf[p + 1])
                    let bytes = Array(buf[p..<min(p + max(saLen, 0), off + msgLen)])
                    if bit == Int(RTAX_DST) { dst = bytes; dstFamily = fam }
                    if bit == Int(RTAX_NETMASK) { mask = bytes }
                    p += roundup(saLen)
                }
                guard let d = dst else { continue }
                let addrOff = dstFamily == AF_INET6 ? 8 : 4
                let addrLen = dstFamily == AF_INET6 ? 16 : 4
                guard dstFamily == AF_INET || dstFamily == AF_INET6, d.count >= addrOff + addrLen else { continue }
                let addrBytes = Array(d[addrOff..<(addrOff + addrLen)])
                var prefix = addrLen * 8
                if hdr.rtm_flags & RTF_HOST == 0 {
                    // A netmask sockaddr may be cut short: the missing bytes are zero.
                    var m = [UInt8](repeating: 0, count: addrLen)
                    if let mk = mask {
                        for i in 0..<addrLen where addrOff + i < mk.count { m[i] = mk[addrOff + i] }
                    }
                    prefix = m.reduce(0) { $0 + $1.nonzeroBitCount }
                }
                let ip: IPAddress? = addrLen == 4 ? IPv4Address(Data(addrBytes)) : IPv6Address(Data(addrBytes))
                guard let a = ip else { continue }
                if a.isLinkLocalOrMulticast { continue }
                if !inMeshRange(a, prefix: prefix) { return prefix == 0 ? "the default route" : "\(a)/\(prefix)" }
            }
        }
        return nil
    }

    static func inMeshRange(_ a: IPAddress, prefix: Int) -> Bool {
        let b = [UInt8](a.rawValue)
        if b.count == 4 {
            let ranges: [([UInt8], Int)] = [([10, 0, 0, 0], 8), ([172, 16, 0, 0], 12), ([192, 168, 0, 0], 16), ([100, 64, 0, 0], 10)]
            return ranges.contains { r in prefix >= r.1 && matches(b, r.0, r.1) }
        }
        return prefix >= 7 && (b[0] & 0xFE) == 0xFC
    }

    private static func matches(_ a: [UInt8], _ net: [UInt8], _ len: Int) -> Bool {
        var bits = len, i = 0
        while bits > 0 {
            let m: UInt8 = bits >= 8 ? 0xFF : UInt8(0xFF << (8 - bits))
            if a[i] & m != net[i] & m { return false }
            bits -= 8; i += 1
        }
        return true
    }
}
