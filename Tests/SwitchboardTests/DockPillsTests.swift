import Foundation
import Testing
@testable import Switchboard

@Suite struct DockPillsTests {
    static func pr(_ n: Int, thread: String = "t1", state: String = "open", draft: Bool = false, checks: String = "",
                   conflict: Bool = false, changes: Bool = false) -> PullRequest {
        PullRequest(["thread_id": .string(thread), "repo": "portal", "number": .num(n), "state": .string(state), "draft": .bool(draft),
                     "checks": .string(checks), "conflict": .bool(conflict), "changes_requested": .bool(changes)])
    }

    @Test func changesNumbers() {
        let repos: [JSON] = [["repo": "portal", "files": [["added": 40, "deleted": 7], ["added": 2, "deleted": 0], ["added": -1, "deleted": -1]]]]
        let l = DockPills.changes(repos: repos, error: "", known: true, readAt: nil, drafts: 2, working: true)
        #expect(l.files == 3 && l.added == 42 && l.deleted == 7 && l.lines && !l.dimmed && !l.warn)
        #expect(l.tip.hasPrefix("Changes: 3 files +42 \u{2212}7"))
        #expect(l.tip.contains("2 comments in your review, not sent yet"))
        #expect(l.tip.contains("Updated after each turn."))
    }

    @Test func changesEmptyAndErrors() {
        let none = DockPills.changes(repos: [], error: "", known: true, readAt: nil, drafts: 0, working: false)
        #expect(none.dimmed && none.files == nil && none.tip.hasPrefix("This project has no repositories"))
        let fresh = DockPills.changes(repos: [["error": "Nothing committed yet."]], error: "", known: true, readAt: nil, drafts: 0, working: false)
        #expect(fresh.dimmed && fresh.tip.hasPrefix("Nothing committed yet."))
        let unread = DockPills.changes(repos: [], error: "", known: false, readAt: nil, drafts: 0, working: false)
        #expect(!unread.dimmed && unread.files == nil)
        let failed = DockPills.changes(repos: [["files": [["added": 1, "deleted": 1]]]], error: "timed out", known: true, readAt: Date(), drafts: 0, working: false)
        #expect(failed.warn && failed.files == 1 && failed.tip.hasPrefix("Couldn't read the changes again: timed out."))
        let never = DockPills.changes(repos: [], error: "timed out", known: true, readAt: nil, drafts: 0, working: false)
        #expect(never.warn && !never.dimmed && never.tip.hasPrefix("Changes: couldn't read them. timed out"))
    }

    @Test func pullsForms() {
        let one = DockPills.pulls(tree: [Self.pr(42, draft: true, checks: "failing")], others: [], lean: false)
        #expect(one.word == "Draft" && one.number == "#42" && one.glyph?.tint == .red && !one.dimmed)
        let two = DockPills.pulls(tree: [Self.pr(1, checks: "passing"), Self.pr(2, conflict: true)], others: [], lean: false)
        #expect(two.number == "2" && two.word == "open" && two.glyph?.symbol == "exclamationmark.triangle.fill")
        let merged = DockPills.pulls(tree: [Self.pr(44, state: "merged")], others: [], lean: false)
        #expect(merged.word == "Merged" && merged.number == "#44" && merged.tint == .purple && !merged.dimmed)
        let nothing = DockPills.pulls(tree: [], others: [Self.pr(9, thread: "x")], lean: false)
        #expect(nothing.word == "No PR" && nothing.dimmed && nothing.tip.hasPrefix("None from this chat. 1 open elsewhere"))
        let trouble = DockPills.pulls(tree: [], others: [Self.pr(9, thread: "x", changes: true)], lean: false)
        #expect(!trouble.dimmed && trouble.glyph?.tint == .yellow && trouble.tip.contains("Needs attention elsewhere in the project:"))
        let lean = DockPills.pulls(tree: [Self.pr(3, checks: "failing")], others: [], lean: true)
        #expect(lean.word == "Pull requests" && lean.number == "1" && lean.glyph?.tint == .red)
    }

    @Test func toolsStates() {
        let ok: JSON = ["name": "Jira", "enabled": true, "status": "connected"]
        let signIn: JSON = ["name": "Linear", "enabled": true, "status": "needs_auth", "auth": "oauth"]
        let down: JSON = ["name": "GitHub", "enabled": true, "status": "error"]
        let off: JSON = ["name": "Off", "enabled": false, "status": "error"]
        let a = DockPills.tools(servers: [ok, off], network: "")
        #expect(a.count == 1 && a.alert == .none && a.tip == "Connected tools: Jira")
        let b = DockPills.tools(servers: [ok, signIn], network: "")
        #expect(b.alert == .yellow && b.tip == "Connected tools:\nLinear: Sign in again")
        #expect(DockPills.tools(servers: [ok, signIn, down], network: "").alert == .red)
        let none = DockPills.tools(servers: [off], network: "")
        #expect(none.count == 0 && none.dimmed && none.tip == "Connected tools: none on for this project.")
        let offline = DockPills.tools(servers: [down], network: "none")
        #expect(offline.offline && offline.dimmed && offline.alert == .none && offline.tip.hasPrefix("Connected tools are off"))
        #expect(DockPills.state(["status": "needs_auth", "auth": "header"]).word == "Key refused")
        #expect(DockPills.state(["status": "new", "auth": "oauth"]).word == "Not signed in")
    }
}
