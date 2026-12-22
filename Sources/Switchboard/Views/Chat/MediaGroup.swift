import AVKit
import ImageIO
import SwiftUI

/// Which media show as pictures and videos (whatever their case, any parameters dropped, as the
/// desktop and Android match them).
enum Media {
    static let pictures: Set<String> = ["image/png", "image/jpeg", "image/gif", "image/webp", "image/bmp"]
    static let videos: Set<String> = ["video/mp4", "video/webm", "video/quicktime", "video/x-matroska"]

    static func base(_ mime: String) -> String {
        (mime.split(separator: ";", maxSplits: 1).first.map(String.init) ?? "").trimmingCharacters(in: .whitespaces).lowercased()
    }
    static func isImage(_ mime: String) -> Bool { pictures.contains(base(mime)) }
    static func isVideo(_ mime: String) -> Bool { videos.contains(base(mime)) }
    /// Pictures and videos group into tiles; a document or a file is a row of its own.
    static func tileable(_ mime: String) -> Bool { isImage(mime) || isVideo(mime) }

    /// The tile block's grid: as many columns as the room allows (two to five), squares at most
    /// 148 wide, at most `cap` shown and "+N" for the rest.
    struct Grid: Equatable { var cols: Int; var tile: CGFloat; var shown: Int; var hidden: Int }
    static func grid(count: Int, width: CGFloat, cap: Int = 8) -> Grid {
        let side: CGFloat = 148
        let cols = max(2, min(5, Int(((width + 6) / (side + 6)).rounded(.down))))
        let tile = min(side, (width - CGFloat(cols - 1) * 6) / CGFloat(cols))
        let shown = min(count, cap)
        return Grid(cols: cols, tile: tile, shown: shown, hidden: count - shown)
    }

