import AppKit
import SwiftUI
import Testing
import WebKit
@testable import Switchboard

/// SB_LIVE=<address of a scratch server>, SB_LIVE_TOKEN=<file with an Owner token>, SB_SHOTS=<folder>:
/// the app's main screens on what that server answers, in offscreen windows, to look at.
@MainActor @Suite(.serialized) struct LiveShots {
    nonisolated static let env = ProcessInfo.processInfo.environment
    nonisolated static let on = env["SB_LIVE"] != nil && env["SB_LIVE_TOKEN"] != nil && env["SB_SHOTS"] != nil

    func save<V: View>(_ name: String, _ v: V, _ s: AppStore, _ size: CGSize, dark: Bool = false, wait: Int = 1200) async {
        let w = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        w.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let host = NSHostingView(rootView: v.environment(s).tint(.sbAccent).frame(width: size.width, height: size.height).background(Color(nsColor: .windowBackgroundColor)))
        w.contentView = host
        w.setContentSize(size)
        for _ in 0..<(wait / 50) { host.layoutSubtreeIfNeeded(); try? await Task.sleep(for: .milliseconds(50)) }
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { Issue.record("no image for \(name)"); return }
        host.cacheDisplay(in: host.bounds, to: rep)
        for web in Self.webs(host) {  // (cacheDisplay leaves a web view blank)
            guard let img = try? await web.takeSnapshot(configuration: nil) else { continue }
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
            var r = web.convert(web.bounds, to: host)
            if host.isFlipped { r.origin.y = host.bounds.height - r.maxY }
            img.draw(in: r)
            NSGraphicsContext.restoreGraphicsState()
        }
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: Self.env["SB_SHOTS"]!).appendingPathComponent(name + ".png"))
        w.close()
    }

    static func webs(_ v: NSView) -> [WKWebView] { v.subviews.flatMap { ($0 as? WKWebView).map { [$0] } ?? webs($0) } }

    /// A store on the live server, its token in a folder of its own for as long as `body` runs.
    func live(level: Int = 6, _ body: (AppStore) async throws -> Void) async throws {
        _ = NSApplication.shared
        let old = DeviceTokenStore.folder
        DeviceTokenStore.folder = FileManager.default.temporaryDirectory.appendingPathComponent("sb-live-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: DeviceTokenStore.folder); DeviceTokenStore.folder = old }
        let url = URL(string: Self.env["SB_LIVE"]!)!
        try #require(["127.0.0.1", "localhost", "::1"].contains(url.host() ?? ""), "a scratch server on this Mac only: these checks change it")
        let token = try String(contentsOfFile: Self.env["SB_LIVE_TOKEN"]!, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        #expect(DeviceTokenStore.save(DeviceRecord(token: token, scope: "owner", caps: ["approve"]), for: url))
        let s = AppStore.shared, was = s.serverURL  // (the artifact viewer's store)
        s.serverURL = url.absoluteString
        defer { s.serverURL = was }
        s.start()
        try await until { s.connected && !s.projects.isEmpty && !s.models.isEmpty }
        #expect(s.connected && s.apiLevel == level && (level < 6 || s.compat == .same) && !s.projects.isEmpty, "\(s.compat)")
        try await body(s)
    }

    func until(_ ok: () -> Bool) async throws {
        for _ in 0..<100 where !ok() { try await Task.sleep(for: .milliseconds(100)) }
        #expect(ok())
    }

    func open(_ s: AppStore, _ id: String) async throws -> ChatSession {
        s.openChat(id)
        try await until { s.chat?.threadID == id && !(s.chat?.events.isEmpty ?? true) }
        return try #require(s.chat)
    }

    /// What the new pages do, through the app's own code: the server's word is what's checked.
    @Test(.enabled(if: on && env["SB_LIVE_ACT"] != nil)) func actions() async throws {
        try await live { s in
            let c = try #require(s.client)
            let p = try #require(s.projects.first { $0.name == "Booking site" })
            // stage agents: only what changed is sent, and the server keeps the rest
            var base = ProjectDraft(p); base.staged = s.stagesSupported; base.agentEfforts = s.agentEffortSupported
            var d = base
            d.stages["reviewer"] = .init(model: "pv_max/claude-opus-5-6", effort: "high")
            d.agentEffort = "low"
            try await s.updateProject(p.id, try d.patch(from: base))
            let saved = try await c.get("/projects/\(p.id)")["project"]
            print("ACT stages", saved["stages"].text(), saved["default_agent_effort"].string)
            #expect(saved["stages"]["reviewer"]["effort"].string == "high" && saved["stages"]["tester"]["model"].string == "pv_api/claude-haiku-5-5")
            // Resync: the server's own words, whatever it says
            await RepoResync.shared.run(p.id, "booking") { try await c.call("POST", $0, body: [:], timeout: 60) }
            print("ACT resync", RepoResync.shared.answers["\(p.id)/booking"]?.text ?? "nil")
            // the plan's answer button
            _ = try await open(s, "t_main")
            let v = ArtifactViewerModel()
            v.open("ar_plan", version: 0)
            try await until { v.doc != nil }
            print("ACT plan page", v.doc?.planPage ?? false, v.doc?.version ?? 0)
            #expect(v.doc?.planPage == true)
            if v.doc?.version == 1 {  // (a plan's question is answered once)
                let asked = s.chat?.events.filter { $0.type == "user_message" }.count ?? 0
                v.bridge(#"sb-plan {"t":"answer","q":0,"a":1}"#)
                try await until { (s.chat?.events.filter { $0.type == "user_message" }.count ?? 0) > asked }
            }
            print("ACT plan toast", s.toasts.map(\.text), (try await c.get("/artifacts/ar_plan"))["version"].int)
            // the question, from its card
            if s.inboxItem("q_mig") != nil { #expect(await s.answerInbox("q_mig", body: ["text": "Tonight at 02:00"])) }
            try await until { !s.inbox.contains { $0.id == "q_mig" } }
            // a piece of work seen, on the server too
            await s.work.load()  // (read only while a page shows it)
            try #require(!s.work.cards.isEmpty)
            let news = s.work.cards.filter(\.isNew).count
            s.work.markAllSeen()
            try await until { !s.work.cards.contains(where: \.isNew) }
            let after = try await c.get("/projects/\(p.id)/work", query: ["chat": s.work.chat])
            print("ACT work", s.work.cards.map { "\($0.group) \($0.title)" }, "new", news, "→", after["cards"].array.filter { $0["new"].bool }.count)
            #expect(!after["cards"].array.contains { $0["new"].bool })
            // archived chats: what holds nothing goes, what can't be told is kept and said
            await s.archive.read(supported: true, own: []) { try await c.call($0, $1, body: $2) }
            print("ACT archived", s.archive.chats.count, s.archive.chats.first?.holds.state ?? "")
            // one comes back, and goes in again
            let back = try #require(s.archive.chats.last { !$0.fixed })
            s.setArchived(back.id, false)
            try await until { s.threads[back.id]?.archived == false }
            await s.archive.read(supported: true, own: []) { try await c.call($0, $1, body: $2) }
            #expect(!s.archive.chats.contains { $0.id == back.id })
            s.setArchived(back.id, true)
            try await until { s.threads[back.id]?.archived == true }
            await s.archive.read(supported: true, own: []) { try await c.call($0, $1, body: $2) }
            print("ACT restored and archived again", s.archive.chats.contains { $0.id == back.id })
            let one = Array(s.archive.chats.prefix(1)), before = s.archive.chats.count
            var said: [String] = []
            await s.archive.delete(one, ask: { try await c.call($0, $1, body: $2) }, say: { t, _ in said.append(t) })
            // (the server deletes in the background)
            for _ in 0..<30 where s.archive.chats.count == before {
                try await Task.sleep(for: .milliseconds(200))
                await s.archive.read(supported: true, own: []) { try await c.call($0, $1, body: $2) }
            }
            print("ACT deleted", said, before, s.archive.chats.count)
            #expect(s.archive.chats.count == before - 1)
        }
    }

    /// Signing in with ChatGPT through the app's own flow, on a server whose OpenAI is core's stand-in
    /// (SB_CHATGPT_PLAN_API); the browser is a request that follows the redirects back here.
    @Test(.enabled(if: on && env["SB_LIVE_PLAN"] != nil)) func chatGPT() async throws {
        try await live { s in
            let plan = ChatGPTPlan.shared
            var allow = false
            defer { plan.openPage = { NSWorkspace.shared.open($0) } }
            plan.openPage = { u in
                print("PLAN page", u.host() ?? "", u.path())
                let press = URL(string: u.absoluteString + "&decision=" + (allow ? "allow" : "decline"))!  // (its page's two links)
                Task { _ = try? await URLSession(configuration: .ephemeral).data(from: press) }
                return true
            }
            var connected = "", sent = false
            plan.signIn(s, other: false) { connected = $0 }
            try await until { plan.step == .none && !plan.error.isEmpty }
            print("PLAN declined:", plan.error)
            #expect(connected.isEmpty)
            allow = true
            plan.signIn(s, other: false) { connected = $0 }
            for _ in 0..<200 where plan.step != .none || (connected.isEmpty && plan.error.isEmpty) {
                if s.sec.hold != nil, !sent, let f = Self.env["SB_LIVE_SECRET"] {
                    sent = true
                    print("PLAN confirmed with the secret")
                    await s.sec.confirmWithSecret(try String(contentsOfFile: f, encoding: .utf8))
                }
                try await Task.sleep(for: .milliseconds(100))
            }
            print("PLAN connected", connected, "error", plan.error, "asks", plan.asksConsent)
            let p = try #require(s.providers.first { $0.id == connected })
            print("PLAN models", s.models.filter { $0.providerID == connected }.map(\.id))
            await save("plan-consent", ChatGPTPlanConsent(), s, CGSize(width: 480, height: 300))
            plan.consent(s, use: true, automations: false)
            try await until { !plan.saving && !plan.asksConsent }
            await save("models-plan", ModelsPane(), s, CGSize(width: 760, height: 1100))
            #expect(p.agentsOnly)
            let c = try #require(s.client)
            let now = try await c.get("/providers").array.first { $0["id"].string == connected }?["chatgpt_plan"] ?? .null
            print("PLAN consent", now["consent"].bool, "automations", now["automations"].bool)
            #expect(now["consent"].bool && !now["automations"].bool)
        }
    }

    /// Operator on a server whose model is a stand-in that reads a file when asked to "read", and
    /// proposes a model's new name when asked to "rename".
    @Test(.enabled(if: on && env["SB_LIVE_OPERATOR"] != nil)) func operatorPage() async throws {
        try await live { s in
            let op = s.op, c = try #require(s.client), big = CGSize(width: 1000, height: 780)
            try await until { op.loaded }
            try await c.call("PATCH", "/models/pv_gpu/qwen4-35b", body: ["label": ""])  // (an earlier run's name)
            op.setSettings(["model_id": "pv_gpu/qwen4-35b"])
            try await until { op.blocker.isEmpty }
            s.showOperator = true
            op.new(scope: "")
            // a file alone makes its conversation; the message goes with it
            op.box.attach(data: Data("Deploy at 02:00, not before.".utf8), name: "notes.txt", mime: "text/plain")
            try await until { op.box.state.files.first?.sha.isEmpty == false }
            print("OP file", op.convID.isEmpty ? "no conversation" : "its conversation", op.draftID == op.convID, op.list.count)
            op.draft = "Please read what I attached"
            op.submit()
            try await until { !op.running && op.rows.contains { $0.kind == .assistant } }
            print("OP rows", op.rows.map { "\($0.kind) \($0.text.prefix(90)) \($0.steps.map(\.title)) \($0.files.count)" })
            #expect(op.rows.contains { $0.kind == .user && $0.files.count == 1 })
            op.draft = "Now rename my home model"
            op.submit()
            try await until { !op.running && op.rows.contains { $0.kind == .proposal } }
            let card = try #require(op.rows.last { $0.kind == .proposal })
            print("OP card", card.meta.text())
            await save("operator-chat", OperatorView(), s, big)
            await op.answer(card.meta["id"].string, "approve", title: "rename")
            let models = try await c.get("/models")
            let m = (models.array.isEmpty ? models["models"].array : models.array).first { $0["id"].string == "pv_gpu/qwen4-35b" }
            print("OP model now", m?.text() ?? "nil")
            #expect(m?.text().contains("Home Qwen") == true)
            await save("operator-done", OperatorView(), s, big, dark: true)
            // about a chat: named in the box, not sent
            let before = op.rows.count
            op.askAbout("t_safari")
            print("OP about", op.draft)
            #expect(op.draft.contains("Safari") && op.rows.count == before)
            op.draft = ""
        }
    }

    /// A file through the real server and back into a cache of its own: whole, from a part, and shared.
    @Test(.enabled(if: on && env["SB_LIVE_ACT"] != nil)) func blobs() async throws {
        try await live { s in
            let c = try #require(s.client)
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("sb-blobs-" + UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: dir) }
            let cache = BlobCache(dir: dir)
            let data = Data((0..<6_000_000).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ $0 >> 8) })
            let sha = try await c.upload("POST", "/threads/t_main/attachments", data: data, query: ["name": "clip.bin"], progress: { @Sendable _ in })["sha"].string
            let dest = cache.path(sha: sha, name: "clip.bin")
            try data.prefix(2_500_000).write(to: dest.appendingPathExtension("part"))  // (an earlier try got this far)
            async let a = BlobDownload.file(sha: sha, name: "clip.bin", client: c, cache: cache)
            async let b = BlobDownload.file(sha: sha, name: "clip.bin", client: c, cache: cache)
            let (x, y) = try await (a, b)
            print("BLOB same", x == y, try Data(contentsOf: x) == data)
            #expect(try x == y && Data(contentsOf: x) == data)
            await #expect(throws: (any Error).self) { try await BlobDownload.file(sha: String(repeating: "0", count: 64), name: "x", client: c, cache: cache) }
            _ = try? await c.call("DELETE", "/threads/t_main/attachments/\(sha)")
        }
    }

    /// A server from before the new pages (a proxy that answers 404 to every endpoint they added, and
    /// writes down each that is asked): the older views stand in.
    @Test(.enabled(if: on && env["SB_LIVE_OLD"] != nil)) func olderServer() async throws {
        try await live(level: 2) { s in
            #expect(!s.stagesSupported && !s.agentEffortSupported && !s.work.supported && !s.op.global && !s.op.takesFiles)
            let size = CGSize(width: 1000, height: 780)
            s.showDashboard = true
            await save("old-dashboard", DashboardView(), s, size)
            let p = try #require(s.projects.first { $0.name == "Booking site" })
            s.showDashboard = false
            s.openProject(p.id)
            let chat = try await open(s, "t_main")
            #expect(s.showsChat)
            await save("old-chat", ChatView(chat: chat), s, size)
            await save("old-gauge", ContextPanel(stats: ChatStats(.null), chat: chat, tint: .sbAccent, used: 0), s, CGSize(width: 440, height: 300))
            await save("old-overview", DockOverview(), s, CGSize(width: 420, height: 700))
            await save("old-usage", UsagePane(model: UsageModel()), s, CGSize(width: 760, height: 700))
            await save("old-archived", ArchivedPane(), s, CGSize(width: 760, height: 700))
            await save("old-providers", ModelsPane(), s, CGSize(width: 760, height: 1100))
            await save("old-export", ExportPane(), s, CGSize(width: 760, height: 700))
            await save("old-models", ProjectEditor(project: p, section: .models), s, size)
            s.showOperator = true
            await save("old-operator", OperatorView(), s, size)
            #expect(!s.archive.chats.isEmpty)
        }
    }

    /// A question that links an artifact, everywhere it shows.
    @Test(.enabled(if: on && env["SB_LIVE_ASK"] != nil)) func question() async throws {
        try await live { s in
            let q = try #require(s.inbox.first { $0.kind == "question" && $0.bodyText.contains("](artifact:") })
            let size = CGSize(width: 1000, height: 780)
            s.showDashboard = false
            s.openProject(q.projectID)
            try await until { s.chat != nil && !s.artifacts.isEmpty }
            await s.work.load()
            #expect(!s.inboxTitle(q).contains("artifact:"))
            #expect(!s.notifier.describe(q, s).1.contains("artifact:"))
            await save("ask-work", WorkPage(), s, size, wait: 2000)
            await save("ask-overview", DockOverview(), s, CGSize(width: 420, height: 600))
            let chat = try await open(s, q.threadID)
            await save("ask-chat", ChatView(chat: chat), s, size, wait: 2000)
            await save("ask-chat-dark", ChatView(chat: chat), s, size, dark: true, wait: 2000)
            s.showDashboard = true
            await save("ask-dashboard", DashboardView(), s, size, wait: 2000)
        }
    }

    /// A request ready to merge, on the pages that offer it.
    @Test(.enabled(if: on && env["SB_LIVE_READY"] != nil)) func readyToMerge() async throws {
        try await live { s in
            s.showDashboard = true
            await save("ready-dashboard", DashboardView(), s, CGSize(width: 1000, height: 600), wait: 2000)
            #expect(s.work.projects.contains { $0.has("ready") })
            s.showDashboard = false
            s.openProject(try #require(s.projects.first { $0.name == "Booking site" }).id)
            try await until { s.chat != nil }
            await s.work.load()
            #expect(s.work.cards.contains { $0.group == "ready" })
            await save("ready-work", WorkPage(), s, CGSize(width: 1000, height: 780), wait: 2000)
        }
    }

    @Test(.enabled(if: on)) func planPage() async throws {
        try await live { s in
            await save("plan", ArtifactPanel().onAppear { ArtifactViewerModel.shared.open("ar_plan", version: 0) }, s, CGSize(width: 900, height: 900), wait: 2500)
            await save("plan-dark", ArtifactPanel().onAppear { ArtifactViewerModel.shared.open("ar_plan", version: 0) }, s, CGSize(width: 900, height: 900), dark: true, wait: 1500)
        }
    }

    @Test(.enabled(if: on)) func screens() async throws {
        try await live(draw)
    }

    func draw(_ s: AppStore) async throws {
        let big = CGSize(width: 1000, height: 780)
        s.showDashboard = true
        await save("dashboard", DashboardView(), s, big)
        await save("dashboard-dark", DashboardView(), s, big, dark: true)
        s.showInbox = true
        await save("needs", DashboardView(), s, big)
        await save("sidebar", SidebarView(), s, CGSize(width: 290, height: 600))
        let p = try #require(s.projects.first { $0.name == "Booking site" })
        s.showDashboard = false
        s.openProject(p.id)
        try await until { !(s.chat?.events.isEmpty ?? true) }
        await save("work", WorkPage(), s, big, wait: 2000)
        let chat = try #require(s.chat)
        await save("chat", ChatView(chat: chat), s, big)
        await save("gauge", ContextPanel(stats: ChatStats(["model": "x", "context": 120_000, "limit": 1_000_000, "tps": 82]), chat: chat, tint: .sbAccent, used: 0.12), s, CGSize(width: 440, height: 520))
        await save("gauge-new", ContextPanel(stats: ChatStats(.null), chat: chat, tint: .sbAccent, used: 0), s, CGSize(width: 440, height: 380), dark: true)
        await save("picker", ModelPicker(chat: chat), s, CGSize(width: 520, height: 600))
        for sec in [ProjectDraft.Section.general, .models] { await save("project-\(sec)", ProjectEditor(project: p, section: sec), s, CGSize(width: 1000, height: 780)) }
        for id in ["t_safari", "t_tf"] {
            await save("chat-" + id, ChatView(chat: try await open(s, id)), s, big)
        }
        let usage = UsageModel()
        await save("usage", UsagePane(model: usage), s, CGSize(width: 760, height: 1300), wait: 2000)
        await save("archived", ArchivedPane(), s, CGSize(width: 760, height: 800), wait: 1500)
        await save("models", ModelsPane(), s, CGSize(width: 760, height: 1000))
        s.showOperator = true
        await save("operator", OperatorView(), s, big, wait: 1500)
        await save("operator-settings", OperatorPane(), s, CGSize(width: 760, height: 900))
        await save("help", HelpView(), s, CGSize(width: 640, height: 760))
    }
}
