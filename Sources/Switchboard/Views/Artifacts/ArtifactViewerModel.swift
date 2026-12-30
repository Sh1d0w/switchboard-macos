import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// The open artifact (store.openArtifactID): its version shown, the newest seen, editing,
/// downloading, deleting, and a design canvas's comments (client contract §4, "Reading and
/// editing artifacts" and "Artifact links"; the desktop's ArtifactPanel).
@MainActor @Observable final class ArtifactViewerModel {
    static let shared = ArtifactViewerModel()

    var doc: ArtifactDoc?
    var openingID: String?
    var loadError = ""
    /// The newest version seen per artifact: from opens, list reloads and saves; never goes back.
    var latest: [String: Int] = [:]
    var showSource = false
    var pendingLink: URL?
    var deleteArmed = false
    var deleting = false
    var notice = ""  // a hint shown in the panel (a save's conflict, "Saved as a plain page")

    // editing
    var editing = false
    var editText = ""
    var editingID = ""
    var baseVersion = 0
    var saving = false

    // the design canvas
    var canvas = false
    var canvasImage = false
    var boards: [CanvasLine.Board] = []
    var tool = "pan"
    var canvasOf = ""
    struct Pick: Equatable { var id: String; var label: String; var version: Int }
    var pick: Pick?
    var pickRect: [Double]?
    var pickArea: [Double]?
    var pickMissing = ""
    var drafts: [String: String] = [:]
    var keptDrafts: [String: [String: String]] = [:]
    /// Why a kept comment wasn't sent and the version it was picked on, by canvas and part: it
    /// comes back with the pop-up, on that version.
    struct Why: Equatable { var text: String; var version: Int }
    var keptWhy: [String: [String: Why]] = [:]
    @ObservationIgnored private var lastReopened = ""
    /// The `@model` tokens picked into each part's draft (ART-014), by canvas and part: they go
    /// with the draft, away and back, and are sent as the message's `mentions`.
    var draftMentions: [String: [ModelMention.Token]] = [:]
    /// The comment pop-up's own Esc (its @ list open): true when it took the press.
    @ObservationIgnored var commentEscape: (() -> Bool)?
    struct Sent: Equatable { var text: String; var version: Int }
    var sentOrder: [String] = []
    var sentByID: [String: [Sent]] = [:]
    var commentBusy = false
    var commentError = ""
    var commentSent = false
    var escFree = false
    /// A newer version of the open video came while its newest was shown (the "is ready" banner).
    var ready = 0
    /// A version asked for with the artifact (a notes chip opens the version it reviewed).
    @ObservationIgnored var wanted: (id: String, version: Int)?
    var pickGated = false
    var imageBusy = false
    @ObservationIgnored private var clientIDs: [String: (text: String, to: String, id: String)] = [:]
    @ObservationIgnored private var seq = 0
    @ObservationIgnored private var lastEscape = Date.distantPast

    let sandbox = SandboxController()
    @ObservationIgnored private var answeringPlan = false

    private var store: AppStore { AppStore.shared }

    init() {
        sandbox.onLink = { [weak self] u in self?.linkRequested(u) }
        sandbox.onCanvasLine = { [weak self] l in self?.bridge(l) }
        sandbox.onEscape = { [weak self] in self?.escape() }
        sandbox.onKey = { [weak self] in self?.escFree = false }
        sandbox.onPress = { [weak self] in self?.escFree = false; self?.pickGated = false }
        sandbox.onReplaced = { [weak self] in self?.pageGone() }
    }

    var latestVersion: Int { doc.map { max(latest[$0.id] ?? 0, $0.version) } ?? 0 }
    var isOlder: Bool { doc.map { $0.version < latestVersion } ?? false }
    var commentOpen: Bool { pick != nil }
    var feedbackDirty: Bool { drafts.values.contains { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } }
    /// Esc is the canvas's while the pop-up is open or the comment tool is on.
    var escTaken: Bool { canvas && !editing && !showSource && !escFree && (commentOpen || tool == "comment") }
    /// The artifact can't be left: an edit or a canvas comment would be lost.
    var holds: Bool { editing || feedbackDirty || commentBusy }

