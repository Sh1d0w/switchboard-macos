import CryptoKit
import Foundation
import Testing
@testable import Switchboard

@Suite struct SemVerTests {
    @Test func order() {
        #expect(SemVer.compare("1.0.0-rc.3", "1.0.0-rc.4") == -1)
        #expect(SemVer.compare("1.0.0-rc.4", "1.0.0-rc.4") == 0)
        #expect(SemVer.compare("1.0.0", "1.0.0-rc.4") == 1)
        #expect(SemVer.compare("1.0.0-rc.10", "1.0.0-rc.9") == 1)
        #expect(SemVer.compare("1.0.1-dev.5+g1a2b3c4", "1.0.1") == -1)
        #expect(SemVer.compare("0.1.0.r900.g1e276b0", "1.0.0-rc.4") == -1)
        #expect(SemVer.compare("0.1.0.r900.g1e", "0.1.0.r901.g2") == -1)
        #expect(SemVer.compare("dev", "1.0.0") == nil)
        #expect(SemVer.compare("01.0.0", "1.0.0") == nil)
        #expect(SemVer.compare("1.0.0-rc.01", "1.0.0") == nil)
        #expect(SemVer.compare("v1.2.3", "1.2.3") == 0)
    }

    @Test func kinds() {
        #expect(SemVer.isRelease("1.0.0"))
        #expect(SemVer.isRelease("1.0.0-rc.4"))
        #expect(!SemVer.isRelease("1.0.1-dev.5"))
        #expect(!SemVer.isRelease("v1.0.0"))
        #expect(!SemVer.isRelease("0.1.0.r900.g1e276b0"))
        #expect(!SemVer.isRelease("1.0.0+local"))
        #expect(SemVer.isDev("dev"))
        #expect(SemVer.isDev("1.0.1-dev.5+g1a2b3c4"))
        #expect(!SemVer.isDev("1.0.0-rc.1"))
        #expect(SemVer.isPrerelease("1.0.0-rc.1"))
        #expect(!SemVer.isPrerelease("1.0.0"))
        #expect(SemVer.isLegacy("0.1.0.r142.g1e276b0"))
    }

    @Test func offer() {
        let pin = "1.0.0-rc.4"
        #expect(ServerUpdate.updateOffer(version: "1.0.0-rc.3", updatable: true, pin: pin) == .update)
        #expect(ServerUpdate.updateOffer(version: "1.0.0-rc.3", updatable: false, pin: pin) == .package)
        #expect(ServerUpdate.updateOffer(version: "0.1.0.r900.g1e276b0", updatable: true, pin: pin) == .byHand)
        #expect(ServerUpdate.updateOffer(version: "1.0.0-rc.4", updatable: true, pin: pin) == .none)
        #expect(ServerUpdate.updateOffer(version: "1.0.0", updatable: true, pin: pin) == .none)
        #expect(ServerUpdate.updateOffer(version: "dev", updatable: true, pin: pin) == .none)
        #expect(ServerUpdate.updateOffer(version: "1.0.0-dev.3", updatable: true, pin: pin) == .none)
        #expect(ServerUpdate.updateOffer(version: "1.0.0-rc.3", updatable: true, pin: "1.0.1-dev.1") == .none)
    }
}

