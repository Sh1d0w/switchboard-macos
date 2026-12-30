import Foundation
import Network
import Testing
@testable import Switchboard

@Suite struct AddressTests {
    @Test func normalize() {
        #expect(ServerAddress.normalize(" box.tailnet.ts.net/ ") == "https://box.tailnet.ts.net")
        #expect(ServerAddress.normalize("10.8.0.1:7777") == "http://10.8.0.1:7777")
        #expect(ServerAddress.normalize("localhost:7777") == "http://localhost:7777")
        #expect(ServerAddress.normalize("mybox") == "http://mybox")
        #expect(ServerAddress.normalize("[fd00::1]:7777") == "http://[fd00::1]:7777")
        #expect(ServerAddress.normalize("http://a.b/path") == nil)
        #expect(ServerAddress.normalize("http://u:p@a.b") == nil)
        #expect(ServerAddress.normalize("ftp://a.b") == nil)
        #expect(ServerAddress.normalize("https://a.b?x=1") == nil)
        #expect(ServerAddress.normalize("") == nil)
    }

    @Test func plainHttpRules() {
        #expect(ServerAddress.check(URL(string: "https://example.com")!) == .fine)
        #expect(ServerAddress.check(URL(string: "http://localhost:7777")!) == .fine)
        #expect(ServerAddress.check(URL(string: "http://127.0.0.1:7777")!) == .fine)
        #expect(ServerAddress.check(URL(string: "http://100.100.1.2")!) == .fine)
        #expect(ServerAddress.check(URL(string: "http://172.20.0.1")!) == .fine)
        #expect(ServerAddress.check(URL(string: "http://[fd7a::1]")!) == .fine)
        #expect(ServerAddress.check(URL(string: "http://[::ffff:10.0.0.1]")!) == .fine)
        #expect(ServerAddress.check(URL(string: "http://8.8.8.8")!) == .refused)
        #expect(ServerAddress.check(URL(string: "http://169.254.1.1")!) == .refused)
        #expect(ServerAddress.check(URL(string: "http://172.32.0.1")!) == .refused)
        #expect(ServerAddress.check(URL(string: "http://box.lan")!) == .resolve)
    }

    @Test func compareApi() {
        #expect(APIClient.clientApi == 6)  // the pinned server's level (compat.json)
        #expect(AppStore.compare(api: 6, apiMin: 1) == .same)
        #expect(AppStore.compare(api: 7, apiMin: 1) == .appOlder)
        #expect(AppStore.compare(api: 7, apiMin: 7) == .appTooOld)
        #expect(AppStore.compare(api: 2, apiMin: 1) == .serverOlder)
        #expect(AppStore.compare(api: 1, apiMin: nil) == .serverOlder)
        #expect(AppStore.compare(api: 0, apiMin: 0) == .unknown)
        #expect(AppStore.compare(api: nil, apiMin: nil) == .unknown)
    }

    @Test func sseBlocks() {
        let f = APIClient.parseBlock(Array("id: 5\ndata: {\"a\":1}\n\n".utf8))
        #expect(f?.data == "{\"a\":1}")
        let r = APIClient.parseBlock(Array("event: ready\ndata: {\"last\":9}\n\n".utf8))
        #expect(r?.event == "ready")
        #expect(APIClient.parseBlock(Array(": ping\n\n".utf8)) == nil)
        let multi = APIClient.parseBlock(Array("data: a\ndata: b\n\n".utf8))
        #expect(multi?.data == "a\nb")
    }

    @Test func routeLookupNamesAnInterface() {
        // Whatever this Mac's network is, the route to a public address has an interface.
        let idx = MeshRoute.routeInterface(IPv4Address("1.1.1.1")!)
        #expect(idx != nil)
        // and a public address's route is never a mesh
        #expect(MeshRoute.evaluate(IPv4Address("1.1.1.1")!) != nil)
        print("route to 1.1.1.1:", MeshRoute.evaluate(IPv4Address("1.1.1.1")!) ?? "mesh")
    }
}

@Suite(.serialized) struct LiveServerTests {
    static let base = ProcessInfo.processInfo.environment["SB_TEST_ADDR"] ?? "http://127.0.0.1:7790"

    @Test func hostHeaderReachesServer() async throws {
        var r = URLRequest(url: URL(string: Self.base + "/api/v1/health")!)
        r.setValue("evil.example", forHTTPHeaderField: "Host")
        let cfg = URLSessionConfiguration.ephemeral
        cfg.connectionProxyDictionary = [:]
        guard let (_, resp) = try? await URLSession(configuration: cfg).data(for: r) else { return }  // no server: skip
        let code = (resp as! HTTPURLResponse).statusCode
        print("Host override answered", code)
        #expect(code == 421, "URLSession dropped the Host header override")
    }
}

@Suite struct JSONNumberTests {
    @Test func hugeNumbersDontTrap() throws {
        let j = try JSON(data: Data(#"{"a":1e19,"b":-1e300,"c":42,"d":2.5}"#.utf8))
        #expect(j["a"].string == "1e+19")
        #expect(j["a"].int == Int.max)
        #expect(j["b"].int64 == Int64.min)
        #expect(j["a"].intOrNil == Int.max)
        #expect(j["c"].string == "42")
        #expect(j["c"].int == 42)
        #expect(j["d"].string == "2.5")
    }

    @Test func unpreparedNameIsRefused() {
        let c = APIClient(base: URL(string: "http://somebox:7777")!)
        #expect(throws: (any Error).self) { try c.routeCheck() }
        let local = APIClient(base: URL(string: "http://127.0.0.1:7777")!)
        #expect(throws: Never.self) { try local.routeCheck() }
    }
}

@Suite struct JSONTimeTests {
    @Test func rfc3339AndMs() throws {
        let j = try JSON(data: Data(#"{"a":"2026-03-01T10:00:00Z","b":"2026-03-01T10:00:00.250+02:00","c":1700000000000}"#.utf8))
        #expect(j["a"].timeMs == 1_772_359_200_000)
        #expect(j["b"].timeMs == 1_772_352_000_250)
        #expect(j["c"].timeMs == 1_700_000_000_000)
    }
}
