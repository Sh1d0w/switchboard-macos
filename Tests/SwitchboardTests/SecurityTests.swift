import AppKit
import Foundation
import Testing
@testable import Switchboard

@Suite struct SecurityTests {
    /// core's TestCanonicalTarget table (client-contract.md, "The canonical target").
    @Test func canonicalTargets() {
        let table: [(String, String)] = [
            ("/api/v1/restore", "/api/v1/restore"),
            ("/api/v1/restore?", "/api/v1/restore"),
            ("/api/v1/restore?&", "/api/v1/restore"),
            ("/api/v1/restore?b=2&a=1", "/api/v1/restore?a=1&b=2"),
            ("/api/v1/machines/m1?force=1", "/api/v1/machines/m1?force=1"),
            ("/api/v1/restore?a=1&a=2", "/api/v1/restore?a=1&a=2"),
            ("/api/v1/restore?a=hello%20world", "/api/v1/restore?a=hello+world"),
            ("/api/v1/restore?a", "/api/v1/restore?a="),
            ("/api/v1/restore?a=%zz", "/api/v1/restore?a=%zz"),
            ("/api/v1/machines/m1%3Fforce=1", "/api/v1/machines/m1%3Fforce=1"),
            ("/api/v1/projects/p%2Fsecrets", "/api/v1/projects/p%2Fsecrets"),
            ("/api/v1/machines/m1?#&force=1", "/api/v1/machines/m1?%23=&force=1"),
        ]
        for (raw, want) in table {
            #expect(ConfirmTarget.canonical(raw) == want, "\(raw)")
            // idempotent: the canonical form canonicalises to itself
            #expect(ConfirmTarget.canonical(want) == want, "\(want)")
        }
        #expect(ConfirmTarget.canonical("/api/v1/x?a=1;b=2") == "/api/v1/x?a=1;b=2")
        #expect(ConfirmTarget.canonical("/api/v1/x?b=%C3%A9&a=~") == "/api/v1/x?a=~&b=%C3%A9")
    }

    /// The target is taken from the request as it goes: the client's own URL encoding.
    @Test func wireTargetFromClientURL() {
        let c = APIClient(base: URL(string: "http://127.0.0.1:7777")!)
        let u = c.url("/machines/m%201", query: ["force": "1"])
        #expect(ConfirmTarget.wire(u) == "/api/v1/machines/m%201?force=1")
        let u2 = c.url("/machines/m1?force=1&b=2")
        #expect(ConfirmTarget.canonical(ConfirmTarget.wire(u2)) == "/api/v1/machines/m1?b=2&force=1")
    }

    @Test func tokenShape() {
        #expect(DeviceRecord(token: "sbd_" + String(repeating: "a1", count: 32)).valid)
        #expect(!DeviceRecord(token: "sbd_123").valid)
        #expect(!DeviceRecord(token: "sbm_" + String(repeating: "a1", count: 32)).valid)
        #expect(!DeviceRecord(token: "sbd_" + String(repeating: "zz", count: 32)).valid)
    }

