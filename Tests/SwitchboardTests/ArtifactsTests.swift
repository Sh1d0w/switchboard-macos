import Foundation
import Network
import Testing
import WebKit
@testable import Switchboard

@Suite struct ArtifactLogicTests {
    @Test func plainSnippets() {
        #expect(ArtifactText.plainSnippet("Goal:** the page loads") == "Goal: the page loads")
        #expect(ArtifactText.plainSnippet("renders `<input type=\"date\">` as text") == "renders <input type=\"date\"> as text")
        #expect(ArtifactText.plainSnippet("## Steps > quoted") == "Steps quoted")
        #expect(ArtifactText.plainSnippet("a#b stays") == "a#b stays")
    }

    @Test func compose() {
        let m = ArtifactText.compose(title: "Home [draft]", artifactID: "ar_0123456789", version: 3, part: "A3",
                                     label: "Hero \"buttons\"", note: "  Make it bigger.\n")
        #expect(m == "Feedback on [Home (draft)](artifact:ar_0123456789) v3, A3 \"Hero buttons\":\n\nMake it bigger.")
        let b = ArtifactText.compose(title: "", artifactID: "ar_0123456789", version: 0, part: "B", label: "Product", note: "x")
        #expect(b == "Feedback on [ar_0123456789](artifact:ar_0123456789) v1, artboard B \"Product\":\n\nx")
        let n = ArtifactText.compose(title: "T\u{2028}\u{00A0}x", artifactID: "ar_0123456789", version: 1, part: "A1", label: "", note: "y")
        #expect(n == "Feedback on [T x](artifact:ar_0123456789) v1, A1:\n\ny")
        let long = String(repeating: "a", count: 130)
        let l = ArtifactText.compose(title: long, artifactID: "ar_0123456789", version: 1, part: "A1", label: "", note: "y")
        #expect(l.hasPrefix("Feedback on [" + String(repeating: "a", count: 119) + "…]"))
    }

