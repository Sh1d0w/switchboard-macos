import AppKit
import SwiftUI

/// The viewers' windows: one per chat and kind (Watch on a resource row opens or brings it
/// forward). A window watches only while it's shown and not minimised; closing it hands back
/// control and ends the stream.
@MainActor
enum ScreenViewerWindows {
    private static var open: [String: (NSWindow, ScreenStream, Delegate)] = [:]

    static func show(threadID: String, kind: String, store: AppStore) {
        let key = "\(threadID)/\(kind)"
        if let (w, s, _) = open[key] {
            w.makeKeyAndOrderFront(nil)
            if !s.active { s.active = true }
            return
        }
        let stream = ScreenStream(threadID: threadID, kind: kind)
        let browser = kind == "browser"
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: browser ? 1180 : 440, height: browser ? 780 : 860),
                         styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        w.minSize = NSSize(width: browser ? 640 : 300, height: 360)
        w.contentView = NSHostingView(rootView: ScreenViewer(stream: stream).environment(store).tint(.sbAccent))
        w.title = (browser ? "Browser · " : "Android device · ") + store.chatTitle(threadID)
        w.identifier = NSUserInterfaceItemIdentifier(browser ? "browserViewer" : "deviceViewer")
        w.center()
        let d = Delegate(key: key, stream: stream)
        w.delegate = d
        open[key] = (w, stream, d)
        w.makeKeyAndOrderFront(nil)
        stream.active = true
    }

    /// (a viewer closes) its stream ends, control is handed back
    fileprivate static func closed(_ key: String) { open[key] = nil }

    final class Delegate: NSObject, NSWindowDelegate {
        let key: String
        let stream: ScreenStream
        init(key: String, stream: ScreenStream) { self.key = key; self.stream = stream }
        func windowWillClose(_ notification: Notification) {
            MainActor.assumeIsolated {
                stream.control.handBack()
                stream.active = false
                ScreenViewerWindows.closed(key)
            }
        }
        func windowDidMiniaturize(_ notification: Notification) {
            MainActor.assumeIsolated {
                stream.control.handBack("you hid the browser's window")
                stream.active = false
            }
        }
        func windowDidDeminiaturize(_ notification: Notification) {
            MainActor.assumeIsolated { stream.active = true }
        }
        func windowDidResignKey(_ notification: Notification) {
            MainActor.assumeIsolated { stream.control.releaseHeld() }
        }
    }
}

extension AppStore {
    func chatTitle(_ id: String) -> String {
        guard let t = threads[id] else { return "A chat" }
        let l = chatLabel(t)
        return l.isEmpty ? "A chat" : l
    }
}

/// A chat's live screen: its browser's page (or its Android device's screen), view only until the
/// user takes control of a browser's page. The head says whose and which, and who watches; a
/// browser's address line comes from the server's M record, never from the page's pixels; the
/// picture fits the window (never past 2×), the agent's last click ringed on it; beside a
/// browser's page its action log; the foot says what the stream does, with Stop.
struct ScreenViewer: View {
    @Environment(AppStore.self) private var store
    let stream: ScreenStream
    @State private var stopping = false
    @State private var addressError = ""
    @State private var goText = ""
    @State private var dialogAnswer = ""
    @State private var pinned = true
    @FocusState private var goFocused: Bool