    func seen(_ id: String, _ v: Int) { if v > (latest[id] ?? 0) { latest[id] = v } }

    // MARK: - Opening

    /// Follows store.openArtifactID.
    func follow(_ id: String?) {
        guard let id else { close(clearStore: false); return }
        let v = wanted?.id == id ? wanted!.version : 0
        wanted = nil
        if doc?.id == id, openingID == nil, v == 0 { return }
        open(id, version: v)
    }

    func open(_ id: String, version: Int) {
        guard let c = store.client else { return }
        seq += 1
        let s = seq
        openingID = id
        loadError = ""
        Task {
            do {
                let j = try await c.get("/artifacts/\(id)", query: version > 0 ? ["version": String(version)] : [:])
                guard s == seq else { return }
                apply(ArtifactDoc(j), wasLatest: version == 0)
            } catch let e as AppError where e.status == 404 {
                guard s == seq else { return }
                openingID = nil
                store.toast("This artifact was deleted.", error: true)
                if store.openArtifactID == id { store.openArtifactID = nil }
            } catch {
                guard s == seq else { return }
                openingID = nil
                loadError = error.localizedDescription
            }
        }
    }

    private func apply(_ d: ArtifactDoc, wasLatest: Bool) {
        let other = doc?.id != d.id
        openingID = nil
        if wasLatest { seen(d.id, d.version) } else { seen(d.id, d.version) }
        if other || d.version >= ready { ready = 0 }
        if other {
            pendingLink = nil
            deleteArmed = false
            showSource = false
            notice = ""
            if editing && editingID != d.id { editing = false; saving = false; editText = "" }
            switchCanvas(to: d.id)
        }
        if d.canvas != 2 { pageGone() }
        doc = d
    }

    /// A list reload (an `artifact` event): the open one has a newer version. Reloaded unless an
    /// older version is being looked at; the editor's text is never replaced.
    func listChanged(_ rows: [ArtifactSummary]) {
        guard let d = doc, let r = rows.first(where: { $0.id == d.id }) else { return }
        let wasLatest = d.version >= latestVersion
        seen(d.id, r.version)
        // a video never switches by itself: "Version N is ready" offers it
        if d.kind == "video" { if r.version > d.version, wasLatest { ready = r.version }; return }
        if r.version > d.version, wasLatest, openingID == nil { open(d.id, version: 0) }
    }

    func close(clearStore: Bool = true) {
        seq += 1
        openingID = nil
        if let d = doc, feedbackDirty { keptDrafts[d.id] = drafts }
        doc = nil
        editing = false; saving = false; editText = ""
        deleteArmed = false; pendingLink = nil; showSource = false; notice = ""
        pick = nil; drafts = [:]; canvasOf = ""; sentOrder = []; sentByID = [:]
        sandbox.clear()
        pageGone()
        if clearStore { store.openArtifactID = nil }
    }

    func older() { if let d = doc, d.version > 1 { open(d.id, version: d.version - 1) } }
    func newer() { if let d = doc, d.version < latestVersion { open(d.id, version: d.version + 1) } }
    func toLatest() { if let d = doc { open(d.id, version: 0) } }
    func version(_ v: Int) { if let d = doc { open(d.id, version: v == latestVersion ? 0 : v) } }

    // MARK: - Links from the page

    func linkRequested(_ u: URL) {
        if u.scheme?.lowercased() == "artifact" { store.openLink(u); return }
        // The first request stands until the user answers it: a page can't swap the address
        // under the pointer on its way to the button.
        if pendingLink == nil { pendingLink = u }
    }

    // MARK: - Editing