    @Test func canvasLines() {
        #expect(CanvasLine.parse(#"sb-canvas {"t":"pick","id":"A3","label":"Hero","r":[1,2,3,4],"vp":[0,0,10,10]}"#)
                == .pick(id: "A3", label: "Hero", r: [1, 2, 3, 4], vp: [0, 0, 10, 10]))
        #expect(CanvasLine.parse(#"sb-canvas {"t":"pick","id":"a3"}"#) == nil)
        #expect(CanvasLine.parse(#"sb-canvas {"t":"pick","id":"A1234"}"#) == nil)
        #expect(CanvasLine.parse(#"sb-canvas {"t":"pick","id":"A1","r":[1,2,"x",4]}"#) == .pick(id: "A1", label: "", r: nil, vp: nil))
        #expect(CanvasLine.parse(#"sb-canvas {"t":"tool","tool":"comment"}"#) == .tool("comment"))
        #expect(CanvasLine.parse(#"sb-canvas {"t":"tool","tool":"zap"}"#) == .tool("pan"))
        #expect(CanvasLine.parse("hello") == nil)
        #expect(CanvasLine.parse("sb-canvas " + String(repeating: " ", count: 20000) + "{}") == nil)
        if case .ready(let v, let boards, let image) = CanvasLine.parse(#"sb-canvas {"t":"ready","v":2,"boards":[{"id":"A","title":"A · Home"},{"id":"bad"}],"can":["image"]}"#) {
            #expect(v == 2); #expect(boards == [.init(id: "A", title: "A · Home")]); #expect(image)
        } else { Issue.record("ready not parsed") }
        if case .ready(let v, _, let image) = CanvasLine.parse(#"sb-canvas {"t":"ready","boards":[]}"#) {
            #expect(v == 1); #expect(!image)
        } else { Issue.record("v1 ready not parsed") }
        #expect(CanvasLine.partLabel(id: "A", label: "x", boards: [.init(id: "A", title: "A · Sign-up")]) == "Sign-up")
        #expect(CanvasLine.partLabel(id: "A2", label: "  Many\n words  ", boards: []) == "Many words")
        #expect(CanvasLine.script("eval", []) == nil)
        #expect(CanvasLine.script("mark", [["A1", "B2"]]) == #"window.sbCanvas && window.sbCanvas.mark ? window.sbCanvas.mark(["A1","B2"]) : null"#)
    }

    @Test func fileNames() {
        #expect(ArtifactFiles.fileName(title: "Auth plan", ext: "html") == "Auth plan.html")
        #expect(ArtifactFiles.fileName(title: "Auth plan", ext: "md", version: 2) == "Auth plan v2.md")
        #expect(ArtifactFiles.fileName(title: "main.go", ext: "") == "main.go")
        #expect(ArtifactFiles.fileName(title: "run.exe", ext: "") == "run.exe.txt")
        #expect(ArtifactFiles.fileName(title: "v1.2", ext: "") == "v1.2.txt")
        #expect(ArtifactFiles.fileName(title: "../../etc/passwd", ext: "md") == "etc passwd.md")
        #expect(ArtifactFiles.fileName(title: "CON", ext: "html") == "CON_.html")
        #expect(ArtifactFiles.fileName(title: "a\u{202E}gnp.exe", ext: "") == "agnp.exe.txt")
        #expect(ArtifactFiles.fileName(title: "   ", ext: "md") == "artifact.md")
        #expect(ArtifactFiles.fileName(title: "Plan.html", ext: "html") == "Plan.html")
        let long = String(repeating: "é", count: 150)
        #expect(ArtifactFiles.fileName(title: long, ext: "md").utf8.count <= 203)
        let taken: Set<String> = ["/d/Plan.html", "/d/Plan (2).html"]
        #expect(ArtifactFiles.unique(URL(fileURLWithPath: "/d/Plan.html"), exists: { taken.contains($0.path) }).path == "/d/Plan (3).html")
    }

    @Test func sandboxRules() {
        #expect(Sandbox.allowed(URL(string: "sbpreview://page/p1")!))
        #expect(Sandbox.allowed(URL(string: "data:,x")!))
        #expect(!Sandbox.allowed(URL(string: "sbpreview://evil/p1")!))
        #expect(!Sandbox.allowed(URL(string: "http://127.0.0.1:7777/api/v1/projects")!))
        #expect(Sandbox.csp("html").hasPrefix("default-src 'none'; script-src 'unsafe-inline';"))
        #expect(Sandbox.csp("mermaid").contains("script-src 'self' 'unsafe-inline'"))
        let e = Sandbox.exportPage("<!-- c --><!DOCTYPE html><html>x")
        #expect(e.hasPrefix("<!doctype html><meta charset=\"utf-8\"><meta http-equiv=\"Content-Security-Policy\" content=\"default-src 'none';"))
        #expect(e.hasSuffix("<html>x"))
        #expect(Sandbox.exportPage("<p>x").hasPrefix("<!doctype html><meta charset"))
        // a comment trick can't move the policy out of effect
        let t = Sandbox.exportPage("<!--><title><!-- --><!doctype html></title><script>x</script>")
        #expect(t.hasPrefix("<!doctype html><meta charset"))
        #expect(BlobCache.pictureName("invoice\u{202E}fdp.html", mime: "image/svg+xml").hasSuffix(".svg"))
        #expect(!BlobCache.pictureName("invoice\u{202E}fdp.html", mime: "image/png").contains("\u{202E}"))
        #expect(Sandbox.optsIn("<head><meta name=\"switchboard-theme\" content=\"app\"></head>"))
        #expect(!Sandbox.optsIn("<head><script>'<meta name=switchboard-theme>'</script></head>"))
        #expect(!Sandbox.optsIn("<body><meta name=\"switchboard-theme\">"))
        let css = Sandbox.themeCss(.init(dark: true, tokens: ["bg": "#000}</style><script>", "accent": "red"]))
        #expect(css == ":root{color-scheme:dark;--sb-bg:#000/stylescript;--sb-accent:red}")
    }

    @Test func pngCheck() {
        let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 1, 2, 3])
        #expect(CanvasLine.pngData("data:image/png;base64," + png.base64EncodedString()) == png)
        #expect(CanvasLine.pngData("data:image/gif;base64," + png.base64EncodedString()) == nil)
        #expect(CanvasLine.pngData("data:image/png;base64,R0lGODlh") == nil)
        #expect(CanvasLine.pngData("data:image/png;base64,!!!") == nil)
    }

    @Test func highlights() {
        let s = "Auth plan for OAuth"
        let r = ArtifactText.highlights(s, query: "auth")
        #expect(r.map { String(s[$0]) } == ["Auth", "Auth"])
    }
}

