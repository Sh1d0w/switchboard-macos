import Foundation

/// A version of a video artifact: its manifest (`sbvideo` 1; client contract, "Videos and review
/// notes"). Every string in it is the agent's: shown as plain text, never Markdown.
struct VideoManifest: Equatable, Sendable {
    struct File: Equatable, Sendable { var sha: String; var name: String; var mime: String; var size: Int64 }
    struct Review: Equatable, Sendable { var sha: String; var size: Int64; var width: Int; var height: Int }
    struct Poster: Equatable, Sendable { var sha: String; var w: Int; var h: Int; var at: Double }
    struct Caption: Equatable, Sendable { var sha: String; var name: String; var lang: String }
    struct Chapter: Equatable, Sendable { var t: Double; var title: String }
    struct Change: Equatable, Sendable { var n: Int; var status: String; var at: Double?; var text: String }
    struct Check: Equatable, Sendable { var name: String; var ok: Bool; var text: String }

    var duration: Double
    var width: Int
    var height: Int
    var fps: Double
    var file: File?
    var fileRemoved: Bool
    var review: Review
    var poster: Poster
    var captions: [Caption]
    var chapters: [Chapter]
    var summary: String
    var fromNotes: (version: Int, count: Int)?
    var changes: [Change]
    var checks: [Check]

    static func == (a: VideoManifest, b: VideoManifest) -> Bool {
        a.review == b.review && a.poster == b.poster && a.file == b.file && a.duration == b.duration && a.changes == b.changes
            && a.summary == b.summary && a.chapters == b.chapters && a.captions == b.captions && a.fileRemoved == b.fileRemoved
    }

    /// The manifest in an artifact's content; nil when it isn't one to play (not `sbvideo` 1, no
    /// review copy or poster, no duration above 0): the app shows the JSON as text then.
    static func parse(_ content: String) -> VideoManifest? {
        guard let j = try? JSON(data: Data(content.utf8)), j["sbvideo"].intOrNil == 1 else { return nil }
        let r = j["review"], p = j["poster"]
        guard let dur = j["duration"].doubleOrNil, dur > 0, dur.isFinite,
              APIClient.validSha(r["sha"].string), APIClient.validSha(p["sha"].string) else { return nil }
        let f = j["file"]
        let fps = j["fps"].doubleOrNil ?? 0
        return VideoManifest(
            duration: dur, width: j["width"].int, height: j["height"].int, fps: fps.isFinite && fps > 0 ? fps : 0,
            file: APIClient.validSha(f["sha"].string)
                ? File(sha: f["sha"].string, name: f["name"].string, mime: f["mime"].string, size: f["size"].int64) : nil,
            fileRemoved: j["file_removed"].bool,
            review: Review(sha: r["sha"].string, size: r["size"].int64, width: r["width"].int, height: r["height"].int),
            poster: Poster(sha: p["sha"].string, w: p["w"].int, h: p["h"].int, at: p["at"].doubleOrNil ?? 0),
            captions: j["captions"].array.prefix(20).compactMap { c in
                APIClient.validSha(c["sha"].string) ? Caption(sha: c["sha"].string, name: c["name"].string, lang: c["lang"].string) : nil
            },
            chapters: j["chapters"].array.prefix(200).compactMap { c in
                c["t"].doubleOrNil.map { Chapter(t: $0, title: c["title"].string) }
            },
            summary: String(j["summary"].string.prefix(2000)),
            fromNotes: j["from_notes"]["version"].intOrNil.map { ($0, j["from_notes"]["count"].int) },
            changes: j["changes"].array.prefix(100).map { c in
                Change(n: c["n"].int, status: c["status"].string, at: c["at"].doubleOrNil, text: String(c["text"].string.prefix(500)))
            },
            checks: j["checks"].array.map { Check(name: $0["name"].string, ok: $0["ok"].bool, text: $0["text"].string) })
    }

    /// The length as a card says it: 1:24, 1:02:05.
    static func length(_ seconds: Double) -> String {
        let s = Int(seconds.rounded())
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s % 3600 / 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
    }
}

/// Manifests read for cards, by artifact and version (a version's manifest never changes).
@MainActor @Observable
final class VideoManifests {
    static let shared = VideoManifests()
    private(set) var byKey: [String: VideoManifest] = [:]
    /// Artifacts the server says are gone (a 404).
    private(set) var gone: Set<String> = []
    @ObservationIgnored private var asked: Set<String> = []

    func manifest(_ id: String, version: Int) -> VideoManifest? { byKey["\(id)@\(version)"] }

    func load(_ id: String, version: Int) {
        let key = "\(id)@\(version)"
        guard !asked.contains(key), let c = AppStore.shared.client else { return }
        asked.insert(key)
        Task {
            do {
                let j = try await c.get("/artifacts/\(id)", query: ["version": String(version)])
                if let m = VideoManifest.parse(j["content"].string) { byKey[key] = m }
            } catch let e as AppError where e.status == 404 {
                gone.insert(id)
                VideoNotesStore.shared.forget(id)
            } catch {
                asked.remove(key)  // (asked again next time)
            }
        }
    }

    func markGone(_ ids: [String]) {
        for id in ids { gone.insert(id); VideoNotesStore.shared.forget(id) }
    }
}

extension JSON {
    var doubleOrNil: Double? { if case .number(let n) = self, n.isFinite { return n } else { return nil } }
}