    private var browser: Bool { stream.kind == "browser" }
    private var ctl: BrowserControl { stream.control }
    private var res: JSON? { store.res.chat(stream.threadID, tree: false, store: store).first { $0["kind"].string == stream.kind } }
    private var detail: JSON { res?["detail"] ?? .null }
    private var running: Bool { res?["state"].string == "running" }
    private var meta: JSON { stream.meta }
    private var viewers: Int { stream.state == "live" ? stream.viewers : detail["viewers"].int }
    private var inControl: Bool { browser && ctl.on }
    private var canControl: Bool {
        guard browser, let mid = res?["machine_id"].string, let m = store.machines.first(where: { $0.id == mid }) else { return false }
        return m.raw["capability"]["browser"]["control"].bool
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            head
            if inControl { controlBar }
            if browser { addressBar; controlLine }
            HStack(alignment: .top, spacing: 10) {
                picture
                if browser { actionLog.frame(width: 300) }
            }
            foot
        }
        .padding(14)
        .frame(minWidth: browser ? 640 : 300, minHeight: 360)
        .background(Color(nsColor: .windowBackgroundColor))
        .onChange(of: running) { _, on in
            // (one that wasn't running when the view opened, or ended, is watched once it runs)
            if on && (stream.state == "error" || stream.state == "ended") && stream.active { stream.restart() }
        }
        .onKeyPress(.escape) {
            if inControl { return .ignored }
            NSApp.keyWindow?.performClose(nil)
            return .handled
        }
    }

    // MARK: Head

    private var head: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: Res.kindIcon(stream.kind)).font(.title3).foregroundStyle(.tint)
                .frame(width: 32, height: 32).background(Color.sbAccent.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
            VStack(alignment: .leading, spacing: 2) {
                Button { openChat() } label: {
                    Text(store.chatTitle(stream.threadID)).font(.headline).lineLimit(1)
                }
                .buttonStyle(.plain).help("Open the chat").accessibilityIdentifier("deviceViewerTitle")
                Text(whatLine).font(.callout).foregroundStyle(.secondary).lineLimit(1).accessibilityIdentifier("deviceViewerWhat")
            }
            Spacer()
            if viewers > 0 {
                Label(Res.watchingWord(viewers), systemImage: "eye").font(.callout).foregroundStyle(.secondary)
                    .accessibilityIdentifier("deviceViewerViewers")
            }
        }
    }

    private var whatLine: String {
        let which = browser
            ? [Res.chromeWord(meta["chrome"].string.isEmpty ? detail["chrome"].string : meta["chrome"].string), Res.browserWhat(detail)].filter { !$0.isEmpty }.joined(separator: " · ")
            : (Res.deviceTitle(detail).isEmpty ? Res.kindName("android") : Res.deviceTitle(detail))
        let m = res?["machine"].string ?? ""
        return [which, m.isEmpty ? "" : "on \(m)"].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    // MARK: In control

    private var controlBar: some View {
        HStack(spacing: 10) {
            Image(systemName: "cursorarrow.click").foregroundStyle(.orange)
            Text("You're in control").fontWeight(.semibold)
            Text(ctl.error.isEmpty ? "What you type goes to this page and to this chat's agent." : ctl.error)
                .foregroundStyle(ctl.error.isEmpty ? Color.primary : .orange).lineLimit(1)
                .accessibilityIdentifier("browserControlNote")
            Spacer()
            Button { ctl.pasteClipboard() } label: { Label("Paste", systemImage: "doc.on.clipboard") }
                .buttonStyle(.borderless)
                .help("Sends your clipboard's text to the page (16 KB at most). ⌘V does too.")
                .accessibilityIdentifier("browserPaste")
            Button { ctl.handBack() } label: { Label("Hand back", systemImage: "arrow.uturn.backward") }
                .buttonStyle(.borderedProminent).tint(.orange)
                .accessibilityIdentifier("browserHandBack")
        }
        .font(.callout)
        .padding(.horizontal, 12).padding(.vertical, 7)
        .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.orange.opacity(0.55)))
        .accessibilityIdentifier("browserControlBar")
    }

    /// "https://accounts.example.com" and the rest: in control the host shows whole.
    static func urlParts(_ u: String) -> (String, String) {
        guard let r = u.range(of: "^[a-zA-Z][a-zA-Z0-9+.-]*://[^/?#]*", options: .regularExpression) else { return (u, "") }
        return (String(u[r]), String(u[r.upperBound...]))
    }

    private var addressBar: some View {
        let url = meta["url"].string
        let tabs = meta["tabs"].int
        return HStack(spacing: 8) {
            if inControl {
                Button { ctl.nav("back") } label: { Image(systemName: "chevron.left") }.help("Back").accessibilityIdentifier("browserBack")
                Button { ctl.nav("forward") } label: { Image(systemName: "chevron.right") }.help("Forward").accessibilityIdentifier("browserForward")
                Button { ctl.nav("reload") } label: { Image(systemName: "arrow.clockwise") }.help("Reload").accessibilityIdentifier("browserReload")
                TextField("Go to an address", text: $goText)
                    .textFieldStyle(.roundedBorder).frame(maxWidth: 360)
                    .focused($goFocused)
                    .onChange(of: goText) { addressError = "" }
                    .onSubmit {
                        let why = ctl.go(goText)
                        addressError = why
                        if why.isEmpty { goText = ""; goFocused = false; ScreenPictureView.focusCurrent() }
                    }
                    .onExitCommand { goText = ""; addressError = ""; goFocused = false; ScreenPictureView.focusCurrent() }
                    .accessibilityIdentifier("browserGo")
            }
            Image(systemName: url.hasPrefix("https://") ? "lock.fill" : "globe").font(.caption).foregroundStyle(.secondary)
            if inControl && !url.isEmpty {
                Text(Self.urlParts(url).0).fontWeight(.semibold).lineLimit(1).fixedSize().accessibilityIdentifier("browserUrlHost")
            }
            Text(inControl ? Self.urlParts(url).1 : !url.isEmpty ? url : stream.state == "live" ? "No page yet" : "")
                .foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
                .textSelection(.enabled)
                .accessibilityIdentifier("browserUrl")
            if !inControl && !meta["title"].string.isEmpty {
                Divider().frame(height: 16)
                Text(meta["title"].string).lineLimit(1).accessibilityIdentifier("browserTitle")
            }
            Spacer(minLength: 0)
            if tabs > 1 {
                Label("\(tabs) tabs", systemImage: "macwindow").font(.caption).foregroundStyle(.secondary).accessibilityIdentifier("browserTabs")
            }
        }
        .buttonStyle(.borderless)
        .font(.callout)
        .padding(.horizontal, inControl ? 6 : 12).frame(height: 34)
        .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(inControl ? Color.orange.opacity(0.55) : Color.secondary.opacity(0.25)))
        .accessibilityIdentifier("browserAddress")
    }

    @ViewBuilder private var controlLine: some View {
        let t = inControl ? addressError
            : !ctl.error.isEmpty ? ctl.error
            : !ctl.ended.isEmpty && ctl.ended != "you handed it back" ? "You're no longer in control: \(ctl.ended)." : ""
        if !t.isEmpty {
            Text(t).font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("browserControlLine")
        }
    }

    // MARK: The picture

    private var picture: some View {
        GeometryReader { geo in
            let fw = Double(meta["width"].int > 0 ? meta["width"].int : stream.image?.width ?? 0)
            let fh = Double(meta["height"].int > 0 ? meta["height"].int : stream.image?.height ?? 0)
            let rect = ScreenPictureView.fit(CGSize(width: stream.image?.width ?? 0, height: stream.image?.height ?? 0), in: geo.size)
            ZStack(alignment: .topLeading) {
                ScreenPictureRep(stream: stream)
                    .opacity(stream.state == "live" || stream.state == "connecting" ? 1 : 0.45)
                    .accessibilityLabel(inControl ? "The browser's page, live: you're in control"
                                        : browser ? "The browser's page, live, view only" : "The Android device's screen, live, view only")
                if rect.width > 0 {
                    RoundedRectangle(cornerRadius: 4).strokeBorder(inControl ? Color.orange : Color.secondary.opacity(0.3), lineWidth: inControl ? 2 : 1)
                        .frame(width: rect.width + 4, height: rect.height + 4)
                        .offset(x: rect.minX - 2, y: rect.minY - 2)
                        .allowsHitTesting(false)
                }
                if browser, let c = stream.lastClick, fw > 0, fh > 0, rect.width > 0, stream.state == "live" {
                    let tone = c.by == "you" || c.by == "user" ? Color.sbBlue : Color.sbAccent
                    ZStack {
                        Circle().strokeBorder(tone, lineWidth: 2)
                        Circle().fill(tone).frame(width: 6, height: 6)
                    }
                    .frame(width: 26, height: 26)
                    .offset(x: rect.minX + c.x * rect.width / fw - 13, y: rect.minY + c.y * rect.height / fh - 13)
                    .allowsHitTesting(false)
                    .accessibilityIdentifier("browserClickRing")
                }
                Group {
                    if browser, meta["dialog"].exists, stream.state == "live" { pageDialog(meta["dialog"]) }
                    if stream.image == nil && ["connecting", "reconnecting", "live"].contains(stream.state) { ProgressView().controlSize(.small) }
                    if stream.state == "error" || stream.state == "ended" { notice }
                }
                .frame(width: geo.size.width, height: geo.size.height)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func pageDialog(_ d: JSON) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("The page asks").font(.headline)
            Text(d["text"].string).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("browserDialogText")
            if inControl && d["type"].string == "prompt" {
                TextField("", text: $dialogAnswer).textFieldStyle(.roundedBorder)
                    .onSubmit { ctl.answerDialog(accept: true, text: dialogAnswer); dialogAnswer = "" }
            }
            if !inControl {
                Text("The page waits for an answer: the agent gives it, or you once you take control.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else {
                HStack {
                    Spacer()
                    if d["type"].string != "alert" {
                        Button("Cancel") { ctl.answerDialog(accept: false); dialogAnswer = ""; ScreenPictureView.focusCurrent() }
                    }
                    Button(d["type"].string == "beforeunload" ? "Leave" : "OK") {
                        ctl.answerDialog(accept: true, text: d["type"].string == "prompt" ? dialogAnswer : "")
                        dialogAnswer = ""
                        ScreenPictureView.focusCurrent()
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
        }
        .padding(14)
        .frame(width: 380)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.secondary.opacity(0.3)))
        .accessibilityIdentifier("browserDialog")
    }

    private var notice: some View {
        VStack(spacing: 10) {
            Image(systemName: stream.state == "ended" && stream.endedBy != "error" ? "stop.circle" : stream.status == 429 ? "eye" : "exclamationmark.triangle")
                .font(.title2).foregroundStyle(.secondary)
            Text(stateWords).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("deviceViewerNoticeText")
            if !(stream.status == 409 || stream.status == 404) && (stream.state == "error" || running) {
                Button { stream.restart() } label: { Label("Watch again", systemImage: "arrow.clockwise") }
                    .accessibilityIdentifier("deviceViewerAgain")
            }
        }
        .padding(16)
        .frame(maxWidth: 340)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))  // (over the faded last picture)
        .accessibilityIdentifier("deviceViewerNotice")
    }

    private var stateWords: String {
        switch stream.state {
        case "connecting": return "Connecting…"
        case "reconnecting": return "Reconnecting…"
        case "live": return stream.image != nil ? "Live · view only" : "Live · waiting for the first picture"
        case "ended", "error": return stream.message
        default: return "Paused while the window is hidden"
        }
    }

    // MARK: The action log

    private var actionLog: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "list.bullet").font(.caption).foregroundStyle(.secondary)
                Text("Actions").fontWeight(.semibold)
                Spacer()
                Text(stream.state != "live" ? "" : inControl ? "you're in control" : ctl.other ? "a viewer is in control" : "watching")
                    .font(.caption).foregroundStyle(.secondary).accessibilityIdentifier("browserActionsMode")
            }
            if stream.actions.isEmpty {
                Text("The agent's navigations, clicks and typing show here. Typed text never does.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("browserActionsEmpty")
                Spacer()
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 6) {
                            ForEach(stream.actions) { a in actionRow(a).id(a.id) }
                        }
                        .padding(.trailing, 6)
                    }
                    .onChange(of: stream.actions.last?.id) { _, id in
                        if pinned, let id { proxy.scrollTo(id, anchor: .bottom) }
                    }
                    .onAppear { if let id = stream.actions.last?.id { proxy.scrollTo(id, anchor: .bottom) } }
                }
                .accessibilityIdentifier("browserActionList")
            }
        }
        .padding(10)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.secondary.opacity(0.2)))
        .accessibilityIdentifier("browserActions")
    }

    private func actionRow(_ a: ScreenAction) -> some View {
        let mine = a.by == "you" || a.by == "user"
        return HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: Res.actionIcon(a.kind)).font(.caption)
                .foregroundStyle(mine ? Color.sbBlue : a.kind == "blocked" ? Color.orange : Color.secondary)
                .frame(width: 14)
            Text(a.t > 0 ? Self.clock.string(from: Date(timeIntervalSince1970: Double(a.t) / 1000)) : "")
                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            Text(Res.actionWords(kind: a.kind, by: a.by, text: a.text, url: a.url))
                .font(.callout).lineLimit(4).foregroundStyle(mine ? Color.sbBlue : Color.primary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("browserActionText")
        }
    }

    static let clock: DateFormatter = { let f = DateFormatter(); f.dateFormat = "HH:mm:ss"; return f }()

    // MARK: The foot

    private var foot: some View {
        TimelineView(.periodic(from: .now, by: 1)) { ctx in
            HStack(spacing: 10) {
                Circle().fill(lampColor).frame(width: 8, height: 8)
                Text(footWords).font(.callout).accessibilityIdentifier("deviceViewerState")
                if inControl {
                    let left = ctl.idleLeft(at: Int64(ctx.date.timeIntervalSince1970 * 1000))
                    Text(left > 0 && left <= 30 ? String(format: "hands back in 0:%02d without input · ⌃⌥⎋", left)
                         : "hands back after 5 min without input · ⌃⌥⎋")
                        .font(.caption).foregroundStyle(left > 0 && left <= 30 ? Color.orange : Color.secondary)
                        .accessibilityIdentifier("browserControlHint")
                }
                Spacer()
                if browser, !memoryLine.isEmpty {
                    Text(memoryLine).font(.caption.monospacedDigit()).foregroundStyle(.secondary).accessibilityIdentifier("deviceViewerMemory")
                }
                Button("Open chat") { openChat() }.buttonStyle(.borderless).accessibilityIdentifier("deviceViewerOpenChat")
                if canControl && !inControl && running {
                    Button {
                        ctl.take()
                    } label: {
                        HStack(spacing: 5) {
                            if ctl.state == "taking" || ctl.state == "releasing" { ProgressView().controlSize(.mini) }
                            else { Image(systemName: "cursorarrow.click") }
                            Text(ctl.other ? "Another viewer is in control" : "Take control")
                        }
                    }
                    .disabled(ctl.other || ctl.state != "off" || stream.state != "live")
                    .help("Click, scroll and type in the page yourself (a sign-in, a code). The agent waits until you hand it back.")
                    .accessibilityIdentifier("browserTakeControl")
                }
                if running {
                    ArmedButton(title: browser ? "Stop browser" : "Stop device",
                                armed: browser ? "Stop? Its profile stays" : "Stop? The app's state stays",
                                systemImage: "stop.fill") { stop() }
                        .disabled(stopping)
                        .accessibilityIdentifier("deviceViewerStop")
                }
            }
        }
    }

    private var lampColor: Color {
        switch stream.state {
        case "live": return .sbGreen
        case "error": return .sbRed
        default: return .secondary
        }
    }

    private var footWords: String {
        if inControl { return "In control" }
        if stream.state == "ended" { return "Ended" }
        if stream.state == "error" { return stream.status == 0 ? "Disconnected" : "Not watching" }
        return stateWords
    }

    private var memoryLine: String {
        guard let r = res, running else { return "" }
        let used = r["memory"]["used"].int64, lim = r["memory"]["limit"].int64
        return lim > 0 ? Res.bytesOf(used, lim) : used > 0 ? Res.bytes(used) : ""
    }

    private func openChat() {
        if let w = NSApp.windows.first(where: { $0.identifier?.rawValue == "main" || $0.title == "Switchboard" }) { w.makeKeyAndOrderFront(nil) }
        store.openChat(stream.threadID)
    }

    private func stop() {
        guard !stopping else { return }
        stopping = true
        Task {
            do { _ = try await store.api().call("POST", "/threads/\(stream.threadID)/resources/\(stream.kind)/stop") }
            catch { store.toast(error.localizedDescription, error: true) }
            stopping = false
        }
    }
}