    @Test func tokenStoreIsPrivateAndPerServer() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("sbtok-\(UUID().uuidString)")
        let old = DeviceTokenStore.folder
        DeviceTokenStore.folder = dir
        defer { DeviceTokenStore.folder = old; try? FileManager.default.removeItem(at: dir) }
        let a = URL(string: "https://box.example.ts.net")!, b = URL(string: "http://10.8.0.1:7777")!
        let r = DeviceRecord(token: "sbd_" + String(repeating: "0f", count: 32), id: "dev_1", name: "Mac", scope: "owner")
        #expect(DeviceTokenStore.save(r, for: a))
        #expect(DeviceTokenStore.load(a) == r)
        #expect(DeviceTokenStore.load(URL(string: "https://BOX.example.ts.net:443/")!) == r)
        #expect(DeviceTokenStore.load(b) == nil)
        let files = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
        #expect(files.count == 1)
        let perm = try FileManager.default.attributesOfItem(atPath: files[0].path)[.posixPermissions] as? Int
        #expect(perm == 0o600)
        DeviceTokenStore.remove(a)
        #expect(DeviceTokenStore.load(a) == nil)
    }

    @Test func gateFollowsTheMode() {
        func s(_ mode: String, claimed: Bool = true, claim: Bool = false) -> SecurityState {
            SecurityState(["mode": .string(mode), "claimed": .bool(claimed), "claim_available": .bool(claim)])
        }
        // a server before device auth, or one that doesn't check: no gate
        #expect(SecurityGate.decide(SecurityState(), paired: false, revoked: false) == nil)
        #expect(SecurityGate.decide(s("none"), paired: false, revoked: false) == nil)
        // a fresh server: claim
        if case .claim = SecurityGate.decide(s("locked", claimed: false, claim: true), paired: false, revoked: false) {} else { Issue.record("locked → claim") }
        // an older server's optional and grace: an app that isn't paired is shown the way in all the same
        if case .claim = SecurityGate.decide(s("optional", claimed: false, claim: true), paired: false, revoked: false) {} else { Issue.record("optional → claim") }
        if case .pair = SecurityGate.decide(s("grace"), paired: false, revoked: false) {} else { Issue.record("grace → pair") }
        #expect(SecurityGate.decide(s("grace"), paired: true, revoked: false) == nil)
        // enforced: pair
        if case .pair = SecurityGate.decide(s("enforced"), paired: false, revoked: false) {} else { Issue.record("enforced → pair") }
        #expect(SecurityGate.decide(s("enforced"), paired: true, revoked: false) == nil)
        // a revoked device stays gated in grace too
        #expect(SecurityGate.decide(s("grace"), paired: false, revoked: true) == .pair(SecurityGate.signedOut))
    }

    @Test func purposes() {
        #expect(ConfirmTarget.purpose("POST", "/api/v1/providers") == "Change a model provider")
        #expect(ConfirmTarget.purpose("DELETE", "/api/v1/projects/p1") == "Delete a project")
        #expect(ConfirmTarget.purpose("POST", "/api/v1/server/update") == "Update the server")
    }

    @Test func auditWords() {
        let a: JSON = ["action": "device_update", "target": "dev_2", "outcome": "refused (last owner)"]
        #expect(SecurityPane.auditLine(a) { $0 == "dev_2" ? "Phone" : $0 } == "renamed or rescoped a device · Phone")
        #expect(SecurityPane.outcome("refused (last owner)") == "refused: last owner)")
        #expect(SecurityPane.outcome("ok") == "done")
    }
}

/// Against a fresh (locked) 1.14+ server: SB_AUTH_TEST_ADDR and its bootstrap secret in
/// SB_AUTH_TEST_SECRET. Claims it, so run it on a throwaway server.
@MainActor @Suite(.serialized) struct SecurityLiveTests {
    nonisolated static let addr = ProcessInfo.processInfo.environment["SB_AUTH_TEST_ADDR"]
    nonisolated static let secret = ProcessInfo.processInfo.environment["SB_AUTH_TEST_SECRET"] ?? ""

    func wait(_ what: String, _ cond: () -> Bool) async {
        for _ in 0..<200 where !cond() { try? await Task.sleep(for: .milliseconds(50)) }
        #expect(cond(), "waited for \(what)")
    }

