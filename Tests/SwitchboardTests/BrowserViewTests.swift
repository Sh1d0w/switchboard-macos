import AppKit
import Foundation
import Testing
@testable import Switchboard

/// The browser's live view and take control (RES-018, RES-019): the stream's records, the action
/// log's words, the address line's rules, the Mac's keys, and what BrowserControl sends.
@MainActor
struct BrowserViewTests {
    static func rec(_ t: Character, _ j: JSON) -> Data { ScreenRecords.encode(t, j.data()) }

    @Test func records() {
        var r = ScreenRecords()
        let m = Self.rec("M", ["width": 1280, "height": 800, "n": 1])
        var f = Data(repeating: 0, count: 8); f.append(Data([0xFF, 0xD8, 0xFF]))
        let all = m + ScreenRecords.encode("F", f) + ScreenRecords.encode("K", Data())
        // (in pieces, as the network gives them)
        var got = [ScreenRecords.Record]()
        got += r.feed(all.prefix(3))
        #expect(got.isEmpty)
        got += r.feed(all.dropFirst(3).prefix(20))
        got += r.feed(all.dropFirst(23))
        #expect(got.map { Character(UnicodeScalar($0.type)) } == ["M", "F", "K"])
        #expect((try? JSON(data: got[0].payload))?["width"].int == 1280)
        #expect(got[1].payload.count == 11)
        #expect(got[2].payload.isEmpty)
        // a length past 16 MB: broken, nothing more
        var b = ScreenRecords()
        _ = b.feed(Data([UInt8(ascii: "F"), 0x02, 0, 0, 0]))
        #expect(b.broken)
        #expect(b.feed(m).isEmpty)
    }

    @Test func actions() {
        let a = ScreenAction.parse((["t": 1_765_000_000_000, "kind": "click", "text": "clicked 'Sign\nin'\u{7}", "x": 10, "y": 20] as JSON).data())
        #expect(a?.text == "clicked 'Sign in'")
        #expect(a?.hasPoint == true)
        #expect(ScreenAction.parse(Data("[1]".utf8)) == nil)
        #expect(ScreenAction.parse((["kind": 3, "text": "x"] as JSON).data())?.kind == "")
        #expect(Res.actionWords(kind: "click", by: "you", text: "clicked 'Sign in'", url: "") == "You clicked 'Sign in'")
        #expect(Res.actionWords(kind: "navigate", by: "user", text: "", url: "https://x.test/") == "A viewer went to https://x.test/")
        #expect(Res.actionWords(kind: "teleport", by: "", text: "", url: "") == "teleport")
        #expect(Res.actionIcon("teleport") == "smallcircle.filled.circle")
        #expect(Res.screenEndWords("the browser stopped", by: "idle", kind: "browser") == "The browser stopped.")
        #expect(Res.screenEndWords("you stopped it", by: "user", kind: "browser") == "The browser stopped: you stopped it.")
        #expect(Res.screenEndWords("", by: "", kind: "browser") == "The screen's stream ended.")
        #expect(Res.screenEndWords("4 are watching already", by: "limit", kind: "browser") == "4 are watching already.")
        #expect(Res.screenRefusal(409, "", kind: "browser") == "The browser isn't running. The agent starts it when it opens a page.")
        #expect(Res.screenRefusal(429, "4 are watching already", kind: "browser") == "4 are watching already.")
    }

    @Test func addresses() {
        #expect(BrowserControl.address("example.com/login").0 == "https://example.com/login")
        #expect(BrowserControl.address("http://localhost:3000").0 == "http://localhost:3000")
        #expect(BrowserControl.address("  ").1 == "Type an address.")
        #expect(BrowserControl.address("javascript:alert(1)").1 == "Only http and https addresses open here.")
        #expect(BrowserControl.address("ftp://x.test").1 == "Only http and https addresses open here.")
        #expect(BrowserControl.address("https://user:pw@x.test/").1 == "An address with a user name or password can't be opened here.")
        #expect(BrowserControl.address("x.test/a@b").0 == "https://x.test/a@b")
        #expect(BrowserControl.address("a b").1 == "That isn't an address.")
        #expect(BrowserControl.address("x.test/" + String(repeating: "a", count: 5000)).1 == "That address is too long (4 KB at most).")
        #expect(BrowserControl.clipped("ää", 3) == "ä")
        #expect(ScreenViewer.urlParts("https://accounts.x.test/signin?next=…").0 == "https://accounts.x.test")
        #expect(ScreenViewer.urlParts("https://accounts.x.test/signin?next=…").1 == "/signin?next=…")
    }

