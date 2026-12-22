import SwiftUI

/// A video artifact in the transcript: its poster with the length, "Video · version N · new"
/// (or updated), and the notes on this Mac not yet sent; dimmed and closed when it's deleted.
struct VideoCard: View {
    @Environment(AppStore.self) private var store
    let row: Row
    @State private var manifests = VideoManifests.shared
    @State private var notes = VideoNotesStore.shared
    @State private var poster: NSImage?

    var body: some View {
        let p = row.payload
        let id = p["id"].string, version = max(1, p["version"].int)
        let deleted = row.deleted || manifests.gone.contains(id)
        let m = manifests.manifest(id, version: version)
        let waiting = deleted ? 0 : notes.waiting(id)
        Button { if !deleted { store.openArtifact(id) } } label: {
            HStack(spacing: 12) {
                ZStack(alignment: .bottomTrailing) {
                    Group {
                        if let poster { Image(nsImage: poster).resizable().aspectRatio(contentMode: .fill) } else {
                            Color.black.overlay(Image(systemName: "film").foregroundStyle(.white.opacity(0.6)))
                        }
                    }
                    .frame(width: 128, height: 72).clipped()
                    if let m {
                        Text(VideoManifest.length(m.duration)).font(.caption2.monospacedDigit().weight(.semibold))
                            .padding(.horizontal, 4).padding(.vertical, 1)
                            .background(.black.opacity(0.7), in: RoundedRectangle(cornerRadius: 3))
                            .foregroundStyle(.white).padding(4)
                    }
                    if !deleted {
                        Image(systemName: "play.circle.fill").font(.title2).foregroundStyle(.white.opacity(0.9))
                            .frame(width: 128, height: 72)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 6))
                VStack(alignment: .leading, spacing: 2) {
                    Text(row.title).fontWeight(.semibold).lineLimit(1)
                    Text(subtitle(p, deleted: deleted, waiting: waiting)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                if !deleted { Image(systemName: "chevron.right").foregroundStyle(.tertiary) }
            }
            .padding(10)
            .background(.background.secondary, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.quaternary))
            .opacity(deleted ? 0.5 : 1)
        }
        .buttonStyle(.plain)
        .disabled(deleted)
        .accessibilityLabel("Video \(row.title)")
        .task(id: "\(id)@\(version)") {
            guard !deleted else { return }
            manifests.load(id, version: version)
        }
        .task(id: m?.poster.sha) {
            guard let sha = m?.poster.sha, let c = store.client, let d = try? await BlobCache.shared.data(sha: sha, client: c) else { return }
            poster = Media.strictImage(d)  // (a damaged poster is none: the card's fallback shows)
        }
    }

    private func subtitle(_ p: JSON, deleted: Bool, waiting: Int) -> String {
        var s = "Video · version \(max(1, p["version"].int)) · " + (deleted ? "deleted" : (p["action"].string == "created" ? "new" : "updated"))
        if waiting > 0 { s += " · \(waiting) \(waiting == 1 ? "change" : "changes") not sent" }
        return s
    }
}
