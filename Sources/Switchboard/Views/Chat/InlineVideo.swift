import AVKit
import SwiftUI

/// A video an agent attached (a `media` event): its poster in the video's shape until the first
/// tap asks for it, then it plays in place while it downloads. Download saves the file; Enlarge
/// plays it large, going on from where it was.
struct InlineVideo: View {
    @Environment(AppStore.self) private var store
    let media: JSON
    @State private var blob = BlobPlayer()
    @State private var posterFailed = false  // (a damaged poster: the black box and the play button)
    @Bindable private var large = VideoEnlargeModel.shared

    var body: some View {
        let ratio = blob.shape.map { Self.clamped($0.width / $0.height) } ?? Self.posterRatio(media)
        let away = large.shown && large.blob === blob
        VStack(alignment: .leading, spacing: 4) {
            ZStack {
                Rectangle().fill(.black.opacity(0.88))
                if blob.state != .idle && !away { BlobVideo(blob: blob, clear: true) }
                if away || !blob.framed {
                    if APIClient.validSha(media["poster"]["sha"].string) && !posterFailed {
                        PosterImage(sha: media["poster"]["sha"].string, failed: $posterFailed).allowsHitTesting(false)
                    }
                    if away {
                        Text("Playing large").font(.callout).foregroundStyle(.white.opacity(0.85))
                            .padding(.horizontal, 10).padding(.vertical, 5).background(.black.opacity(0.55), in: Capsule())
                    } else if blob.state == .idle {
                        Button { start(large: false) } label: {
                            Image(systemName: "play.circle.fill").font(.system(size: 54)).foregroundStyle(.white)
                                .shadow(radius: 6)
                        }
                        .buttonStyle(.plain).accessibilityLabel("Play \(media["name"].string)")
                    }
                }
                if blob.state != .idle && !away { BlobVideoState(blob: blob) }
            }
            .aspectRatio(ratio, contentMode: .fit)
            .frame(maxWidth: ratio < 1 ? 300 : 520)
            .clipShape(RoundedRectangle(cornerRadius: 10))
            HStack(spacing: 14) {
                Button { store.saveBlob(sha: media["sha"].string, name: media["name"].string, mime: media["mime"].string) } label: {
                    Label("Download", systemImage: "arrow.down.circle")
                }
                Button { start(large: true) } label: {
                    Label("Enlarge", systemImage: "arrow.up.left.and.arrow.down.right")
                }
            }
            .buttonStyle(.borderless).font(.caption).foregroundStyle(.secondary)
        }
    }

    /// The poster's shape, else 16:10 (the server's poster is the video's own size).
    static func posterRatio(_ media: JSON) -> CGFloat {
        let w = media["poster"]["w"].int, h = media["poster"]["h"].int
        guard w > 0, h > 0 else { return 1.6 }
        return clamped(CGFloat(w) / CGFloat(h))
    }
    private static func clamped(_ r: CGFloat) -> CGFloat { min(3, max(0.33, r)) }

    /// Asks for the video (once) and plays it, here or large (Enlarge on one already here keeps it as it was).
    private func start(large toLarge: Bool) {
        let sha = media["sha"].string
        if blob.state == .idle {
            guard let c = store.client, APIClient.validSha(sha) else { return }
            blob.open(.init(sha: sha, name: media["name"].string, mime: media["mime"].string, size: Int64(media["size"].int)), client: c, play: true)
        }
        if toLarge { large.open(blob, name: media["name"].string, sha: sha, mime: media["mime"].string) }
    }
}

/// A video from the blobs with AppKit's controls, and over it what it waits for.
struct BlobVideo: View {
    let blob: BlobPlayer
    var large = false
    /// Nothing but the picture (the ring is the caller's, over its poster).
    var clear = false

    var body: some View {
        ZStack {
            PlayerView(blob: blob)
            if !clear { BlobVideoState(blob: blob, large: large) }
        }
    }
}

/// The ring while a video waits, or why it stopped with another try.
struct BlobVideoState: View {
    let blob: BlobPlayer
    var large = false

    var body: some View {
        if case .failed(let why) = blob.state {
            VStack(spacing: 8) {
                Label("Couldn't load the video", systemImage: "exclamationmark.triangle").font(.callout.weight(.medium))
                Text(why).font(.caption).opacity(0.8).lineLimit(3).multilineTextAlignment(.center)
                Button("Try Again") { blob.tryAgain() }.controlSize(.small)
            }
            .foregroundStyle(.white).padding(12)
            .background(.black.opacity(0.65), in: RoundedRectangle(cornerRadius: 10)).padding(8)
        } else if blob.state == .loading || blob.waiting {
            VideoProgress(received: blob.received, total: blob.total, ring: large ? 56 : 44)
                .allowsHitTesting(false)  // (a click still pauses)
        }
    }
}

/// The large player: the same player as the chat's, so it goes on from where it was and the chat's
/// picks up from where the large one stopped.
@MainActor @Observable final class VideoEnlargeModel {
    static let shared = VideoEnlargeModel()
    private(set) var blob: BlobPlayer?
    var name = ""
    var sha = ""
    var mime = ""
    var shown = false
    private var monitor: Any?
    private weak var filled: NSWindow?  // the window F made full screen, given back as it was on close

    func open(_ b: BlobPlayer, name: String, sha: String, mime: String) {
        blob = b; self.name = name; self.sha = sha; self.mime = mime; shown = true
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
        blob = nil  // (the chat's own from here on: gone when its row goes)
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
        guard let b = blob, b.state == .ready else { return }
        if b.player.timeControlStatus == .paused { b.play() } else { b.pause() }
    }
    func jump(_ s: Double) {
        guard let b = blob, b.state == .ready else { return }
        let p = b.player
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
        if model.shown, let blob = model.blob {
            ZStack {
                Color.black.opacity(0.92).ignoresSafeArea().onTapGesture { model.close() }
                BlobVideo(blob: blob, large: true).padding(.horizontal, 40).padding(.top, 64).padding(.bottom, 40)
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
    let blob: BlobPlayer
    func makeNSView(context: Context) -> AVPlayerView {
        let v = AVPlayerView()
        v.controlsStyle = .inline
        v.showsFullScreenToggleButton = false
        v.videoGravity = .resizeAspect
        return v
    }
    func updateNSView(_ v: AVPlayerView, context: Context) {
        guard v.player !== blob.player else { return }
        v.player = blob.player
        context.coordinator.shows = blob.watchFrames(v, \.isReadyForDisplay)
    }
    func makeCoordinator() -> Coordinator { Coordinator() }
    static func dismantleNSView(_ v: AVPlayerView, coordinator: Coordinator) { coordinator.shows = nil; v.player = nil }
    final class Coordinator { var shows: NSKeyValueObservation? }
}
