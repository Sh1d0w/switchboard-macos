import AppKit
import Foundation
import Observation

/// Device auth on the app's side (SRV-016): the gate (claim or pair), this device's token, the
/// confirm dialog for guarded changes, the Owner's lists (Settings → Security) and the approval
/// requests other Owner devices raise.
@MainActor @Observable
final class SecurityModel: Confirmer {
    @ObservationIgnored weak var store: AppStore?

    // MARK: State from the server
    var state = SecurityState()
    /// The way in the app shows instead of everything else (nil: none).
    var gate: SecurityGate? = nil
    /// This device's token was refused (`device_revoked`): the gate stands until it pairs again.
    var revoked = false
    var device: DeviceRecord? = nil
    var busy = false
    var gateError = ""

    var isOwner: Bool {
        // the scope as the server has it now (/whoami), else what pairing said
        let s = state.device["scope"].stringOrNil ?? device?.scope ?? ""
        return device != nil && s == "owner"
    }
    var myDeviceID: String { state.device["id"].stringOrNil ?? device?.id ?? "" }

    static var deviceName: String { Host.current().localizedName ?? ProcessInfo.processInfo.hostName }

    // MARK: Connecting

    /// The token kept for this server goes on the client before anything is asked.
    func attach(_ c: APIClient) {
        device = DeviceTokenStore.load(c.base)
        c.device = device
        c.confirmer = self
        c.onRefused = { [weak self] code, sent in
            Task { @MainActor in self?.refused(code, sent: sent) }
        }
    }

    /// /whoami answered: its `security` and the caller's own device.
    func apply(_ whoami: JSON) {
        state = SecurityState(whoami["security"])
        if var d = device, state.device.exists {
            // the scope and caps are the server's now: a promotion or demotion shows at once
            let scope = state.device["scope"].string, caps = state.device["caps"].strings
            let name = state.device["name"].string, id = state.device["id"].string
            if d.scope != scope || d.caps != caps || d.name != name || d.id != id {
                let wasOwner = d.isOwner
                d.scope = scope; d.caps = caps; d.name = name; d.id = id
                device = d
                if let c = store?.client { c.device = d; DeviceTokenStore.save(d, for: c.base) }
                if wasOwner && !d.isOwner { dropOwnerData() }
            }
        }
        decideGate()
    }

    func decideGate() {
        let g = SecurityGate.decide(state, paired: device != nil, revoked: revoked)
        if g != gate { gate = g }
        if g == nil { Task { await self.loadApprovals() } }
    }

    /// The device check refused a request.
    func refused(_ code: String, sent: String) {
        // an answer about another token — a request in flight while this app paired again — is stale
        if let d = device, sent != d.token { return }
        if device != nil {
            // the token this app presented was refused: it's dead, and the gate stands
            if let c = store?.client { DeviceTokenStore.remove(c.base); c.device = nil }
            device = nil
            revoked = true
            dropOwnerData()
            gate = .pair(SecurityGate.signedOut)
            store?.securityGated()
            return
        }
        // an unpaired app: /whoami says whether that's the mode or only an admin route
        Task { await store?.checkWhoami() }
    }

    // MARK: Claim and pair

    func claim(secret: String) async { await takeToken("/auth/claim", ["secret": .string(secret.trimmingCharacters(in: .whitespacesAndNewlines))]) }
    func pair(code: String) async {
        let c = code.uppercased().filter { !$0.isWhitespace && $0 != "-" }
        await takeToken("/auth/pair", ["code": .string(c)])
    }

    private func takeToken(_ path: String, _ fields: [String: JSON]) async {
        guard let c = store?.client else { return }
        busy = true; gateError = ""
        defer { busy = false }
        var body = fields
        body["name"] = .string(Self.deviceName)
        body["kind"] = "mac"
        do {
            let j = try await c.call("POST", path, body: .object(body))
            let d = j["device"]
            let r = DeviceRecord(token: j["token"].string, id: d["id"].string, name: d["name"].string,
                                 scope: d["scope"].string, caps: d["caps"].strings)
            guard r.valid else { gateError = "The server answered without a device token."; return }
            if !DeviceTokenStore.save(r, for: c.base) {
                gateError = "Paired, but the token couldn't be kept on this Mac: the app will ask again next time."
            }
            device = r
            c.device = r
            revoked = false
            gate = nil
            await store?.paired()
        } catch {
            gateError = error.localizedDescription
        }
    }

