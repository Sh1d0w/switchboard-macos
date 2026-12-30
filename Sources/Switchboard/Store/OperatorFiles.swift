import AppKit
import Foundation
import UniformTypeIdentifiers

/// The files waiting in Operator's message box (OPS-010), each conversation's its own: added by the
/// picker, a drop or a paste, uploaded at once to the conversation, removed there too. A chat's
/// limits, words and chunked uploads hold. A new conversation has no place on the server yet: its
/// first file asks for one (`needsHolder`), and the files wait for `adopt`.
@MainActor final class OperatorFiles {
    /// The files, and a send waiting for them.
    let state = ComposerState()
    /// The conversation they go to ("" a new one).
    private(set) var convID = ""
    weak var store: AppStore?
    /// Files taken up already (uploading, or there).
    private var started: Set<UUID> = []

    var needsHolder: () -> Void = {}
    /// An upload ended, or a file left the box.
    var settled: () -> Void = {}
    /// The last file was removed (not sent).
    var emptied: () -> Void = {}

    init(convID: String, store: AppStore?) { self.convID = convID; self.store = store }

    var anyFailed: Bool { state.files.contains { !$0.error.isEmpty } }
    var anyUploading: Bool { state.files.contains { $0.uploading } }
    private var holder: String { "/operator/conversations/\(convID)" }

    // MARK: Adding

    func attach(urls: [URL]) { for u in urls { attach(url: u) } }

    private func attach(url: URL) {
        guard let limits = room(), !state.files.contains(where: { $0.path == url }) else { return }
        var isDir: ObjCBool = false
        FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir)
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        var f = PendingFile(name: url.lastPathComponent, path: url, size: size,
                            mime: UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "application/octet-stream")
        f.error = isDir.boolValue ? "Folders can't be attached" : ChatSession.refusal(size: Int64(size), others: state.files, limits: limits)
        add(f)
    }

    func attach(data: Data, name: String, mime: String) {
        guard let limits = room() else { return }
        var f = PendingFile(name: name, path: nil, size: data.count, mime: mime, data: data)
        // (pasted bytes go in one request)
        f.error = ChatSession.refusal(size: Int64(data.count), others: state.files, limits: limits.chunked ? UploadLimits(maxMessage: limits.maxMessage, chunked: true) : limits)
        add(f)
    }

    /// True when the clipboard held files or a picture alone (attached then).
    func paste(_ pb: NSPasteboard = .general) -> Bool {
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty {
            attach(urls: urls); return true
        }
        if pb.string(forType: .string) == nil, let img = NSImage(pasteboard: pb), let tiff = img.tiffRepresentation,
           let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
            let f = DateFormatter(); f.dateFormat = "HH.mm.ss"
            attach(data: png, name: "Pasted image \(f.string(from: Date())).png", mime: "image/png")
            return true
        }
        return false
    }

    private func room() -> UploadLimits? {
        guard let store else { return nil }
        let limits = store.uploadLimits
        if state.files.count >= limits.maxFiles { store.toast("Up to \(limits.maxFiles) files a message", error: true); return nil }
        return limits
    }

    private func add(_ f: PendingFile) {
        state.files.append(f)
        guard f.error.isEmpty else { return }
        if convID.isEmpty { needsHolder() } else { upload(f) }
    }

    // MARK: Its conversation

    /// The new conversation was made: what waited for it goes to it.
    func adopt(_ id: String) {
        convID = id
        for f in state.files where f.uploading && !started.contains(f.id) { upload(f) }
    }

    /// It couldn't be made: the files that waited for it say why.
    func adoptFailed(_ error: String) {
        for i in state.files.indices where state.files[i].uploading { state.files[i].error = error }
        state.sendQueued = false
    }

    /// Its conversation is gone, or left: nothing of it stays (the server drops what it had).
    func drop() {
        let going = state.uploads.values
        state.uploads = [:]; state.files = []; state.sendQueued = false
        started = []
        going.forEach { $0.cancel() }
    }

    /// The message's now: out of the box.
    func take() -> [PendingFile] {
        let f = state.files
        state.files = []; started = []
        return f
    }

    /// A message that didn't go gives its files back, unless others wait here by now.
    func giveBack(_ files: [PendingFile]) { if state.files.isEmpty { state.files = files } }

    /// Removed before sending: gone from the server at once.
    func remove(_ f: PendingFile) {
        guard let now = state.files.first(where: { $0.id == f.id }) else { return }
        state.uploads.removeValue(forKey: f.id)?.cancel()
        state.files.removeAll { $0.id == f.id }
        if !now.sha.isEmpty { forget(now.sha, holder: holder) }
        if convID.isEmpty && state.files.isEmpty { state.sendQueued = false } else { settled() }
        if state.files.isEmpty { emptied() }
    }

    private func forget(_ sha: String, holder: String) {
        let c = store?.client
        Task { _ = try? await c?.call("DELETE", "\(holder)/attachments/\(sha)") }
    }

    // MARK: Uploading

    private func upload(_ f: PendingFile) {
        started.insert(f.id)
        guard let store, let c = store.client else { return fail(f.id, "Not connected") }
        let holder = self.holder, size = Int64(f.size)
        if let url = f.path, size > UploadLimits.small {
            // a large file, in chunks, in its turn
            let up = ChunkedUpload(threadID: convID, url: url, name: f.name, size: size, limits: store.uploadLimits, holder: holder) { [weak store] in store?.client }
            state.uploads[f.id] = up
            let show = { [weak self, weak up] in
                guard let self, let up else { return }
                self.update(f.id) {
                    $0.note = up.note
                    $0.progress = Double(min(max(up.sent, up.offset), size)) / Double(size)
                }
            }
            up.onChange = show
            show()
            Task {
                let outcome = await UploadLine.shared.run(up)
                state.uploads[f.id] = nil
                switch outcome {
                case .done(let j): done(f.id, j, holder: holder)
                case .failed(let e): fail(f.id, e)
                case .cancelled: break
                }
            }
            return
        }
        guard let data = f.data ?? f.path.flatMap({ try? Data(contentsOf: $0) }) else { return fail(f.id, "Can't read this file.") }
        Task {
            do {
                let j = try await c.upload("POST", holder + "/attachments", data: data, query: ["name": f.name]) { p in
                    Task { @MainActor in self.update(f.id) { $0.progress = p } }
                }
                done(f.id, j, holder: holder)
            } catch {
                let msg = error.localizedDescription
                fail(f.id, msg.contains("in time") ? "The upload timed out." : msg)
            }
        }
    }

    private func update(_ id: UUID, _ change: (inout PendingFile) -> Void) {
        if let i = state.files.firstIndex(where: { $0.id == id }) { change(&state.files[i]) }
    }

    private func done(_ id: UUID, _ j: JSON, holder: String) {
        guard state.files.contains(where: { $0.id == id }) else {
            // removed while it went: the server forgets it too
            return forget(j["sha"].string, holder: holder)
        }
        update(id) {
            $0.sha = j["sha"].string; $0.mime = j["mime"].string; $0.name = j["name"].string; $0.size = j["size"].int
            $0.preview = j["preview"]; $0.remark = j["note"].string; $0.note = ""; $0.progress = 1
        }
        settled()
    }

    private func fail(_ id: UUID, _ error: String) {
        update(id) { $0.error = error; $0.note = "" }
        settled()
    }
}
