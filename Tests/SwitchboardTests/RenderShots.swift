import AppKit
import SwiftUI
import Testing
@testable import Switchboard

/// SB_SHOTS=<folder>: renders the chat screen's pieces offscreen to PNGs there, to look at.
@MainActor @Suite(.serialized) struct RenderShots {
    nonisolated static let dir = ProcessInfo.processInfo.environment["SB_SHOTS"]

    func save<V: View>(_ name: String, _ v: V, width: CGFloat = 760, dark: Bool = false) {
        let r = ImageRenderer(content: v.environment(AppStore.shared).frame(width: width).padding(12)
            .background(Color(nsColor: .windowBackgroundColor)).environment(\.colorScheme, dark ? .dark : .light))
        r.scale = 2
        guard let img = r.nsImage, let tiff = img.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
              let png = rep.representation(using: .png, properties: [:]) else { Issue.record("no image for \(name)"); return }
        try? png.write(to: URL(fileURLWithPath: Self.dir!).appendingPathComponent(name + ".png"))
    }

    @Test(.enabled(if: dir != nil)) func chatPieces() {
        _ = NSApplication.shared
        let store = AppStore.shared
        store.projects = [Project(["id": "p1", "name": "Shop", "default_model": "m1"])]
        store.models = [LLMModel(["id": "m1", "provider_id": "pv", "name": "claude-opus", "caps": ["label": "Claude Opus 5.5", "efforts": ["low", "medium", "high"]]])]
        store.threads = [
            "t1": ChatThread(["id": "t1", "project_id": "p1", "kind": "chat", "title": "Checkout flow", "model_id": "m1", "status": "running", "effort": "high"]),
            "a1": ChatThread(["id": "a1", "project_id": "p1", "parent_id": "t1", "kind": "sub", "title": "Write the payment tests", "model_id": "m1", "status": "running"]),
            "a2": ChatThread(["id": "a2", "project_id": "p1", "parent_id": "t1", "kind": "sub", "title": "Fix the cart badge", "model_id": "m1", "status": "idle"]),
        ]
        store.todos["t1"] = [
            TodoItem(id: "1", content: "Read the checkout code", status: "completed"),
            TodoItem(id: "2", content: "Add the payment step", status: "in_progress"),
            TodoItem(id: "3", content: "Write tests for it", status: "pending"),
            TodoItem(id: "4", content: "Rewrite the cart", status: "cancelled"),
        ]
        store.todos["a1"] = [TodoItem(id: "x", content: "a", status: "completed"), TodoItem(id: "y", content: "Run go test", status: "in_progress")]
        let chat = ChatSession(store: store, threadID: "t1")
        save("header", ChatHeader(chat: chat))
        save("ribbon", PlanRibbon(chat: chat))
        save("composer", ComposerView(chat: chat))
        var g1 = Row(id: "g1", kind: .git); g1.title = "Opened pull request"; g1.payload = ["number": 42, "repo": "acme/shop", "title": "Add the payment step", "url": "https://github.com/acme/shop/pull/42", "status": ["state": "open", "checks": "passing"]]
        var g2 = Row(id: "g2", kind: .git); g2.title = "Pushed sb/checkout"; g2.payload = ["repo": "acme/shop", "url": "https://github.com/acme/shop/tree/sb/checkout"]
        var ag1 = Row(id: "c1", kind: .agentCard); ag1.title = "Write the payment tests"; ag1.linkThread = "a1"; ag1.text = "Tests for the payment step"; ag1.payload = ["model": "m1"]
        var ag2 = Row(id: "c2", kind: .agentCard); ag2.title = "Fix the cart badge"; ag2.linkThread = "a2"; ag2.status = "reported"; ag2.payload = ["model": "m1"]
        let rows = [g1, g2, ag1, ag2]
        let joins = GitJoin.of(rows)
        save("rows", VStack(alignment: .leading, spacing: 14) {
            ForEach(rows) { r in
                RowView(row: r, chat: chat, join: joins[r.id] ?? (false, false)).padding(.top, joins[r.id]?.prev == true ? -15 : 0)
            }
        })
        save("rows-dark", VStack(alignment: .leading, spacing: 14) {
            ForEach(rows) { r in
                RowView(row: r, chat: chat, join: joins[r.id] ?? (false, false)).padding(.top, joins[r.id]?.prev == true ? -15 : 0)
            }
        }, dark: true)
        chat.close()
    }