    /// Sign out: revoke this device's own token. `409 last_owner` keeps it.
    func signOut() async -> String? {
        guard let c = store?.client, let d = device else { return nil }
        do {
            _ = try await c.call("POST", "/auth/devices/\(myDeviceID.isEmpty ? d.id : myDeviceID)/revoke")
            forgetHere()
            return nil
        } catch let e as AppError where e.status == 409 {
            return e.body["detail"].stringOrNil ?? e.localizedDescription
        } catch let e as AppError where e.status == 0 {
            return "network:" + e.localizedDescription
        } catch {
            return "network:" + error.localizedDescription
        }
    }

    /// Drops the token on this Mac only (the server still knows the device until an Owner revokes it).
    func forgetHere() {
        if let c = store?.client { DeviceTokenStore.remove(c.base); c.device = nil }
        device = nil
        dropOwnerData()
        store?.securityGated()
        Task { await store?.checkWhoami() }
    }

    // MARK: The confirm dialog

    /// The change waiting for its confirmation (the dialog shows while it's set).
    var hold: ConfirmHold? = nil
    var holdHost = ""
    var cardID = ""
    var cardExpires: Int64 = 0
    var approversOnline: Int = -1
    var raising = false
    var confirmError = ""
    var confirmBusy = false
    @ObservationIgnored private var cont: CheckedContinuation<ConfirmCredential, Error>?
    @ObservationIgnored private var pollTask: Task<Void, Never>?
    @ObservationIgnored private var waitStarted = Date()
    /// Confirm token issuances this app made: their `issued` cards aren't anyone's to approve.
    @ObservationIgnored var issuedIDs: Set<String> = []

    /// The client the held change goes through: the confirm's own requests go to that server
    /// (the restore's is another server's than the app's).
    @ObservationIgnored private var holdClient: APIClient?

    nonisolated func confirm(_ hold: ConfirmHold, via client: APIClient) async throws -> ConfirmCredential {
        try await withCheckedThrowingContinuation { k in
            Task { @MainActor in self.begin(hold, client, k) }
        }
    }

    nonisolated func finished(_ hold: ConfirmHold, credential: ConfirmCredential, ok: Bool, via client: APIClient) async {
        // a card that didn't end in its change goes, so no Owner device approves it later
        guard !ok, !credential.hasPrefix("sbd_") else { return }
        await MainActor.run { self.cancelCard(credential, via: client) }
    }

    private func begin(_ h: ConfirmHold, _ client: APIClient, _ k: CheckedContinuation<ConfirmCredential, Error>) {
        if let old = cont {
            // never drop a waiting caller: it hears this one replaced it
            old.resume(throwing: ConfirmRefused(reason: "Another change is waiting for its confirmation."))
            if !cardID.isEmpty { cancelCard(cardID) }
        }
        pollTask?.cancel()
        cont = k
        hold = h
        holdClient = client
        holdHost = client.displayHost
        cardID = ""; cardExpires = 0; approversOnline = -1; raising = false; confirmError = ""; confirmBusy = false
        NSApp.activate(ignoringOtherApps: true)
    }

    private func end(_ r: Result<ConfirmCredential, Error>) {
        pollTask?.cancel(); pollTask = nil
        let k = cont
        cont = nil
        hold = nil
        if case .failure = r, !cardID.isEmpty { cancelCard(cardID) }
        cardID = ""
        k?.resume(with: r)
    }

    func cancelConfirm() { end(.failure(ConfirmRefused.cancelled)) }

    func confirmWithSecret(_ secret: String) async {
        guard let h = hold, let c = holdClient, !confirmBusy else { return }
        confirmBusy = true; confirmError = ""
        defer { confirmBusy = false }
        do {
            let j = try await c.call("POST", "/auth/confirm", body: [
                "purpose": .string(h.purpose), "method": .string(h.method), "path": .string(h.path),
                "body_sha256": .string(h.bodySha256), "secret": .string(secret.trimmingCharacters(in: .whitespacesAndNewlines)),
            ])
            if let id = j["confirmation_id"].stringOrNil { issuedIDs.insert(id) }
            let tok = j["token"].string
            guard !tok.isEmpty, hold != nil else { if hold != nil { confirmError = "The server issued no confirm token." }; return }
            end(.success(tok))
        } catch {
            confirmError = error.localizedDescription
        }
    }

    /// Raises a card the other Owner devices see at once, then watches it.
    func askAnotherDevice() async {
        guard let h = hold, let c = holdClient, !raising, cardID.isEmpty else { return }
        raising = true; confirmError = ""
        defer { raising = false }
        do {
            let j = try await c.call("POST", "/auth/confirmations", body: [
                "purpose": .string(h.purpose), "method": .string(h.method), "path": .string(h.path), "body_sha256": .string(h.bodySha256),
            ])
            let id = j["confirmation_id"].string
            guard hold != nil else { if !id.isEmpty { cancelCard(id) }; return }
            guard !id.isEmpty else { confirmError = "The server raised no confirmation to wait for."; return }
            cardID = id
            cardExpires = j["expires_at"].int64
            approversOnline = j["approvers_online"].intOrNil ?? -1
            waitStarted = Date()
            pollTask = Task { await self.watchCard(id) }
        } catch {
            confirmError = error.localizedDescription
        }
    }

