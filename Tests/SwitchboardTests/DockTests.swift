import Foundation
import Testing
@testable import Switchboard

@Suite struct DiffParseTests {
    static let patch = [
        "diff --git a/greet.py b/greet.py", "--- a/greet.py", "+++ b/greet.py",
        "@@ -1,4 +1,5 @@ def main():", " import sys", "-print(\"hi\")", "+print(\"hello\")", "+print(\"world\")", " ", " x = 1",
        "@@ -20,2 +21,2 @@", "-a", "+b", "\\ No newline at end of file",
    ].joined(separator: "\n")

    @Test func parseNumbersBothSides() {
        let rows = DiffParse.parse(Self.patch)
        #expect(rows.first?.kind == .hunk)
        #expect(rows.map(\.kind) == [.hunk, .ctx, .del, .add, .add, .ctx, .ctx, .hunk, .del, .add, .meta])
        #expect(rows[1].old == 1 && rows[1].new == 1)
        #expect(rows[2].old == 2 && rows[2].new == 0)
        #expect(rows[3].new == 2 && rows[4].new == 3 && rows[3].old == 0)
        #expect(rows[5].text == "" && rows[5].old == 3 && rows[5].new == 4)
        #expect(rows[6].old == 4 && rows[6].new == 5)
        #expect(rows[8].old == 20 && rows[9].new == 21)
        #expect(rows[10].text == "No newline at end of file")
        #expect(rows[8].hunk == 1 && rows[1].hunk == 0)
    }

    @Test func theLineCursorStepsOverHunksAndNotes() {
        let rows = DiffParse.parse(Self.patch)  // hunk 0, lines 1…6, hunk 7, lines 8 9, meta 10
        #expect(DiffParse.step(rows, from: nil, 1) == 1)
        #expect(DiffParse.step(rows, from: nil, -1) == 9)
        #expect(DiffParse.step(rows, from: 6, 1) == 8)   // over the hunk header
        #expect(DiffParse.step(rows, from: 8, -1) == 6)
        #expect(DiffParse.step(rows, from: 9, 1) == 9)   // the last line stays (not the note)
        #expect(DiffParse.step(rows, from: 1, -1) == 1)
    }

    @Test func nAndPGoToTheNextCommentAroundTheEnds() {
        #expect(DiffParse.jump([8, 3], from: nil, 1) == 3)
        #expect(DiffParse.jump([8, 3], from: nil, -1) == 8)
        #expect(DiffParse.jump([8, 3], from: 3, 1) == 8)
        #expect(DiffParse.jump([8, 3], from: 8, 1) == 3)
        #expect(DiffParse.jump([8, 3], from: 3, -1) == 8)
        #expect(DiffParse.jump([8, 3], from: 5, -1) == 3)
        #expect(DiffParse.jump([], from: 5, 1) == nil)
    }

    @Test func headersOutsideHunksAreDropped() {
        #expect(DiffParse.parse("").isEmpty)
        #expect(DiffParse.parse("--- a/x\n+++ b/x").isEmpty)
        #expect(DiffParse.parse("@@ bogus @@\n+x").isEmpty)
    }

    @Test func hunkStarts() {
        #expect(DiffParse.hunkStarts("@@ -12,3 +14,5 @@ func x()")! == (12, 14))
        #expect(DiffParse.hunkStarts("@@ -1 +1 @@")! == (1, 1))
        #expect(DiffParse.hunkStarts("@@ -0,0 +1,3 @@")! == (0, 1))
        #expect(DiffParse.hunkStarts("@@ -a +1 @@") == nil)
    }

    @Test func anchorTakesTheLastRowsSideAndConsecutiveLines() {
        let rows = DiffParse.parse(Self.patch)
        // ctx(1) .. add(3): the new side, lines 1–3
        let a = DiffParse.anchor(rows, from: 1, to: 4)!
        #expect(a.side == "new" && a.lineStart == 1 && a.lineEnd == 3 && a.row == 4)
        #expect(a.snippet == "import sys\nprint(\"hello\")\nprint(\"world\")")
        // a removed line alone: the old side
        let d = DiffParse.anchor(rows, from: 2, to: 2)!
        #expect(d.side == "old" && d.lineStart == 2 && d.lineEnd == 2 && d.snippet == "print(\"hi\")")
        // reversed range, and across a hunk gap it starts after the gap
        let g = DiffParse.anchor(rows, from: 9, to: 5)!
        #expect(g.side == "new" && g.lineStart == 21 && g.lineEnd == 21)
        // nothing commentable
        #expect(DiffParse.anchor(rows, from: 0, to: 0) == nil)
        #expect(DiffParse.anchor([], from: 0, to: 3) == nil)
    }

