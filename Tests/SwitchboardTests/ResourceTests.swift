import Foundation
import Testing
@testable import Switchboard

/// Chat resources (RES-002..RES-019): the words every list says them with, and the store's rule
/// that a GET never undoes a newer event. Payloads follow core's resourcetypes.go.
@MainActor
struct ResourceTests {
    static func res(_ kind: String = "docker", state: String = "running", thread: String = "t1", extra: [String: JSON] = [:]) -> JSON {
        var o: [String: JSON] = [
            "id": .string("\(thread)/\(kind)"), "kind": .string(kind), "thread_id": .string(thread), "project_id": "p1",
            "machine_id": "local", "machine": "GMKtec M3", "state": .string(state),
            "disk": ["own": 1_503_238_553, "shared": 3_435_973_837, "shared_id": "docker-image"],
        ]
        for (k, v) in extra { o[k] = v }
        return .object(o)
    }

    @Test func numbers() {
        #expect(Res.bytes(0) == "0 B")
        #expect(Res.bytes(1_503_238_553) == "1.4 GB")
        #expect(Res.bytes(12 * 1_073_741_824) == "12 GB")
        #expect(Res.bytesOf(2_254_857_830, 12 * 1_073_741_824) == "2.1 of 12 GB")
        #expect(Res.bytesOf(512 * 1_048_576, 12 * 1_073_741_824) == "512 MB of 12 GB")
        #expect(Res.clock(761_000) == "12:41")
        #expect(Res.clock(3_729_000) == "1:02:09")
    }

    @Test func rowLines() {
        let now: Int64 = 1_000_000_000
        let r = Self.res(extra: [
            "started_at": .number(Double(now - 761_000)),
            "memory": ["used": 2_254_857_830, "limit": 12_884_901_888], "cpus": 4,
            "detail": ["tier": "vm", "containers": 3, "ports": [8080, 5432, 3000, 6379, 9000]],
            "stops": ["rule": "idle", "after_s": 600, "at": .number(Double(now + 245_000)), "text": "after 10 min without a Docker command"],
        ])
        #expect(Res.stateWords(r, serverNow: now) == "Running · 12:41")
        #expect(Res.holdLine(r) == "3 containers · Ports 8080, 5432, 3000, 6379 +1 · 2.1 of 12 GB · 4 CPUs")
        #expect(Res.diskLine(r) == "Disk 1.4 GB · shares 3.2 GB")
        #expect(Res.stopLine(r, serverNow: now) == "Stops in 4:05 without a Docker command")
        // far off: the server's words
        var far = r; if case .object(var o) = far { o["stops"] = ["rule": "idle", "at": .number(Double(now + 3_600_000)), "text": "after 10 min without a Docker command"]; far = .object(o) }
        #expect(Res.stopLine(far, serverNow: now) == "Stops after 10 min without a Docker command")
        // the compose tier says so first
        let compose = Self.res(extra: ["detail": ["tier": "compose", "containers": 1, "ports": []]])
        #expect(Res.holdLine(compose) == "Docker (no VM) · 1 container")
    }

    @Test func stoppedAndFailed() {
        let now: Int64 = 1_000_000_000
        let stopped = Self.res(state: "stopped", extra: ["by": "idle", "stopped_at": .number(Double(now - 180_000))])
        #expect(Res.stateWords(stopped, serverNow: now) == "Stopped")
        #expect(Res.stateWords(stopped, serverNow: now, kept: true) == "Stopped · 1.4 GB kept")
        #expect(Res.stopLine(stopped, serverNow: now) == "Stopped 3 min ago: not used for a while. Disk kept: 1.4 GB")
        let held = Self.res("browser", state: "stopped", extra: ["by": "user", "reason": "you stopped it", "detail": ["held": true]])
        #expect(Res.stateWords(held, serverNow: now) == "Stopped by you")
        let failed = Self.res(state: "failed", extra: ["reason": "no KVM: no /dev/kvm"])
        #expect(Res.stateWords(failed, serverNow: now) == "Couldn't start")
        #expect(Res.stopLine(failed, serverNow: now) == "No KVM: no /dev/kvm")
        let stale = Self.res(extra: ["stale": true])
        #expect(Res.stateWords(stale, serverNow: now) == "Running · not reporting")
        #expect(Res.freeConfirm(stopped) == "Free 1.4 GB? Images download again")
        #expect(Res.freeConfirm(held) == "Free 1.4 GB? Sign-ins and downloads go")
        #expect(Res.stopConfirm(Self.res(state: "preparing")) == "Stop? It won't start")
    }

    @Test func browserWords() {
        let b = Self.res("browser", extra: ["detail": ["chrome": "159.0.8154.59", "shape": "desktop", "width": 1280, "height": 800, "webgl": true, "viewers": 2, "control": "user"]])
        #expect(Res.titleDetail(b) == "Chrome 159")
        #expect(Res.chromeWord("") == "Chrome")
        #expect(Res.holdLine(b) == "Desktop · 1280×800 · WebGL · in control")
        #expect(Res.viewersOf(b) == 2)
        #expect(Res.browserStep("root") == "Browser root (once per machine)")
    }

