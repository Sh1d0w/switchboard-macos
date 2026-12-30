import AppKit
import Network
import SwiftUI
import WebKit

/// The preview sandbox for agent-written HTML, plans' pages and mermaid diagrams, which are
/// untrusted (client contract §1, "HTML and diagrams run sandboxed"; the desktop's
/// PreviewSandbox and SandboxView):
/// - every page is served from the private `sbpreview://page/<id>` scheme with a strict
///   Content-Security-Policy header (`csp(kind)`);
/// - a content rule list blocks every load except that scheme, `data:` and `about:`;
/// - the data store is off the record (a fresh non-persistent store per page) and all its
///   traffic goes to a SOCKS proxy that doesn't exist, so what the rules can't see can't leave;
/// - the page can't navigate away, open windows, dialogs, file pickers or permissions: a link it
///   asks to open is only offered to the user.
enum Sandbox {
    static let scheme = "sbpreview"

    /// What a page may load (exposed for tests).
    static func allowed(_ url: URL) -> Bool {
        let s = url.scheme?.lowercased() ?? ""
        return s == "data" || s == "about" || (s == scheme && url.host == "page")
    }

    /// HTML runs its own inline code only, without eval; a diagram page also loads the bundled mermaid.
    /// A pull request's description ("pr", the host's rendering, sanitised by the server) runs
    /// nothing of its own, and its images and videos come through the app from the server.
    static func csp(_ kind: String) -> String {
        if kind == "pr" {
            return "default-src 'none'; script-src 'none'; style-src 'unsafe-inline'; img-src 'self' data:; font-src data:; "
                + "media-src 'self'; connect-src 'none'; form-action 'none'; base-uri 'none'; frame-src 'none'; child-src 'none'; "
                + "worker-src 'none'; object-src 'none'; manifest-src 'none'"
        }
        let scripts = kind == "mermaid" ? "'self' 'unsafe-inline'" : "'unsafe-inline'"
        return "default-src 'none'; script-src " + scripts + "; style-src 'unsafe-inline'; img-src data:; font-src data:; "
            + "media-src data:; connect-src 'none'; form-action 'none'; base-uri 'none'; frame-src 'none'; child-src 'none'; "
            + "worker-src 'none'; object-src 'none'; manifest-src 'none'"
    }