    @Test func rowForSideAndLine() {
        let rows = DiffParse.parse(Self.patch)
        #expect(DiffParse.row(rows, side: "new", line: 3) == 4)
        #expect(DiffParse.row(rows, side: "old", line: 2) == 2)
        #expect(DiffParse.row(rows, side: "new", line: 99) == nil)
        #expect(DiffParse.row(rows, side: "new", line: 0) == nil)
    }

    @Test func countsSkipBinary() {
        let files: [JSON] = [["path": "a", "added": 40, "removed": 7], ["path": "b", "added": 2, "removed": 0], ["path": "c.png", "added": -1, "removed": -1]]
        let (a, d) = DiffParse.counts(files)
        #expect(a == 42 && d == 7)
        #expect(DiffParse.counts([]) == (0, 0))
        #expect(DiffParse.filesLabel(1) == "1 file" && DiffParse.filesLabel(3) == "3 files")
    }

    @Test func cutSnippetKeepsWholeLines() {
        let short = "a\nb"
        #expect(DiffParse.cutSnippet(short) == short)
        let line = String(repeating: "x", count: 99)
        let long = Array(repeating: line, count: 100).joined(separator: "\n")
        let cut = DiffParse.cutSnippet(long)
        #expect(cut.count <= 2600)
        #expect(cut.split(separator: "\n").allSatisfy { $0.count == 99 })
        let one = String(repeating: "y", count: 5000)
        #expect(DiffParse.cutSnippet(one).count == 2600)
    }

    @Test func composerInput() {
        let a = DiffAnchor(side: "new", lineStart: 3, lineEnd: 5, snippet: "x", row: 7)
        let c = ReviewComposer(repo: "app", path: "a.go", commit: String(repeating: "a", count: 40), anchor: a, text: "why?")
        let j = c.input
        #expect(j["repo"].string == "app" && j["side"].string == "new" && j["line_start"].int == 3 && j["line_end"].int == 5)
        #expect(j["snippet"].string == "x" && j["body"].string == "why?" && j["commit"].string.count == 40)
    }
}

@Suite struct DockRulesTests {
    @Test func pathSegmentsAreEncoded() {
        #expect(DockRules.segment("a b/c") == "a%20b%2Fc")
        #expect(DockRules.path("notes/my note.md") == "notes/my%20note.md")
        #expect(DockRules.path("RULES.md") == "RULES.md")
        #expect(DockRules.segment("é?#") == "%C3%A9%3F%23")
    }

    @Test func memoryOrder() {
        let list = ["work/2024-01.md", "notes/b.md", "archive/x.md", "MEMORY.md", "a.md", "RULES.md", "work/2025-03.md"]
        #expect(DockRules.memoryOrder(list) == ["RULES.md", "MEMORY.md", "a.md", "notes/b.md", "work/2025-03.md", "work/2024-01.md", "archive/x.md"])
        #expect(DockRules.memoryKept("RULES.md") && DockRules.memoryKept("MEMORY.md") && !DockRules.memoryKept("notes/a.md"))
    }

    @Test func noteNames() {
        #expect(DockRules.validNoteName("notes/testing.md"))
        #expect(DockRules.validNoteName("a-b_c.d.md"))
        #expect(!DockRules.validNoteName("notes/testing.txt"))
        #expect(!DockRules.validNoteName("../x.md"))
        #expect(!DockRules.validNoteName("my note.md"))
        #expect(!DockRules.validNoteName(".md"))
    }

    @Test func skillNames() {
        #expect(DockRules.validSkillName("release-notes"))
        #expect(DockRules.validSkillName("a1"))
        #expect(!DockRules.validSkillName(""))
        #expect(!DockRules.validSkillName("Release"))
        #expect(!DockRules.validSkillName("a_b"))
        #expect(!DockRules.validSkillName(String(repeating: "a", count: 41)))
    }

    @Test func skillOrigin() {
        let sha = "0123456789abcdef0123456789abcdef01234567"
        let o = DockRules.skillOrigin("github.com/owner/repo/skills/x@\(sha)")!
        #expect(o.label == "owner/repo/skills/x @ 0123456")
        #expect(o.url?.absoluteString == "https://github.com/owner/repo/tree/\(sha)/skills/x")
        #expect(DockRules.skillOrigin("") == nil)
    }