    @Test(.enabled(if: addr != nil)) func claimConfirmApproveRevoke() async throws {
        _ = NSApplication.shared
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("sbtok-live-\(UUID().uuidString)")
        DeviceTokenStore.folder = dir
        let base = URL(string: Self.addr!)!
        let store = AppStore.shared
        let c = APIClient(base: base)
        try await c.prepare(confirmedName: true)
        store.client = c
        let sec = store.sec
        sec.store = store
        sec.attach(c)
        #expect(sec.device == nil)

        // locked: the gate asks for a claim, and an unpaired call is refused
        sec.apply(try await c.get("/whoami"))
        guard case .claim = sec.gate else { Issue.record("expected the claim gate, got \(String(describing: sec.gate))"); return }
        await #expect(throws: AppError.self) { try await c.get("/threads") }

        // claim with the secret: an Owner token, kept 0600 for this server
        await sec.claim(secret: Self.secret)
        #expect(sec.gateError == "")
        #expect(sec.gate == nil)
        #expect(sec.device?.isOwner == true)
        #expect(DeviceTokenStore.load(base)?.token == sec.device?.token)
        _ = try await c.get("/threads")

        // a guarded change: an Owner code needs a confirmation → the dialog → the secret
        let codeTask = Task { try await c.confirmed("POST", "/auth/pair/code", body: ["scope": "owner", "caps": [], "minutes": 10], purpose: "Create an Owner pairing code") }
        await wait("the confirm dialog") { sec.hold != nil }
        #expect(sec.hold?.path == "/api/v1/auth/pair/code")
        await sec.confirmWithSecret(Self.secret)
        let code = try await codeTask.value["code"].string
        #expect(code.filter { $0.isLetter || $0.isNumber }.count == 8, "\(code)")
        #expect(sec.hold == nil)

        // a second Owner device pairs with it
        let other = APIClient(base: base)
        try await other.prepare(confirmedName: true)
        let paired = try await other.call("POST", "/auth/pair", body: ["code": .string(code), "name": "Other", "kind": "test"])
        let otherDev = DeviceRecord(token: paired["token"].string, id: paired["device"]["id"].string, scope: "owner")
        other.device = otherDev
        #expect(otherDev.valid)

        // a card: raised here, approved on the other device, the held change goes once
        let code2Task = Task { try await c.confirmed("POST", "/auth/pair/code", body: ["scope": "owner", "caps": [], "minutes": 5], purpose: "Card test") }
        await wait("the confirm dialog") { sec.hold != nil }
        await sec.askAnotherDevice()
        #expect(!sec.cardID.isEmpty)
        #expect(sec.approversOnline >= 0)
        let pending = try await other.get("/auth/confirmations", query: ["status": "pending"])
        let card = pending.array.first { $0["id"].string == sec.cardID }
        #expect(card?["purpose"].string == "Card test")
        _ = try await other.call("POST", "/auth/confirmations/\(sec.cardID)/answer", body: ["approve": true])
        let code2 = try await code2Task.value["code"].string
        #expect(code2.filter { $0.isLetter || $0.isNumber }.count == 8)

        // the other device sees this one's cards as approvals only when they're not its own
        // (a card the other raises shows here)
        let raised = try await other.call("POST", "/auth/confirmations", body: ["purpose": "From other", "method": "POST", "path": "/api/v1/vault/rotate", "body_sha256": .string(ConfirmTarget.sha256Hex(Data("{}".utf8)))])
        await sec.loadApprovals()
        await wait("the approval request") { sec.approvals.contains { $0["id"].string == raised["confirmation_id"].string && $0["device_name"].string == "Other" } }
        await sec.answer(raised["confirmation_id"].string, approve: false)
        #expect(sec.approvalEnded[raised["confirmation_id"].string]?.hasPrefix("Denied") == true)

        // cancelling the dialog cancels the change
        let cancelTask = Task { try await c.confirmed("POST", "/vault/rotate", body: .object([:]), purpose: "Rotate the vault key") }
        await wait("the confirm dialog") { sec.hold != nil }
        sec.cancelConfirm()
        await #expect(throws: ConfirmRefused.self) { try await cancelTask.value }

        // revoking the other Owner needs a confirmation too; its token is then refused
        let revoke = Task { try await c.confirmed("POST", "/auth/devices/\(otherDev.id)/revoke", purpose: "Revoke a device") }
        await wait("the confirm dialog") { sec.hold != nil }
        await sec.confirmWithSecret(Self.secret)
        _ = try await revoke.value
        do { _ = try await other.get("/threads"); Issue.record("a revoked token was served") }
        catch let e as AppError { #expect(e.status == 401 && e.body["error"].string == "device_revoked") }

        // this device's own owner lists
        await sec.loadOwnerData()
        #expect(sec.devices.contains { $0["id"].string == sec.myDeviceID })
        #expect(!sec.audit.isEmpty)
        #expect(sec.vault["key_id"].string.count > 0)
        try? FileManager.default.removeItem(at: dir)
    }
}

/// Backups and the restore under device auth, end to end: SB_VAULT_TEST_A (a fresh server, its
/// secret in SB_VAULT_TEST_A_SECRET) is backed up to S3 (SB_VAULT_TEST_S3 endpoint as the server
/// reaches it, bucket swbtest, minioadmin), then restored into SB_VAULT_TEST_B (fresh, its secret
/// in SB_VAULT_TEST_B_SECRET), first with no and a wrong vault key, then with the exported file.
@MainActor @Suite(.serialized) struct BackupVaultLiveTests {
    nonisolated static let a = ProcessInfo.processInfo.environment["SB_VAULT_TEST_A"]
    nonisolated static let env = ProcessInfo.processInfo.environment

