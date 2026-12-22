import AppKit
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import Switchboard

/// A run of the agent's pictures and videos as one tile block (the desktop's MediaGroup and
/// ChatModel's merge), mime types in any case, and posters decoded strictly.
struct MediaGroupTests {
    static let sha = String(repeating: "a", count: 64)

    private func media(_ name: String, _ mime: String) -> JSON {
        ["sha": .string(Self.sha), "name": .string(name), "mime": .string(mime), "size": 10, "caption": .string("about " + name)]
    }

    private func build(_ t: TurnBuilder) -> [Row] {
        var b = TranscriptBuilder(tidy: true, threadID: t.thread, mcpNames: [:], queued: [])
        return b.build(t.events, overlay: LiveOverlay(), working: false)
    }

    @Test func runsMerge() {
        var t = TurnBuilder()
        t.add("media", media("a.png", "image/png"))
        var r = build(t)
        #expect(r.last?.kind == .media && r.last?.text == "about a.png")   // one stays a row of its own
        t.add("media", media("b.MP4", "Video/MP4"))
        t.add("media", media("c.jpg", "image/jpeg; q=1"))
        r = build(t)
        #expect(r.filter { $0.kind == .mediaGroup }.count == 1 && r.filter { $0.kind == .media }.isEmpty)
        #expect(r.last?.files.map { $0["name"].string } == ["a.png", "b.MP4", "c.jpg"] && r.last?.text == "")
        // a document breaks the run, and the next picture starts a new one
        t.add("media", media("spec.pdf", "application/pdf"))
        t.add("media", media("d.png", "image/png"))
        t.add("media", media("e.png", "image/png"))
        r = build(t)
        #expect(r.map(\.kind).suffix(3) == [.mediaGroup, .media, .mediaGroup])
        // text between: no merge
        t.say("m1", "Here's another one.")
        t.add("media", media("f.png", "image/png"))
        r = build(t)
        #expect(r.last?.kind == .media)
        // a helper's files stay their own block
        t.add("media", ["sha": .string(Self.sha), "name": "g.png", "mime": "image/png", "from": "th_x"])
        #expect(build(t).last?.kind == .agentFiles)
    }

    /// The desktop's consecutiveMediaGroups, event for event: the same rows; and the same with a
    /// reply still streaming after the run.
    @Test func desktopParity() {
        func m(_ c: Character, _ name: String, _ mime: String) -> JSON {
            var p: [String: JSON] = ["sha": .string(String(repeating: c, count: 64)), "name": .string(name), "mime": .string(mime), "size": 10,
                                     "caption": .string("what \(name) shows"), "w": 1280, "h": 800]
            if mime.lowercased().hasPrefix("video/") { p["poster"] = ["sha": .string(String(repeating: "p", count: 64)), "w": 960, "h": 540] }
            return .object(p)
        }
        var t = TurnBuilder()
        t.add("user_message", ["text": "go"])
        t.add("media", m("a", "a.png", "image/png")); t.add("media", m("b", "b.png", "image/png")); t.add("media", m("c", "c.mp4", "video/mp4"))
        t.say("m1", "Done.")
        t.add("media", m("d", "d.png", "image/png")); t.add("media", m("e", "e.pdf", "application/pdf"))
        t.add("media", m("f", "f.png", "image/png")); t.add("media", m("g", "g.png", "image/png"))
        t.add("media", m("h", "h.png", "Image/PNG")); t.add("media", m("i", "i.mp4", "Video/MP4"))
        let r = build(t)
        let shape = r.map { $0.kind.rawValue + ($0.kind == .mediaGroup ? "/" + $0.files.map { $0["name"].string }.joined(separator: ",") : $0.kind == .media ? "/" + $0.payload["name"].string : "") }
        #expect(shape == ["user", "mediaGroup/a.png,b.png,c.mp4", "assistant", "media/d.png", "media/e.pdf", "mediaGroup/f.png,g.png,h.png,i.mp4"])
        let first = r[1].files[0]
        #expect(first["w"].int == 1280 && first["caption"].string == "what a.png shows" && r[1].files[2]["poster"]["w"].int == 960)
        // a reply streaming after the run doesn't keep the next picture out of it
        var b = TranscriptBuilder(tidy: true, threadID: t.thread, mcpNames: [:], queued: [])
        var o = LiveOverlay(); o.texts["m2"] = ("Looking", 1)
        let live = b.build(t.events, overlay: o, working: true)
        #expect(live.last?.streaming == true && live.dropLast().last?.kind == .mediaGroup)
    }

