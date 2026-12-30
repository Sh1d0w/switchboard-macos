import AppKit
import Foundation
import Testing
import WebKit
@testable import Switchboard

@Suite struct PullLogicTests {
    static let pv: JSON = [
        "kind": "pull_request", "state": "open", "base": "main", "branch": "sb/pay", "head_sha": "abcdef1234567",
        "mergeable": false, "unresolved": 2,
        "commits": [["sha": "1111111aaa", "title": "first"], ["sha": "abcdef1234567", "title": "Add the payment step"]],
        "checks": ["state": "failing", "runs": [["name": "ui-tests", "status": "failing"], ["name": "lint", "status": "passing"],
                                                 ["name": "build", "status": "pending"]]],
        "agent": ["title": "Checkout flow", "advisor": "stale"],
        "gates": [["key": "open", "ok": true, "label": "Open"], ["key": "checks", "ok": false, "label": "Checks"],
                  ["key": "conflict", "ok": true, "label": "No conflicts"], ["key": "advisor", "ok": false, "label": "Advisor review"],
                  ["key": "threads", "ok": false, "label": "Threads"], ["key": "host", "ok": false, "label": "Branch rules", "detail": "1 approving review is required"]],
    ]

    @Test func gatesAndBlockers() {
        let pv = Self.pv
        let gates = pv["gates"].array
        #expect(PullLogic.gateText(gates[1], pv) == "Checks 1/3 · ui-tests")
        #expect(PullLogic.gateText(gates[4], pv) == "2 open threads")
        #expect(PullLogic.gateText(gates[2], pv) == "No conflicts")
        #expect(PullLogic.blockers(pv) == "ui-tests failing, the advisor reviewed an older commit, 2 open threads, 1 approving review is required")
        #expect(PullLogic.barText(.blocked, pv, seen: "abcdef1234567", number: 7)
                == "Can't merge yet: ui-tests failing, the advisor reviewed an older commit, 2 open threads, 1 approving review is required.")
        #expect(PullLogic.barNote(.blocked, pv) == "The agent on it: Checkout flow")
    }

    @Test func modes() {
        var pv = Self.pv
        #expect(PullLogic.mode(pv, seen: "abcdef1234567", merging: false, confirming: false) == .blocked)
        pv = ["state": "open", "mergeable": true, "head_sha": "abcdef1234567", "base": "main", "kind": "merge_request",
              "gates": [["key": "open", "ok": true], ["key": "checks", "ok": true], ["key": "threads", "ok": true]],
              "checks": ["state": "pending"], "commits": [["sha": "abcdef1234567", "title": "Fix it"]]]
        #expect(PullLogic.mode(pv, seen: "abcdef1234567", merging: false, confirming: false) == .ready)
        #expect(PullLogic.canMerge(pv, seen: "abcdef1234567", merging: false))
        #expect(PullLogic.barText(.ready, pv, seen: "", number: 7) == "All 2 gates green. Merges exactly abcdef1; refused if the branch moves.")
        #expect(PullLogic.mode(pv, seen: "abcdef1234567", merging: false, confirming: true) == .confirm)
        #expect(PullLogic.barText(.confirm, pv, seen: "", number: 7) == "Merge #7 into main at exactly abcdef1?")
        // a push while the user reads: look first, and no merge until then
        #expect(PullLogic.mode(pv, seen: "0000000aaaa", merging: false, confirming: true) == .moved)
        #expect(!PullLogic.canMerge(pv, seen: "0000000aaaa", merging: false))
        #expect(PullLogic.barText(.moved, pv, seen: "0000000aaaa", number: 7) == "New commit since you opened this: 0000000 → abcdef1 “Fix it”")
        #expect(PullLogic.barNote(.moved, pv) == "Waiting for checks on abcdef1. You merge what you've seen: look at the new commit first.")
        #expect(PullLogic.methods(pv).map(\.key) == ["merge", "squash"])               // GitLab: no rebase
        #expect(PullLogic.methods(Self.pv).map(\.key) == ["merge", "squash", "rebase"])
        #expect(PullLogic.methodAt("squash", "abcdef1") == "Squash and merge at abcdef1")
        pv = ["state": "merged", "head_sha": "abcdef1234567", "base": "main"]
        #expect(PullLogic.mode(pv, seen: "x", merging: false, confirming: false) == .merged)
        #expect(PullLogic.barText(.merged, pv, seen: "", number: 7) == "Merged. abcdef1 is on main.")
        #expect(PullLogic.duration(75) == "1m 15s" && PullLogic.duration(9) == "9s")
    }

    @Test func stageGatesAndChecksThatNeverRan() {
        let tester: JSON = ["key": "tester", "ok": false, "state": "waiting", "label": "Tester waiting"]
        let pv: JSON = ["state": "open", "mergeable": true, "head_sha": "abcdef1234567", "checks": ["state": "none"], "agent": ["advisor": "none"],
                        "gates": [["key": "open", "ok": true], ["key": "checks", "ok": true, "label": "No checks"], ["key": "advisor", "ok": true, "label": "Advisor"], tester]]
        #expect(PullLogic.shownGates(pv).map { $0["key"].string } == ["checks", "tester"])
        #expect(PullLogic.gateText(pv["gates"].array[1], pv) == "No checks" && PullLogic.gateState(pv["gates"].array[1], pv) == "missing")
        #expect(PullLogic.gateState(tester, pv) == "waiting" && PullLogic.blockers(pv) == "tester waiting")
        #expect(PullLogic.barText(.ready, pv, seen: "", number: 1).hasPrefix("The gate is green."))  // (checks that never ran aren't counted)
        let pending: JSON = ["checks": ["state": "pending"], "gates": [["key": "checks", "ok": false]]]
        #expect(PullLogic.gateState(pending["gates"].array[0], pending) == "running" && PullLogic.blockers(pending) == "checks still running")
        #expect(PullLogic.planWords(["stages": [["stage": "planner", "state": "passed"]]]) == "planned by the planner")
    }

    @Test func theConversationInOrder() {
        let pv: JSON = ["comments": [["author": "b", "at": "2026-12-02T10:00:00Z", "body": "two"]],
                        "reviews": [["author": "a", "at": "2026-12-01T10:00:00Z", "body": "one", "state": "approved"], ["author": "c", "body": "", "state": "approved"]],
                        "threads": [["path": "x.go", "line": 3, "comments": [["at": "2026-12-03T10:00:00.5Z", "body": "three"]]]]]
        #expect(PullCommentsView.items(pv).map(\.id) == ["review0", "comment0", "thread0"])
    }

    @Test func diffFilesCountBinaryAsUnknown() {
        let files = PullLogic.diffFiles(["files": [["path": "a", "additions": 3, "deletions": 1, "patch": "@@"], ["path": "b.png", "omitted": "binary", "additions": 0]]])
        #expect(files[0]["added"].int == 3 && files[1]["added"].int == -1)
        #expect(DiffFilesView.pick([["path": "b.png"], files[0]], "")?["path"].string == "a")
        #expect(DiffFilesView.pick(files, "b.png")?["path"].string == "b.png")
    }

    @Test func mediaPathAndPolicy() {
        #expect(Sandbox.mediaPath("/api/v1/projects/p1/pulls/shop/12/media"))
        #expect(Sandbox.mediaPath("/api/v1/projects/p1/pulls/org%2Fshop/12/media"))
        #expect(!Sandbox.mediaPath("/api/v1/projects/p1/pulls/shop/12/merge"))
        #expect(!Sandbox.mediaPath("/api/v1/projects/p1/files/x"))
        #expect(Sandbox.csp("pr").contains("script-src 'none'") && Sandbox.csp("pr").contains("img-src 'self' data:"))
    }
}