@Suite struct ReleaseCheckTests {
    // Switchboard 1.14.0's manifest.json and manifest.json.sig, as published.
    static let manifest = Data(base64Encoded: "ewogICJ2ZXJzaW9uIjogIjEuMTQuMCIsCiAgImNvbW1pdCI6ICJjM2UzYjY0ODljZjk5ZmE3NmQzZDU1MDU3OTk0MWIyYzY1ZmMzYmNlIiwKICAiYXBpIjogMiwKICAiYXBpX21pbiI6IDEsCiAgInByb3RvY29sIjogNywKICAic2V0dXBfc2NoZW1hIjogMSwKICAiYXNzZXRzIjogewogICAgInN3YmN0bC1saW51eC1hbWQ2NCI6IHsKICAgICAgInNoYTI1NiI6ICI2ZDcyY2E0YjcxMWQzZGQyNmYzMTFkZjQyYTVlMTQxZWFmMWUwNjMxMmU4MzcwYWY2ZmRlZTFlNmEyOWNkOTI3IiwKICAgICAgInNpemUiOiA0NzEzMDY1NQogICAgfSwKICAgICJzd2JjdGwtbGludXgtYXJtNjQiOiB7CiAgICAgICJzaGEyNTYiOiAiNWY5YmRiMGNiYTQzNmQ1N2NmYWJiODU0MWZjYTQ2N2Y0ZGQ3NDdjMGQ3ZTZlNDI3NDUyMzk2OGQwMGUwZDZjOCIsCiAgICAgICJzaXplIjogNDQzMjIyMzkKICAgIH0sCiAgICAiY29udHJhY3QtZml4dHVyZXMudGFyLmd6IjogewogICAgICAic2hhMjU2IjogIjZmMTI2YWE3NjgzMWY1NDNhMzQwZGIzODZjMTNhMzkzZTUzNTZkNjg3MmI1M2E2ODEzZjBiY2ZlOGI2N2Y4ZGEiLAogICAgICAic2l6ZSI6IDcxNjYzCiAgICB9CiAgfQp9Cg==")!
    static let sig = "1gJj4w7S8soiTKj76HWSlnuvPB5d9hxWKehJ0sbOoijqUTVTHOmmwPjhjYra9ZKV3dI4W9uf2BHpsGiQs+oLBg==\n"

    @Test func realReleaseVerifies() throws {
        for arch in ReleasePin.arches {
            let a = try ReleaseCheck.checkManifest(Self.manifest, sigLine: Self.sig, asset: ReleasePin.assetName(arch))
            #expect(a == ReleasePin.assets[ReleasePin.assetName(arch)])
        }
    }

    @Test func updateBodyNamesTheStagedFiles() {
        let b = ReleaseCheck.updateBody(pin: "1.14.0", binary: Data("bin".utf8), sig: Data("sig".utf8))
        #expect(b["version"].string == "1.14.0")
        #expect(b["binary_sha256"].string == ConfirmTarget.sha256Hex(Data("bin".utf8)))
        #expect(b["sig_sha256"].string == ConfirmTarget.sha256Hex(Data("sig".utf8)))
        #expect(!b["prerelease"].exists)
        let dev = ReleaseCheck.updateBody(pin: "1.15.0-rc.1", binary: Data(), sig: Data())
        #expect(dev["prerelease"].bool && !dev["sig_sha256"].exists)
        #expect(ConfirmTarget.purpose("PUT", "/api/v1/server/update/swbctl") == "Update the server: the binary")
        #expect(ConfirmTarget.purpose("PUT", "/api/v1/server/update/swbctl.sig") == "Update the server: the binary's signature")
        #expect(ConfirmTarget.purpose("POST", "/api/v1/server/update") == "Update the server")
    }

    @Test func tamperedManifestFails() {
        var m = Self.manifest
        m[m.count - 3] = UInt8(ascii: " ")
        #expect(throws: ReleaseCheck.Failure.self) { try ReleaseCheck.checkManifest(m, sigLine: Self.sig, asset: "swbctl-linux-arm64") }
    }

    @Test func otherKeyFails() {
        let k = Curve25519.Signing.PrivateKey()
        let sig = try! k.signature(for: Self.manifest).base64EncodedString()
        #expect(throws: ReleaseCheck.Failure.self) { try ReleaseCheck.checkManifest(Self.manifest, sigLine: sig, asset: "swbctl-linux-arm64") }
        // ... but verifies when that key is trusted (the checks after the signature still run)
        let pub = k.publicKey.rawRepresentation.base64EncodedString()
        #expect((try? ReleaseCheck.checkManifest(Self.manifest, sigLine: sig, asset: "swbctl-linux-arm64", keys: [pub])) != nil)
    }

