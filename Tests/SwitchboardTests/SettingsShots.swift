import AppKit
import SwiftUI
import Testing
@testable import Switchboard

/// SB_SHOTS=<folder>: the Usage, Archived chats and Machines settings in an offscreen window, to look at.
@MainActor @Suite(.serialized) struct SettingsShots {
    nonisolated static let dir = ProcessInfo.processInfo.environment["SB_SHOTS"]

    func save<V: View>(_ name: String, _ v: V, _ store: AppStore, height: CGFloat = 900, dark: Bool = false) async {
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: height), styleMask: [.titled], backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        w.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let host = NSHostingView(rootView: v.environment(store))
        w.contentView = host
        for _ in 0..<12 { host.layoutSubtreeIfNeeded(); try? await Task.sleep(for: .milliseconds(50)) }
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { Issue.record("no image for \(name)"); return }
        host.cacheDisplay(in: host.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: Self.dir!).appendingPathComponent(name + ".png"))
        w.close()
    }

    func store() -> AppStore {
        let s = AppStore()
        s.whoami = ["usage_report": true, "archived": true, "export_training": true]
        s.projects = [Project(["id": "p", "name": "Shop"]), Project(["id": "q", "name": "Infra"]), Project(["id": "shop", "name": "Shop"]), Project(["id": "infra", "name": "Infra"]), Project(["id": "docs", "name": "Docs"])]
        s.providers = [Provider(["id": "sub", "name": "Claude Personal", "kind": "claude-subscription"]), Provider(["id": "api", "name": "Work key", "kind": "anthropic", "has_key": true])]
        return s
    }

    @Test(.enabled(if: dir != nil)) func usage() async {
        _ = NSApplication.shared
        let s = store()
        let gpt: JSON = ["provider_id": "g", "name": "ChatGPT Plus", "state": "limit", "requests": 412, "tokens": 9_000_000, "last_limit_at": .num64(UsageTests.now - 3_600_000), "usage_url": "https://example.com"]
        for (name, filter, dark) in [("usage", UsageLogic.Filter(), false), ("usage-dark-filtered", .init(accounts: ["sub"]), true)] {
            let m = UsageModel()
            await m.fetch(overTime: true) { _, _ in UsageTests.report(chatgpt: gpt) }
            m.filter = filter
            await save(name, UsagePane(model: m), s, height: 1500, dark: dark)
        }
        let month: [UsageLogic.Bar] = (0..<30).map { i in
            let v = Double(i * 7 % 11) * 1e6, local = "2026-12-" + String(format: "%02d", i + 1) + "T00:00"
            return UsageLogic.Bar(start: 0, local: local, now: i == 29, all: v, value: v, parts: [.init(account: "a", value: v * 0.6), .init(account: "b", value: v * 0.4)])
        }
        await save("usage-month", UsageChart(series: month, peak: 10e6, ghost: false, unit: "day", days: 30, metric: .tokens, color: { UsageColors.color($0, ["a", "b"]) }, name: { $0 }).padding(), s, height: 230)
    }

    @Test(.enabled(if: dir != nil)) func archived() async {
        _ = NSApplication.shared
        let s = store()
        let chats: [JSON] = [ArchiveTests.chat("run1", "infra", "Nightly audit", days: 210, more: ["automation": "au1"]),
                             ArchiveTests.chat("c1", "shop", "Rebuild the product page", days: 150, more: ["agents": 4, "pulls": [["number": 142, "state": "merged"]]]),
                             ArchiveTests.chat("held2", "infra", "Move orders to Postgres 17", days: 122, more: ["holds": ["state": "holds", "unmerged": ["infra"]]]),
                             ArchiveTests.chat("run2", "infra", "Nightly audit", days: 120, more: ["automation": "au1"]),
                             ArchiveTests.chat("check1", "docs", "Rename the guides", days: 100, state: "checking")]
        await s.archive.read(supported: true, own: []) { _, _, _ in ["chats": .array(chats), "now": .num64(ArchiveTests.now)] }
        s.archive.pick(["run1", "c1", "held2"], true)
        await save("archived", ArchivedPane(), s, height: 700)
        await s.archive.read(supported: true, own: []) { _, _, _ in ["chats": [], "now": .num64(ArchiveTests.now)] }
        await save("archived-empty", ArchivedPane(), s, height: 500)
    }

    @Test(.enabled(if: dir != nil)) func machines() async {
        _ = NSApplication.shared
        let s = store()
        s.machines = [
            Machine(["id": "local", "name": "box", "online": true, "state": "active", "capacity": 4, "running": 4, "info": ["hostname": "box", "cpus": 8, "memory_mb": 32768],
                     "docker": ["version": "29.1.0", "source": "ce", "notices": [["text": "live-restore is off: a Docker restart stops the chats", "command": "sudo swbctl docker-config update", "docs": "https://example.com"]]]]),
            Machine(["id": "m2", "name": "arm", "online": false, "state": "active", "outdated": ["build": "1.25.0", "arch": "arm64", "self_update": true, "reason": "the server couldn't download release 1.26.0 for arm64: no answer for 1m0s"]]),
            Machine(["id": "m3", "name": "old", "online": true, "state": "draining", "removing": true, "running": 1]),
        ]
        await save("machines", MachinesPane(), s, height: 700)
    }
}