    @Test(.enabled(if: dir != nil)) func pictureViewer() async throws {
        _ = NSApplication.shared
        func shot(_ name: String, _ v: some View, _ size: CGSize = CGSize(width: 1000, height: 700), then: () -> Void = {}) async throws {
            let win = NSWindow(contentRect: CGRect(origin: CGPoint(x: -4000, y: -4000), size: size), styleMask: [.borderless], backing: .buffered, defer: false)
            win.isReleasedWhenClosed = false
            let h = NSHostingView(rootView: v.environment(AppStore.shared).frame(width: size.width, height: size.height).background(.white))
            win.contentView = h
            win.orderBack(nil)
            try await Task.sleep(for: .milliseconds(600))
            then()
            try await Task.sleep(for: .milliseconds(300))
            let c = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
                              space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            c.translateBy(x: 0, y: size.height); c.scaleBy(x: 1, y: -1)  // (the hosting view counts from the top)
            h.layer?.render(in: c)
            try NSBitmapImageRep(cgImage: c.makeImage()!).representation(using: .png, properties: [:])?
                .write(to: URL(fileURLWithPath: Self.dir!).appendingPathComponent(name + ".png"))
            win.close()
        }
        let page = VStack(alignment: .leading, spacing: 8) { ForEach(0..<120, id: \.self) { Text("Line \($0 + 1): what this page says here, at its own size.").font(.system(size: 22)) } }
            .padding(30).frame(width: 1000).background(.white)
        let r = ImageRenderer(content: page)
        let png = NSBitmapImageRep(cgImage: r.cgImage!).representation(using: .png, properties: [:])!
        let m = LightboxModel.shared
        let one = LightboxItem(sha: "", name: "a-long-page.png", mime: "image/png", caption: "What the page says after the change.", data: png, key: "a")
        m.open([one, LightboxItem(sha: "", name: "broken.png", mime: "image/png", caption: "", data: Data("x".utf8), key: "b")], at: 0)
        try await shot("viewer-fit", LightboxView())
        try await shot("viewer-actual", LightboxView()) { _ = m.key(18, "1") }
        try await shot("viewer-end", LightboxView()) { _ = m.key(18, "1"); _ = m.key(119, "") }
        m.step(1)
        try await shot("viewer-error", LightboxView())
        m.close()
        try await shot("video-progress", HStack(spacing: 40) {
            VideoProgress(received: 1_258_291, total: 5_138_022)
            VideoProgress(received: 1 << 20, total: 40 << 20, text: "Loading the preview · 1.0 of 40.0 MB", ring: 44)
            VideoProgress(received: 0, total: 0)
        }.frame(maxWidth: .infinity, maxHeight: .infinity).background(.gray), CGSize(width: 700, height: 200))
    }

    @Test(.enabled(if: dir != nil)) func mediaGroup() {
        _ = NSApplication.shared
        let sha = String(repeating: "b", count: 64)
        let files: [JSON] = (0..<11).map { i in
            i % 3 == 1 ? ["sha": .string(sha), "name": .string("clip\(i).mp4"), "mime": "video/mp4"]
                : ["sha": .string(sha), "name": .string("shot\(i).png"), "mime": "image/png"]
        }
        save("media-group", MediaGroupView(files: files), width: 680)
        save("media-group-dark", MediaGroupView(files: Array(files.prefix(3))), width: 680, dark: true)
    }

    @Test(.enabled(if: dir != nil)) func dashboard() {
        _ = NSApplication.shared
        let store = AppStore.shared
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        store.projects = [Project(["id": "p1", "name": "Shop"]), Project(["id": "p2", "name": "Docs"])]
        store.threads = [
            "t1": ChatThread(["id": "t1", "project_id": "p1", "kind": "chat", "title": "Checkout flow", "status": "running", "updated": .num(Int(now - 60_000))]),
            "t2": ChatThread(["id": "t2", "project_id": "p1", "kind": "chat", "title": "Fix the cart badge", "status": "queued", "updated": .num(Int(now - 300_000))]),
            "t3": ChatThread(["id": "t3", "project_id": "p2", "kind": "chat", "title": "Write the API guide", "status": "done", "updated": .num(Int(now - 600_000))]),
        ]
        store.todos["t1"] = [TodoItem(id: "1", content: "Read the code", status: "completed"), TodoItem(id: "2", content: "Add the payment step", status: "in_progress")]
        store.machines = [Machine(["id": "local", "online": true]), Machine(["id": "m2", "name": "builder", "online": false, "last_seen": .num(Int(now - 7_200_000))])]
        store.inbox = [InboxItem(["id": "i1", "project_id": "p1", "thread_id": "t1", "kind": "question", "body": ["text": "Which payment provider?"], "created": .num(Int(now - 120_000))])]
        save("dashboard", DashboardView(scrolls: false), width: 1300)
    }
}
