import AppKit
import Foundation

// The live screen of a chat's browser (or Android device), and taking control of a browser's page
// (switchboard-core: client-contract.md, "The live screen", "The browser's live view", "Take
// control"; RES-018, RES-019). A port of the desktop's DeviceScreen and BrowserControl.

// MARK: - The stream's records

/// The records of `GET /threads/{id}/resources/{kind}/screen`, from its bytes as they come: a
/// type byte, a 4-byte big-endian length, the payload.
struct ScreenRecords {
    struct Record: Equatable { var type: UInt8; var payload: Data }
    static let maxRecord = 16 << 20  // (a frame is under 1 MB; more means a broken stream)

    private var head = [UInt8]()
    private var want = -1
    private var payload = Data()
    private(set) var broken = false

    /// One byte: the record it completes, if any. Once a length is past maxRecord the stream is
    /// broken (`broken`) and nothing more comes.
    mutating func push(_ b: UInt8) -> Record? {
        if broken { return nil }
        if want < 0 {
            head.append(b)
            guard head.count == 5 else { return nil }
            let n = Int(head[1]) << 24 | Int(head[2]) << 16 | Int(head[3]) << 8 | Int(head[4])
            if n > Self.maxRecord { broken = true; return nil }
            want = n
            payload = Data(); payload.reserveCapacity(n)
            if n == 0 { return finish() }
            return nil
        }
        payload.append(b)
        return payload.count == want ? finish() : nil
    }

    mutating func feed(_ bytes: Data) -> [Record] {
        var out = [Record]()
        for b in bytes { if let r = push(b) { out.append(r) } }
        return out
    }

    private mutating func finish() -> Record {
        let r = Record(type: head[0], payload: payload)
        head.removeAll(keepingCapacity: true); want = -1; payload = Data()
        return r
    }

    /// A record as the server writes it (tests, the stub).
    static func encode(_ type: Character, _ payload: Data) -> Data {
        var d = Data([type.asciiValue ?? 0])
        let n = UInt32(payload.count).bigEndian
        withUnsafeBytes(of: n) { d.append(contentsOf: $0) }
        d.append(payload)
        return d
    }
}

// MARK: - The action log

/// One line of a browser's action log (an `A` record): the page's own words, plain text only.
struct ScreenAction: Identifiable, Equatable {
    var id = 0
    var t: Int64 = 0
    var kind = "", by = "", text = "", url = ""
    var x: Double = -1, y: Double = -1
    var hasPoint: Bool { x >= 0 && y >= 0 }
    static let maxText = 400  // (the server clips at 200 and 300; past it, not the server's)

    /// A record's action; nil when it isn't a JSON object. Fields of other types are dropped.
    static func parse(_ payload: Data) -> ScreenAction? {
        guard let j = try? JSON(data: payload), case .object(let o) = j else { return nil }
        func str(_ k: String, _ max: Int) -> String { if case .string(let s)? = o[k] { return clean(s, max) } else { return "" } }
        func num(_ k: String) -> Double? { if case .number(let n)? = o[k] { return n } else { return nil } }
        var a = ScreenAction()
        a.t = Int64(num("t") ?? 0)
        a.kind = str("kind", 40); a.by = str("by", 20); a.text = str("text", maxText); a.url = str("url", maxText)
        if let x = num("x"), let y = num("y"), x >= 0, y >= 0 { a.x = x; a.y = y }
        return a
    }

    /// Without control characters (a newline becomes a space), at most `max` characters.
    static func clean(_ s: String, _ max: Int) -> String {
        var out = String.UnicodeScalarView()
        for u in s.unicodeScalars {
            if u == "\n" || u == "\t" || u == "\r" { out.append(" "); continue }
            if u.properties.generalCategory == .control || u.properties.generalCategory == .format && u.value != 0x200D { continue }
            out.append(u)
        }
        let t = String(out)
        return t.count > max ? String(t.prefix(max - 1)) + "…" : t
    }
}