    func wait(_ what: String, _ secs: Int = 10, _ cond: () -> Bool) async {
        for _ in 0..<(secs * 20) where !cond() { try? await Task.sleep(for: .milliseconds(50)) }
        #expect(cond(), "waited for \(what)")
    }

    /// Sends a guarded change through the app's confirm dialog, answered with the secret.
    func confirmed(_ c: APIClient, _ secret: String, _ m: String, _ p: String, _ body: JSON, _ purpose: String) async throws -> JSON {
        let sec = AppStore.shared.sec
        let t = Task { try await c.callFull(m, p, body: body, timeout: 120, purpose: purpose).0 }
        await wait("the confirm dialog for \(p)") { sec.hold != nil }
        #expect(sec.hold?.purpose == purpose)
        await sec.confirmWithSecret(secret)
        return try await t.value
    }

    func claimed(_ addr: String, _ secret: String) async throws -> APIClient {
        let c = APIClient(base: URL(string: addr)!)
        try await c.prepare(confirmedName: true)
        c.confirmer = AppStore.shared.sec
        let j = try await c.call("POST", "/auth/claim", body: ["secret": .string(secret), "name": "Test Mac", "kind": "mac"])
        c.device = DeviceRecord(token: j["token"].string, id: j["device"]["id"].string, scope: "owner")
        return c
    }