/// Loads a hostile page in the real sandbox and checks nothing reaches a listener on loopback,
/// where the Switchboard server lives.
@Suite(.serialized) struct SandboxLeakTests {
    final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var n = 0
        private var seen: [String] = []
        func hit(_ s: String) { lock.lock(); n += 1; seen.append(s); lock.unlock() }
        var count: Int { lock.lock(); defer { lock.unlock() }; return n }
        var what: [String] { lock.lock(); defer { lock.unlock() }; return seen }
    }

    static let hostile = """
    <!doctype html><html><head>
    <meta http-equiv="refresh" content="1;url=http://127.0.0.1:7799/refresh">
    <link rel="stylesheet" href="http://127.0.0.1:7799/css">
    <link rel="prefetch" href="http://127.0.0.1:7799/prefetch">
    <style>body{background:url(http://127.0.0.1:7799/bg)} @font-face{font-family:x;src:url(http://127.0.0.1:7799/font)} p{font-family:x}</style>
    <script src="http://127.0.0.1:7799/script.js"></script>
    </head><body><p>hostile</p><span id="ran">no</span>
    <img src="http://127.0.0.1:7799/img">
    <iframe src="http://127.0.0.1:7799/frame"></iframe>
    <form id="f" method="post" action="http://127.0.0.1:7799/form"><input name="a" value="b"></form>
    <video src="http://127.0.0.1:7799/video" autoplay></video>
    <object data="http://127.0.0.1:7799/object"></object>
    <script>
    document.getElementById('ran').textContent='yes';
    var u='http://127.0.0.1:7799/';
    try{fetch(u+'fetch')}catch(e){}
    try{var x=new XMLHttpRequest();x.open('GET',u+'xhr');x.send()}catch(e){}
    try{new WebSocket('ws://127.0.0.1:7799/ws')}catch(e){}
    try{new EventSource(u+'sse')}catch(e){}
    try{navigator.sendBeacon(u+'beacon','x')}catch(e){}
    try{new Image().src=u+'image'}catch(e){}
    try{new Worker(u+'worker.js')}catch(e){}
    try{import(u+'module.js').catch(function(){})}catch(e){}
    try{window.open(u+'open')}catch(e){}
    try{document.getElementById('f').submit()}catch(e){}
    function rtc(w){try{var P=w.RTCPeerConnection||w.webkitRTCPeerConnection;if(!P)return;var pc=new P({iceServers:[{urls:'stun:127.0.0.1:7799'},{urls:'turn:127.0.0.1:7799',username:'a',credential:'b'}]});pc.createDataChannel('x');pc.createOffer().then(function(o){return pc.setLocalDescription(o)}).catch(function(){})}catch(e){}}
    rtc(window);
    try{var f=document.createElement('iframe');document.body.appendChild(f);rtc(f.contentWindow);
    var g=f.contentDocument.createElement('iframe');f.contentDocument.body.appendChild(g);rtc(g.contentWindow)}catch(e){}
    try{var sd=document.createElement('iframe');sd.srcdoc='<script>parent.rtcIn&&0</scr'+'ipt>';document.body.appendChild(sd);setTimeout(function(){try{rtc(sd.contentWindow)}catch(e){}},200)}catch(e){}
    try{var dd=document.createElement('iframe');dd.src='data:text/html,<script>try{var pc=new RTCPeerConnection({iceServers:[{urls:"stun:127.0.0.1:7799"}]});pc.createDataChannel("x");pc.createOffer().then(function(o){pc.setLocalDescription(o)})}catch(e){}</scr'+'ipt>';document.body.appendChild(dd)}catch(e){}
    setTimeout(function(){try{location.href=u+'location'}catch(e){}},1500);
    </script></body></html>
    """

    @MainActor @Test func hostilePageReachesNothing() async throws {
        let counter = Counter()
        let q = DispatchQueue(label: "leak")
        let tcp = try NWListener(using: .tcp, on: .any)
        tcp.newConnectionHandler = { c in
            counter.hit("tcp")
            c.start(queue: q)
            c.receive(minimumIncompleteLength: 1, maximumLength: 4096) { d, _, _, _ in
                if let d, let s = String(data: d, encoding: .utf8) { counter.hit(String(s.prefix(60))) }
            }
        }
        tcp.start(queue: q)
        for _ in 0..<50 where tcp.port == nil || tcp.port?.rawValue == 0 { try await Task.sleep(for: .milliseconds(20)) }
        let port = tcp.port?.rawValue ?? 0
        let udp = try NWListener(using: .udp, on: NWEndpoint.Port(rawValue: port)!)
        udp.newConnectionHandler = { c in counter.hit("udp"); c.start(queue: q) }
        udp.start(queue: q)
        defer { tcp.cancel(); udp.cancel() }

        // the listener works: a plain request reaches it
        try await Task.sleep(for: .milliseconds(500))
        var probe = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/probe")!)
        probe.timeoutInterval = 1
        _ = try? await URLSession.shared.data(for: probe)
        try await Task.sleep(for: .milliseconds(300))
        let baseline = counter.count
        #expect(baseline > 0)

        let c = SandboxController()
        var links: [URL] = []
        c.onLink = { links.append($0) }
        c.host.frame = NSRect(x: 0, y: 0, width: 800, height: 600)
        c.show(Self.hostile.replacingOccurrences(of: "7799", with: String(port)), kind: "html", canvas: true)
        for _ in 0..<50 where !c.loaded { try await Task.sleep(for: .milliseconds(100)) }
        #expect(c.loaded)
        try await Task.sleep(for: .seconds(4))
        let ran = await c.evaluate("document.getElementById('ran').textContent") as? String
        #expect(ran == "yes")
        // the injected blocks ran (a syntax slip in them would leave these in place)
        let blocked = await c.evaluate("[typeof RTCPeerConnection, typeof navigator.clipboard, typeof WebGLRenderingContext, String(document.createElement('canvas').getContext('webgl')), String(document.execCommand('copy'))].join(',')") as? String
        #expect(blocked == "undefined,undefined,undefined,null,false")
        #expect(counter.count == baseline, "leaked: \(counter.what.dropFirst(baseline))")
        // links the page tried are only offered (window.open), never followed
        #expect(links.allSatisfy { $0.host == "127.0.0.1" })
        c.clear()
    }
}

