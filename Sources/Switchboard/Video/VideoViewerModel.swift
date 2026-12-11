import AVFoundation
import AppKit
import Foundation

/// The video viewer's state for the version shown: its review copy downloading, then playing
/// with exact frames; the mark and range being placed; the notes queued for this version and
/// their send (client contract, "Videos and review notes"; ART-015, ART-016).
@MainActor @Observable
final class VideoViewerModel {
    enum Tool: String { case none, point, area }
    enum Load: Equatable { case idle, loading(Int64, Int64), ready, failed(String) }

    let artifactID: String
    private(set) var doc: ArtifactDoc
    private(set) var manifest: VideoManifest
    var latestVersion: Int

    // playing
    let player = AVPlayer()
    private(set) var load: Load = .idle
    private(set) var time: Double = 0
    private(set) var playing = false
    private(set) var rate: Float = 1
    var muted = false { didSet { player.isMuted = muted } }
    var volume: Float = 1 { didSet { player.volume = volume } }
    @ObservationIgnored private var observer: Any?
    @ObservationIgnored private var statusWatch: NSKeyValueObservation?
    @ObservationIgnored private var playWatch: NSKeyValueObservation?
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored private var resumeAt: Double?

    // a note being made
    var tool: Tool = .none
    var point: [Double]? = nil
    var area: [Double]? = nil
    var rangeIn: Double? = nil
    var rangeOut: Double? = nil
    var text = "" { didSet { if editing == nil { VideoNotesStore.shared.setTyping(artifactID, version: doc.version, text) } } }
    var editing: UUID? = nil  // a queued note being changed
    /// The `@model` tokens picked into the words being written (kept with the note it makes).
    var tokens: [ModelMention.Token] = []
    var selected: UUID? = nil

    // sending
    private(set) var sending = false
    var sendError = ""
    var undo: (note: VideoNote, index: Int)? = nil

    static func previewName(_ version: Int) -> String { "review-v\(version).mp4" }

    static let rates: [Float] = [0.25, 0.5, 0.75, 1, 1.25, 1.5, 2]
    /// The viewer on screen (the panel's header and Esc reach it).
    static weak var current: VideoViewerModel?

