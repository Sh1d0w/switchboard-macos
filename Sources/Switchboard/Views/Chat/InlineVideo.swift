import AVKit
import SwiftUI

/// A video an agent attached (a `media` event): its poster in the video's shape until the first
/// tap loads it, then it plays in place. Download saves the file; Enlarge plays it large, going
/// on from where it was.
struct InlineVideo: View {
    @Environment(AppStore.self) private var store
    let media: JSON
    @State private var player: AVPlayer?
    @State private var loading = false
    @State private var failed = false
    @State private var posterFailed = false  // (a damaged poster: the black box and the play button)
    @State private var shape: CGFloat? = nil  // width / height, once the video is known
    @Bindable private var large = VideoEnlargeModel.shared

    var body: some View {
        let ratio = shape ?? Self.posterRatio(media)
        VStack(alignment: .leading, spacing: 4) {
            ZStack {
                Rectangle().fill(.black.opacity(0.88))
                if let player, !(large.shown && large.player === player) {
                    PlayerView(player: player)
                } else {
                    if APIClient.validSha(media["poster"]["sha"].string) && !posterFailed {
                        PosterImage(sha: media["poster"]["sha"].string, failed: $posterFailed)
                    }
                    if player != nil {
                        Text("Playing large").font(.callout).foregroundStyle(.white.opacity(0.85))
                            .padding(.horizontal, 10).padding(.vertical, 5).background(.black.opacity(0.55), in: Capsule())
                    } else if loading {
                        ProgressView().controlSize(.large).tint(.white)
                    } else if failed {
                        Label("Couldn't load the video", systemImage: "exclamationmark.triangle")
                            .font(.callout).foregroundStyle(.white).padding(8).background(.black.opacity(0.55), in: Capsule())
                    } else {
                        Button { Task { await start(large: false) } } label: {
                            Image(systemName: "play.circle.fill").font(.system(size: 54)).foregroundStyle(.white)
                                .shadow(radius: 6)
                        }
                        .buttonStyle(.plain).accessibilityLabel("Play \(media["name"].string)")
                    }
                }
            }
            .aspectRatio(ratio, contentMode: .fit)
            .frame(maxWidth: ratio < 1 ? 300 : 520)
            .clipShape(RoundedRectangle(cornerRadius: 10))
            HStack(spacing: 14) {
                Button { store.saveBlob(sha: media["sha"].string, name: media["name"].string, mime: media["mime"].string) } label: {
                    Label("Download", systemImage: "arrow.down.circle")
                }
                Button { Task { await start(large: true) } } label: {
                    Label("Enlarge", systemImage: "arrow.up.left.and.arrow.down.right")
                }
                .disabled(loading)
            }
            .buttonStyle(.borderless).font(.caption).foregroundStyle(.secondary)
        }
    }

    /// The poster's shape, else 16:10 (the server's poster is the video's own size).
    static func posterRatio(_ media: JSON) -> CGFloat {
        let w = media["poster"]["w"].int, h = media["poster"]["h"].int
        guard w > 0, h > 0 else { return 1.6 }
        return min(3, max(0.33, CGFloat(w) / CGFloat(h)))
    }

    /// Loads the file (once) and plays it, here or large.
    private func start(large toLarge: Bool) async {
        if player == nil {
            guard !loading, let c = store.client, APIClient.validSha(media["sha"].string) else { return }
            loading = true; failed = false
            defer { loading = false }
            guard let url = try? await BlobCache.shared.file(sha: media["sha"].string, name: media["name"].string, client: c) else {
                failed = true; return
            }
            let asset = AVURLAsset(url: url)
            if let track = try? await asset.loadTracks(withMediaType: .video).first,
               let size = try? await track.load(.naturalSize), let t = try? await track.load(.preferredTransform) {
                let r = size.applying(t)
                if abs(r.width) > 0, abs(r.height) > 0 { shape = min(3, max(0.33, abs(r.width) / abs(r.height))) }
            }
            player = AVPlayer(playerItem: AVPlayerItem(asset: asset))
            player?.play()  // (loaded by a tap: it plays; Enlarge on one already loaded keeps it as it was)
        }
        guard let player else { return }
        if toLarge {
            large.open(player, name: media["name"].string, sha: media["sha"].string, mime: media["mime"].string)
        }
    }
}

