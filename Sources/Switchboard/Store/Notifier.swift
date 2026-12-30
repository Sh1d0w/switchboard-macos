import AppKit
import Foundation
import UserNotifications

/// What the app tells the user outside its window (client contract §4, "Notifications"):
/// Needs you from the inbox by item id, and Agent finished from turn ends. All client-side.
@MainActor
final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    private var seen: Set<String> = []
    private var left: [String] = []  // the newest 2048 ids that left the inbox
    private var firstLoad = true
    private var queuedNeeds: [InboxItem] = []
    private var queuedDone: [String] = []
    private var flushTask: Task<Void, Never>?
    private var lastChime = Date.distantPast
    private var lastFinished: Int64 = 0
    /// Chats whose turn failed on their model (CHAT-018): they wait for it, not finished.
    private var modelWaiting: Set<String> = []
    /// Chats whose wait was given up: told once as failed.
    private var waitFailed: Set<String> = []
    /// Why the ChatGPT plan stopped a chat, until it runs again.
    private var planStopped: [String: String] = [:]
    private var available: Bool { Bundle.main.bundleIdentifier != nil }
    weak var store: AppStore?

    /// A different server: its ids and event numbers mean nothing here.
    func reset() {
        seen = []; left = []; firstLoad = true; queuedNeeds = []; queuedDone = []
        flushTask?.cancel(); flushTask = nil; lastFinished = 0; modelWaiting = []; waitFailed = []; planStopped = [:]
    }

    func setup() async {
        guard available else { return }
        let c = UNUserNotificationCenter.current()
        c.delegate = self
        _ = try? await c.requestAuthorization(options: [.alert, .sound, .badge])
    }

    private var mode: String { Prefs.notifyMode }

    // MARK: Needs you

    func inboxChanged(_ store: AppStore) {
        self.store = store
        let ids = Set(store.inbox.map(\.id))
        if firstLoad {
            firstLoad = false
            seen = ids
            updateBadge(store)
            return
        }
        for id in seen where !ids.contains(id) {
            left.append(id)
            if available { UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: ["needs:" + id]) }
        }
        if left.count > 2048 { left.removeFirst(left.count - 2048) }
        let new = store.inbox.filter { !seen.contains($0.id) && !left.contains($0.id) }
        seen = ids.union(seen.intersection(ids))
        for it in new { seen.insert(it.id) }
        updateBadge(store)
        guard Prefs.notifyNeedsYou, mode != "off" else { return }
        let front = NSApp.isActive && store.showsChat ? store.openThreadID : nil
        let tell = new.filter { $0.threadID.isEmpty || $0.threadID != front }
        guard !tell.isEmpty else { return }
        queuedNeeds += tell
        scheduleFlush()
    }

    private func updateBadge(_ store: AppStore) {
        NSApp.dockTile.badgeLabel = store.needsCount == 0 ? nil : "\(store.needsCount)"
    }

    func chatOpened(_ id: String, store: AppStore) {
        guard available, NSApp.isActive else { return }
        let ids = store.inbox.filter { $0.threadID == id }.map { "needs:" + $0.id }
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: ids + ["done:" + id])
    }

    func windowFocused(_ store: AppStore) {
        if let id = store.openThreadID { chatOpened(id, store: store) }
    }

    // MARK: Agent finished

    func streamEvent(_ e: StreamEvent, store: AppStore) {
        self.store = store
        if e.type == "run_started" || (e.type == "status" && e.payload["status"].string != "error") {
            modelWaiting.remove(e.threadID); waitFailed.remove(e.threadID)
        }
        if e.type == "error" && e.payload["kind"].string == "model_unreachable" {
            modelWaiting.insert(e.threadID)
            queuedDone.removeAll { $0 == e.threadID }
            return
        }
        if e.type == "run_started" { planStopped[e.threadID] = nil }
        if e.type == "error", let why = Self.planStop(e.payload) { planStopped[e.threadID] = why }
        // (the failed turn's end comes after its error)
        if e.type == "run_finished" && modelWaiting.contains(e.threadID) { return }
        guard e.type == "run_finished", e.id > lastFinished, !e.payload["compact"].bool else { return }
        lastFinished = e.id
        guard Prefs.notifyFinished, mode != "off" else { return }
        guard let t = store.threads[e.threadID], t.parentID.isEmpty else { return }
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        guard now - e.ts < 10 * 60 * 1000 else { return }
        if NSApp.isActive && store.openThreadID == t.id && store.showsChat { return }
        queuedDone.append(t.id)
        scheduleFlush()
    }

    /// A chat's wait for its model was given up (6 hours, or woken too often for nothing): it
    /// failed after all, and is told once as such. A wait ended by archiving isn't told.
    func modelWaitEnded(_ id: String, store: AppStore) {
        self.store = store
        modelWaiting.remove(id)
        guard Prefs.notifyFinished, mode != "off", let t = store.threads[id], t.parentID.isEmpty, !t.archived else { return }
        if NSApp.isActive && store.openThreadID == t.id && store.showsChat { return }
        waitFailed.insert(id)
        queuedDone.append(id)
        scheduleFlush()
    }

    private func scheduleFlush() {
        flushTask?.cancel()
        flushTask = Task {
            try? await Task.sleep(for: .seconds(1))
            if Task.isCancelled { return }
            flush()
        }
    }

    private func flush() {
        guard let store else { return }
        let needs = queuedNeeds.filter { item in store.inbox.contains { $0.id == item.id } }
        queuedNeeds = []
        // a finished chat is checked again: skipped when it needs you or its agents still work
        let done = Array(Set(queuedDone)).filter { id in
            guard let t = store.threads[id] else { return false }
            if t.isWorking || t.waitsForModel || store.inbox.contains(where: { $0.threadID == id }) { return false }
            return !store.descendants(of: id).contains { !$0.archived && $0.isWorking }
        }
        queuedDone = []
        if needs.isEmpty && done.isEmpty { return }
        if mode == "both" {
            if needs.count == 1 {
                let (title, body) = describe(needs[0], store)
                post(id: "needs:" + needs[0].id, title: title, body: body, info: ["inbox": needs[0].id])
            } else if needs.count > 1 {
                var lines = needs.prefix(3).map { describe($0, store).0 }
                if needs.count > 3 { lines.append("and \(needs.count - 3) more") }
                post(id: "needs:many", title: "\(needs.count) things need you", body: lines.joined(separator: "\n"), info: ["inbox": "*"])
            }
            if done.count == 1, let t = store.threads[done[0]] {
                let last = store.chat?.threadID == t.id
                    ? store.chat?.rows.last(where: { $0.kind == .assistant })?.text ?? "" : ""
                let pname = store.project(t.projectID)?.name ?? ""
                let why = waitFailed.remove(t.id) != nil ? "Its model couldn't be reached" : planStopped[t.id]
                let failed = why != nil
                let text = why ?? (last.isEmpty ? "Waiting for you" : last)
                post(id: "done:" + t.id, title: "\(store.chatLabel(t)) " + (failed ? "failed" : "finished"),
                     body: oneLine(pname.isEmpty || pname == store.chatLabel(t) ? text : pname + " · " + text, 280), info: ["chat": t.id])
            } else if done.count > 1 {
                post(id: "done:many", title: "\(done.count) chats finished", body: "", info: ["chat": done.last!])
            }
        }
        chime()
    }

    /// The ChatGPT plan stopped the chat, until the user does something: how it's told (nil for any other error).
    nonisolated static func planStop(_ p: JSON) -> String? {
        guard p["kind"].string.hasPrefix("plan_") else { return nil }
        return p["kind"].string == "plan_limit" ? "Your ChatGPT plan reached a usage limit" : oneLine(p["message"].string, 240)
    }

    func describe(_ it: InboxItem, _ store: AppStore) -> (String, String) {
        let t = store.threads[it.threadID]
        let chat = t.map { $0.title.isEmpty ? $0.role : $0.title } ?? "An agent"
        let pname = store.project(it.projectID)?.name ?? ""
        let isMain = t.map { store.mainChat(of: $0.projectID)?.id == $0.id } ?? false
        func body(_ detail: String) -> String {
            oneLine((isMain || pname.isEmpty ? "" : pname + " · ") + detail, 280)
        }
        let b = it.body
        switch it.kind {
        case "question":
            return ("\(chat) asks", body(ArtifactLinks.named(it.bodyText, store.artifacts)))
        case "mcp_auth":
            return ("\(b["server_name"].string) needs you to sign in again", body(b["reason"].string))
        case "resource":
            return (b["title"].string.isEmpty ? "A machine needs you" : b["title"].string, oneLine(b["text"].string, 280))
        case "automation":
            if b["error"].string.contains("restore") { return ("Automations paused after a restore", b["error"].string) }
            return ("Automation couldn't start: \(b["name"].string)", b["error"].string)
        default: break
        }
        switch b["action"].string {
        case "push_branch":
            var d = "Push \(b["chat_branch"].string) of \(b["repo"].string)"
            if !b["branch"].string.isEmpty { d += " as \(b["branch"].string)" }
            return ("\(chat) wants to push", body(d))
        case "open_pull_request":
            return ("\(chat) wants to open a pull request", body("“\(b["title"].string)” from \(b["chat_branch"].string) in \(b["repo"].string)"))
        case "tool":
            let w = b["kind"].string == "execute" ? "run a command" : b["kind"].string == "edit" ? "edit a file" : "use a tool"
            return ("\(chat) wants to \(w)", body(b["detail"].string.isEmpty ? b["title"].string : b["detail"].string))
        case "mcp_call":
            return ("\(chat) wants to use \(b["server_name"].string)", body(b["title"].string.isEmpty ? b["tool"].string : b["title"].string))
        case "skill_save": return ("\(chat) wants to save a skill", body(b["name"].string))
        case "skill_import": return ("\(chat) wants to install a skill", body(b["name"].string))
        case "skill_delete": return ("\(chat) wants to delete a skill", body(b["name"].string))
        case "automation_save":
            return (b["op"].string == "edit" ? "\(chat) wants to change an automation" : "\(chat) wants to save an automation", body(b["name"].string))
        case "bootstrap_save": return ("\(chat) wants to change the bootstrap script", body(""))
        default:
            return (it.kind == "approval" ? "\(chat) needs your approval" : "\(chat) needs you", body(b["title"].string))
        }
    }

    private func post(id: String, title: String, body: String, info: [String: String]) {
        guard available else { return }
        let c = UNMutableNotificationContent()
        c.title = title
        c.body = body
        c.userInfo = info
        c.interruptionLevel = id.hasPrefix("needs") ? .timeSensitive : .active
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id, content: c, trigger: nil))
    }

    /// Another Owner device asks for an approval (SRV-016): a notification, as the modal opens.
    func approvalRequest(from device: String, purpose: String, id: String, store: AppStore?) {
        guard mode == "both" else { if mode != "off" { chime() }; return }
        post(id: "approval-\(id)", title: "Approve a change from \(device)?",
             body: purpose.isEmpty ? "The server runs it only once an Owner device approves." : "It says: “\(purpose)”",
             info: ["approval": id])
        chime()
    }

    func closeApproval(_ id: String) {
        guard available else { return }
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: ["approval-\(id)"])
    }

    func test() {
        if mode == "both" {
            post(id: "test", title: "Notifications work", body: "This is how agents reach you when they need you.", info: [:])
        }
        if mode != "off" { chime(force: true) }
    }

    // MARK: The chime: two soft bell notes, G5 then C6, 0.7 s

    private lazy var chimeSound: NSSound? = NSSound(data: Self.chimeWav())

    func chime(force: Bool = false) {
        guard mode != "off" else { return }
        guard force || Date().timeIntervalSince(lastChime) > 2 else { return }
        lastChime = Date()
        guard let s = chimeSound, !s.isPlaying else { return }
        s.volume = 0.7
        s.play()
    }

    static func chimeWav() -> Data {
        let rate = 44100.0, dur = 0.7
        let n = Int(rate * dur)
        var samples = [Int16](repeating: 0, count: n)
        let amp = 0.5 * 32767  // −6 dBFS
        func note(_ f: Double, at start: Double, len: Double) {
            let s0 = Int(start * rate)
            for i in 0..<Int(len * rate) where s0 + i < n {
                let t = Double(i) / rate
                let env = min(1, t / 0.005) * exp(-t * 6)
                let v = (sin(2 * .pi * f * t) + 0.3 * sin(2 * .pi * 2 * f * t) + 0.1 * sin(2 * .pi * 3 * f * t)) / 1.4
                let x = Double(samples[s0 + i]) + amp * env * v * 0.7
                samples[s0 + i] = Int16(max(-32767, min(32767, x)))
            }
        }
        note(783.99, at: 0, len: 0.55)
        note(1046.5, at: 0.18, len: 0.52)
        var d = Data()
        func u32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        func u16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        d.append(contentsOf: Array("RIFF".utf8)); u32(UInt32(36 + n * 2)); d.append(contentsOf: Array("WAVE".utf8))
        d.append(contentsOf: Array("fmt ".utf8)); u32(16); u16(1); u16(1); u32(44100); u32(88200); u16(2); u16(16)
        d.append(contentsOf: Array("data".utf8)); u32(UInt32(n * 2))
        samples.withUnsafeBytes { d.append(contentsOf: $0) }
        return d
    }

    // MARK: A click opens its place

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let info = response.notification.request.content.userInfo
        await MainActor.run {
            NSApp.activate()
            guard let store = self.store else { return }
            if let chat = info["chat"] as? String, store.threads[chat] != nil { store.openChat(chat) }
            if let ib = info["inbox"] as? String {
                if ib == "*" { store.showInbox = true }
                else if let it = store.inboxItem(ib) {
                    if it.kind == "mcp_auth" { store.settingsPane = "connections"; SettingsOpener.open() }
                    else if it.kind == "automation" { store.showAutomations = true }
                    else if it.kind == "resource" { store.openMachine(it.body["machine_id"].string) }
                    else if !it.threadID.isEmpty { store.openChat(it.threadID) }
                }
            }
        }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .list]
    }
}

enum SettingsOpener {
    @MainActor static var action: (() -> Void)?
    @MainActor static func open() { action?() }
}