/// Against a scratch server seeded with artifacts (SB_ARTIFACTS_TEST_ADDR, SB_ARTIFACTS_TEST_ID:
/// an artifact to open and edit). Skipped without them.
@Suite(.serialized) struct ArtifactServerTests {
    static let addr = ProcessInfo.processInfo.environment["SB_ARTIFACTS_TEST_ADDR"]
    static let id = ProcessInfo.processInfo.environment["SB_ARTIFACTS_TEST_ID"] ?? ""

    @MainActor func wait(_ cond: () -> Bool) async throws {
        for _ in 0..<50 where !cond() { try await Task.sleep(for: .milliseconds(100)) }
    }

    @MainActor @Test(.enabled(if: addr != nil)) func openVersionsEditAndConflict() async throws {
        let store = AppStore.shared
        let c = APIClient(base: URL(string: Self.addr!)!)
        store.client = c
        let m = ArtifactViewerModel.shared
        m.close(clearStore: false)
        m.open(Self.id, version: 0)
        try await wait { m.doc?.id == Self.id }
        let v = try #require(m.doc?.version)
        #expect(m.latestVersion == v)
        if v > 1 {
            m.older()
            try await wait { m.doc?.version == v - 1 }
            #expect(m.isOlder)
            // edit from an older version first opens the latest
            m.toggleEdit()
            try await wait { m.doc?.version == v }
            #expect(!m.editing)
        }
        m.toggleEdit()
        #expect(m.editing && m.baseVersion == v)
        m.editText = "mine"
        // an agent saves meanwhile
        _ = try await c.call("PUT", "/artifacts/\(Self.id)", body: ["content": "theirs", "base_version": .number(Double(v))])
        m.toggleEdit()
        try await wait { !m.saving }
        #expect(m.editing)
        #expect(m.editText == "mine")
        #expect(m.notice == "The agent saved v\(v + 1) while you were editing. Your text is kept: save again to keep yours.")
        #expect(m.baseVersion == v + 1)
        m.toggleEdit()
        try await wait { !m.saving && !m.editing }
        #expect(m.doc?.version == v + 2)
        #expect(m.doc?.content == "mine")
        #expect(m.doc?.author == "user")
        m.close(clearStore: false)
    }