    @Test(.enabled(if: a != nil)) func backupVaultRestore() async throws {
        _ = NSApplication.shared
        let sa = Self.env["SB_VAULT_TEST_A_SECRET"]!, sb = Self.env["SB_VAULT_TEST_B_SECRET"]!
        let storage: [String: JSON] = ["endpoint": .string(Self.env["SB_VAULT_TEST_S3"]!), "region": "us-east-1", "bucket": "swbtest",
                                       "prefix": .string("t\(Int(Date().timeIntervalSince1970))"), "access_key": "minioadmin", "secret_key": "minioadmin", "path_style": true]
        let a = try await claimed(Self.a!, sa)

        // the wizard: destination (guarded) → backup key; vault export (guarded) + ack; enable (guarded)
        var dest = storage; dest["daily"] = true; dest["hour"] = 3; dest["keep"] = 7
        let d = try await confirmed(a, sa, "PUT", "/backup/destination", .object(dest), "Set the backup destination")
        let backupKey = d["key"].string
        #expect(!backupKey.isEmpty)
        let vault = try await a.get("/vault")
        #expect(!vault["key_id"].string.isEmpty)
        let file = try await confirmed(a, sa, "POST", "/vault/export", .object([:]), "Export the vault key")
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("vt-\(UUID().uuidString).sbvk")
        try VaultExport.write(file.data(pretty: true), to: url)
        #expect((try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int) == 0o600)
        let acked = try await a.call("POST", "/vault/export/ack", body: ["key_id": .string(file["key_id"].string), "created": file["created"]])
        #expect(acked["key_id"].string == vault["key_id"].string)
        _ = try await confirmed(a, sa, "POST", "/backup/enable", ["on": true, "key_id": .string(d["key_id"].string)], "Turn backups on")
        _ = try await a.call("POST", "/backup/run")
        var list: [JSON] = []
        for _ in 0..<60 {
            try await Task.sleep(for: .seconds(1))
            list = (try? await a.get("/backup/list"))?.array ?? []
            if !list.isEmpty { break }
        }
        #expect(!list.isEmpty, "a backup was made")
        guard let name = list.first?["name"].string else { return }

        // the restore into B: claimed by this app, listing and restoring are guarded
        let b = try await claimed(Self.env["SB_VAULT_TEST_B"]!, sb)
        let found = try await confirmed(b, sb, "POST", "/restore/list", .object(storage), "List the backup archives")
        #expect(found.array.contains { $0["name"].string == name })
        var body = storage; body["key"] = .string(backupKey); body["name"] = .string(name)

        // no vault key, then a wrong one: refused before anything is swapped in, in words the app reads as a mismatch
        for bad in [nil, "{\"key_id\":\"nope\",\"key\":\"AAAA\"}"] as [String?] {
            var x = body
            if let bad { x["vault_key"] = .string(bad) }
            do {
                _ = try await confirmed(b, sb, "POST", "/restore", .object(x), "Restore from backup")
                // (or the job fails on it)
                var phase = "", e = ""
                for _ in 0..<60 {
                    try await Task.sleep(for: .milliseconds(500))
                    let j = try await b.get("/restore")["job"]
                    phase = j["phase"].string; e = j["error"].string
                    if phase == "failed" || phase == "restarting" || phase == "done" { break }
                }
                #expect(phase == "failed" && VaultKeyField.isMismatch(e), "\(phase): \(e)")
            } catch {
                #expect(VaultKeyField.isMismatch(error.localizedDescription), "\(error.localizedDescription)")
            }
        }
        #expect(try await b.get("/backup")["empty"].bool, "nothing was swapped in")

        // the loaded .sbvk file: restored
        let text = try String(contentsOf: url, encoding: .utf8)
        body["vault_key"] = .string(VaultKeyField.value(typed: "", fileText: text)!)
        _ = try await confirmed(b, sb, "POST", "/restore", .object(body), "Restore from backup")
        var restored = false
        for _ in 0..<120 {
            try await Task.sleep(for: .seconds(1))
            do {
                if try await b.get("/backup")["empty"].boolOrNil == false { restored = true; break }
            } catch let e as AppError where e.status == 401 {
                // the restored server has A's devices: this token isn't one of them
                #expect(["pair_required", "device_revoked"].contains(e.body["error"].string))
                restored = true; break
            } catch {}
        }
        #expect(restored)
        try? FileManager.default.removeItem(at: url)
    }
}

/// The update under device auth: SB_UPDATE_AUTH_E2E is a fresh, updatable server whose binary
/// isn't the pinned file (its secret in SB_UPDATE_AUTH_SECRET). The uploads go unconfirmed, the
/// install is the one confirmation, and its hashes name the staged files.
@MainActor @Suite struct ServerUpdateAuthE2E {
    nonisolated static let addr = ProcessInfo.processInfo.environment["SB_UPDATE_AUTH_E2E"]

    @Test(.enabled(if: addr != nil)) func oneConfirmation() async throws {
        _ = NSApplication.shared
        let secret = ProcessInfo.processInfo.environment["SB_UPDATE_AUTH_SECRET"]!
        let c = APIClient(base: URL(string: Self.addr!)!)
        try await c.prepare(confirmedName: true)
        let sec = AppStore.shared.sec
        c.confirmer = sec
        let j = try await c.call("POST", "/auth/claim", body: ["secret": .string(secret), "name": "Test Mac", "kind": "mac"])
        c.device = DeviceRecord(token: j["token"].string, id: j["device"]["id"].string, scope: "owner")
        let w = try await c.get("/whoami")
        #expect(w["update_one_confirm"].bool)
        var asked: [String] = []
        let watcher = Task { @MainActor in
            while !Task.isCancelled {
                if let h = sec.hold, !sec.confirmBusy {
                    asked.append(h.purpose + " " + h.path)
                    await sec.confirmWithSecret(secret)
                }
                try? await Task.sleep(for: .milliseconds(50))
            }
        }
        defer { watcher.cancel() }
        try await ServerUpdater().run(client: c, arch: w["arch"].string, was: w["version"].string)
        #expect(asked == ["Update the server /api/v1/server/update"], "\(asked)")
        let h = try await c.get("/health")
        #expect(h["version"].string == ReleasePin.version)
    }
}