extension Res {
    /// A screen stream's end, in a sentence (Res.screenEndWords).
    static func screenEndWords(_ reason: String, by: String, kind: String) -> String {
        let stop = ["idle", "user", "agent", "chat", "machine"].contains(by)
        var r = reason.trimmingCharacters(in: .whitespaces)
        while r.hasSuffix(".") { r.removeLast() }
        let b = kind == "browser"
        if r.isEmpty { return stop ? (b ? "The browser stopped." : "The device stopped.") : "The screen's stream ended." }
        let said = b ? "the browser stopped" : "the device stopped"
        if stop && !r.lowercased().hasPrefix(said) { return (b ? "The browser stopped: " : "The device stopped: ") + r + "." }
        return cap(r) + "."
    }

    /// An action-log line's symbol by its kind (a newer kind: a generic one).
    static func actionIcon(_ kind: String) -> String {
        ["navigate": "globe", "click": "cursorarrow.click", "type": "character.cursor.ibeam", "key": "keyboard",
         "scroll": "arrow.up.arrow.down", "script": "chevron.left.forwardslash.chevron.right", "shot": "camera",
         "tab": "macwindow", "dialog": "text.bubble", "download": "arrow.down.circle", "blocked": "nosign",
         "more": "ellipsis"][kind] ?? "smallcircle.filled.circle"
    }

    /// An action-log line: the server's text as it comes, "You …" / "A viewer …" for the user's.
    static func actionWords(kind: String, by: String, text: String, url: String) -> String {
        var w = text
        if w.isEmpty {
            switch kind {
            case "navigate": w = url.isEmpty ? "went to a page" : "went to \(url)"
            case "click": w = "clicked"
            case "type": w = "typed"
            case "key": w = "pressed a key"
            case "scroll": w = "scrolled"
            case "script": w = "ran a script"
            case "shot": w = "took a screenshot"
            case "tab": w = "switched tabs"
            case "dialog": w = "the page showed a dialog"
            case "download": w = "started a download"
            case "blocked": w = "blocked a host"
            case "more": w = "…and more"
            default: w = url.isEmpty ? kind : url
            }
        }
        return by == "you" ? "You \(w)" : by == "user" ? "A viewer \(w)" : w
    }

    /// Why a screen couldn't be opened, by the status before the stream.
    static func screenRefusal(_ status: Int, _ serverError: String, kind: String) -> String {
        func sentence(_ s: String) -> String {
            let t = s.trimmingCharacters(in: .whitespaces)
            if t.isEmpty { return t }
            let c = cap(t)
            return c.hasSuffix(".") || c.hasSuffix("!") || c.hasSuffix("?") ? c : c + "."
        }
        if kind == "browser" {
            switch status {
            case 404: return "This chat has no browser now."
            case 409: return "The browser isn't running. The agent starts it when it opens a page."
            case 503: return sentence(serverError.isEmpty ? "the browser's machine isn't answering" : serverError)
            default: break
            }
        }
        switch status {
        case 404: return "This chat has no Android device now."
        case 409: return "The device isn't running. The agent starts it when it needs it."
        case 429: return sentence(serverError.isEmpty ? "4 are watching already" : serverError)
        case 503: return sentence(serverError.isEmpty ? "the device's machine isn't answering" : serverError)
        case 426: return "This app and the server can't work together until one of them is updated."
        default: return sentence(serverError.isEmpty ? "couldn't open the screen (HTTP \(status))" : serverError)
        }
    }
}

// MARK: - Take control

/// This app's hold on a chat's browser page. Nothing is sent unless this app holds control: every
/// input call is a no-op otherwise. The token lives in memory only. Input goes as messages
/// `{control, seq, m, events}`, one at a time, at most one every 33 ms, pointer moves (and wheel
/// turns) merged to the last; `m` the n of the picture shown, coordinates in its frame's pixels.
@MainActor @Observable
final class BrowserControl {
    /// (route "control" or "input", body) → (HTTP status, 0 when the server wasn't reached; the answer)
    typealias Sender = (String, JSON) async -> (Int, JSON)

    static let eventsMax = 64, textMax = 16 << 10, gapMs: Int64 = 33, idleFull = 300, urlMax = 4 << 10
    static let messageMax = 128 << 10
    static let goneMs: Int64 = 10_000
    enum Mods { static let alt = 1, ctrl = 2, meta = 4, shift = 8 }