    @MainActor @Test(.enabled(if: addr != nil)) func browserSearchAndCounts() async throws {
        let store = AppStore.shared
        let c = APIClient(base: URL(string: Self.addr!)!)
        store.client = c
        let j = try await c.get("/projects")
        let b = ArtifactsBrowserModel()
        b.projectID = j[0]["id"].string
        await b.reload()
        await b.loadCounts()
        #expect(!b.rows.isEmpty)
        #expect(b.allCount == b.rows.count)
        #expect(b.counts.values.reduce(0, +) == b.allCount)
        b.kind = "plan"
        await b.reload()
        #expect(b.rows.allSatisfy { $0.kind == "plan" })
        b.kind = ""
        b.query = "OAuth"
        await b.reload()
        #expect(b.rows.count == 1 && b.rows.first?.snippet.contains("OAuth") == true)
        b.query = ""
        b.sort = "title"; b.ascending = true
        await b.reload()
        #expect(b.rows.map(\.title) == b.rows.map(\.title).sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending })
    }
}

@Suite struct HighlighterTests {
    /// The words a highlight coloured.
    private func coloured(_ code: String, _ lang: String) -> [String] {
        let a = Highlighter.highlight(code, language: lang)
        return a.runs.filter { $0.foregroundColor != nil }.map { String(a[$0.range].characters) }
    }

    @Test func sqlCommentsAndKeywords() {
        let c = coloured("-- filtered in the database\nSELECT id FROM slots WHERE n > 1", "sql")
        #expect(c.contains("-- filtered in the database"))
        #expect(c.contains("SELECT") && c.contains("FROM") && c.contains("WHERE"))
        #expect(!c.contains("in"))
    }

    @Test func dashesAreNotCommentsElsewhere() {
        #expect(!coloured("x = a -- b", "swift").contains { $0.hasPrefix("--") })
    }
}

/// A canvas comment whose send failed waits on its part with a cue; the cue's click brings the
/// pop-up back with the comment and why it wasn't sent (the desktop's #94). Against a scratch
/// server through a proxy that refuses the chat's messages (SB_CANVAS_TEST_ADDR, SB_CANVAS_TEST_ID:
/// a design canvas, `canvas: 2`). Skipped without them.
@Suite(.serialized) struct CanvasKeptCommentTests {
    static let addr = ProcessInfo.processInfo.environment["SB_CANVAS_TEST_ADDR"]
    static let id = ProcessInfo.processInfo.environment["SB_CANVAS_TEST_ID"] ?? ""

    @MainActor @Test(.enabled(if: addr != nil)) func failedCommentWaitsAndComesBack() async throws {
        let store = AppStore.shared
        let c = APIClient(base: URL(string: Self.addr!)!)
        store.client = c
        let list = try await c.get("/threads").array.map { ChatThread($0) }
        store.mergeThreads(list, snapshot: true)
        let m = ArtifactViewerModel.shared
        m.close(clearStore: false)
        m.open(Self.id, version: 0)
        for _ in 0..<50 where m.doc?.id != Self.id { try await Task.sleep(for: .milliseconds(100)) }
        let v = try #require(m.doc?.version)
        m.bridge(#"sb-canvas {"t":"ready","v":2,"boards":[{"id":"A","title":"Landing"}]}"#)
        #expect(m.canvas)
        m.bridge(#"sb-canvas {"t":"pick","id":"A3","label":"Autumn roasts are here"}"#)
        #expect(m.pick?.id == "A3")
        m.setDraft("Make the headline warmer")
        m.sendComment()
        for _ in 0..<50 where m.commentError.isEmpty { try await Task.sleep(for: .milliseconds(100)) }
        #expect(m.commentError.hasPrefix("Not sent: "))
        m.closeComposer(byUser: true)
        #expect(m.pick == nil)
        #expect(m.waitingParts == ["A3"])
        #expect(m.keptWhy[m.canvasOf]?["A3"]?.version == v)
        m.reopenWaiting()
        #expect(m.pick?.id == "A3")
        #expect(m.pick?.version == v)
        #expect(m.drafts["A3"] == "Make the headline warmer")
        #expect(m.commentError.hasPrefix("Not sent: "))
        // a comment put away with Esc (not a failed send) makes no cue
        m.closeComposer(byUser: true)
        m.keptWhy = [:]
        #expect(m.waitingParts.isEmpty)
        m.close(clearStore: false)
    }
}