// MARK: - The picture and its input

struct ScreenPictureRep: NSViewRepresentable {
    let stream: ScreenStream
    func makeNSView(context: Context) -> ScreenPictureView { ScreenPictureView(stream: stream) }
    func updateNSView(_ v: ScreenPictureView, context: Context) {
        v.image = stream.image
        v.taking = stream.kind == "browser" && stream.control.on
    }
}

/// The picture, fitted (never past 2×); while this app holds control of a browser's page, it
/// takes the pointer, wheel and keys and sends them in the frame's pixels. Otherwise nothing
/// here is sent anywhere.
final class ScreenPictureView: NSView {
    let stream: ScreenStream
    private let pic = CALayer()
    private var tracking: NSTrackingArea?
    private static weak var current: ScreenPictureView?

    var image: CGImage? { didSet { if image !== oldValue { pic.contents = image; needsLayout = true } } }
    var taking = false {
        didSet {
            guard taking != oldValue else { return }
            if taking { Self.current = self; window?.makeFirstResponder(self) }
            else if window?.firstResponder === self { window?.makeFirstResponder(nil) }
            window?.invalidateCursorRects(for: self)
        }
    }

    init(stream: ScreenStream) {
        self.stream = stream
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = true
        pic.contentsGravity = .resize
        pic.magnificationFilter = .linear
        pic.minificationFilter = .trilinear
        pic.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
        layer?.addSublayer(pic)
    }
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { taking }