    @Test func mimes() {
        #expect(Media.isImage("IMAGE/PNG") && Media.isImage(" image/webp ;x") && !Media.isImage("image/svg+xml"))
        #expect(Media.isVideo("video/QuickTime") && !Media.isVideo("video/ogg"))
        #expect(!Media.tileable("application/pdf"))
    }

    @Test func grid() {
        #expect(Media.grid(count: 3, width: 640) == .init(cols: 4, tile: 148, shown: 3, hidden: 0))
        #expect(Media.grid(count: 12, width: 640) == .init(cols: 4, tile: 148, shown: 8, hidden: 4))
        let narrow = Media.grid(count: 2, width: 200)
        #expect(narrow.cols == 2 && narrow.tile == 97)                         // never below two
        #expect(Media.grid(count: 9, width: 2000).cols == 5)                   // at most five
    }

    @Test func strictPosters() throws {
        let img = NSImage(size: NSSize(width: 64, height: 48), flipped: false) { r in NSColor.systemTeal.setFill(); r.fill(); return true }
        let cg = try #require(img.cgImage(forProposedRect: nil, context: nil, hints: nil))
        let d = NSMutableData()
        let dest = try #require(CGImageDestinationCreateWithData(d, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, cg, nil)
        #expect(CGImageDestinationFinalize(dest))
        let full = d as Data
        #expect(Media.strictImage(full) != nil)
        #expect(Media.strictImage(full.prefix(full.count * 2 / 3)) == nil)   // cut off: no poster
        #expect(Media.strictImage(Data("not an image".utf8)) == nil)
        #expect(NSImage(data: full.prefix(full.count * 2 / 3)) != nil)       // (what a loose decode would have shown)
    }
}

/// read_mail and drop_pending: their words, read_mail quiet (it makes no row of its own).
struct NewToolWordsTests {
    @Test func words() {
        #expect(Steps.stage(kind: "other", title: "switchboard_read_mail", input: .null, mcpNames: [:]) == "Reading a message")
        #expect(Steps.stage(kind: "other", title: "switchboard_drop_pending", input: .null, mcpNames: [:]) == "Dropping a pending agent")
        #expect(Steps.quietTools.contains("read_mail") && Steps.quietTools.contains("drop_pending"))
        #expect(Steps.stageWords.contains("Reading a message") && Steps.stageWords.contains("Dropping a pending agent"))
    }
}

/// A machine's storage: what Tidy now frees, and the server's low-disk floor.
struct StorageWordsTests {
    @Test func freeText() {
        #expect(ScreensLogic.freeText(["reclaimable": 0]) == "Nothing to free here now.")
        #expect(ScreensLogic.freeText(["reclaimable": 2_000_000]).hasPrefix("Up to 2"))
        #expect(ScreensLogic.freeText(["reclaimable": 0, "tidy": 0]) == "Tidy now has nothing to free.")
        let t = ScreensLogic.freeText(["reclaimable": 5_000_000_000, "tidy": 1_000_000_000])
        #expect(t.hasPrefix("Tidy now frees about 1") && t.contains("The buttons below free up to 5"))
        #expect(!ScreensLogic.freeText(["reclaimable": 1_000, "tidy": 1_000]).contains("buttons"))
    }

    @Test func lowDisk() {
        let gib: Int64 = 1 << 30
        #expect(ScreensLogic.lowDisk(free: 20 * gib, total: 200 * gib))          // 15% of 200 is 30
        #expect(!ScreensLogic.lowDisk(free: 6 * gib, total: 20 * gib))           // floor 5 GiB
        #expect(ScreensLogic.lowDisk(free: 4 * gib, total: 20 * gib))
        #expect(!ScreensLogic.lowDisk(free: 101 * gib, total: 2000 * gib))       // at most 100 GiB
        #expect(!ScreensLogic.lowDisk(free: 0, total: 0))
    }
}