    @Test func keys() {
        // a letter: its code and character; with ⌘ (sent as Ctrl) still the letter
        #expect(BrowserControl.keyOut(keyCode: 0x00, characters: "a", ignoringModifiers: "a", flags: []) == .key(code: "KeyA", key: "a"))
        #expect(BrowserControl.keyOut(keyCode: 0x00, characters: "A", ignoringModifiers: "A", flags: [.shift]) == .key(code: "KeyA", key: "A"))
        #expect(BrowserControl.keyOut(keyCode: 0x00, characters: "\u{1}", ignoringModifiers: "a", flags: [.control]) == .key(code: "KeyA", key: "a"))
        #expect(BrowserControl.mods([.command]) == BrowserControl.Mods.ctrl)
        #expect(BrowserControl.mods([.option, .shift]) == BrowserControl.Mods.alt | BrowserControl.Mods.shift)
        // ⌥ with a character types it (the Mac's second level)
        #expect(BrowserControl.keyOut(keyCode: 0x00, characters: "å", ignoringModifiers: "a", flags: [.option]) == .text("å"))
        // named keys: no character
        #expect(BrowserControl.keyOut(keyCode: 0x24, characters: "\r", ignoringModifiers: "\r", flags: []) == .key(code: "Enter", key: ""))
        #expect(BrowserControl.keyOut(keyCode: 0x7E, characters: "\u{F700}", ignoringModifiers: "\u{F700}", flags: []) == .key(code: "ArrowUp", key: ""))
        #expect(BrowserControl.keyOut(keyCode: 0x7A, characters: "\u{F704}", ignoringModifiers: "\u{F704}", flags: []) == .key(code: "F1", key: ""))
        // a key outside the table that gives a character: its text; one that gives none: nothing
        #expect(BrowserControl.keyOut(keyCode: 0x43, characters: "*", ignoringModifiers: "*", flags: []) == .text("*"))
        #expect(BrowserControl.keyOut(keyCode: 0x6A, characters: "\u{F713}", ignoringModifiers: "\u{F713}", flags: []) == .none)
    }

    /// A control with a fake server: answers by route, records what was sent.
    final class Fake {
        var answers: [String: [(Int, JSON)]] = [:]
        var sent: [(String, JSON)] = []
        func sender() -> BrowserControl.Sender {
            { route, body in
                self.sent.append((route, body))
                return self.answers[route]?.isEmpty == false ? self.answers[route]!.removeFirst() : (204, .null)
            }
        }
    }

    static func settle() async { for _ in 0..<20 { await Task.yield() } }

    @Test func takeSendAndHandBack() async {
        let c = BrowserControl()
        let fake = Fake()
        c.send = fake.sender()
        // nothing goes without control
        c.move(1, 2, mods: 0)
        c.text("hi")
        #expect(fake.sent.isEmpty)
        // a take waits for the stream's id
        c.take()
        #expect(c.error == "Wait for the page's picture, then take control.")
        c.setViewer("v1")
        c.setFrame(7)
        fake.answers["control"] = [(200, ["control": "tok", "idle_s": 300])]
        c.take()
        #expect(c.state == "taking")
        await Self.settle()
        #expect(c.on)
        #expect(fake.sent.last?.1["viewer"].string == "v1")
        // moves merge to the last; a click and a key follow in order, one message
        c.move(1, 1, mods: 0); c.move(2, 2, mods: 0); c.move(3, 3, mods: 0)
        c.button(down: true, 3, 3, button: "left", count: 2, mods: 0)
        c.button(down: false, 3, 3, button: "left", count: 2, mods: 0)
        c.key(down: true, code: "KeyA", key: "a", mods: 0, isRepeat: false)
        c.flushForTests()
        await Self.settle()
        let m = c.sentForTests.last!
        #expect(m["control"].string == "tok")
        #expect(m["seq"].int == 1)
        #expect(m["m"].int == 7)
        #expect(m["events"].array.map { $0["type"].string } == ["move", "down", "up", "key"])
        #expect(m["events"].array[0]["x"].double == 3)
        #expect(m["events"].array[1]["count"].int == 2)
        #expect(m["events"].array[3]["key"].string == "a")
        // an up whose down wasn't sent isn't sent
        c.key(down: false, code: "KeyB", key: "", mods: 0, isRepeat: false)
        // a new picture drops what was queued for the old one
        c.text("x")
        c.setFrame(8)
        c.flushForTests()
        #expect(c.sentForTests.count == 1)
        // the next message counts on
        c.nav("reload")
        c.flushForTests()
        await Self.settle()
        #expect(c.sentForTests.last?["seq"].int == 2)
        #expect(c.sentForTests.last?["m"].int == 8)
        // an address that can't go isn't queued
        #expect(c.go("ftp://x") == "Only http and https addresses open here.")
        // hand back: released with the token, said why
        c.handBack()
        #expect(c.state == "releasing")
        await Self.settle()
        #expect(c.state == "off")
        #expect(c.ended == "you handed it back")
        #expect(fake.sent.last?.1["action"].string == "release")
        #expect(fake.sent.last?.1["control"].string == "tok")
        c.text("after")
        c.flushForTests()
        #expect(c.sentForTests.count == 2)
    }