/// The large player: the same player as the chat's, so it goes on from where it was and the chat's
/// picks up from where the large one stopped.
@MainActor @Observable final class VideoEnlargeModel {
    static let shared = VideoEnlargeModel()
    var player: AVPlayer?
    var name = ""
    var sha = ""
    var mime = ""
    var shown = false
    private var monitor: Any?
    private weak var filled: NSWindow?  // the window F made full screen, given back as it was on close

    func open(_ p: AVPlayer, name: String, sha: String, mime: String) {
        player = p; self.name = name; self.sha = sha; self.mime = mime; shown = true
        // its keys whatever has the focus underneath (the composer, the transcript, the player)
        if monitor == nil {
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
                guard let self, self.shown else { return e }
                return self.key(e) ? nil : e
            }
        }
    }
    func close() {
        shown = false
        if let m = monitor { NSEvent.removeMonitor(m); monitor = nil }
        if let w = filled, w.styleMask.contains(.fullScreen) { w.toggleFullScreen(nil) }
        filled = nil
    }
    func fullScreen() {
        guard let w = NSApp.keyWindow ?? NSApp.mainWindow else { return }
        filled = w.styleMask.contains(.fullScreen) ? nil : w
        w.toggleFullScreen(nil)
    }
    /// Space plays and pauses, Left/Right go 5 s, F fills the screen, Esc closes.
    func key(_ e: NSEvent) -> Bool {
        if !e.modifierFlags.intersection([.command, .control, .option]).isEmpty { return false }
        switch e.keyCode {
        case 49: toggle()
        case 123: jump(-5)
        case 124: jump(5)
        case 53: close()
        case 3: fullScreen()
        default: return false
        }
        return true
    }
    func toggle() {
        guard let p = player else { return }
        if p.timeControlStatus == .paused { p.play() } else { p.pause() }
    }
    func jump(_ s: Double) {
        guard let p = player else { return }
        let now = p.currentTime().seconds, end = p.currentItem?.duration.seconds ?? .infinity
        let to = max(0, min(end.isFinite ? end : .infinity, (now.isFinite ? now : 0) + s))
        p.seek(to: CMTime(seconds: to, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    }
}

/// Over the window: the video large, Space plays and pauses, Left/Right go 5 s, F fills the screen, Esc closes.
struct VideoEnlargeView: View {
    @Environment(AppStore.self) private var store
    @Bindable var model = VideoEnlargeModel.shared

    var body: some View {
        if model.shown, let player = model.player {
            ZStack {
                Color.black.opacity(0.92).ignoresSafeArea().onTapGesture { model.close() }
                PlayerView(player: player).padding(.horizontal, 40).padding(.top, 64).padding(.bottom, 40)
                VStack {
                    HStack(spacing: 14) {
                        Text(model.name).foregroundStyle(.white).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Button { store.saveBlob(sha: model.sha, name: model.name, mime: model.mime) } label: { Image(systemName: "arrow.down.circle.fill") }
                            .help("Download").accessibilityLabel("Download")
                        Button { fullScreen() } label: { Image(systemName: "arrow.up.left.and.arrow.down.right.circle.fill") }
                            .help("Full screen (F)").accessibilityLabel("Full screen")
                        Button { model.close() } label: { Image(systemName: "xmark.circle.fill") }
                            .keyboardShortcut(.cancelAction).help("Close (Esc)").accessibilityLabel("Close")
                    }
                    .font(.title2).buttonStyle(.plain).foregroundStyle(.white).padding(16)
                    Spacer()
                }
            }
            .transition(.opacity)
        }
    }

    private func fullScreen() { model.fullScreen() }
}

/// AppKit's player (its play and pause, the bar to seek, the time). SwiftUI's VideoPlayer is not
/// used: it fails as it loads on this macOS (_AVKit_SwiftUI's metadata), ending the app.
struct PlayerView: NSViewRepresentable {
    let player: AVPlayer
    func makeNSView(context: Context) -> AVPlayerView {
        let v = AVPlayerView()
        v.controlsStyle = .inline
        v.showsFullScreenToggleButton = false
        v.videoGravity = .resizeAspect
        v.player = player
        return v
    }
    func updateNSView(_ v: AVPlayerView, context: Context) { if v.player !== player { v.player = player } }
    static func dismantleNSView(_ v: AVPlayerView, coordinator: ()) { v.player = nil }
}