    /// An HTML artifact as a downloaded file: the sandbox's policy in a `<meta>` at its very start
    /// (after a doctype, if there is one), so it runs as it did in the app wherever it is opened.
    static func exportPage(_ html: String) -> String {
        let meta = "<meta charset=\"utf-8\"><meta http-equiv=\"Content-Security-Policy\" content=\"" + csp("html") + "\">"
        let re = try! NSRegularExpression(pattern: #"^\s*(<!--[\s\S]*?-->\s*)*<!doctype[^>]*>"#, options: [.caseInsensitive])
        let ns = html as NSString
        let at = re.firstMatch(in: html, range: NSRange(location: 0, length: ns.length)).map { $0.range.location + $0.range.length } ?? 0
        // Ours first, always: a page's own leading comments and doctype are dropped, so no comment
        // trick can push the policy into a place where it doesn't apply.
        return "<!doctype html>" + meta + ns.substring(from: at)
    }

    /// The page asks for the app's theme: `<meta name="switchboard-theme">` in its head (not in a
    /// script or a comment there).
    static func optsIn(_ html: String) -> Bool {
        let ns = html as NSString
        let end = (try! NSRegularExpression(pattern: #"</head|<body"#, options: [.caseInsensitive]))
            .firstMatch(in: html, range: NSRange(location: 0, length: ns.length))
        var head = end.map { ns.substring(to: $0.range.location) } ?? html
        let skip = try! NSRegularExpression(pattern: #"<!--[\s\S]*?(-->|$)|<script\b[\s\S]*?(</script|$)"#, options: [.caseInsensitive])
        head = skip.stringByReplacingMatches(in: head, range: NSRange(location: 0, length: (head as NSString).length), withTemplate: "")
        return head.range(of: #"<meta\s[^>]*\bname\s*=\s*["']?switchboard-theme(["'\s/>]|$)"#, options: [.regularExpression, .caseInsensitive]) != nil
    }

    static let themeVars = ["bg", "surface", "surface-2", "line", "text", "strong", "muted", "accent", "on-accent",
                            "accent-soft", "ok", "warn", "bad", "info", "magenta", "blue", "orange", "radius",
                            "font", "mono", "font-size"]

    struct Theme: Equatable {
        var dark: Bool
        var tokens: [String: String]
    }

    /// Values are colours, lengths and font names: nothing that could close the rule or the style gets through.
    static func themeCss(_ t: Theme) -> String {
        var css = ":root{color-scheme:" + (t.dark ? "dark" : "light")
        for name in themeVars {
            var v = t.tokens[name] ?? ""
            v.removeAll { "<>{};\\\n\r@".contains($0) }
            v = v.trimmingCharacters(in: .whitespaces)
            if !v.isEmpty { css += ";--sb-" + name + ":" + v }
        }
        return css + "}"
    }

    /// The page's own doctype, `<html>` and `<head>` come after these: the parser merges them.
    static func themed(_ html: String, _ t: Theme) -> String {
        "<!doctype html><html data-sb-theme=\"" + (t.dark ? "dark" : "light") + "\"><head><meta charset=\"utf-8\"><style id=\"sb-theme\">"
            + themeCss(t) + "</style>" + html
    }

    /// Pushes a theme into an open page without reloading it (one way: no bridge back).
    static func themeScript(_ t: Theme) -> String {
        let arg: JSON = ["css": .string(themeCss(t)), "mode": .string(t.dark ? "dark" : "light")]
        return "(function(t){var s=document.getElementById('sb-theme');if(!s)return false;s.textContent=t.css;"
            + "document.documentElement.setAttribute('data-sb-theme',t.mode);"
            + "try{window.dispatchEvent(new Event('sb-theme'))}catch(e){}return true})(" + arg.text() + ")"
    }

    /// The app's colours, as the system resolves them for light or dark.
    @MainActor static func theme(dark: Bool) -> Theme {
        var tokens: [String: String] = [:]
        let appearance = NSAppearance(named: dark ? .darkAqua : .aqua) ?? NSAppearance.currentDrawing()
        appearance.performAsCurrentDrawingAppearance {
            func css(_ c: NSColor, alpha: CGFloat? = nil) -> String {
                guard let s = c.usingColorSpace(.sRGB) else { return "" }
                let r = Int((s.redComponent * 255).rounded()), g = Int((s.greenComponent * 255).rounded()), b = Int((s.blueComponent * 255).rounded())
                let a = alpha ?? s.alphaComponent
                if a >= 0.999 { return String(format: "#%02x%02x%02x", r, g, b) }
                return "rgba(\(r),\(g),\(b),\(String(format: "%.2f", a)))"
            }
            tokens = [
                "bg": css(.textBackgroundColor), "surface": css(.controlBackgroundColor),
                "surface-2": css(.underPageBackgroundColor), "line": css(.separatorColor),
                "text": css(.labelColor), "strong": css(.labelColor), "muted": css(.secondaryLabelColor),
                // the app's pastel palette (Style.swift), not the system's saturated colours; the
                // dark accent is light, so text on it is dark
                "accent": css(NSColor(Color.sbAccent)), "on-accent": dark ? "#15171d" : "#ffffff",
                "accent-soft": css(NSColor(Color.sbAccent), alpha: 0.16), "ok": css(NSColor(Color.sbGreen)),
                "warn": css(NSColor(Color.sbYellow)), "bad": css(NSColor(Color.sbRed)), "info": css(NSColor(Color.sbCyan)),
                "magenta": css(NSColor(Color.sbPink)), "blue": css(NSColor(Color.sbBlue)),
                "orange": css(NSColor(Color.sbOrange)), "radius": "8px", "font": "-apple-system, system-ui, sans-serif",
                "mono": "ui-monospace, monospace", "font-size": "13px",
            ]
        }
        return Theme(dark: dark, tokens: tokens)
    }

    /// A pull request's media, as its description links it (the server's own rewrite): the only
    /// path a "pr" page loads besides itself.
    static func mediaPath(_ path: String) -> Bool {
        path.range(of: #"^/api/v1/projects/[^/]+/pulls/[^/]+/\d+/media$"#, options: .regularExpression) != nil
    }

    /// A pull request's description page, in the app's colours.
    static func prPage(_ html: String, _ t: Theme) -> String {
        "<!doctype html><html><head><meta charset=\"utf-8\"><style id=\"sb-theme\">" + themeCss(t) + "</style><style>"
            + "html,body{margin:0;background:transparent;color:var(--sb-text);font:13px/1.55 -apple-system,system-ui,sans-serif}"
            + "body{padding:2px 2px 8px;overflow-wrap:anywhere}h1,h2,h3,h4{color:var(--sb-strong);margin:1.1em 0 .4em;line-height:1.3}"
            + "h1{font-size:1.35em}h2{font-size:1.15em}h3{font-size:1.05em}body>:first-child{margin-top:0}a{color:var(--sb-accent)}"
            + "p,ul,ol{margin:.4em 0 .7em}li{margin:.15em 0}code{font-family:ui-monospace,monospace;font-size:.9em;background:var(--sb-surface);padding:.1em .35em;border-radius:4px}"
            + "pre{background:var(--sb-surface);padding:10px 12px;border-radius:6px;overflow:auto}pre code{padding:0;background:none}"
            + "img,video{max-width:100%;height:auto;border-radius:6px;border:1px solid var(--sb-line)}"
            + "blockquote{margin:.5em 0;padding:0 1em;border-left:3px solid var(--sb-line);color:var(--sb-muted)}"
            + "table{border-collapse:collapse}td,th{border:1px solid var(--sb-line);padding:4px 8px}hr{border:0;border-top:1px solid var(--sb-line)}"
            + "</style></head><body>" + html + "</body></html>"
    }

    static func escapeHTML(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
    }

    /// A mermaid diagram's page (it loads only the bundled script).
    static func mermaidPage(_ source: String, _ t: Theme) -> String {
        let c = { (k: String) in t.tokens[k] ?? "" }
        return "<!doctype html><meta charset=utf-8><style>html,body{margin:0;background:" + c("bg") + ";color:" + c("text") + ";font-family:sans-serif}"
            + "#d{padding:20px}#d pre{margin:0;text-align:center}#d svg{height:auto}"
            + "#e{color:" + c("bad") + ";padding:20px;white-space:pre-wrap;font:13px monospace}</style>"
            + "<div id=d><pre class=mermaid>" + escapeHTML(source) + "</pre></div><div id=e></div>"
            + "<script src=\"/mermaid.min.js\"></script><script>"
            + "mermaid.initialize({startOnLoad:false,securityLevel:'strict',theme:'base',themeVariables:{"
            + "darkMode:" + (t.dark ? "true" : "false") + ",background:'" + c("bg") + "',primaryColor:'" + c("surface") + "',primaryTextColor:'" + c("strong")
            + "',primaryBorderColor:'" + c("accent") + "',lineColor:'" + c("muted") + "',textColor:'" + c("text")
            + "',edgeLabelBackground:'" + c("surface") + "',fontSize:'15px',fontFamily:'sans-serif'}});"
            + "mermaid.run({querySelector:'.mermaid'}).catch(err=>{document.getElementById('e').textContent=String(err&&err.message||err)})"
            + "</script>"
    }

    /// The bundled mermaid script: the package's resource bundle, the app's Resources, or (in a
    /// development build) next to this source file.
    static let mermaidScript: Data? = {
        var places: [URL] = []
        if let r = Bundle.main.resourceURL {
            places.append(r.appendingPathComponent("mermaid.min.js"))
            places.append(r.appendingPathComponent("Switchboard_Switchboard.bundle/mermaid.min.js"))
            places.append(r.appendingPathComponent("Switchboard_Switchboard.bundle/Contents/Resources/mermaid.min.js"))
        }
        places.append(Bundle.main.bundleURL.appendingPathComponent("Switchboard_Switchboard.bundle/mermaid.min.js"))
        places.append(URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Resources/mermaid.min.js"))
        for p in places { if let d = try? Data(contentsOf: p) { return d } }
        return nil
    }()

    static var hasMermaid: Bool { mermaidScript != nil }

    /// Blocks every load but the page's own scheme, data: and about: (the desktop's interceptor).
    static let rulesJSON = """
    [{"trigger":{"url-filter":".*"},"action":{"type":"block"}},
     {"trigger":{"url-filter":"^sbpreview://page/"},"action":{"type":"ignore-previous-rules"}},
     {"trigger":{"url-filter":"^data:"},"action":{"type":"ignore-previous-rules"}},
     {"trigger":{"url-filter":"^about:"},"action":{"type":"ignore-previous-rules"}}]
    """

    @MainActor private static var rules: WKContentRuleList?
    @MainActor static func ruleList() async -> WKContentRuleList? {
        if let rules { return rules }
        let list = try? await WKContentRuleListStore.default().compileContentRuleList(forIdentifier: "switchboard-sandbox-v1", encodedContentRuleList: rulesJSON)
        rules = list
        return list
    }

    // Page-world script: the canvas's console lines reach the app (it's the page's word, checked
    // there). Main frame only.
    static let canvasHook = """
    (function(){var h=window.webkit&&window.webkit.messageHandlers&&window.webkit.messageHandlers.sbcanvas;if(!h)return;
    var post=h.postMessage.bind(h);['info','log'].forEach(function(k){var o=console[k];console[k]=function(){
    try{var m=arguments[0];if(typeof m==='string'&&(m.slice(0,10)==='sb-canvas '||m.slice(0,8)==='sb-plan ')&&m.length<=20000)post(m)}catch(e){}
    return o.apply(console,arguments)}})})();
    """

    // The user's keys and presses, as the app sees them: in a world of the app's own (the page's
    // scripts can't reach it or its handler), trusted events only. Esc is reported once the
    // page's own handlers ran and didn't take it.
    static let userHook = """
    addEventListener('keydown',function(e){if(!e.isTrusted)return;var h=window.webkit.messageHandlers.sbuser;
    if(e.key==='Escape'){if(!e.repeat&&!e.ctrlKey&&!e.altKey&&!e.metaKey&&!e.shiftKey)setTimeout(function(){if(!e.defaultPrevented)h.postMessage('escape')},0)}
    else h.postMessage('key')},true);
    addEventListener('pointerdown',function(e){if(e.isTrusted)window.webkit.messageHandlers.sbuser.postMessage('press')},true);
    """

    /// WebRTC off for the whole page, its frames included (WebKit's own switch; checked before
    /// it's used, so a WebKit without it only loses this layer).
    static func turnOffPeerConnections(_ p: WKPreferences) {
        let sel = NSSelectorFromString("_setPeerConnectionEnabled:")
        guard p.responds(to: sel), let m = class_getInstanceMethod(type(of: p), sel) else { return }
        typealias Setter = @convention(c) (AnyObject, Selector, Bool) -> Void
        unsafeBitCast(method_getImplementation(m), to: Setter.self)(p, sel, false)
    }

    // WebRTC is the one channel CSP and the rules don't cover (the desktop needed a Chromium
    // flag): its constructors are taken away before the page runs, in every frame.
    static let noRTC = """
    (function(){['RTCPeerConnection','webkitRTCPeerConnection','RTCDataChannel','RTCIceCandidate','RTCSessionDescription','RTCRtpSender','RTCRtpReceiver','RTCRtpTransceiver'].forEach(function(n){
    try{Object.defineProperty(window,n,{value:undefined,writable:false,configurable:false})}catch(e){}});
    try{if(navigator.mediaDevices)Object.defineProperty(navigator,'mediaDevices',{value:undefined,configurable:false})}catch(e){}
    try{Object.defineProperty(navigator,'clipboard',{value:undefined,configurable:false})}catch(e){}
    try{var ex=Document.prototype.execCommand;Object.defineProperty(Document.prototype,'execCommand',{value:function(c){var k=String(c).toLowerCase();if(k==='copy'||k==='cut'||k==='paste')return false;return ex.apply(this,arguments)},writable:false,configurable:false})}catch(e){}
    ['copy','cut','paste'].forEach(function(t){window.addEventListener(t,function(e){e.stopImmediatePropagation()},true)});
    try{['WebGLRenderingContext','WebGL2RenderingContext'].forEach(function(n){Object.defineProperty(window,n,{value:undefined,writable:false,configurable:false})});
    var gc=HTMLCanvasElement.prototype.getContext;Object.defineProperty(HTMLCanvasElement.prototype,'getContext',{value:function(t){if(/webgl|gpu/i.test(String(t)))return null;return gc.apply(this,arguments)},writable:false,configurable:false})}catch(e){}})();
    """
}

/// Serves the one page a web view shows, with its policy as a header, and the bundled mermaid;
/// a pull request's page also its media, fetched from the server by the app (with the range the
/// page's player asks for: a video plays from parts).
final class SandboxSchemeHandler: NSObject, WKURLSchemeHandler {
    typealias Media = @MainActor (_ pathAndQuery: String, _ range: String?) async throws -> (Data, HTTPURLResponse)
    let html: Data
    let kind: String
    let media: Media?
    /// Tasks WebKit stopped: answering one raises, so they're skipped.
    @MainActor private var stopped = Set<ObjectIdentifier>()
    init(html: String, kind: String, media: Media? = nil) { self.html = Data(html.utf8); self.kind = kind; self.media = media }

    @MainActor func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
        guard let url = task.request.url, url.host == "page" else { task.didFailWithError(URLError(.fileDoesNotExist)); return }
        if kind == "pr", Sandbox.mediaPath(url.path) {
            guard let media else { task.didFailWithError(URLError(.fileDoesNotExist)); return }
            let id = ObjectIdentifier(task)
            let path = url.path + (url.query.map { "?" + $0 } ?? "")
            let range = task.request.value(forHTTPHeaderField: "Range")
            Task { @MainActor in
                let answer = try? await media(path, range)
                guard !self.stopped.contains(id) else { self.stopped.remove(id); return }
                guard let (data, r) = answer, r.statusCode == 200 || r.statusCode == 206 else {
                    task.didFailWithError(URLError(.resourceUnavailable)); return
                }
                let type = (r.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()
                guard type.hasPrefix("image/") || type.hasPrefix("video/") else { task.didFailWithError(URLError(.resourceUnavailable)); return }
                var h = ["Content-Type": type, "X-Content-Type-Options": "nosniff", "Content-Length": String(data.count)]
                for k in ["Content-Range", "Accept-Ranges"] { if let v = r.value(forHTTPHeaderField: k) { h[k] = v } }
                task.didReceive(HTTPURLResponse(url: url, statusCode: r.statusCode, httpVersion: "HTTP/1.1", headerFields: h)!)
                task.didReceive(data)
                task.didFinish()
            }
            return
        }
        let body: Data
        var headers = ["Content-Security-Policy": Sandbox.csp(kind), "X-Content-Type-Options": "nosniff"]
        if url.path == "/mermaid.min.js", kind == "mermaid", let js = Sandbox.mermaidScript {
            body = js
            headers["Content-Type"] = "text/javascript"
        } else if url.path.hasPrefix("/p") {
            body = html
            headers["Content-Type"] = "text/html; charset=utf-8"
        } else {
            task.didFailWithError(URLError(.fileDoesNotExist)); return
        }
        let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: headers)!
        task.didReceive(resp)
        task.didReceive(body)
        task.didFinish()
    }

    @MainActor func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {
        if kind == "pr" { stopped.insert(ObjectIdentifier(task)) }
    }
}

/// A web view whose context menu offers nothing (no "Open Link", "Download Image"…).
final class SandboxWKWebView: WKWebView {
    override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
        menu.removeAllItems()
    }
}

/// One sandboxed page at a time: a fresh web view and data store for each page shown.
@MainActor @Observable final class SandboxController: NSObject, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler {
    var stopped = false
    var loaded = false
    /// The page is on screen (kept hidden until drawn): a spinner stands in until then.
    private(set) var shown = false
    @ObservationIgnored private(set) var webView: SandboxWKWebView?
    @ObservationIgnored private var pageURL: URL?
    @ObservationIgnored private var key = ""
    @ObservationIgnored private var themedPage = false
    @ObservationIgnored private var pushedTheme = ""
    @ObservationIgnored private var lastSource: (html: String, kind: String, canvas: Bool)?
    @ObservationIgnored var theme = Sandbox.theme(dark: false)
    @ObservationIgnored let host = NSView()

    @ObservationIgnored var onLink: (URL) -> Void = { _ in }
    @ObservationIgnored var onCanvasLine: (String) -> Void = { _ in }
    @ObservationIgnored var onEscape: () -> Void = {}
    @ObservationIgnored var onKey: () -> Void = {}
    @ObservationIgnored var onPress: () -> Void = {}
    @ObservationIgnored var onReplaced: () -> Void = {}
    /// A pull request page's media, from the server.
    @ObservationIgnored var media: SandboxSchemeHandler.Media?

    /// The next source is this page after an answer: put in place, not loaded again.
    @ObservationIgnored var inPlace = false

    /// Shows `html` (an HTML page) or a mermaid source; the same source again keeps the page.
    func show(_ source: String, kind: String, canvas: Bool) {
        let k = kind == "mermaid" || kind == "pr" ? kind : "html"
        let newKey = k + "\u{1}" + String(canvas) + "\u{1}" + source
        if newKey == key, webView != nil { return }
        key = newKey
        lastSource = (source, k, canvas)
        if inPlace, let w = webView {
            inPlace = false
            Task {
                let took = try? await w.evaluateJavaScript("sbPlan.update(\(JSON.string(source).text()))") as? Bool
                if took != true, key == newKey { await load(source, kind: k, canvas: canvas, key: newKey) }
            }
            return
        }
        inPlace = false
        Task { await load(source, kind: k, canvas: canvas, key: newKey) }
    }

    func reload() {
        guard let s = lastSource else { return }
        key = ""
        show(s.html, kind: s.kind, canvas: s.canvas)
    }

    func clear() {
        key = ""
        lastSource = nil
        tearDown()
    }

    private func tearDown() {
        if let w = webView {
            w.stopLoading()
            w.navigationDelegate = nil
            w.uiDelegate = nil
            w.configuration.userContentController.removeAllScriptMessageHandlers()
            w.removeFromSuperview()
        }
        webView = nil
        pageURL = nil
    }

    private func load(_ source: String, kind: String, canvas: Bool, key k: String) async {
        let rules = await Sandbox.ruleList()
        guard k == key else { return }
        // No request filter, no page: never run it with less than the full sandbox.
        guard let rules else { tearDown(); return }
        tearDown()
        onReplaced()
        stopped = false
        loaded = false
        shown = false
        themedPage = kind == "html" && Sandbox.optsIn(source)
        let html = kind == "mermaid" ? Sandbox.mermaidPage(source, theme) : kind == "pr" ? Sandbox.prPage(source, theme)
            : (themedPage ? Sandbox.themed(source, theme) : source)
        pushedTheme = themedPage ? Sandbox.themeScript(theme) : ""

        let config = WKWebViewConfiguration()
        let store = WKWebsiteDataStore.nonPersistent()
        // all traffic to a proxy that doesn't exist: nothing the rules can't see leaves either
        store.proxyConfigurations = [ProxyConfiguration(socksv5Proxy: .hostPort(host: "127.0.0.1", port: 9))]
        config.websiteDataStore = store
        config.setURLSchemeHandler(SandboxSchemeHandler(html: html, kind: kind, media: kind == "pr" ? media : nil), forURLScheme: Sandbox.scheme)
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        config.preferences.isElementFullscreenEnabled = false
        config.preferences.isFraudulentWebsiteWarningEnabled = false
        Sandbox.turnOffPeerConnections(config.preferences)
        config.defaultWebpagePreferences.allowsContentJavaScript = kind != "pr"  // (a description runs nothing)
        config.mediaTypesRequiringUserActionForPlayback = .all
        config.allowsAirPlayForMediaPlayback = false
        config.suppressesIncrementalRendering = true  // nothing half-drawn shows
        let ucc = config.userContentController
        ucc.add(rules)
        ucc.addUserScript(WKUserScript(source: Sandbox.noRTC, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .page))
        let world = WKContentWorld.world(name: "switchboard-app")
        ucc.addUserScript(WKUserScript(source: Sandbox.userHook, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: world))
        ucc.add(WeakHandler(self), contentWorld: world, name: "sbuser")
        if kind == "html" && canvas {
            ucc.addUserScript(WKUserScript(source: Sandbox.canvasHook, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .page))
            ucc.add(WeakHandler(self), contentWorld: .page, name: "sbcanvas")
        }

        let w = SandboxWKWebView(frame: host.bounds, configuration: config)
        w.autoresizingMask = [.width, .height]
        w.navigationDelegate = self
        w.uiDelegate = self
        w.allowsLinkPreview = false
        w.allowsBackForwardNavigationGestures = false
        w.isInspectable = false
        w.underPageBackgroundColor = (kind == "mermaid" || themedPage) ? NSColor.textBackgroundColor : .white
        if kind == "pr" { w.setValue(false, forKey: "drawsBackground") }
        w.alphaValue = 0
        host.addSubview(w)
        webView = w
        let url = URL(string: "\(Sandbox.scheme)://page/p\(UUID().uuidString.lowercased())")!
        pageURL = url
        w.load(URLRequest(url: url))
        // shown once loaded, or after a while however it went
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(3.5))
            guard let self, self.webView === w else { return }
            self.reveal()
        }
    }

    private func reveal() {
        guard let w = webView, w.alphaValue < 1 else { return }
        shown = true
        NSAnimationContext.runAnimationGroup { c in
            c.duration = 0.14
            w.animator().alphaValue = 1
        }
    }

    func setTheme(_ t: Theme) {
        guard t != theme else { return }
        theme = t
        guard webView != nil, let s = lastSource else { return }
        if s.kind == "mermaid" || s.kind == "pr" { reload(); return }
        pushTheme()
    }
    typealias Theme = Sandbox.Theme

    private func pushTheme() {
        guard themedPage, let w = webView, !w.isLoading else { return }
        let js = Sandbox.themeScript(theme)
        if js == pushedTheme { return }
        w.evaluateJavaScript(js) { [weak self] r, _ in
            if (r as? Bool) == true { self?.pushedTheme = js }
        }
        w.underPageBackgroundColor = NSColor.textBackgroundColor
    }

    /// Runs one of the app's own scripts in the page; the answer as JSON-ish Any.
    func evaluate(_ js: String) async -> Any? {
        guard let w = webView else { return nil }
        return try? await w.evaluateJavaScript(js)
    }

    var isLoading: Bool { webView?.isLoading ?? true }

    // MARK: messages

    func userContentController(_ ucc: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.webView === webView, message.frameInfo.isMainFrame, let s = message.body as? String else { return }
        switch message.name {
        case "sbcanvas": onCanvasLine(s)
        case "sbuser":
            switch s {
            case "escape": onEscape()
            case "key": onKey()
            case "press": onPress()
            default: break
            }
        default: break
        }
    }

    // MARK: navigation (SandboxView.onNavigationRequested, line for line)

    private func sameDocument(_ a: URL, _ b: URL) -> Bool {
        var x = URLComponents(url: a, resolvingAgainstBaseURL: false), y = URLComponents(url: b, resolvingAgainstBaseURL: false)
        x?.fragment = nil; y?.fragment = nil
        return x?.url == y?.url
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, preferences: WKWebpagePreferences) async -> (WKNavigationActionPolicy, WKWebpagePreferences) {
        guard let url = action.request.url, let page = pageURL else { return (.cancel, preferences) }
        let mainFrame = action.targetFrame?.isMainFrame ?? false
        let click = action.navigationType == .linkActivated
        if url == page && !click && mainFrame { return (.allow, preferences) }  // the page itself
        if mainFrame, sameDocument(url, page), url.fragment != nil { return (.allow, preferences) }  // a link within the page
        if action.shouldPerformDownload { return (.cancel, preferences) }
        let s = url.scheme?.lowercased() ?? ""
        if (s == "http" || s == "https") && (mainFrame || action.targetFrame == nil) {
            onLink(url)
        } else if s == "artifact" && mainFrame && click {  // another artifact: only on a click, never a script's own
            onLink(url)
        }
        return (.cancel, preferences)
    }

    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse) async -> WKNavigationResponsePolicy {
        response.canShowMIMEType ? .allow : .cancel
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard webView === self.webView else { return }
        loaded = true
        pushTheme()
        // drawn: two animation frames after it loaded
        webView.evaluateJavaScript("new Promise(function(r){requestAnimationFrame(function(){requestAnimationFrame(function(){r(true)})})})") { [weak self] _, _ in
            self?.reveal()
        }
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(700))
            self?.reveal()
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) { reveal() }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) { reveal() }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        guard webView === self.webView else { return }
        stopped = true
    }

    // MARK: UI: no windows, dialogs, file pickers or permissions

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let u = action.request.url, ["http", "https"].contains(u.scheme?.lowercased() ?? "") { onLink(u) }
        return nil
    }

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo) async {}
    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo) async -> Bool { false }
    func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String, defaultText: String?, initiatedByFrame frame: WKFrameInfo) async -> String? { nil }
    func webView(_ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters, initiatedByFrame frame: WKFrameInfo) async -> [URL]? { nil }
    func webView(_ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin, initiatedByFrame frame: WKFrameInfo,
                 type: WKMediaCaptureType, decisionHandler: @escaping @MainActor (WKPermissionDecision) -> Void) {
        decisionHandler(.deny)
    }
}

/// Script message handlers are retained by the content controller: this breaks the cycle.
final class WeakHandler: NSObject, WKScriptMessageHandler {
    weak var target: (any WKScriptMessageHandler)?
    init(_ t: any WKScriptMessageHandler) { target = t }
    func userContentController(_ ucc: WKUserContentController, didReceive message: WKScriptMessage) {
        target?.userContentController(ucc, didReceive: message)
    }
}

/// The sandboxed page in SwiftUI: the controller's host view, the page swapped inside it.
struct SandboxView: NSViewRepresentable {
    let controller: SandboxController
    let source: String
    let kind: String
    let canvas: Bool
    @Environment(\.colorScheme) private var colorScheme

    func makeNSView(context: Context) -> NSView {
        let v = controller.host
        v.removeFromSuperview()
        controller.theme = Sandbox.theme(dark: colorScheme == .dark)
        controller.show(source, kind: kind, canvas: canvas)
        return v
    }

    func updateNSView(_ v: NSView, context: Context) {
        controller.setTheme(Sandbox.theme(dark: colorScheme == .dark))
        controller.show(source, kind: kind, canvas: canvas)
    }

    static func dismantleNSView(_ v: NSView, coordinator: ()) {}
}
