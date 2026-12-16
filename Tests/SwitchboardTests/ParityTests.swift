import Foundation
import Testing
@testable import Switchboard

/// What the desktop added in December, on the Mac.
@MainActor struct ParityTests {
    /// The Changes header lists what the chat changed, a repository it couldn't read, and the one picked.
    @Test func changesRepositories() {
        let repos: [JSON] = [
            ["repo": "web", "files": [["path": "a"], ["path": "b"]], "error": ""],
            ["repo": "api", "files": [], "error": "git fetch failed"],
            ["repo": "docs", "files": [], "error": "Nothing committed yet."],
            ["repo": "infra", "files": [], "error": ""],
        ]
        #expect(DockChanges.shownRepos(repos, selected: "web").map { $0["repo"].string } == ["web", "api"])
        #expect(DockChanges.shownRepos(repos, selected: "infra").map { $0["repo"].string } == ["web", "api", "infra"])
        #expect(DockChanges.menuTitle(repos, selected: "web") == "web · 2 files")
        #expect(DockChanges.menuTitle(repos, selected: "api") == "api")
        #expect(DockChanges.menuTitle(repos, selected: "") == "4 repositories")
    }

    /// A chat's video takes its poster's shape before it loads (a phone recording is tall), else 16:10.
    @Test func videoPosterShape() {
        func r(_ j: JSON) -> Double { Double(InlineVideo.posterRatio(j)) }
        #expect(abs(r(["poster": ["sha": "a", "w": 360, "h": 640]]) - 0.5625) < 1e-9)
        #expect(abs(r(["poster": ["sha": "a", "w": 1920, "h": 1080]]) - 1920.0 / 1080.0) < 1e-9)
        #expect(r(["sha": "a"]) == 1.6)
        #expect(abs(r(["poster": ["w": 10, "h": 1000]]) - 0.33) < 1e-9)  // clamped
    }

    @Test func machinesThatCantUseRegistryLogins() {
        let ms: [JSON] = [
            ["machine": "old vm", "capability": ["docker": ["tier": "vm"]]],
            ["machine": "new vm", "capability": ["docker": ["tier": "vm", "registry_logins": true]]],
            ["machine": "no vm", "capability": ["docker": ["tier": "compose", "registry_logins": false]]],
            ["machine": "none", "capability": ["docker": ["tier": "none"]]],
        ]
        #expect(RegistryLoginsSection.older(ms).map { $0["machine"].string } == ["old vm"])
    }

    private func item(_ id: String, kind: String = "note", read: Bool = false, pinned: Bool = false,
                      updated: Int64, project: String = "pj_a") -> FeedItem {
        FeedItem(["id": .string(id), "project_id": .string(project), "kind": .string(kind), "title": .string(id),
                  "read": .bool(read), "pinned": .bool(pinned), "updated": .number(Double(updated))])
    }

    @Test func feedGroups() {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "UTC")!
        let day: Int64 = 86_400_000, t0: Int64 = 1_797_379_200_000 // a midnight UTC
        let items = [
            item("old-read", read: true, updated: t0 + 5000),
            item("new-unread", updated: t0 + 1000),
            item("alert", kind: "alert", updated: t0 + 100),
            item("read-alert", kind: "alert", read: true, updated: t0 + 200),
            item("pin", pinned: true, updated: t0 - day),
            item("yesterday", updated: t0 - day + 10),
        ]
        let g = FeedModel.groups(items, unreadOnly: false, calendar: cal)
        #expect(g.map(\.kind) == [.looks, .pinned, .day, .day])
        #expect(g[0].items.map(\.id) == ["alert"])
        #expect(g[1].items.map(\.id) == ["pin"])
        // unread first, then newest
        #expect(g[2].items.map(\.id) == ["new-unread", "old-read", "read-alert"])
        #expect(g[3].items.map(\.id) == ["yesterday"])
        let unread = FeedModel.groups(items, unreadOnly: true, calendar: cal)
        #expect(unread.flatMap(\.items).allSatisfy { !$0.read })
    }

    @Test func feedApply() {
        let f = FeedModel()
        f.setScopeForTests("")
        f.apply(item("a", kind: "alert", updated: 2))
        f.apply(item("b", updated: 1))
        #expect(f.items.map(\.id) == ["b", "a"] || f.items.map(\.id) == ["a", "b"])
        #expect(f.unread == 2 && f.openAlerts == 1)
        f.apply(item("a", kind: "alert", read: true, updated: 2))
        #expect(f.unread == 1 && f.openAlerts == 0)
        var gone = item("b", updated: 1); gone.dismissed = true
        f.apply(gone)
        #expect(f.items.map(\.id) == ["a"] && f.unread == 0)
        // another project's item stays out of a project's page
        f.setScopeForTests("pj_b")
        f.apply(item("c", updated: 3))
        #expect(!f.items.contains { $0.id == "c" })
    }

    @Test func reminderDue() {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = .current
        let now = Date(timeIntervalSince1970: 1_797_400_000)
        let ms = { (d: Date) in Int64(d.timeIntervalSince1970 * 1000) }
        #expect(FeedModel.due(0, now: now).text == "")
        #expect(FeedModel.due(ms(now.addingTimeInterval(60)), now: now, calendar: cal).text.hasPrefix("Due today · "))
        #expect(FeedModel.due(ms(now.addingTimeInterval(-60)), now: now, calendar: cal).late)
        #expect(FeedModel.due(ms(now.addingTimeInterval(-7300)), now: now, calendar: cal).text == "2 h late")
    }

    @Test func feedDayLabels() {
        let now = Date()
        #expect(FeedCard.dayLabel(now, now: now) == "TODAY")
        #expect(FeedCard.dayLabel(now.addingTimeInterval(-86_400), now: now) == "YESTERDAY")
    }

    @Test func modelDisplayNames() {
        let own = LLMModel(["id": "pv/m", "provider_id": "pv", "name": "m",
                            "caps": ["label": "Fast: Claude", "label_user": "Fast: Claude"]])
        #expect(own.label == "Fast: Claude")
        #expect(own.mentionBase == "Fast: Claude")   // whole: the ": " is the user's
        let vendor = LLMModel(["id": "or/a", "provider_id": "or", "name": "anthropic/claude",
                               "caps": ["label": "Anthropic: Claude  Opus"]])
        #expect(vendor.mentionBase == "Claude Opus")
        #expect(LLMModel(["id": "x/y", "name": "y", "caps": .object([:])]).mentionBase == "y")
    }
}