    func toggleEdit() {
        guard let d = doc, !saving, d.kind != "video" else { return }
        if editing {
            if editText == d.content && baseVersion == d.version { editing = false; return }
            save()
        } else {
            if d.version < latestVersion { open(d.id, version: 0); return }
            editText = d.content
            editingID = d.id
            baseVersion = d.version
            notice = ""
            editing = true
        }
    }

    func discardEdit() { editing = false; editText = "" }

    private func save() {
        guard let c = store.client, let d = doc else { return }
        saving = true
        let id = d.id, base = baseVersion, text = editText
        Task {
            do {
                let j = try await c.call("PUT", "/artifacts/\(id)", body: ["content": .string(text), "base_version": .number(Double(base))])
                saving = false
                guard doc?.id == id else { return }
                editing = false
                editText = ""
                let nd = ArtifactDoc(j)
                seen(id, nd.version)
                apply(nd, wasLatest: true)
                let refused = j["canvas_refused"].string
                if !refused.isEmpty { store.toast("Saved as a plain page: " + refused) }
            } catch let e as AppError where e.status == 409 {
                saving = false
                // the latest version: newer than the base, the base moves to it and the text stays
                if let j = try? await c.get("/artifacts/\(id)") {
                    let v = j["version"].int
                    seen(id, v)
                    if v > baseVersion {
                        baseVersion = v
                        notice = "The agent saved v\(v) while you were editing. Your text is kept: save again to keep yours."
                        return
                    }
                }
                notice = "Not saved: " + e.localizedDescription
            } catch {
                saving = false
                notice = "Not saved: " + error.localizedDescription
            }
        }
    }

    // MARK: - Deleting

    func armDelete() {
        deleteArmed = true
        Task { try? await Task.sleep(for: .seconds(3.5)); deleteArmed = false }
    }

    func delete() {
        guard let c = store.client, let d = doc, !deleting else { return }
        deleting = true
        let pid = d.projectID.isEmpty ? (store.currentProjectID ?? "") : d.projectID
        Task {
            do {
                _ = try await c.call("POST", "/projects/\(pid)/artifacts/delete", body: ["ids": .array([.string(d.id)])])
                deleting = false; deleteArmed = false
                if d.kind == "video" { VideoManifests.shared.markGone([d.id]) }
                if doc?.id == d.id { close() }
                await store.loadArtifacts()
            } catch {
                deleting = false; deleteArmed = false
                store.toast("Couldn't delete: " + error.localizedDescription, error: true)
            }
        }
    }

    // MARK: - Copy and download

    /// The text shown: the source (a page's HTML, a diagram's mermaid, the markdown or code).
    func copySource() {
        guard let d = doc else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(d.content, forType: .string)
        store.toast("Copied “\(d.title)”")
    }

    var diagramDrawn: Bool { doc?.kind == "mermaid" && !showSource && !editing && sandbox.loaded && Sandbox.hasMermaid }

    func formats() -> [ArtifactFiles.Format] {
        guard let d = doc else { return [] }
        return ArtifactFiles.formats(for: d, diagramDrawn: diagramDrawn)
    }

    private func downloadName(_ ext: String) -> String {
        guard let d = doc else { return "artifact." + ext }
        return ArtifactFiles.fileName(title: d.title, ext: ext, version: d.version < latestVersion ? d.version : 0)
    }

    /// A format from the menu: straight to Downloads, under a name nothing there has.
    func download(_ f: ArtifactFiles.Format) {
        guard let d = doc else { return }
        let taken = d.id + "@\(d.version)"
        Task {
            guard let text = await fileText(f) else { return }
            guard let now = doc, now.id + "@\(now.version)" == taken else {
                store.toast("Not saved: the artifact changed. Download it again.", error: true); return
            }
            let dir = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
                ?? FileManager.default.homeDirectoryForCurrentUser
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let file = ArtifactFiles.unique(dir.appendingPathComponent(downloadName(f.ext)))
            do {
                try Data(text.utf8).write(to: file, options: .withoutOverwriting)
                Quarantine.mark(file)
                store.toast("Saved \(file.lastPathComponent) to Downloads", action: "Show in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([file])
                }
            } catch { store.toast("Not saved: " + error.localizedDescription, error: true) }
        }
    }