    @Test func refusalsAndRecords() async {
        let c = BrowserControl()
        let fake = Fake()
        c.send = fake.sender()
        c.setViewer("v1")
        fake.answers["control"] = [(409, ["error": "another viewer is in control"])]
        c.take()
        await Self.settle()
        #expect(c.state == "off")
        #expect(c.error == "Another viewer is in control")
        // another viewer's hold (C) disables the take
        c.takeC(["held": true, "you": false, "idle_s": 200])
        #expect(c.other)
        c.takeC(["held": false, "you": false])
        #expect(!c.other)
        // taken; a 409 on input ends the hold
        fake.answers["control"] = [(200, ["control": "t2"])]
        c.take()
        await Self.settle()
        #expect(c.on)
        fake.answers["input"] = [(409, ["error": "you're not in control"])]
        c.text("x")
        c.flushForTests()
        await Self.settle()
        #expect(c.state == "off")
        #expect(c.ended == "you're not in control")
        // taken again; the C record with a reason ends it with the server's words
        fake.answers["control"] = [(200, ["control": "t3"])]
        c.take()
        await Self.settle()
        c.takeC(["held": false, "you": false, "reason": "5 minutes without input"])
        #expect(c.state == "off")
        #expect(c.ended == "5 minutes without input")
    }

    @Test func reconnectKeepsTheHold() async {
        let c = BrowserControl()
        let fake = Fake()
        c.send = fake.sender()
        var t: Int64 = 1_000_000
        c.now = { t }
        c.setViewer("v1")
        fake.answers["control"] = [(200, ["control": "tok"])]
        c.take()
        await Self.settle()
        // the stream goes and comes back within 10 s: taken again with the token
        c.streamGone()
        c.streamOpening()
        t += 4000
        fake.answers["control"] = [(200, ["control": "tok"])]
        c.setViewer("v2")
        await Self.settle()
        #expect(c.on)
        #expect(fake.sent.last?.1["control"].string == "tok")
        #expect(fake.sent.last?.1["viewer"].string == "v2")
        // gone longer than that: over, nothing asked
        c.streamGone()
        c.streamOpening()
        t += 11_000
        let before = fake.sent.count
        c.setViewer("v3")
        #expect(c.state == "off")
        #expect(c.ended == "your view of the browser closed")
        #expect(fake.sent.count == before)
    }

    @Test func streamRecords() {
        let s = ScreenStream(threadID: "t1", kind: "browser")
        let r = { (t: Character, j: JSON) in ScreenRecords.Record(type: t.asciiValue!, payload: j.data()) }
        s.feedForTests([
            r("C", ["held": false, "you": false, "idle_s": 0]),
            r("M", ["width": 1280, "height": 800, "url": "https://x.test/", "title": "X", "tabs": 2, "n": 3, "viewers": 2, "viewer": "v9"]),
            r("A", ["t": 100, "kind": "click", "text": "clicked 'Go'", "x": 40, "y": 50]),
        ])
        #expect(s.state == "live")
        #expect(s.viewers == 2)
        #expect(s.control.viewer == "v9")
        #expect(s.actions.count == 1)
        #expect(s.lastClick?.x == 40)
        // another page: the ring goes
        s.feedForTests([r("M", ["width": 1280, "height": 800, "url": "https://x.test/next", "n": 4, "viewers": 2])])
        #expect(s.lastClick == nil)
        s.feedForTests([r("E", ["reason": "you stopped it", "by": "user"])])
        #expect(s.state == "ended")
        #expect(s.message == "The browser stopped: you stopped it.")
        #expect(s.control.viewer == "")
    }

    @Test func fit() {
        #expect(ScreenPictureView.fit(CGSize(width: 1280, height: 800), in: CGSize(width: 640, height: 800)) == CGRect(x: 0, y: 200, width: 640, height: 400))
        // never past 2×
        #expect(ScreenPictureView.fit(CGSize(width: 100, height: 100), in: CGSize(width: 1000, height: 1000)) == CGRect(x: 400, y: 400, width: 200, height: 200))
    }

    /// The Android device's view (RES-014): watchable, its own words, refusals and end.
    @Test func device() {
        #expect(AppStore.shared.canWatch("android") && AppStore.shared.canWatch("browser") && !AppStore.shared.canWatch("docker"))
        #expect(Res.screenEndWords("", by: "agent", kind: "android") == "The device stopped.")
        #expect(Res.screenEndWords("it went 5 minutes without adb", by: "idle", kind: "android") == "The device stopped: it went 5 minutes without adb.")
        #expect(Res.screenEndWords("", by: "", kind: "android") == "The screen's stream ended.")
        let s = ScreenStream(threadID: "t1", kind: "android")
        #expect(s.kind == "android")
        #expect(ScreenStream(threadID: "t1", kind: "weird").kind == "android")
    }
}