    /// off (not this app's), taking, on (this app holds it), releasing
    private(set) var state = "off"
    private(set) var held = false
    private(set) var error = ""
    /// why this app's control ended ("you handed it back", "5 minutes without input"…), until taken again
    private(set) var ended = ""
    private(set) var idle = 0
    private(set) var idleAt: Int64 = 0

    @ObservationIgnored var send: Sender?
    @ObservationIgnored private(set) var token = ""
    @ObservationIgnored private(set) var viewer = ""
    @ObservationIgnored private var n: Int64 = -1
    @ObservationIgnored private var seq: Int64 = 0
    @ObservationIgnored private var cYou = false
    @ObservationIgnored private var hold = 0
    @ObservationIgnored private var takes = 0
    @ObservationIgnored private var takenAt: Int64 = 0
    @ObservationIgnored var goneAt: Int64 = 0
    @ObservationIgnored private var queue: [JSON] = []
    @ObservationIgnored private var inFlight = false
    @ObservationIgnored private var lastSent: Int64 = 0
    @ObservationIgnored private var flushTask: Task<Void, Never>?
    @ObservationIgnored private(set) var keys = Set<String>()
    @ObservationIgnored private(set) var buttons: [String: CGPoint] = [:]
    @ObservationIgnored private var at = CGPoint(x: -1, y: -1)
    @ObservationIgnored private var atMods = 0
    /// (tests) the messages as sent, oldest first
    @ObservationIgnored var sentForTests: [JSON] = []
    @ObservationIgnored var now: () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1000) }

    var on: Bool { state == "on" }
    /// this app's hold: on, or being taken again after a reconnect (input waits for it)
    var holding: Bool { !token.isEmpty && (on || state == "taking") }
    /// another viewer holds it
    var other: Bool { held && !cYou && state != "on" }
    func idleLeft(at t: Int64) -> Int { on ? max(0, idle - Int((t - idleAt) / 1000)) : 0 }

    private func control(_ body: JSON) async -> (Int, JSON) {
        guard let send else { return (0, .null) }
        return await send("control", body)
    }

    func take() {
        guard state == "off" else { return }
        if viewer.isEmpty { error = "Wait for the page's picture, then take control."; return }
        error = ""
        state = "taking"
        takes += 1
        let take = takes
        let body: JSON = ["action": "take", "viewer": .string(viewer)]
        Task {
            let (status, o) = await control(body)
            guard take == takes, state == "taking" else {
                // (the view moved on while the server was taking it: a hold it gave all the same isn't kept)
                if status == 200, !o["control"].string.isEmpty { _ = await control(["action": "release", "control": .string(o["control"].string)]) }
                return
            }
            if status == 200, !o["control"].string.isEmpty {
                token = o["control"].string
                goneAt = 0
                hold += 1
                inFlight = false
                seq = 0
                at = CGPoint(x: -1, y: -1)
                idle = o["idle_s"].exists ? o["idle_s"].int : Self.idleFull
                idleAt = now(); takenAt = idleAt
                held = true; cYou = true
                ended = ""
                queue = []
                state = "on"
                return
            }
            state = "off"
            let e = o["error"].string.trimmingCharacters(in: .whitespaces)
            error = status == 0 ? "The server didn't answer. Try again." : e.isEmpty ? "Couldn't take control (\(status))." : Res.cap(e)
        }
    }

    /// Hand back (the button, ⌃⌥⎋, the window hidden or closed). `why`: said instead of "you
    /// handed it back" when the app does it by itself.
    func handBack(_ why: String = "") {
        if token.isEmpty && state == "taking" { takes += 1; state = "off"; return }
        guard !token.isEmpty, state != "releasing" else { return }
        let t = token
        drop()
        ended = why.isEmpty ? "you handed it back" : why
        error = ""
        state = "releasing"
        Task {
            _ = await control(["action": "release", "control": .string(t)])
            if state == "releasing" { state = "off" }
        }
    }

    private func drop() {
        token = ""
        hold += 1
        goneAt = 0
        takes += 1
        inFlight = false
        queue = []
        keys.removeAll(); buttons.removeAll()
        flushTask?.cancel(); flushTask = nil
        held = false; cYou = false
    }

    private func lost(_ why: String) {
        drop()
        ended = why
        error = ""
        state = "off"
    }

    // MARK: From the live stream

    /// A stream's first M names it; a new one after a reconnect takes control again with the token.
    func setViewer(_ v: String) {
        guard !v.isEmpty, v != viewer else { return }
        viewer = v
        guard !token.isEmpty, state != "releasing" else { return }
        if goneAt > 0 && now() - goneAt > Self.goneMs { return lost("your view of the browser closed") }
        state = "taking"
        takes += 1
        let take = takes
        let body: JSON = ["action": "take", "viewer": .string(v), "control": .string(token)]
        Task {
            let (status, o) = await control(body)
            guard take == takes, state == "taking" else { return }
            if status == 200, !o["control"].string.isEmpty {
                token = o["control"].string
                goneAt = 0
                hold += 1
                inFlight = false
                seq = 0
                idle = o["idle_s"].exists ? o["idle_s"].int : Self.idleFull
                idleAt = now(); takenAt = idleAt
                held = true; cYou = true
                state = "on"
                schedule()
                return
            }
            let e = o["error"].string.trimmingCharacters(in: .whitespaces)
            lost(e.isEmpty ? "the connection to the browser dropped" : e)
        }
    }

    /// A stream is being opened: the one before is gone, and its id with it.
    func streamOpening() { viewer = "" }

    /// The stream this app holds control through went (a reconnect follows).
    func streamGone() { if !token.isEmpty && goneAt == 0 { goneAt = now() } }

    /// The picture shown: its M's n (events queued for another picture go).
    func setFrame(_ newN: Int64) {
        if newN != n && n >= 0 {
            queue = []
            keys.removeAll(); buttons.removeAll()  // (the server lets go of them: their ups aren't sent)
        }
        n = newN
    }

    /// The C record: who holds it.
    func takeC(_ c: JSON) {
        let h = c["held"].bool, you = c["you"].bool
        let reason = c["reason"].string.trimmingCharacters(in: .whitespaces)
        held = h
        cYou = h && you
        if c["idle_s"].exists { idle = c["idle_s"].int; idleAt = now() }
        // this app's hold is over (a record without a reason counts only once the take is 3 s old)
        if !token.isEmpty && state == "on" && !you && (!reason.isEmpty || now() - takenAt > 3000) {
            lost(!reason.isEmpty ? reason : h ? "another viewer is in control" : "control ended")
            held = h
            return
        }
        if !reason.isEmpty && token.isEmpty { ended = reason }
        else if h && !you && token.isEmpty { ended = "" }
    }

    /// The stream ended (E) or the view closes: control is over here.
    func streamEnded(_ reason: String) {
        held = false; cYou = false
        viewer = ""
        if !token.isEmpty { return lost(reason) }
        if state == "taking" { takes += 1; state = "off" }
    }

    // MARK: The user's input

    private func enqueue(_ ev: JSON, merge: Bool = false) {
        guard holding else { return }
        if merge, let last = queue.last {
            if last["type"].string == "move" && ev["type"].string == "move" { queue[queue.count - 1] = ev; return schedule() }
            if last["type"].string == "wheel" && ev["type"].string == "wheel" && last["mods"].int == ev["mods"].int {
                var sum = ev.object
                sum["dx"] = .number(min(10000, max(-10000, last["dx"].double + ev["dx"].double)))
                sum["dy"] = .number(min(10000, max(-10000, last["dy"].double + ev["dy"].double)))
                queue[queue.count - 1] = .object(sum)
                return schedule()
            }
        }
        queue.append(ev)
        schedule()
    }

    private func schedule() {
        guard !inFlight, flushTask == nil, !queue.isEmpty, on else { return }
        let wait = max(0, Self.gapMs - (now() - lastSent))
        flushTask = Task { [weak self] in
            if wait > 0 { try? await Task.sleep(for: .milliseconds(wait)) }
            guard let self, !Task.isCancelled else { return }
            self.flushTask = nil
            self.flush()
        }
    }

    /// (tests) sends what's queued now, without the 33 ms wait
    func flushForTests() { flushTask?.cancel(); flushTask = nil; flush() }

    private func flush() {
        guard !inFlight, !queue.isEmpty, on, let send else { return }
        var events = [JSON]()
        while !queue.isEmpty && events.count < Self.eventsMax { events.append(queue.removeFirst()) }
        var msg: [String: JSON] = ["control": .string(token), "seq": .number(Double(seq + 1)), "m": .number(Double(n)), "events": .array(events)]
        while JSON.object(msg).data().count > Self.messageMax && events.count > 1 {
            queue.insert(events.removeLast(), at: 0)
            msg["events"] = .array(events)
        }
        seq += 1
        let body = JSON.object(msg)
        sentForTests.append(body)
        inFlight = true
        lastSent = now()
        idle = Self.idleFull; idleAt = lastSent  // (each message starts the 5 minutes again)
        let h = hold
        Task { [weak self] in
            var (status, answer) = await send("input", body)
            var tries = 0
            // (not reached: the same message again, its seq kept: never done twice)
            while status == 0 && tries < 3 {
                try? await Task.sleep(for: .milliseconds(250 * (tries + 1)))
                guard let self, self.hold == h else { return }
                if !self.on { self.inFlight = false; return }
                (status, answer) = await send("input", body)
                tries += 1
            }
            guard let self, self.hold == h else { return }
            self.answered(status, answer)
        }
    }

    private func answered(_ status: Int, _ body: JSON) {
        inFlight = false
        let err = body["error"].string.trimmingCharacters(in: .whitespaces)
        if status == 204 || status == 200 { error = "" }
        else if status == 409 { return lost(err.isEmpty ? "you're not in control" : err) }
        else if status == 0 { error = "The server isn't answering: what you did last may not have reached the page." }
        else { error = err.isEmpty ? "The page didn't take that (\(status))." : Res.cap(err) }
        schedule()
    }

    func move(_ x: Double, _ y: Double, mods: Int) {
        guard holding, CGPoint(x: x, y: y) != at || mods != atMods else { return }
        at = CGPoint(x: x, y: y); atMods = mods
        var ev: [String: JSON] = ["type": "move", "x": .number(x), "y": .number(y)]
        if mods != 0 { ev["mods"] = .number(Double(mods)) }
        enqueue(.object(ev), merge: true)
    }

    func button(down: Bool, _ x: Double, _ y: Double, button: String, count: Int, mods: Int) {
        guard holding else { return }
        if down { buttons[button] = CGPoint(x: x, y: y) }
        else if buttons.removeValue(forKey: button) == nil { return }  // (its down wasn't sent)
        at = CGPoint(x: x, y: y)
        var ev: [String: JSON] = ["type": .string(down ? "down" : "up"), "x": .number(x), "y": .number(y), "button": .string(button)]
        if count > 1 { ev["count"] = .number(Double(min(count, 3))) }
        if mods != 0 { ev["mods"] = .number(Double(mods)) }
        enqueue(.object(ev))
    }

    func wheel(_ x: Double, _ y: Double, dx: Double, dy: Double, mods: Int) {
        guard holding, dx != 0 || dy != 0 else { return }
        var ev: [String: JSON] = ["type": "wheel", "x": .number(x), "y": .number(y),
                                  "dx": .number(min(10000, max(-10000, dx))), "dy": .number(min(10000, max(-10000, dy)))]
        if mods != 0 { ev["mods"] = .number(Double(mods)) }
        enqueue(.object(ev), merge: true)
    }

    func key(down: Bool, code: String, key: String, mods: Int, isRepeat: Bool) {
        guard holding, !code.isEmpty else { return }
        if down { keys.insert(code) } else if keys.remove(code) == nil { return }
        var ev: [String: JSON] = ["type": "key", "down": .bool(down), "code": .string(code)]
        if !key.isEmpty && Self.characterCode(code) { ev["key"] = .string(key) }
        if mods != 0 { ev["mods"] = .number(Double(mods)) }
        if isRepeat && down { ev["repeat"] = true }
        enqueue(.object(ev))
    }

    func text(_ t: String) {
        guard holding, !t.isEmpty else { return }
        if t.utf8.count > Self.textMax { error = "Too long to type at once: 16 KB at most."; return }
        enqueue(["type": "text", "text": .string(t)])
    }

    /// An explicit paste (⌘V, the Paste button): "" sent, else why not.
    @discardableResult
    func paste(_ t: String) -> String {
        guard holding else { return "Take control first." }
        if t.isEmpty { return "The clipboard has no text." }
        if t.utf8.count > Self.textMax { error = "Too long to paste: 16 KB at most at once."; return error }
        enqueue(["type": "text", "text": .string(t), "paste": true])
        return ""
    }

    @discardableResult
    func pasteClipboard() -> String { paste(NSPasteboard.general.string(forType: .string) ?? "") }

    func nav(_ to: String) {
        guard ["back", "forward", "reload"].contains(to) else { return }
        enqueue(["type": "nav", "to": .string(to)])
    }

    /// The address line: "" sent, else why not.
    func go(_ typed: String) -> String {
        guard holding else { return "Take control first." }
        let (url, why) = Self.address(typed)
        guard let url else { return why }
        enqueue(["type": "go", "url": .string(url)])
        return ""
    }

    func answerDialog(accept: Bool, text: String = "") {
        var ev: [String: JSON] = ["type": "dialog", "accept": .bool(accept)]
        if !text.isEmpty { ev["text"] = .string(Self.clipped(text, Self.urlMax)) }
        enqueue(.object(ev))
    }

    /// The view lost focus: the up of every key and button held.
    func releaseHeld() {
        guard holding else { keys.removeAll(); buttons.removeAll(); return }
        for code in keys.sorted() { key(down: false, code: code, key: "", mods: 0, isRepeat: false) }
        for (b, p) in buttons.sorted(by: { $0.key < $1.key }) { button(down: false, p.x, p.y, button: b, count: 1, mods: 0) }
    }

    // MARK: Rules

    /// A character key of the contract's table (its `key` is sent).
    static func characterCode(_ code: String) -> Bool {
        let named: Set<String> = ["Minus", "Equal", "BracketLeft", "BracketRight", "Backslash", "Semicolon", "Quote", "Backquote",
                                  "Comma", "Period", "Slash", "IntlBackslash", "Space"]
        return (code.count == 4 && code.hasPrefix("Key")) || (code.count == 6 && code.hasPrefix("Digit")) || named.contains(code)
    }

    /// A text's first `bytes` of UTF-8 at most, never half a character.
    static func clipped(_ text: String, _ bytes: Int) -> String {
        if text.utf8.count <= bytes { return text }
        var out = "", n = 0
        for ch in text {
            let c = String(ch).utf8.count
            if n + c > bytes { break }
            out.append(ch); n += c
        }
        return out
    }

    /// The address line's: https:// added to one without a scheme; nil (with why) for one this can't send.
    static func address(_ typed: String) -> (String?, String) {
        var s = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.isEmpty { return (nil, "Type an address.") }
        let only = "Only http and https addresses open here."
        if let r = s.range(of: "^[A-Za-z][A-Za-z0-9+.-]*://", options: .regularExpression) {
            let scheme = s[r].dropLast(3).lowercased()
            if scheme != "http" && scheme != "https" { return (nil, only) }
        } else if s.range(of: "^(javascript|data|file|blob|about|mailto|view-source|chrome|chrome-extension|ftp|ws|wss|tel|sms):",
                          options: [.regularExpression, .caseInsensitive]) != nil {
            return (nil, only)
        } else {
            s = "https://" + s
        }
        guard s.rangeOfCharacter(from: .whitespacesAndNewlines) == nil, let c = URLComponents(string: s),
              let host = c.host, !host.isEmpty else { return (nil, "That isn't an address.") }
        let rest = s[s.range(of: "://")!.upperBound...]
        let authority = rest.prefix { $0 != "/" && $0 != "?" && $0 != "#" }
        if c.user != nil || c.password != nil || authority.contains("@") {
            return (nil, "An address with a user name or password can't be opened here.")
        }
        if s.utf8.count > urlMax { return (nil, "That address is too long (4 KB at most).") }
        return (s, "")
    }

    // MARK: The Mac's keys

    /// The contract's modifier bits from AppKit's. ⌘ is sent as Ctrl: the page is Chrome on Linux,
    /// where ⌘'s shortcuts (select all, copy, undo) are Ctrl's. ⌥ is Alt.
    static func mods(_ f: NSEvent.ModifierFlags) -> Int {
        (f.contains(.option) ? Mods.alt : 0) | (f.contains(.control) || f.contains(.command) ? Mods.ctrl : 0)
            | (f.contains(.shift) ? Mods.shift : 0)
    }

    /// The physical key (the DOM's `code`) by the Mac's virtual key code; "" for one outside the table.
    static func code(keyCode: UInt16) -> String {
        macCodes[keyCode] ?? ""
    }

    static let macCodes: [UInt16: String] = {
        var t: [UInt16: String] = [
            0x00: "KeyA", 0x01: "KeyS", 0x02: "KeyD", 0x03: "KeyF", 0x04: "KeyH", 0x05: "KeyG", 0x06: "KeyZ", 0x07: "KeyX",
            0x08: "KeyC", 0x09: "KeyV", 0x0A: "IntlBackslash", 0x0B: "KeyB", 0x0C: "KeyQ", 0x0D: "KeyW", 0x0E: "KeyE", 0x0F: "KeyR",
            0x10: "KeyY", 0x11: "KeyT", 0x12: "Digit1", 0x13: "Digit2", 0x14: "Digit3", 0x15: "Digit4", 0x16: "Digit6",
            0x17: "Digit5", 0x18: "Equal", 0x19: "Digit9", 0x1A: "Digit7", 0x1B: "Minus", 0x1C: "Digit8", 0x1D: "Digit0",
            0x1E: "BracketRight", 0x1F: "KeyO", 0x20: "KeyU", 0x21: "BracketLeft", 0x22: "KeyI", 0x23: "KeyP", 0x24: "Enter",
            0x25: "KeyL", 0x26: "KeyJ", 0x27: "Quote", 0x28: "KeyK", 0x29: "Semicolon", 0x2A: "Backslash", 0x2B: "Comma",
            0x2C: "Slash", 0x2D: "KeyN", 0x2E: "KeyM", 0x2F: "Period", 0x30: "Tab", 0x31: "Space", 0x32: "Backquote",
            0x33: "Backspace", 0x35: "Escape", 0x38: "ShiftLeft", 0x3C: "ShiftRight", 0x3A: "AltLeft", 0x3D: "AltRight",
            0x3B: "ControlLeft", 0x3E: "ControlRight", 0x4C: "Enter", 0x72: "Insert", 0x73: "Home", 0x74: "PageUp",
            0x75: "Delete", 0x77: "End", 0x79: "PageDown", 0x7B: "ArrowLeft", 0x7C: "ArrowRight", 0x7D: "ArrowDown", 0x7E: "ArrowUp",
        ]
        let f: [UInt16] = [0x7A, 0x78, 0x63, 0x76, 0x60, 0x61, 0x62, 0x64, 0x65, 0x6D, 0x67, 0x6F]
        for (i, k) in f.enumerated() { t[k] = "F\(i + 1)" }
        return t
    }()

    /// One printable character (a space counts).
    static func printable(_ s: String) -> Bool {
        guard s.count == 1, let u = s.unicodeScalars.first else { return false }
        if u == " " { return true }
        let cat = u.properties.generalCategory
        return u.value >= 0x20 && u.value != 0x7F && !(0xF700...0xF8FF).contains(u.value) && cat != .control && cat != .format
    }

    /// A key event as the contract's: (code, key) for a key in the table, else (text) for a key
    /// that gives a character, else nothing (not sent). ⌥ with a character (the Mac's second
    /// level: å, ∑, @ on some layouts) types that character.
    enum KeyOut: Equatable { case key(code: String, key: String), text(String), none }

    static func keyOut(keyCode: UInt16, characters: String, ignoringModifiers: String, flags: NSEvent.ModifierFlags) -> KeyOut {
        let code = code(keyCode: keyCode)
        let shortcut = flags.contains(.command) || flags.contains(.control)
        if flags.contains(.option) && !shortcut && printable(characters) && characterCode(code) {
            return .text(characters)
        }
        if !code.isEmpty {
            guard characterCode(code) else { return .key(code: code, key: "") }
            var ch = printable(characters) && !shortcut ? characters : ""
            if ch.isEmpty, printable(ignoringModifiers) {  // (with ⌘ or ⌃ the characters aren't the key's)
                ch = flags.contains(.shift) ? ignoringModifiers.uppercased() : ignoringModifiers.lowercased()
            }
            return .key(code: code, key: ch)
        }
        if printable(characters) { return .text(characters) }
        return .none
    }
}