    static func focusCurrent() {
        if let v = current, v.taking { v.window?.makeFirstResponder(v) }
    }

    /// Where a picture of this size is drawn in `bounds`: fitted, centred, at most 2×.
    static func fit(_ size: CGSize, in bounds: CGSize) -> CGRect {
        guard size.width > 0, size.height > 0, bounds.width > 0, bounds.height > 0 else { return .zero }
        let s = min(2, min(bounds.width / size.width, bounds.height / size.height))
        let w = size.width * s, h = size.height * s
        return CGRect(x: (bounds.width - w) / 2, y: (bounds.height - h) / 2, width: w, height: h)
    }

    private var rect: CGRect {
        guard let img = image else { return .zero }
        return Self.fit(CGSize(width: img.width, height: img.height), in: bounds.size)
    }

    override func layout() {
        super.layout()
        pic.frame = rect
        pic.contentsScale = window?.backingScaleFactor ?? 2
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let t = tracking { removeTrackingArea(t) }
        let t = NSTrackingArea(rect: bounds, options: [.mouseMoved, .activeInKeyWindow, .inVisibleRect, .cursorUpdate], owner: self)
        addTrackingArea(t)
        tracking = t
    }

    override func cursorUpdate(with event: NSEvent) {
        if taking { NSCursor.arrow.set() } else { super.cursorUpdate(with: event) }
    }