    func saveAs() {
        guard let d = doc else { return }
        let formats = formats()
        guard let first = formats.first else { return }
        let taken = d.id + "@\(d.version)"
        let panel = NSSavePanel()
        panel.title = "Download “\(d.title)”"
        panel.nameFieldStringValue = downloadName(first.ext)
        panel.directoryURL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
        panel.allowedContentTypes = formats.compactMap { UTType(filenameExtension: $0.ext) }
        panel.allowsOtherFileTypes = true
        panel.isExtensionHidden = false
        panel.begin { [weak self] r in
            guard r == .OK, let url = panel.url, let self else { return }
            Task { @MainActor in
                guard let now = self.doc, now.id + "@\(now.version)" == taken else {
                    self.store.toast("Not saved: the artifact changed. Download it again.", error: true); return
                }
                var file = url
                let typed = url.pathExtension.lowercased()
                var f = first
                if let match = formats.first(where: { $0.ext == typed }) { f = match } else {
                    file = ArtifactFiles.unique(url.appendingPathExtension(first.ext))
                }
                guard let text = await self.fileText(f) else { return }
                do {
                    try Data(text.utf8).write(to: file)
                    Quarantine.mark(file)
                    self.store.toast("Saved \(file.lastPathComponent)")
                } catch { self.store.toast("Not saved: " + error.localizedDescription, error: true) }
            }
        }
    }

    /// The file's text; an HTML page keeps the sandbox's policy, so opened from the disk it runs
    /// only its own code and loads nothing.
    private func fileText(_ f: ArtifactFiles.Format) async -> String? {
        guard let d = doc else { return nil }
        switch f.from {
        case "page": return Sandbox.exportPage(d.page)
        case "svg": return await mermaidSVG()
        default: return d.kind == "html" ? Sandbox.exportPage(d.content) : d.content
        }
    }

    /// A diagram as a standalone picture: drawn again in the preview with text labels (no HTML
    /// inside), its size set, on the page's background.
    private func mermaidSVG() async -> String? {
        guard let d = doc, diagramDrawn else {
            store.toast("Not saved: the diagram isn't drawn. Save it as Mermaid source instead.", error: true); return nil
        }
        let token = "sbx" + UUID().uuidString.prefix(8).lowercased()
        let src = JSON.string(d.content).text(), k = JSON.string(token).text()
        let script = "(function(){var k=" + k + ";window.__sbx=null;if(typeof mermaid==='undefined'){window.__sbx={k:k,err:'no diagram'};return}try{"
            + "var cfg=mermaid.mermaidAPI.getConfig();"
            + "mermaid.initialize(Object.assign({},cfg,{htmlLabels:false,flowchart:Object.assign({},cfg.flowchart||{},{htmlLabels:false})}));"
            + "mermaid.render(k," + src + ").then(function(r){"
            + "var s=new DOMParser().parseFromString(r.svg,'image/svg+xml').documentElement;var n='http://www.w3.org/2000/svg';"
            + "var vb=(s.getAttribute('viewBox')||'').trim().split(/[\\s,]+/).map(Number);"
            + "if(vb.length===4&&vb.every(isFinite)){s.setAttribute('width',vb[2]);s.setAttribute('height',vb[3]);"
            + "var b=s.ownerDocument.createElementNS(n,'rect');b.setAttribute('x',vb[0]);b.setAttribute('y',vb[1]);"
            + "b.setAttribute('width',vb[2]);b.setAttribute('height',vb[3]);b.setAttribute('fill',getComputedStyle(document.body).backgroundColor);"
            + "s.insertBefore(b,s.firstChild)}"
            + "s.style.removeProperty('max-width');"
            + "s.querySelectorAll('text').forEach(function(t){t.setAttributeNS('http://www.w3.org/XML/1998/namespace','xml:space','preserve')});"
            + "window.__sbx={k:k,svg:'<?xml version=\"1.0\" encoding=\"UTF-8\"?>\\n'+new XMLSerializer().serializeToString(s)}"
            + "}).catch(function(e){window.__sbx={k:k,err:String(e&&e.message||e)}}).finally(function(){mermaid.initialize(cfg)})}catch(e){try{if(cfg)mermaid.initialize(cfg)}catch(_){}window.__sbx={k:k,err:String(e&&e.message||e)}}})()"
        _ = await sandbox.evaluate(script)
        for _ in 0..<100 {
            try? await Task.sleep(for: .milliseconds(100))
            guard let r = await sandbox.evaluate("JSON.stringify(window.__sbx === undefined ? 'gone' : window.__sbx)") as? String,
                  let j = try? JSON(data: Data(r.utf8)) else { continue }
            guard j["k"].string == token else { continue }
            if let svg = j["svg"].stringOrNil { return svg }
            store.toast("Not saved: " + (j["err"].stringOrNil ?? "the diagram couldn't be drawn as a picture."), error: true)
            return nil
        }
        store.toast("Not saved: the diagram couldn't be drawn as a picture.", error: true)
        return nil
    }