    init(doc: ArtifactDoc, manifest: VideoManifest, latest: Int) {
        artifactID = doc.id
        self.doc = doc
        self.manifest = manifest
        latestVersion = max(latest, doc.version)
        text = VideoNotesStore.shared.typing(doc.id, version: doc.version)
        player.actionAtItemEnd = .pause
        // playing or not as the player says (it stops by itself at the end)
        playWatch = player.observe(\.timeControlStatus) { [weak self] p, _ in
            let on = p.timeControlStatus != .paused
            Task { @MainActor in self?.playing = on }
        }
        observer = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 30), queue: .main) { [weak self] t in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.time = t.seconds.isFinite ? t.seconds : 0
                self.playing = self.player.timeControlStatus != .paused
            }
        }
    }

    func stop() {
        loadTask?.cancel()
        player.pause()
        player.replaceCurrentItem(with: nil)
        if let observer { player.removeTimeObserver(observer) }
        observer = nil
        playWatch = nil
    }

    // MARK: Versions

    var isOlder: Bool { doc.version < latestVersion }
    var fps: Double { manifest.fps > 0 ? manifest.fps : 30 }
    var duration: Double { manifest.duration }

    /// Another version: the playhead's time kept (clamped), paused.
    func show(_ d: ArtifactDoc, _ m: VideoManifest) {
        let keep = time
        let from = doc.version, wasOlder = isOlder, typed = editing == nil ? text : VideoNotesStore.shared.typing(artifactID, version: from)
        editing = nil
        doc = d; manifest = m
        latestVersion = max(latestVersion, d.version)
        clearMark(); rangeIn = nil; rangeOut = nil; selected = nil
        undo = nil  // (an undo is for the version it was offered on)
        sendError = ""
        text = VideoNotesStore.shared.typing(d.id, version: d.version)
        let carried = tokens
        tokens = []
        // words typed on a version a newer one overtook come along to the newest (notes go there),
        // unless something is being typed there already
        if wasOlder, d.version == latestVersion, d.version != from, text.isEmpty,
           !typed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            VideoNotesStore.shared.setTyping(artifactID, version: from, "")
            text = typed
            tokens = carried
        }
        resumeAt = min(keep, m.duration)
        player.pause()
        player.replaceCurrentItem(with: nil)  // (the old picture never plays under the new one's loading)
        statusWatch = nil
        startLoading()
    }

    // MARK: Loading the review copy

    func startLoading() {
        guard let c = AppStore.shared.client else { load = .failed("Not connected to a server"); return }
        loadTask?.cancel()
        let r = manifest.review, total = r.size
        let version = doc.version
        let name = Self.previewName(version)
        load = .loading(0, total)
        loadTask = Task {
            do {
                let url = try await BlobDownload.file(sha: r.sha, name: name, size: total, client: c) { done, all in
                    Task { @MainActor [weak self] in
                        guard let self, case .loading = self.load else { return }
                        self.load = .loading(done, all)
                    }
                }
                guard !Task.isCancelled, doc.version == version else { return }
                play(url)
            } catch is CancellationError {
                // (a cancel this viewer didn't ask for still says so, with Try Again)
                if !Task.isCancelled, doc.version == version { load = .failed("The download stopped.") }
            } catch {
                if !Task.isCancelled, doc.version == version { load = .failed(error.localizedDescription) }
            }
        }
    }

    private func play(_ url: URL) {
        let item = AVPlayerItem(url: url)
        item.audioTimePitchAlgorithm = .spectral  // (slower and faster keep the pitch)
        player.replaceCurrentItem(with: item)
        statusWatch = item.observe(\.status) { [weak self] item, _ in
            Task { @MainActor in
                guard let self, item === self.player.currentItem else { return }
                if item.status == .readyToPlay {
                    self.load = .ready
                    if let t = self.resumeAt { self.resumeAt = nil; self.seek(t) }
                } else if item.status == .failed {
                    self.load = .failed(item.error?.localizedDescription ?? "The preview can't be played.")
                }
            }
        }
    }

    // MARK: Transport

    func togglePlay() {
        if playing { player.pause() } else {
            // at the last frame (of the manifest, or of a review copy a little shorter): from the start
            let itemEnd = player.currentItem?.duration.seconds
            let end = min(duration, itemEnd.flatMap { $0.isFinite && $0 > 0 ? $0 : nil } ?? duration)
            if frame >= lastFrame || time >= end - 1 / fps { seek(0) }
            player.playImmediately(atRate: rate)
        }
        playing.toggle()
    }

    func pause() { player.pause(); playing = false }

    /// The frame shown: frame k covers k / fps up to the next (the review copy and the full file
    /// alike). A note and a range take its moment.
    var frame: Int { min(Int((time * fps + 1e-6).rounded(.down)), lastFrame) }
    /// The last frame: the one that starts before the end.
    var lastFrame: Int { max(0, Int((duration * fps - 1e-6).rounded(.up)) - 1) }
    var frameTime: Double { Double(frame) / fps }

    func seek(_ t: Double) {
        let c = min(max(t, 0), duration)
        time = c
        player.seek(to: CMTime(seconds: c, preferredTimescale: 600_000), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    func seekFrame(_ k: Int) {
        seek(Double(min(max(k, 0), lastFrame)) / fps + 0.0001)
    }

    func step(_ frames: Int) { pause(); seekFrame(frame + frames) }

    func jump(_ seconds: Double) { seek(time + seconds) }

    func slower() { setRate(Self.rates.last { $0 < rate } ?? rate) }
    func faster() { setRate(Self.rates.first { $0 > rate } ?? rate) }
    func setRate(_ r: Float) {
        rate = r
        if playing { player.rate = r }
    }

    // MARK: Marks and range

    var hasMark: Bool { point != nil || area != nil }
    func clearMark() { point = nil; area = nil }

    func choose(_ t: Tool) {
        tool = tool == t ? .none : t
        if tool == .none { clearMark() }
    }

    /// Enter on the video: the chosen mark in the middle.
    func markMiddle() {
        switch tool {
        case .point: point = [0.5, 0.5]; area = nil
        case .area: area = [0.4, 0.4, 0.2, 0.2]; point = nil
        case .none: tool = .point; point = [0.5, 0.5]
        }
        pause()
    }

    /// Arrow keys on the video: move the mark (Shift: resize an area).
    func nudge(dx: Double, dy: Double, resize: Bool) {
        if var p = point {
            p[0] = min(max(p[0] + dx, 0), 1); p[1] = min(max(p[1] + dy, 0), 1); point = p
        } else if var a = area {
            if resize {
                a[2] = min(max(a[2] + dx, 0.01), 1 - a[0]); a[3] = min(max(a[3] + dy, 0.01), 1 - a[1])
            } else {
                a[0] = min(max(a[0] + dx, 0), 1 - a[2]); a[1] = min(max(a[1] + dy, 0), 1 - a[3])
            }
            area = a
        }
    }

    func markIn() { let t = frameTime; rangeIn = t; if let o = rangeOut, o <= t { rangeOut = nil } }
    func markOut() {
        let t = frameTime
        if rangeIn == nil { rangeIn = 0 }
        if t > (rangeIn ?? 0) { rangeOut = t }
    }
    func clearRange() { rangeIn = nil; rangeOut = nil }

    /// Esc: the mark, then the range; false when there was neither (the caller goes on).
    func escape() -> Bool {
        if hasMark { clearMark(); return true }
        if rangeIn != nil || rangeOut != nil { clearRange(); return true }
        if editing != nil { endEdit(); clearMark(); return true }
        return false
    }

    // MARK: Notes

    var drafts: [VideoNote] { VideoNotesStore.shared.drafts(artifactID, version: doc.version) }
    var canNote: Bool { !isOlder }

    /// Adds the note being written (or saves the one being edited).
    func addNote() {
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty, canNote || editing != nil else { return }
        var list = drafts
        let said = ModelMention.payload(text, tokens).map { $0.text() }
        if let id = editing, let i = list.firstIndex(where: { $0.id == id }) {
            list[i].text = text
            list[i].mentions = said
            if hasMark { list[i].mark = point != nil ? "point" : "area"; list[i].point = point; list[i].area = area }
        } else {
            guard list.count < VideoReview.maxNotes else { AppStore.shared.toast("At most \(VideoReview.maxNotes) changes a review."); return }
            let at = rangeIn ?? frameTime
            var n = VideoNote(at: at, text: text)
            n.mentions = said
            if let o = rangeOut, o > at { n.to = o }
            if let p = point { n.mark = "point"; n.point = p } else if let a = area { n.mark = "area"; n.area = a }
            list.append(n)
        }
        VideoNotesStore.shared.setDrafts(artifactID, version: doc.version, list)
        if editing != nil { endEdit() } else { text = ""; tokens = [] }
        clearMark(); clearRange(); tool = .none
    }

    /// Out of changing a note: the field shows again the words typed before it (kept in the store).
    func endEdit() {
        editing = nil
        tokens = []
        text = VideoNotesStore.shared.typing(artifactID, version: doc.version)
    }

    func edit(_ n: VideoNote) {
        editing = n.id; selected = n.id
        text = n.text
        tokens = Self.tokens(n.mentions)
        point = n.point; area = n.area
        tool = n.mark == "area" ? .area : (n.mark == "point" ? .point : .none)
        seek(n.at)
        pause()
    }

    /// A note's mentions (their JSON text) as tokens.
    static func tokens(_ mentions: [String]) -> [ModelMention.Token] {
        mentions.compactMap { m in
            guard let j = try? JSON(data: Data(m.utf8)), !j["text"].string.isEmpty, !j["model_id"].string.isEmpty else { return nil }
            return .init(token: j["text"].string, model: j["model_id"].string)
        }
    }

    /// The notes' mentions for the message: each once, at most 10.
    static func mentions(of notes: [VideoNote]) -> [JSON] {
        var seen = Set<String>(), out: [JSON] = []
        for n in notes {
            for t in tokens(n.mentions) where n.text.contains(t.token) && !seen.contains(t.token) && out.count < 10 {
                seen.insert(t.token)
                out.append(["model_id": .string(t.model), "text": .string(t.token)])
            }
        }
        return out
    }

    func delete(_ n: VideoNote) {
        var list = drafts
        guard let i = list.firstIndex(where: { $0.id == n.id }) else { return }
        list.remove(at: i)
        undo = (n, i)
        VideoNotesStore.shared.setDrafts(artifactID, version: doc.version, list)
        if editing == n.id { endEdit() }
    }

    func undoDelete() {
        guard let u = undo else { return }
        var list = drafts
        list.insert(u.note, at: min(u.index, list.count))
        VideoNotesStore.shared.setDrafts(artifactID, version: doc.version, list)
        undo = nil
    }

    func move(_ n: VideoNote, by d: Int) {
        var list = drafts
        guard let i = list.firstIndex(where: { $0.id == n.id }), list.indices.contains(i + d) else { return }
        list.swapAt(i, i + d)
        VideoNotesStore.shared.setDrafts(artifactID, version: doc.version, list)
    }

    func goTo(_ n: VideoNote) { selected = n.id; pause(); seek(n.at) }

    /// [ and ]: the previous or next note by time.
    func neighbour(_ d: Int) {
        let sorted = drafts.sorted { $0.at < $1.at }
        let target = d < 0 ? sorted.last { $0.at < time - 0.5 / fps } : sorted.first { $0.at > time + 0.5 / fps }
        if let t = target { goTo(t) }
    }

    // MARK: Sending

    /// The chat that made the video when it's there and not archived, else the chat open when it's
    /// in the same project; nil: Send is disabled.
    var target: ChatThread? {
        let store = AppStore.shared
        if let t = store.threads[doc.threadID], !store.isArchived(t) { return t }
        if let t = store.chat?.thread, t.projectID == doc.projectID { return t }
        return nil
    }

    /// The notes that go: the shown version's (an older one's too: those left on it when a newer came).
    var sendCount: Int { drafts.count }

    func send() {
        guard !sending, let to = target, let c = AppStore.shared.client else { return }
        if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { addNote() }  // text typed but not added goes too
        let version = doc.version, m = manifest
        let notes = drafts
        guard !notes.isEmpty else { return }
        let meta = VideoReview.Meta(artifact: artifactID, version: version, title: doc.title, duration: m.duration,
                                    width: m.width, height: m.height, fps: m.fps)
        let clean = VideoReview.clean(notes, duration: m.duration, fps: m.fps)
        let file = VideoReview.notesJSON(meta, clean)
        guard file.count <= VideoReview.maxFileBytes else { sendError = "Too many words for one review: send fewer changes."; return }
        let message = VideoReview.message(meta, clean)
        // one client id for every retry of the same text
        let entry = VideoNotesStore.shared.entry(artifactID)
        let clientID = entry.clientText == message && entry.clientID != nil ? entry.clientID! : "vr-" + UUID().uuidString.lowercased()
        VideoNotesStore.shared.setClient(artifactID, clientID: clientID, text: message)
        sending = true; sendError = ""
        let id = artifactID
        Task {
            do {
                let a = try await c.upload("POST", "/threads/\(to.id)/attachments", data: file, contentType: "application/json",
                                           query: ["name": VideoReview.fileName(id, version: version)])
                var body: [String: JSON] = [
                    "text": .string(message), "grant": ["push": false, "pr": false],
                    "attachments": [["sha": a["sha"], "name": a["name"]]], "client_id": .string(clientID),
                ]
                let said = Self.mentions(of: notes)
                if !said.isEmpty { body["mentions"] = .array(said) }
                _ = try await c.call("POST", "/threads/\(to.id)/messages", body: .object(body))
                VideoNotesStore.shared.markSent(id, version: version, notes: notes)
                sending = false
                AppStore.shared.toast(notes.count == 1 ? "Sent 1 change to \(AppStore.shared.chatLabel(to))" : "Sent \(notes.count) changes to \(AppStore.shared.chatLabel(to))")
            } catch {
                sending = false
                sendError = "Couldn't send. Your changes are kept."
            }
        }
    }

    // MARK: Downloads

    /// `cache`: the name it's kept under (the preview the viewer plays: no second download).
    func save(sha: String, name: String, size: Int64, cache: String? = nil) {
        guard let c = AppStore.shared.client else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = ArtifactFiles.clean(name)
        guard panel.runModal() == .OK, let dest = panel.url else { return }
        AppStore.shared.toast("Downloading \(name)…")
        Task {
            do {
                let u = try await BlobDownload.file(sha: sha, name: cache ?? name, size: size, client: c)
                try? FileManager.default.removeItem(at: dest)
                try FileManager.default.copyItem(at: u, to: dest)
                Quarantine.mark(dest)
                AppStore.shared.toast("Saved \(dest.lastPathComponent)")
            } catch {
                AppStore.shared.toast("Couldn't download: " + error.localizedDescription, error: true)
            }
        }
    }

    /// This frame as a PNG, from the review copy at the playhead's frame.
    func saveFrame() {
        guard let asset = player.currentItem?.asset else { return }
        let k = frame
        let panel = NSSavePanel()
        panel.nameFieldStringValue = ArtifactFiles.clean("\(doc.title) v\(doc.version) frame \(k).png")
        guard panel.runModal() == .OK, let dest = panel.url else { return }
        let gen = AVAssetImageGenerator(asset: asset)
        gen.requestedTimeToleranceBefore = .zero
        gen.requestedTimeToleranceAfter = .zero
        gen.appliesPreferredTrackTransform = true
        let t = CMTime(seconds: Double(k) / fps + 0.0001, preferredTimescale: 600_000)
        Task {
            do {
                let (img, _) = try await gen.image(at: t)
                let rep = NSBitmapImageRep(cgImage: img)
                try rep.representation(using: .png, properties: [:])?.write(to: dest)
                AppStore.shared.toast("Saved \(dest.lastPathComponent)")
            } catch {
                AppStore.shared.toast("Couldn't save the frame: " + error.localizedDescription, error: true)
            }
        }
    }
}

@MainActor extension AppStore {
    /// How an `@` mention names a model in a message ("@Sonnet 4.5", with its name or provider when two read alike).
    func mentionLabel(_ m: LLMModel) -> String {
        var label = m.caps.label
        if let r = label.range(of: ": ", options: .backwards) { label = String(label[r.upperBound...]) }
        label = label.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        if label.isEmpty { label = m.name }
        func lab(_ x: LLMModel) -> String {
            var l = x.caps.label
            if let r = l.range(of: ": ", options: .backwards) { l = String(l[r.upperBound...]) }
            return (l.isEmpty ? x.name : l).lowercased()
        }
        var out = label
        if models.contains(where: { $0.id != m.id && $0.providerID == m.providerID && lab($0) == label.lowercased() }) { out += " (\(m.name))" }
        if models.contains(where: { $0.providerID != m.providerID && lab($0) == label.lowercased() }) { out += " · " + providerName(m.providerID) }
        return out
    }
}