    /// A point in the view as the frame's pixels (the M's width × height), clamped to it.
    private func framePoint(_ e: NSEvent) -> (Double, Double)? {
        let r = rect
        guard r.width > 0 else { return nil }
        let p = convert(e.locationInWindow, from: nil)
        let fw = Double(stream.meta["width"].int > 0 ? stream.meta["width"].int : image?.width ?? 0)
        let fh = Double(stream.meta["height"].int > 0 ? stream.meta["height"].int : image?.height ?? 0)
        guard fw > 0, fh > 0 else { return nil }
        let x = min(fw - 1, max(0, (p.x - r.minX) * fw / r.width))
        let y = min(fh - 1, max(0, (p.y - r.minY) * fh / r.height))
        return ((x * 10).rounded() / 10, (y * 10).rounded() / 10)
    }

    private func inside(_ e: NSEvent) -> Bool { rect.contains(convert(e.locationInWindow, from: nil)) }
    private var ctl: BrowserControl { stream.control }

    private func press(_ e: NSEvent, down: Bool, button: String) {
        guard taking, let (x, y) = framePoint(e) else { return }
        if down {
            guard inside(e) else { return }
            window?.makeFirstResponder(self)
        }
        ctl.button(down: down, x, y, button: button, count: max(1, e.clickCount), mods: BrowserControl.mods(e.modifierFlags))
    }