    @Test func pinMismatchesFail() {
        #expect(throws: ReleaseCheck.Failure.self) {
            try ReleaseCheck.checkManifest(Self.manifest, sigLine: Self.sig, asset: "swbctl-linux-arm64", pin: "1.0.0-rc.5")
        }
        var pinned = ReleasePin.assets
        pinned["swbctl-linux-arm64"]?.size += 1
        #expect(throws: ReleaseCheck.Failure.self) {
            try ReleaseCheck.checkManifest(Self.manifest, sigLine: Self.sig, asset: "swbctl-linux-arm64", pinned: pinned)
        }
        #expect(throws: ReleaseCheck.Failure.self) {
            try ReleaseCheck.checkManifest(Self.manifest, sigLine: Self.sig, asset: "swbctl-linux-riscv64")
        }
        #expect(throws: ReleaseCheck.Failure.self) {
            try ReleaseCheck.checkManifest(Self.manifest, sigLine: "not base64!", asset: "swbctl-linux-arm64")
        }
    }

    @Test func binaryCheck() {
        let d = Data("hello".utf8)
        let a = ReleasePin.Asset(sha256: "2cf24dba5fb0a30e26e83b2ac5b9e29e1b161e5c1fa7425e73043362938b9824", size: 5)
        #expect(ReleaseCheck.checkBinary(d, a))
        #expect(!ReleaseCheck.checkBinary(Data("hellO".utf8), a))
        #expect(!ReleaseCheck.checkBinary(d, ReleasePin.Asset(sha256: a.sha256, size: 6)))
    }

    @Test func updateSigBody() throws {
        let body = ReleaseCheck.updateSig(manifest: Self.manifest, sigLine: Self.sig)
        let j = try JSON(data: body)
        #expect(Data(base64Encoded: j["manifest"].string) == Self.manifest)
        #expect(j["signature"].string == Self.sig.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    @Test func refusals() {
        #expect(ReleaseCheck.refusal("x", code: "trial_open", serverVersion: "1.0.0-rc.3").contains("hasn't proven itself"))
        #expect(ReleaseCheck.refusal("x", code: "older_than_server", serverVersion: "1.0.0").contains("Update this app instead"))
        #expect(ReleaseCheck.refusal("release 1.0.0 is older than this server", code: "", serverVersion: "1.0.1").contains("newer release"))
        #expect(ReleaseCheck.refusal("secret server words", code: "brand_new_code", serverVersion: "1").contains("refused the update"))
        #expect(ReleaseCheck.refusal("plain words", code: "", serverVersion: "1") == "plain words")
    }
}

@Suite struct SettingsFormatTests {
    @Test func tokensAndMoney() {
        #expect(Fmt.tokens(950) == "950")
        #expect(Fmt.tokens(12_400) == "12k")
        #expect(Fmt.tokens(999_500) == "1.0M")
        #expect(Fmt.tokens(2_345_678) == "2.3M")
        #expect(Fmt.money(0.004) == "<$0.01")
        #expect(Fmt.money(12.345) == "$12.35")
        #expect(Fmt.number("1,5") == 1.5)
    }