    @Test func chipWords() {
        #expect(Res.kindsWord(["docker"]) == "Docker")
        #expect(Res.kindsWord(["docker", "android"]) == "Docker + device")
        #expect(Res.kindsWord(["docker", "android", "browser"]) == "Docker + 2")
        let list = [Self.res("browser", extra: ["detail": ["chrome": "159.0.1"], "memory": ["used": 314_572_800, "limit": 2_147_483_648]]),
                    Self.res(extra: ["detail": ["containers": 3]])]
        #expect(Res.kinds(list) == ["docker", "browser"])
        #expect(Res.chipTip(list, tree: false, title: { _ in "" }) == "Running beside this chat: Browser (Chrome 159, 300 MB), Docker (3 containers)")
        #expect(Res.chipTip([Self.res(state: "preparing", thread: "a1")], tree: true, title: { _ in "Fix the login" })
                == "Running beside this chat's agents: Docker for Fix the login (getting ready)")
        #expect(Res.countsLine(list + [Self.res("browser", thread: "t2")]) == "1 Docker · 2 browsers")
        #expect(Res.summaryTip([["kind": "docker", "state": "running"], ["kind": "browser", "state": "starting"]]) == "Runs Docker and Browser")
    }

    @Test func capabilities() {
        let c: JSON = ["docker": ["tier": "vm"], "browser": ["tier": "sidecar-x"], "android": ["tier": "device"]]
        #expect(Res.capOf(c)["tier"].string == "vm")
        #expect(Res.capOf(c, "browser")["tier"].string == "none") // (an unknown tier reads as none)
        #expect(Res.capOf(["docker": ["tier": "vm"]], "browser").isNull)
        #expect(Res.kindCap(["tier": "browser"], "browser")["tier"].string == "browser")
        // Set up again only when the machine is the cause
        let failed = Self.res("browser", state: "failed")
        let m = Machine(["id": "local", "name": "M", "capability": ["browser": ["tier": "browser"]]])
        #expect(!ResourceRow.machineCause(failed, shared: [], machines: [m]))
        #expect(ResourceRow.machineCause(failed, shared: [["id": "browser-root", "kind": "browser-root", "machine_id": "local", "state": "failed"]], machines: [m]))
    }

    @Test func storeKeepsNewerEvents() {
        let s = ResourceStore()
        let asked = s.ask()
        // an event after the GET was asked: the GET's older word doesn't undo it
        s.event("resource", Self.res(state: "stopped"))
        s.apply([Self.res(state: "running")], inScope: { _ in true }, asked: asked)
        #expect(s.resources["t1/docker"]?["state"].string == "stopped")
        // a GET asked later wins, and drops what it doesn't list in its scope
        s.event("resource", Self.res("browser"))
        let later = s.ask()
        s.apply([Self.res(state: "running")], inScope: { $0["thread_id"].string == "t1" }, asked: later)
        #expect(s.resources["t1/docker"]?["state"].string == "running")
        #expect(s.resources["t1/browser"] == nil)
        // gone, and shared items keyed by machine
        s.event("resource_gone", ["id": "t1/docker", "kind": "docker", "thread_id": "t1", "machine_id": "local"])
        #expect(s.resources.isEmpty)
        s.event("resource_shared", ["id": "docker-image", "kind": "docker-image", "machine_id": "m1", "state": "ready", "disk": 100])
        s.event("resource_shared", ["id": "docker-image", "kind": "docker-image", "machine_id": "m2", "state": "preparing", "disk": 0])
        #expect(s.shared.count == 2)
        s.event("resource_shared", ["id": "docker-image", "kind": "docker-image", "machine_id": "m1", "state": "removed", "disk": 0])
        #expect(s.sharedOn("m1").isEmpty && s.sharedOn("m2").count == 1)
    }

    @Test func firstUseCard() {
        let s = ResourceStore()
        let prep = Self.res(state: "preparing", extra: ["progress": ["step": "image", "text": "Building the VM image", "done": 3, "total": 9, "unit": "steps", "steps": ["image", "start"]]])
        s.event("resource", prep)
        let since = s.prepSince["t1/docker"] ?? 0
        #expect(since > 0)
        // not before 4 s of steps; at once for a download
        #expect(ResourceCard.pick([prep], prepSince: s.prepSince, readyAt: s.readyAt, now: since + 1000) == nil)
        #expect(ResourceCard.pick([prep], prepSince: s.prepSince, readyAt: s.readyAt, now: since + 5000) != nil)
        // a start on a prepared machine never shows it
        let quick = Self.res(state: "starting", extra: ["progress": ["step": "start", "steps": ["start"]]])
        #expect(ResourceCard.pick([quick], prepSince: ["t1/docker": since], readyAt: [:], now: since + 9000) == nil)
        #expect(ResourceCard.title("image", prep) == "VM image")
        #expect(ResourceCard.note("browser", ready: false, machine: "gmktec") == "Gmktec builds the browser's root and downloads Chrome once. Later browsers start in about a second, for every chat on it.")
    }

    @Test func threadSummary() {
        let t = ChatThread(["id": "t1", "resources": [["kind": "docker", "state": "running"]]])
        #expect(t.resources.count == 1)
        #expect(ChatThread(["id": "t1"]).resources.isEmpty) // (absent: none, a thread event clears it)
    }
}