    // MARK: - The design canvas

    private func switchCanvas(to id: String) {
        if !canvasOf.isEmpty, !drafts.isEmpty { keptDrafts[canvasOf] = drafts }
        canvasOf = id
        drafts = keptDrafts.removeValue(forKey: id) ?? [:]
        pickGated = false
        sentOrder = []; sentByID = [:]
        pick = nil; commentError = ""; commentSent = false; pickMissing = ""
    }

    /// The page went away (a new version, the source view, another artifact): an open pop-up
    /// stays and finds its part again when the next page is ready.
    func pageGone() {
        canvas = false
        canvasImage = false
        tool = "pan"
    }

    private func call(_ fn: String, _ args: [JSON] = []) async -> Any? {
        guard canvas, let js = CanvasLine.script(fn, args) else { return nil }
        return await sandbox.evaluate(js)
    }
    private func fire(_ fn: String, _ args: [JSON] = []) { Task { _ = await call(fn, args) } }

    /// A click on an answer in a plan's page: `sb-plan {"t":"answer","q":0,"a":1}`, whole numbers
    /// from 0 to 9 only. The server has the words: it sends the message and marks the plan.
    static func planAnswer(_ line: String) -> (q: Int, a: Int)? {
        guard let m = line.wholeMatch(of: #/sb-plan \{"t":"answer","q":([0-9]),"a":([0-9])\}/#), let q = Int(m.1), let a = Int(m.2) else { return nil }
        return (q, a)
    }

    private func answerPlan(_ d: ArtifactDoc, q: Int, a: Int) {
        let retry = { [sandbox] in Task { _ = await sandbox.evaluate("sbPlan.retry()") } }
        if answeringPlan { _ = retry(); return }  // (another plan's answer is still on its way)
        guard let c = store.client, let to = commentTarget else {
            store.toast("Not sent: open a chat of this project first.", error: true)
            _ = retry()
            return
        }
        answeringPlan = true
        Task {
            var next: ArtifactDoc?, why = ""
            do {
                next = ArtifactDoc(try await c.call("POST", "/artifacts/\(d.id)/answer",
                                                    body: ["version": .num(d.version), "q": .num(q), "a": .num(a), "thread_id": .string(to.id)]))
                store.toast("Answer sent to \(to.title)")
            } catch {
                why = error.localizedDescription
                store.toast(why == "version conflict" ? "Not sent: the plan changed or was answered meanwhile." : "Not sent: \(why)", error: true)
            }
            answeringPlan = false
            guard doc?.id == d.id, doc?.version == d.version else { return }
            if let next, !next.page.isEmpty, next.page != d.page {
                sandbox.inPlace = true
                apply(next, wasLatest: true)
            } else {  // (not sent, or sent but the plan isn't marked: the same page)
                _ = retry()
                if !why.isEmpty { open(d.id, version: 0) }
            }
        }
    }

    func bridge(_ line: String) {
        if let d = doc, d.planPage, let m = Self.planAnswer(line) { answerPlan(d, q: m.q, a: m.a); return }
        guard let d = doc, d.kind == "html", let m = CanvasLine.parse(line) else { return }
        switch m {
        case .ready(let v, let b, let image):
            // only a canvas the server says it built (canvas 2 on the version shown), at level 2
            guard v >= 2, d.canvas == 2 else { return }
            boards = b
            canvas = true
            canvasImage = image
            tool = "pan"
            fire("hosted", [2])
            if !sentOrder.isEmpty { fire("mark", [.array(sentOrder.map { .string($0) })]) }
            if let p = pick {
                pickRect = nil
                pickMissing = ""
                let of = canvasOf, ver = d.version
                Task {
                    let found = await call("pick", [.string(p.id)])
                    if (found as? Bool) == false, pick?.id == p.id, canvasOf == of, doc?.version == ver, ver != pick?.version {
                        pickMissing = "\(p.id) isn't in v\(ver): the comment is on v\(p.version), where it was picked."
                    }
                }
            }
        case .pick(let id, let label, let r, let vp):
            guard canvas else { return }
            if pickGated { fire("unpick"); return }
            openComposer(id, CanvasLine.partLabel(id: id, label: label, boards: boards), r, vp)
        case .at(let id, let r, let vp):
            guard canvas, pick?.id == id else { return }
            pickRect = r
            if let vp { pickArea = vp }
        case .dismiss:
            guard canvas else { return }
            closeComposer(byUser: false)
        case .tool(let t):
            guard canvas else { return }
            tool = t
        }
    }

    private func openComposer(_ id: String, _ label: String, _ r: [Double]?, _ area: [Double]?) {
        if commentBusy {
            if let p = pick { fire("pick", [.string(p.id)]) } else { fire("unpick") }
            return
        }
        pick = Pick(id: id, label: label, version: doc?.version ?? 1)
        pickRect = r
        pickArea = area
        commentError = ""
        commentSent = false
        pickMissing = ""
    }

    func closeComposer(byUser: Bool) {
        guard let p = pick else { return }
        if byUser { pickGated = true }
        if !commentError.isEmpty, drafts[p.id] != nil { keptWhy[canvasOf, default: [:]][p.id] = Why(text: commentError, version: p.version) }
        pick = nil
        commentError = ""
        commentSent = false
        pickMissing = ""
        fire("unpick")
        if let w = sandbox.webView { w.window?.makeFirstResponder(w) }
    }

    /// Esc: the pop-up goes, else the comment tool (the app says so, whatever the page answers),
    /// and the next Esc is the view's — unless an edit or a comment would be lost.
    func escape() {
        let now = Date()
        if now.timeIntervalSince(lastEscape) < 0.15 { return }  // (the page's line and the key command for one press)
        lastEscape = now
        if let v = VideoViewerModel.current, v.artifactID == doc?.id, v.escape() { return }
        if commentOpen, commentEscape?() == true { return }  // the comment's @ list closes first
        if escTaken {
            if commentOpen { closeComposer(byUser: true) } else {
                fire("tool", ["pan"])
                tool = "pan"
                escFree = true
                pickGated = true
            }
            return
        }
        if editing || feedbackDirty || commentBusy { return }
        close()
    }

    /// Where the comments go: the chat that made the canvas, else the open chat when it's of the
    /// canvas's project.
    var commentTarget: (id: String, title: String)? {
        guard let d = doc else { return nil }
        if let t = store.threads[d.threadID], !t.archived { return (t.id, t.title.isEmpty ? "its chat" : store.chatLabel(t)) }
        if let chat = store.chat, let t = store.threads[chat.threadID], d.projectID.isEmpty || t.projectID == d.projectID {
            return (t.id, t.title.isEmpty ? "this chat" : store.chatLabel(t))
        }
        return nil
    }

    /// The tokens of the open part's draft.
    var mentions: [ModelMention.Token] {
        get { pick.flatMap { draftMentions[canvasOf + " " + $0.id] } ?? [] }
        set { if let p = pick { draftMentions[canvasOf + " " + p.id] = newValue.isEmpty ? nil : newValue } }
    }

    /// Whether the comment goes to a coordinator (it starts an agent on each model mentioned)
    /// rather than asking one model as a consult agent.
    var commentToCoordinator: Bool {
        guard let to = commentTarget, let t = store.threads[to.id] else { return false }
        return t.kind == "orchestrator" && t.parentID.isEmpty
    }

    /// A token in the open draft whose model is gone: the comment isn't sent.
    var commentMentionGone: Bool {
        guard let p = pick else { return false }
        return ModelMention.gone(drafts[p.id] ?? "", mentions, store: store)
    }

    func setDraft(_ text: String) {
        guard let p = pick, !commentSent, !commentBusy else { return }  // (the words being sent stay as sent)
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { drafts[p.id] = nil } else { drafts[p.id] = text }
    }

    private func of_key(_ part: String) -> String { canvasOf + " " + part }

    var history: [Sent] { pick.flatMap { sentByID[$0.id] } ?? [] }

    /// The parts of the open canvas whose comment wasn't sent (its send failed) and still waits
    /// there; none while a comment is being sent.
    var waitingParts: [String] {
        guard !commentBusy else { return [] }
        let why = keptWhy[canvasOf] ?? [:]
        return drafts.filter { why[$0.key] != nil && !$0.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .keys.sorted()
    }

    private func dropWhy(_ of: String, _ part: String) {
        keptWhy[of]?[part] = nil
        if keptWhy[of]?.isEmpty == true { keptWhy[of] = nil }
    }

    /// The cue's click: the pop-up again with the comment, why it wasn't sent and Retry, on the
    /// version it was picked on; each click the one after the last opened, round again.
    func reopenWaiting() {
        let parts = waitingParts
        guard canvas, pick == nil, !parts.isEmpty else { return }
        let id = parts.first { $0 > lastReopened } ?? parts[0]
        lastReopened = id
        let why = keptWhy[canvasOf]?[id]
        pickGated = false
        openComposer(id, CanvasLine.partLabel(id: id, label: "", boards: boards), nil, nil)
        if let why { pick?.version = why.version; commentError = why.text }
        fire("pick", [.string(id)])
    }

    func sendComment() {
        guard let p = pick, let d = doc, let c = store.client, !commentBusy else { return }
        let note = (drafts[p.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !note.isEmpty, let to = commentTarget, !commentMentionGone else { return }
        let mkey = of_key(p.id)
        let said = ModelMention.payload(note, draftMentions[mkey] ?? [])
        let msg = ArtifactText.compose(title: d.title, artifactID: d.id, version: p.version, part: p.id, label: p.label, note: note)
        let of = canvasOf
        let key = of + " " + p.id
        let cid: String
        if let kept = clientIDs[key], kept.text == msg, kept.to == to.id { cid = kept.id } else {
            cid = "cv-" + String(Int(Date().timeIntervalSince1970 * 1000), radix: 36) + "-" + UUID().uuidString.prefix(8).lowercased()
        }
        clientIDs[key] = (msg, to.id, cid)
        commentBusy = true
        commentError = ""
        var body: JSON = ["text": .string(msg), "grant": ["push": false, "pr": false], "client_id": .string(cid)]
        if !said.isEmpty, case .object(var o) = body { o["mentions"] = .array(said); body = .object(o) }
        Task {
            var err: String?
            do { _ = try await c.call("POST", "/threads/\(to.id)/messages", body: body) } catch { err = error.localizedDescription }
            commentBusy = false
            if err == nil { clientIDs[key] = nil }
            if of != canvasOf {  // another artifact meanwhile: the comment waits for it, or is done
                if let err {
                    var k = keptDrafts[of] ?? [:]
                    if k[p.id] == nil { k[p.id] = note }
                    keptDrafts[of] = k
                    keptWhy[of, default: [:]][p.id] = Why(text: "Not sent: " + err, version: p.version)
                    store.toast("Comment on \(p.id) not sent: \(err)", error: true)
                } else { keptDrafts[of]?[p.id] = nil; dropWhy(of, p.id) }
                return
            }
            if let err {
                if pick?.id != p.id {
                    openComposer(p.id, p.label, nil, pickArea)
                    pick?.version = p.version
                    fire("pick", [.string(p.id)])
                }
                commentError = "Not sent: " + err
                return
            }
            draftMentions[mkey] = nil
            dropWhy(of, p.id)
            if sentByID[p.id] == nil { sentOrder.append(p.id) }
            sentByID[p.id, default: []].append(Sent(text: note, version: p.version))
            drafts[p.id] = nil
            escFree = false
            fire("mark", [.array(sentOrder.map { .string($0) })])
            if pick?.id == p.id {
                commentSent = true
                try? await Task.sleep(for: .milliseconds(900))
                if commentSent, pick?.id == p.id { commentSent = false; closeComposer(byUser: false) }
            }
        }
    }

    /// The page draws the artboard as a PNG; the app polls for it, checks it and copies it.
    func copyImage(brand: Bool) {
        guard canvas, canvasImage, !imageBusy, let d = doc else { return }
        imageBusy = true
        let taken = d.id + "@\(d.version)"
        Task {
            defer { imageBusy = false }
            // the artboard the user is on: the part picked, the one fitted, else the most in sight
            var board: CanvasLine.Board?
            if let r = await call("inView") as? [String: Any], let id = r["id"] as? String,
               id.range(of: "^[A-Z]$", options: .regularExpression) != nil {
                let t = ArtifactText.cut((r["title"] as? String) ?? "", 60)
                board = .init(id: id, title: t.isEmpty ? id : t)
            }
            let t = await call("snapshot", [.string(board?.id ?? ""), ["brand": .bool(brand)]]) as? String ?? ""
            guard t.range(of: "^[a-z0-9]{1,24}$", options: .regularExpression) != nil else {
                store.toast("Not copied: the artboard couldn't be drawn.", error: true); return
            }
            for _ in 0..<200 {
                try? await Task.sleep(for: .milliseconds(100))
                guard let now = doc, now.id + "@\(now.version)" == taken, canvas else { break }
                guard let r = await sandbox.evaluate("JSON.stringify(window.sbCanvas.snapshotResult(\(JSON.string(t).text())))") as? String,
                      r != "null", let j = try? JSON(data: Data(r.utf8)) else { continue }
                guard j["ok"].bool, let png = CanvasLine.pngData(j["data"].string), let img = NSImage(data: png) else {
                    let why = j["error"].stringOrNil.map { ArtifactText.cut($0, 120) } ?? "it isn't a picture"
                    store.toast("Not copied: " + why, error: true); return
                }
                let item = NSPasteboardItem()
                item.setData(png, forType: .png)
                if let tiff = img.tiffRepresentation { item.setData(tiff, forType: .tiff) }
                NSPasteboard.general.clearContents()
                NSPasteboard.general.writeObjects([item])
                let name = board?.title ?? ArtifactText.cut(j["title"].string, 60)
                store.toast(name.isEmpty ? "Copied the artboard as an image" : "Copied \(name) as an image")
                return
            }
            store.toast("Not copied: the artboard couldn't be drawn.", error: true)
        }
    }
}