    @Test func ago() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        let ms = { (s: Double) in Int64((1_000_000 - s) * 1000) }
        #expect(Fmt.ago(ms(10), now: now) == "just now")
        #expect(Fmt.ago(ms(60), now: now) == "a minute ago")
        #expect(Fmt.ago(ms(600), now: now) == "10 minutes ago")
        #expect(Fmt.ago(ms(3600), now: now) == "an hour ago")
        #expect(Fmt.ago(ms(5 * 3600), now: now) == "5 hours ago")
        #expect(Fmt.ago(ms(3 * 86400), now: now) == "3 days ago")
    }

    @Test func names() {
        #expect(Fmt.cleanName("  Work   laptop ") == "Work laptop")
        #expect(Fmt.nameProblem(" ", taken: [], what: "provider").hasPrefix("Give it a name"))
        #expect(Fmt.nameProblem(String(repeating: "a", count: 61), taken: [], what: "provider") == "Keep it to 60 characters.")
        #expect(Fmt.nameProblem("work ", taken: ["Work"], what: "provider") == "Another provider is already called that.")
        #expect(Fmt.nameProblem("Home", taken: ["Work"], what: "provider") == "")
    }

    @Test func exportQuery() {
        let q = ExportPane.query(from: 1, to: 2, projects: ["pj_a", "pj b"], models: ["pv_x/m+1"])
        #expect(q == "from=1&to=2&project=pj_a&project=pj%20b&model=pv_x/m%2B1")
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        let d = Date(timeIntervalSince1970: 86400 * 10 + 3600)
        let (a, b) = ExportPane.bounds("custom", from: d, to: d, cal: cal)
        #expect(a == 86400 * 10 * 1000)
        #expect(b == 86400 * 11 * 1000 - 1)
        let now = Date(timeIntervalSince1970: 1_000_000)
        let (c, e) = ExportPane.bounds("7", from: d, to: d, now: now)
        #expect(e - c == 7 * 86400 * 1000)
    }

    @Test func usageRows() throws {
        let j = try JSON(data: Data(#"[{"project_id":"pj_1","model_id":"pv/m","input":10,"output":5,"cached":2,"cache_write":1,"cost":0.5,"requests":3}]"#.utf8))
        let r = UsagePane.rows(j)
        #expect(r.count == 1 && r[0].input == 10 && r[0].cacheWrite == 1 && r[0].cost == 0.5 && r[0].requests == 3)
    }

    @Test func loopbackRequestLine() {
        #expect(LoopbackAuth.requestLine(Data("GET /callback/abc?code=1 HTTP/1.1\r\nHost: x\r\n\r\n".utf8))! == ("GET", "/callback/abc?code=1"))
        #expect(LoopbackAuth.requestLine(Data("GET http://evil/ HTTP/1.1\r\n\r\n".utf8)) == nil)
        #expect(LoopbackAuth.requestLine(Data("GARBAGE\r\n\r\n".utf8)) == nil)
        #expect(LoopbackAuth.sameSecret("/callback/abc", "/callback/abc"))
        #expect(!LoopbackAuth.sameSecret("/callback/abd", "/callback/abc"))
        #expect(!LoopbackAuth.sameSecret("", ""))
    }
}

/// The loopback listener answers only its own path, once.
@Suite(.serialized) struct LoopbackAuthTests {
    /// A GET that tries again when the connection is refused: once, on a loaded CI machine, a
    /// listener that had said it was ready refused the first connect. A real failure still fails.
    static func get(_ url: String) async throws -> (Data, URLResponse) {
        var tries = 0
        while true {
            do { return try await URLSession.shared.data(from: URL(string: url)!) } catch let e as URLError where e.code == .cannotConnectToHost && tries < 20 {  // (up to 5 s: a loaded CI machine)
                tries += 1
                try await Task.sleep(for: .milliseconds(250))
            }
        }
    }

    @MainActor @Test func oneUseCallback() async throws {
        let a = LoopbackAuth()
        var got: LoopbackAuth.Outcome? = nil
        let ok = await a.listen(timeoutSeconds: 20) { got = $0 }
        #expect(ok && a.port > 0)
        a.expect(path: "/callback", state: "st123")
        let base = "http://127.0.0.1:\(a.port)"
        let (_, r404) = try await Self.get(base + "/callback?state=wrong&code=1")
        #expect((r404 as? HTTPURLResponse)?.statusCode == 404)
        let (_, r200) = try await Self.get(base + "/callback?state=st123&code=xyz&iss=")
        #expect((r200 as? HTTPURLResponse)?.statusCode == 200)
        try await Task.sleep(for: .milliseconds(100))
        guard case .query(let q, let hasIss)? = got else { Issue.record("no callback"); return }
        #expect(q["code"] == "xyz" && hasIss)
    }

    /// A taken preferred port falls back to a free one instead of hanging.
    @MainActor @Test func takenPortFallsBack() async throws {
        let a = LoopbackAuth(), b = LoopbackAuth()
        #expect(await a.listen(preferred: 0, timeoutSeconds: 20) { _ in })
        let okB = await b.listen(preferred: a.port, timeoutSeconds: 20) { _ in }
        #expect(okB && b.port > 0 && b.port != a.port)
        a.cancel(); b.cancel()
    }
}

/// Updates a real server end to end: set SB_UPDATE_E2E to the address of a server that runs an
/// older signed release (e.g. 1.0.0-rc.3) and can update itself.
@Suite struct ServerUpdateE2E {
    @MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["SB_UPDATE_E2E"] != nil))
    func updatesToThePin() async throws {
        let url = URL(string: ProcessInfo.processInfo.environment["SB_UPDATE_E2E"]!)!
        let c = APIClient(base: url)
        try await c.prepare(confirmedName: true)
        let w = try await c.get("/whoami")
        #expect(ServerUpdate.updateOffer(version: w["version"].string, updatable: w["updatable"].bool) == .update)
        let u = ServerUpdater()
        try await u.run(client: c, arch: w["arch"].string, was: w["version"].string)
        let h = try await c.get("/health")
        #expect(h["version"].string == ReleasePin.version)
    }
}