    override func mouseDown(with e: NSEvent) { taking ? press(e, down: true, button: "left") : super.mouseDown(with: e) }
    override func mouseUp(with e: NSEvent) { taking ? press(e, down: false, button: "left") : super.mouseUp(with: e) }
    override func rightMouseDown(with e: NSEvent) { taking ? press(e, down: true, button: "right") : super.rightMouseDown(with: e) }
    override func rightMouseUp(with e: NSEvent) { taking ? press(e, down: false, button: "right") : super.rightMouseUp(with: e) }
    override func otherMouseDown(with e: NSEvent) { taking ? press(e, down: true, button: "middle") : super.otherMouseDown(with: e) }
    override func otherMouseUp(with e: NSEvent) { taking ? press(e, down: false, button: "middle") : super.otherMouseUp(with: e) }

    override func mouseMoved(with e: NSEvent) { pointer(e) }
    override func mouseDragged(with e: NSEvent) { pointer(e) }
    override func rightMouseDragged(with e: NSEvent) { pointer(e) }
    override func otherMouseDragged(with e: NSEvent) { pointer(e) }
    private func pointer(_ e: NSEvent) {
        guard taking, (inside(e) || !ctl.buttons.isEmpty), let (x, y) = framePoint(e) else { return }
        ctl.move(x, y, mods: BrowserControl.mods(e.modifierFlags))
    }

