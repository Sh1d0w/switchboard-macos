import Foundation
import Testing
@testable import Switchboard

@Suite struct DockPillsTests {
    static func pr(_ n: Int, thread: String = "t1", state: String = "open", draft: Bool = false, checks: String = "",
                   conflict: Bool = false, changes: Bool = false) -> PullRequest {
        PullRequest(["thread_id": .string(thread), "repo": "portal", "number": .num(n), "state": .string(state), "draft": .bool(draft),
                     "checks": .string(checks), "conflict": .bool(conflict), "changes_requested": .bool(changes)])
    }

    @Test func commentsNotSentLightThePill() {
        let l = DockPills.pulls(tree: [], others: [], lean: false).with(drafts: 2)
        #expect(l.drafts == 2 && !l.dimmed && l.tip.hasSuffix("2 comments not sent"))
        #expect(DockPills.pulls(tree: [], others: [], lean: false).with(drafts: 0).dimmed)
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