/// SB_UPDATE_E2E_REFUSE: a server that already runs the pin refuses the upload by its code, and
/// the app says so in its own words.
@Suite struct ServerUpdateRefusalE2E {
    @MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["SB_UPDATE_E2E_REFUSE"] != nil))
    func alreadyRunning() async throws {
        let c = APIClient(base: URL(string: ProcessInfo.processInfo.environment["SB_UPDATE_E2E_REFUSE"]!)!)
        try await c.prepare(confirmedName: true)
        let w = try await c.get("/whoami")
        do {
            try await ServerUpdater().run(client: c, arch: w["arch"].string, was: w["version"].string)
            Issue.record("the update went through")
        } catch {
            #expect(error.localizedDescription == "The server already runs Switchboard \(ReleasePin.version): nothing to install.")
        }
    }
}

/// Against a scratch server (SB_SETTINGS_LIVE=http://127.0.0.1:7791): the export streams a zip,
/// and a refused one is an error, not a file.
@Suite struct SettingsLiveTests {
    @MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["SB_SETTINGS_LIVE"] != nil))
    func exportDownloads() async throws {
        let c = APIClient(base: URL(string: ProcessInfo.processInfo.environment["SB_SETTINGS_LIVE"]!)!)
        try await c.prepare(confirmedName: true)
        let dest = FileManager.default.temporaryDirectory.appendingPathComponent("sb-export-test.zip")
        let q = ExportPane.query(from: 0, to: 99_999_999_999_999, projects: [], models: [])
        try await ExportDownload.run(client: c, path: "/export?" + q, to: dest) { _ in }
        let d = try Data(contentsOf: dest)
        #expect(d.prefix(2) == Data("PK".utf8))
        await #expect(throws: AppError.self) {
            try await ExportDownload.run(client: c, path: "/export?from=5&to=1", to: dest) { _ in }
        }
    }
}

@Suite struct PriceTests {
    @Test func prices() {
        #expect(Fmt.priceProblem("") == nil)
        #expect(Fmt.priceProblem(" 0,40 ") == nil)
        #expect(Fmt.priceProblem("1.5") == nil)
        #expect(Fmt.priceProblem("abc") != nil)
        #expect(Fmt.priceProblem("-1") != nil)
        #expect(Fmt.priceProblem("inf") != nil)
        #expect(Fmt.number("0,40") == 0.4)
    }
}