    /// A video's poster, decoded strictly: a damaged or cut-off file is no poster (the film icon
    /// shows), not half a picture.
    static func strictImage(_ d: Data) -> NSImage? {
        guard let src = CGImageSourceCreateWithData(d as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetCount(src) > 0, CGImageSourceGetStatus(src) == .statusComplete,
              CGImageSourceGetStatusAtIndex(src, 0) == .statusComplete,
              let cg = CGImageSourceCreateImageAtIndex(src, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
        else { return nil }
        // (a JPEG cut short still reads as complete to ImageIO: it must end with its EOI marker)
        if d.count >= 2, d[d.startIndex] == 0xFF, d[d.startIndex + 1] == 0xD8 {
            let tail = d.suffix(64)
            guard tail.indices.contains(where: { $0 + 1 < d.endIndex && d[$0] == 0xFF && d[$0 + 1] == 0xD9 }) else { return nil }
        }
        return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
    }
}

/// A video's poster from the server's blobs, decoded strictly; `failed` when it won't show.
struct PosterImage: View {
    @Environment(AppStore.self) private var store
    let sha: String
    @Binding var failed: Bool
    @State private var image: NSImage? = nil

    var body: some View {
        Group {
            if let image { Image(nsImage: image).resizable().scaledToFill() } else { Color.clear }
        }
        .task(id: sha) {
            guard let c = store.client, APIClient.validSha(sha) else { failed = true; return }
            if let d = try? await BlobCache.shared.data(sha: sha, client: c), let i = Media.strictImage(d) { image = i } else { failed = true }
        }
    }
}

/// A run of the agent's pictures and videos: uniform square tiles, cover-cropped, at most eight
/// and "+N" for the rest. A tile opens the viewer on it, with the run's whole list (pictures and
/// videos mixed); "+N" opens it on the first hidden one. Nothing of a video is fetched until it's
/// opened. Captions are in the viewer.
struct MediaGroupView: View {
    let files: [JSON]
    var maxWidth: CGFloat = 640
    var cap = 8

    var body: some View {
        let g = Media.grid(count: files.count, width: maxWidth, cap: cap)
        LazyVGrid(columns: Array(repeating: GridItem(.fixed(g.tile), spacing: 6), count: g.cols), alignment: .leading, spacing: 6) {
            ForEach(0..<g.shown, id: \.self) { i in
                MediaTile(file: files[i]) { MediaViewer.open(files, at: i) }
                    .frame(width: g.tile, height: g.tile)
            }
            if g.hidden > 0 {
                Button { MediaViewer.open(files, at: g.shown) } label: {
                    VStack(spacing: 0) {
                        Text("+\(g.hidden)").font(.title3.weight(.semibold))
                        Text("more").font(.caption).foregroundStyle(.secondary)
                    }
                    .frame(width: g.tile, height: g.tile)
                    .background(.background.secondary, in: RoundedRectangle(cornerRadius: 14))
                    .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(.quaternary))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(g.hidden) more")
            }
        }
        .frame(width: CGFloat(g.cols) * g.tile + CGFloat(g.cols - 1) * 6, alignment: .leading)
    }
}

private struct MediaTile: View {
    @Environment(AppStore.self) private var store
    let file: JSON
    var onOpen: () -> Void
    @State private var hover = false
    @State private var posterFailed = false

    var body: some View {
        let video = Media.isVideo(file["mime"].string)
        let poster = file["poster"]["sha"].string
        let hasPoster = video && APIClient.validSha(poster) && !posterFailed
        ZStack {
            RoundedRectangle(cornerRadius: 14).fill(.background.secondary)
            if !video {
                BlobImage(sha: file["sha"].string)
            } else if hasPoster {
                PosterImage(sha: poster, failed: $posterFailed)
                Image(systemName: "play.fill").font(.system(size: 16)).foregroundStyle(.white).offset(x: 1)
                    .frame(width: 36, height: 36).background(.black.opacity(0.55), in: Circle())
            } else {
                // no poster, or it wouldn't load: a film icon (it still opens)
                Image(systemName: "film").font(.system(size: 26)).foregroundStyle(.secondary)
            }
            Color.white.opacity(hover ? 0.07 : 0)
        }
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(.quaternary))
        .overlay(alignment: .topTrailing) {
            if hover && APIClient.validSha(file["sha"].string) {
                Button { store.saveBlob(sha: file["sha"].string, name: file["name"].string, mime: file["mime"].string) } label: {
                    Image(systemName: "arrow.down").font(.system(size: 12, weight: .semibold)).foregroundStyle(.white)
                        .frame(width: 28, height: 28).background(.black.opacity(0.55), in: Circle())
                }
                .buttonStyle(.plain).padding(6).help("Download")
                .accessibilityLabel("Download \(file["name"].string)")
            }
        }
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .onTapGesture(perform: onOpen)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(file["name"].string.isEmpty ? (video ? "video" : "picture") : file["name"].string)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { onOpen() }
    }
}

enum MediaViewer {
    /// The viewer on one of a run's items: pictures and videos step through together.
    @MainActor static func open(_ files: [JSON], at i: Int) {
        let lb = LightboxModel.shared
        lb.items = files.map { LightboxItem(sha: $0["sha"].string, name: $0["name"].string, mime: $0["mime"].string, caption: $0["caption"].string) }
        lb.index = max(0, min(files.count - 1, i))
        lb.shown = true
    }
}

/// A video in the viewer: fetched when it's shown, then it plays.
struct LightboxVideo: View {
    @Environment(AppStore.self) private var store
    let item: LightboxItem
    @State private var player: AVPlayer?
    @State private var failed = false

    var body: some View {
        ZStack {
            if let player {
                PlayerView(player: player)
            } else if failed {
                Label("Couldn't load the video", systemImage: "exclamationmark.triangle").foregroundStyle(.white)
            } else {
                ProgressView().controlSize(.large).tint(.white)
            }
        }
        .task(id: item.sha) {
            player?.pause(); player = nil; failed = false
            guard let c = store.client, APIClient.validSha(item.sha),
                  let url = try? await BlobCache.shared.file(sha: item.sha, name: item.name, client: c) else { failed = true; return }
            let p = AVPlayer(url: url)
            player = p
            p.play()
        }
        .onDisappear { player?.pause() }
    }
}
