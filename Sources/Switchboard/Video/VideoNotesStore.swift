import Foundation

/// Review notes kept on this Mac until sent, per video artifact and version, written on every
/// change (they survive closing the viewer and the app); sent groups kept read-only. The server
/// has no model for them (client contract, "Videos and review notes").
@MainActor @Observable
final class VideoNotesStore {
    static let shared = VideoNotesStore()

    struct Sent: Codable, Equatable, Identifiable {
        var id = UUID()
        var version: Int
        var at: Date
        var notes: [VideoNote]
    }

    struct Entry: Codable, Equatable {
        /// Drafts by version ("3").
        var drafts: [String: [VideoNote]] = [:]
        var sent: [Sent] = []
        /// The client id of a send under way, kept for its retries.
        var clientID: String? = nil
        var clientText: String? = nil
        /// Words typed but not yet added, by version (kept when the viewer closes).
        var typing: [String: String]? = nil
    }

    private(set) var entries: [String: Entry] = [:]
    @ObservationIgnored private var loaded: Set<String> = []

    let dir: URL

    /// `dir`: where the notes are kept (Application Support/Switchboard/video-notes; a test's own).
    init(dir: URL? = nil) {
        let d = dir ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Switchboard/video-notes", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        self.dir = d
    }

    private func url(_ id: String) -> URL { dir.appendingPathComponent(BlobCache.safeName(id) + ".json") }

    func entry(_ id: String) -> Entry {
        if !loaded.contains(id) {
            loaded.insert(id)
            if let d = try? Data(contentsOf: url(id)), let e = try? JSONDecoder().decode(Entry.self, from: d) { entries[id] = e }
        }
        return entries[id] ?? Entry()
    }

    func drafts(_ id: String, version: Int) -> [VideoNote] { entry(id).drafts[String(version)] ?? [] }

    /// Drafts waiting for this video, every version together (the card's "N changes not sent").
    func waiting(_ id: String) -> Int { entry(id).drafts.values.reduce(0) { $0 + $1.count } }

    /// The versions holding drafts, oldest first.
    func draftVersions(_ id: String) -> [Int] { entry(id).drafts.filter { !$0.value.isEmpty }.keys.compactMap(Int.init).sorted() }

    func setDrafts(_ id: String, version: Int, _ notes: [VideoNote]) {
        var e = entry(id)
        e.drafts[String(version)] = notes.isEmpty ? nil : notes
        save(id, e)
    }

    func typing(_ id: String, version: Int) -> String { entry(id).typing?[String(version)] ?? "" }

    func setTyping(_ id: String, version: Int, _ text: String) {
        var e = entry(id)
        guard (e.typing?[String(version)] ?? "") != text else { return }
        var t = e.typing ?? [:]
        t[String(version)] = text.isEmpty ? nil : text
        e.typing = t.isEmpty ? nil : t
        save(id, e)
    }

    func setClient(_ id: String, clientID: String?, text: String?) {
        var e = entry(id)
        e.clientID = clientID; e.clientText = text
        save(id, e)
    }

    /// These drafts of `version` went: they become a sent group (any added or changed meanwhile stay).
    func markSent(_ id: String, version: Int, notes: [VideoNote]) {
        var e = entry(id)
        let left = (e.drafts[String(version)] ?? []).filter { d in !notes.contains(d) }
        e.drafts[String(version)] = left.isEmpty ? nil : left
        e.sent.append(Sent(version: version, at: Date(), notes: notes))
        e.clientID = nil; e.clientText = nil
        save(id, e)
    }

    /// A deleted video: its notes go.
    func forget(_ id: String) {
        entries[id] = nil
        loaded.insert(id)
        try? FileManager.default.removeItem(at: url(id))
    }

    private func save(_ id: String, _ e: Entry) {
        entries[id] = e
        if e.drafts.isEmpty && e.sent.isEmpty && e.clientID == nil && e.typing == nil {
            try? FileManager.default.removeItem(at: url(id)); return
        }
        if let d = try? JSONEncoder().encode(e) { try? d.write(to: url(id), options: .atomic) }
    }
}