/// A description page in the real sandbox: its images come through the app's media hook (with
/// the range a player asks for), its scripts don't run, and nothing else loads.
@Suite(.serialized) struct PullDescriptionSandboxTests {
    final class Seen: @unchecked Sendable {
        var paths: [String] = []
        var ranges: [String?] = []
    }

    static let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAIAAAADCAYAAAC56t6BAAAAEklEQVR4nGP4z8DAwMDAxAADAA8DAQBe9Nk1AAAAAElFTkSuQmCC")!

    @MainActor @Test func mediaThroughTheAppAndNoScripts() async throws {
        _ = NSApplication.shared
        let seen = Seen()
        let c = SandboxController()
        c.host.frame = NSRect(x: 0, y: 0, width: 600, height: 400)
        c.media = { p, range in
            seen.paths.append(p); seen.ranges.append(range)
            let u = URL(string: "http://x" + p)!
            if p.contains("u=bad") {
                return (Data("<html>".utf8), HTTPURLResponse(url: u, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "text/html"])!)
            }
            return (Self.png, HTTPURLResponse(url: u, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "image/png"])!)
        }
        let html = """
        <h2>Payment</h2><p id="t">before</p>
        <img id="a" src="/api/v1/projects/p1/pulls/shop/12/media?u=https%3A%2F%2Fgithub.com%2Fuser-attachments%2Fassets%2Fx">
        <img id="b" src="/api/v1/projects/p1/pulls/shop/12/media?u=bad">
        <img id="c" src="/api/v1/projects/p1/files/secret">
        <script>document.getElementById('t').textContent='ran'</script>
        <img src=x onerror="document.getElementById('t').textContent='handler'">
        """
        c.show(html, kind: "pr", canvas: false)
        for _ in 0..<50 where !c.loaded { try await Task.sleep(for: .milliseconds(100)) }
        #expect(c.loaded)
        try await Task.sleep(for: .seconds(1.5))
        let r = await c.evaluate("[document.getElementById('t').textContent, document.getElementById('a').naturalWidth, document.getElementById('b').naturalWidth, document.getElementById('c').naturalWidth].join(',')") as? String
        #expect(r == "before,2,0,0")
        #expect(seen.paths.count == 2)  // the two media links; never the files path
        #expect(seen.paths.first == "/api/v1/projects/p1/pulls/shop/12/media?u=https%3A%2F%2Fgithub.com%2Fuser-attachments%2Fassets%2Fx")
        let h = await c.evaluate("document.documentElement.scrollHeight") as? Double
        #expect((h ?? 0) > 20)
        c.clear()
    }
}