    override func scrollWheel(with e: NSEvent) {
        guard taking, inside(e), let (x, y) = framePoint(e) else { return super.scrollWheel(with: e) }
        let css = Double(stream.meta["css_width"].int > 0 ? stream.meta["css_width"].int : stream.meta["width"].int)
        let perPt = rect.width > 0 && css > 0 ? css / rect.width : 1
        let dx, dy: Double
        if e.hasPreciseScrollingDeltas {
            dx = -e.scrollingDeltaX * perPt; dy = -e.scrollingDeltaY * perPt
        } else {
            dx = -e.scrollingDeltaX * 100; dy = -e.scrollingDeltaY * 100
        }
        ctl.wheel(x, y, dx: dx.rounded(), dy: dy.rounded(), mods: BrowserControl.mods(e.modifierFlags))
    }

    // MARK: Keys

    override func keyDown(with e: NSEvent) {
        guard taking else { return super.keyDown(with: e) }
        // the app's own hand back (⌃⌥⎋): never sent to the page
        if e.keyCode == 0x35 && e.modifierFlags.contains(.control) && e.modifierFlags.contains(.option) { ctl.handBack(); return }
        send(e, down: true)
    }

    override func keyUp(with e: NSEvent) {
        guard taking else { return super.keyUp(with: e) }
        let code = BrowserControl.code(keyCode: e.keyCode)
        if !code.isEmpty { ctl.key(down: false, code: code, key: "", mods: BrowserControl.mods(e.modifierFlags), isRepeat: false) }
    }

    override func flagsChanged(with e: NSEvent) {
        guard taking else { return super.flagsChanged(with: e) }
        let code: String = switch e.keyCode {
        case 0x37: "ControlLeft"; case 0x36: "ControlRight"  // (⌘ is sent as Ctrl: the page runs on Linux)
        default: BrowserControl.code(keyCode: e.keyCode)
        }
        guard !code.isEmpty else { return }
        let down = !ctl.keys.contains(code)
        ctl.key(down: down, code: code, key: "", mods: BrowserControl.mods(e.modifierFlags), isRepeat: false)
    }

    /// ⌘ shortcuts: ⌘V pastes; the app's own (close, quit, hide, minimise, settings) stay the
    /// app's; the rest go to the page as Ctrl's (⌘A selects all there, ⌘Z undoes).
    override func performKeyEquivalent(with e: NSEvent) -> Bool {
        // (⌃⌥⎋ comes here first, as a key equivalent: the app's hand back, wherever the focus is in this window)
        if taking, e.keyCode == 0x35, e.modifierFlags.contains(.control), e.modifierFlags.contains(.option), window?.isKeyWindow == true {
            ctl.handBack()
            return true
        }
        guard taking, window?.firstResponder === self, e.modifierFlags.contains(.command) else { return super.performKeyEquivalent(with: e) }
        let ch = (e.charactersIgnoringModifiers ?? "").lowercased()
        if ch == "v" && !e.modifierFlags.contains(.option) { ctl.pasteClipboard(); return true }
        if ["w", "q", "h", "m", ",", "`"].contains(ch) { return super.performKeyEquivalent(with: e) }
        send(e, down: true)
        let code = BrowserControl.code(keyCode: e.keyCode)
        if !code.isEmpty { ctl.key(down: false, code: code, key: "", mods: BrowserControl.mods(e.modifierFlags), isRepeat: false) }
        return true
    }

    private func send(_ e: NSEvent, down: Bool) {
        switch BrowserControl.keyOut(keyCode: e.keyCode, characters: e.characters ?? "",
                                     ignoringModifiers: e.charactersIgnoringModifiers ?? "", flags: e.modifierFlags) {
        case .key(let code, let key):
            ctl.key(down: down, code: code, key: key, mods: BrowserControl.mods(e.modifierFlags), isRepeat: e.isARepeat)
        case .text(let t):
            ctl.text(t)
        case .none: break
        }
    }
}