    /// The card's state, every 2 s, from its own route: approved sends the held change once;
    /// a definite refusal ends the wait with the server's word; a passing failure waits on.
    private func watchCard(_ id: String) async {
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(2))
            if Task.isCancelled || cardID != id { return }
            guard let c = holdClient else { return }
            var st = ""
            do {
                let j = try await c.call("GET", "/auth/confirmations/\(id)", timeout: 15)
                st = j["status"].string
            } catch let e as AppError where e.status == 404 {
                st = "gone"
            } catch let e as AppError where e.status != 0 && e.status != 408 && e.status != 429 && e.status < 500 {
                return end(.failure(ConfirmRefused(reason: e.localizedDescription)))
            } catch {
                st = ""
            }
            if Task.isCancelled || cardID != id { return }
            switch st {
            case "approved":
                let cred = id
                cardID = ""   // (it's spent by the change: not cancelled on the way out)
                return end(.success(cred))
            case "", "pending":
                if Date().timeIntervalSince(waitStarted) >= 600 { return end(.failure(ConfirmRefused(reason: "The confirmation expired."))) }
            case "denied": return end(.failure(ConfirmRefused(reason: "Another Owner device denied this change.")))
            case "cancelled": return end(.failure(ConfirmRefused(reason: "This confirmation was cancelled.")))
            case "used": return end(.failure(ConfirmRefused(reason: "This confirmation was already used.")))
            case "expired", "gone": return end(.failure(ConfirmRefused(reason: "This confirmation has expired.")))
            default: return end(.failure(ConfirmRefused(reason: "This confirmation can't run the change any more (\(st)).")))
            }
        }
    }

    private func cancelCard(_ id: String, via client: APIClient? = nil) {
        guard let c = client ?? holdClient ?? store?.client else { return }
        Task { _ = try? await c.call("DELETE", "/auth/confirmations/\(id)", timeout: 15) }
    }

    // MARK: Approval requests from other Owner devices

    /// Pending cards another device raised, oldest first: the approval sheet shows the first.
    var approvals: [JSON] = []
    /// What the sheet shows when a card ended elsewhere while it was up ("Approved on …").
    var approvalEnded: [String: String] = [:]
    var approvalBusy = false
    /// Cards put off with Later: no panel for them, listed in the Dashboard's Needs you until answered.
    var later: Set<String> = []
    /// The cards the approval panel goes through (Later's left out).
    var shownApprovals: [JSON] { approvals.filter { !later.contains($0["id"].string) } }
    /// Later's cards still waiting.
    var laterApprovals: [JSON] { approvals.filter { later.contains($0["id"].string) && approvalEnded[$0["id"].string] == nil } }
    /// Every card still waiting (a tapped-away panel leaves it in Needs you).
    var waitingApprovals: [JSON] { approvals.filter { approvalEnded[$0["id"].string] == nil } }
    func deferApproval(_ id: String) { later.insert(id) }
    /// A put-off card's panel again.
    func reviewApproval(_ id: String) { later.remove(id) }
    @ObservationIgnored private var approvalSeq = 0
    @ObservationIgnored private var approvalTimer: Timer?
    @ObservationIgnored private var notified: Set<String> = []
    @ObservationIgnored private var deviceNames: [String: String] = [:]

    func loadApprovals() async {
        guard isOwner, gate == nil, let c = store?.client else {
            if !approvals.isEmpty { approvals = [] }
            approvalTimer?.invalidate(); approvalTimer = nil
            return
        }
        if approvalTimer == nil {
            approvalTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
                Task { @MainActor in await self?.loadApprovals() }
            }
        }
        approvalSeq += 1
        let seq = approvalSeq
        guard let j = try? await c.get("/auth/confirmations", query: ["status": "pending"]), seq == approvalSeq else { return }
        let me = myDeviceID
        let rows = (j.array.isEmpty ? j["confirmations"].array : j.array)
            .filter { $0["status"].string == "pending" && !$0["device_id"].string.isEmpty && $0["device_id"].string != me }
            .sorted { $0["created"].int64 < $1["created"].int64 }
        if rows.contains(where: { deviceNames[$0["device_id"].string] == nil }),
           let d = try? await c.get("/auth/devices") {
            for x in (d.array.isEmpty ? d["devices"].array : d.array) { deviceNames[x["id"].string] = x["name"].string }
        }
        // a card that was showing and has gone was answered (or ended) elsewhere
        let ids = Set(rows.map { $0["id"].string })
        later.formIntersection(ids)
        for old in approvals where !ids.contains(old["id"].string) && approvalEnded[old["id"].string] == nil {
            approvalEnded[old["id"].string] = "No longer waiting"
        }
        let kept = approvals.filter { approvalEnded[$0["id"].string] != nil && !ids.contains($0["id"].string) }
        approvals = kept + rows.map { r in
            var o = r.object
            o["device_name"] = .string(deviceNames[r["device_id"].string] ?? "another device")
            return .object(o)
        }
        for r in rows where !notified.contains(r["id"].string) {
            notified.insert(r["id"].string)
            store?.notifier.approvalRequest(from: deviceNames[r["device_id"].string] ?? "another device", purpose: r["purpose"].string,
                                            id: r["id"].string, store: store)
        }
    }

    func answer(_ id: String, approve: Bool) async {
        guard let c = store?.client else { return }
        approvalBusy = true
        defer { approvalBusy = false }
        let name = approvals.first { $0["id"].string == id }?["device_name"].string ?? "the device"
        do {
            _ = try await c.call("POST", "/auth/confirmations/\(id)/answer", body: ["approve": .bool(approve)])
            approvalEnded[id] = approve ? "Approved — \(name)'s change runs now" : "Denied — \(name)'s change won't run"
        } catch let e as AppError {
            let t = e.localizedDescription
            approvalEnded[id] = t.range(of: "expired", options: .caseInsensitive) != nil ? "Expired"
                : t.range(of: "already|not pending|answered", options: [.regularExpression, .caseInsensitive]) != nil ? "Already answered on another device" : t
        } catch {
            approvalEnded[id] = error.localizedDescription
        }
        store?.notifier.closeApproval(id)
    }

    /// Closes the shown card that has ended (or "Later": put off until the next).
    func dismissApproval(_ id: String) {
        approvals.removeAll { $0["id"].string == id }
        approvalEnded[id] = nil
    }

    // MARK: Owner lists (Settings → Security)

    var devices: [JSON] = []
    var confirmations: [JSON] = []
    var audit: [JSON] = []
    var vault: JSON = .null
    var vaultError = ""
    /// GET /vault answered (or the server has no vault key route): the backup wizard may go on.
    var vaultLoaded = false
    var loaded = false
    var paneError = ""
    var pairCode: JSON = .null

    func loadOwnerData() async {
        if state.checks && !isOwner {
            vaultLoaded = false
            vaultError = "Only an Owner device can read the server's vault key. Pair this app as an Owner in Settings → Security, or turn backups on from an Owner device."
            return
        }
        guard let c = store?.client else { return }
        async let d = try? c.get("/auth/devices")
        async let cf = try? c.get("/auth/confirmations")
        async let a = try? c.get("/auth/audit")
        async let v: Result<JSON, Error> = { do { return .success(try await c.get("/vault")) } catch { return .failure(error) } }()
        let (dj, cj, aj, vr) = await (d, cf, a, v)
        if let dj { devices = dj.array.isEmpty ? dj["devices"].array : dj.array }
        for x in devices { deviceNames[x["id"].string] = x["name"].string }
        if let cj { confirmations = cj.array.isEmpty ? cj["confirmations"].array : cj.array }
        if let aj { audit = aj.array.isEmpty ? (aj["events"].array.isEmpty ? aj["audit"].array : aj["events"].array) : aj.array }
        switch vr {
        case .success(let j): vault = j; vaultError = ""; vaultLoaded = true
        case .failure(let e):
            // (an older server without the route: no vault key to ask for)
            if (e as? AppError)?.status == 404 { vaultError = ""; vaultLoaded = true }
            else { vaultError = e.localizedDescription; vaultLoaded = false }
        }
        loaded = true
    }

    func name(of id: String) -> String {
        if id.isEmpty { return "the bootstrap secret" }
        if id == myDeviceID { return "this device" }
        return deviceNames[id] ?? devices.first { $0["id"].string == id }?["name"].string ?? id
    }

    private func dropOwnerData() {
        devices = []; confirmations = []; audit = []; vault = .null; vaultLoaded = false; vaultError = ""; loaded = false; pairCode = .null
        approvals = []; approvalEnded = [:]; later = []
        approvalTimer?.invalidate(); approvalTimer = nil
    }

    func reset() {
        if cont != nil { cancelConfirm() }
        dropOwnerData()
        state = SecurityState(); gate = nil; revoked = false; device = nil; gateError = ""
    }
}