    @Test func prSeverityAndSummary() {
        let conflict: JSON = ["state": "open", "conflict": true, "checks": "failing"]
        let changes: JSON = ["state": "open", "changes_requested": true]
        let failing: JSON = ["state": "open", "checks": "failing"]
        let pending: JSON = ["state": "open", "checks": "pending"]
        let passing: JSON = ["state": "merged", "checks": "passing"]
        let none: JSON = ["state": "closed", "checks": "unknown"]
        #expect([conflict, changes, failing, pending, passing, none].map(DockRules.prSeverity) == [0, 1, 2, 3, 4, 5])
        #expect(DockRules.prTrouble(failing) && !DockRules.prTrouble(pending))
        #expect(DockRules.prSummary([conflict, changes, passing, none]) == "2 open · 1 merged · 1 closed")
    }

    @Test func checkedLabel() {
        let now: Int64 = 10_000_000_000
        #expect(DockRules.checkedLabel(0, now: now) == "not checked yet")
        #expect(DockRules.checkedLabel(now - 10_000, now: now) == "checked just now")
        #expect(DockRules.checkedLabel(now - 5 * 60_000, now: now) == "checked 5 min ago")
        #expect(DockRules.checkedLabel(now - 3 * 3_600_000, now: now) == "checked 3 h ago")
        #expect(DockRules.checkedLabel(now - 3 * 86_400_000, now: now).hasPrefix("checked "))
    }

    @Test func chatTree() {
        let parents = ["c": "", "a1": "c", "a2": "c", "b1": "a1", "x": "", "y": "x"]
        #expect(DockRules.tree("c", parents: parents) == ["c", "a1", "a2", "b1"])
        #expect(DockRules.tree("a1", parents: parents) == ["a1", "b1"])
        #expect(DockRules.tree("zz", parents: parents) == ["zz"])
    }

    @Test func reviewWords() {
        #expect(DockRules.lineLabel(3, 3) == "line 3")
        #expect(DockRules.lineLabel(3, 5) == "lines 3–5")
        #expect(DockRules.stateWord("draft") == "Draft" && DockRules.stateWord("replied") == "Replied")
        let now: Int64 = 10_000_000_000
        #expect(DockRules.ago(now - 1000, now: now) == "just now")
        #expect(DockRules.ago(now - 120_000, now: now) == "2 min ago")
    }

    @Test func timerWhen() {
        let now: Int64 = 10_000_000_000
        #expect(DockOverview.timerWhen(["due": .num64(now + 30_000)], now: now) == "in under a minute")
        #expect(DockOverview.timerWhen(["due": .num64(now + 12 * 60_000)], now: now) == "in 12m")
        #expect(DockOverview.timerWhen(["due": .num64(now + 125 * 60_000), "every_s": 600, "fires": 2, "max_fires": 12], now: now)
                == "in 2h 5m, then every 10m · fired 2 of 12")
    }

    @Test func inboxWords() {
        let q = InboxItem(["kind": "question", "body": "Which DB?\nMore"])
        #expect(DockOverview.inboxWords(q).1 == "Which DB?" && DockOverview.inboxWords(q).2 == "Answer")
        let a = InboxItem(["kind": "approval", "body": "{\"action\":\"push_branch\",\"branch\":\"sb/x\"}"])
        #expect(DockOverview.inboxWords(a).1 == "Approval · push branch sb/x" && DockOverview.inboxWords(a).2 == "Review")
    }
}

/// Against a scratch server (SB_DOCK_TEST_ADDR, with SB_DOCK_TEST_PROJECT seeded with
/// notes/my note.md, an artifact and the skill release-notes); skipped otherwise.
@Suite struct DockServerTests {
    static let addr = ProcessInfo.processInfo.environment["SB_DOCK_TEST_ADDR"]
    static let project = ProcessInfo.processInfo.environment["SB_DOCK_TEST_PROJECT"] ?? ""

    @Test(.enabled(if: addr != nil)) func memoryPathArtifactCountSkills() async throws {
        let c = APIClient(base: URL(string: Self.addr!)!)
        try await c.prepare(confirmedName: true)
        let f = try await c.get("/projects/\(Self.project)/memory/" + DockRules.path("notes/my note.md"))
        #expect(f["path"].string == "notes/my note.md")
        let (_, resp) = try await c.callFull("GET", "/projects/\(Self.project)/artifacts", query: ["limit": "1"])
        #expect((Int(resp.value(forHTTPHeaderField: "X-Total-Count") ?? "") ?? 0) >= 1)
        let skills = try await c.get("/projects/\(Self.project)/skills")
        #expect(skills.array.contains { $0["name"].string == "release-notes" })
        let one = try await c.get("/projects/\(Self.project)/skills/\(DockRules.segment("release-notes"))", query: ["source": "project"])
        #expect(!one["version"].string.isEmpty)
    }
}
