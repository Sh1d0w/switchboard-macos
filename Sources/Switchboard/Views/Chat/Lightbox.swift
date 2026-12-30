import AVKit
import SwiftUI

struct LightboxItem: Identifiable, Equatable {
    var id: String { sha.isEmpty ? key : sha }
    var sha: String
    var name: String
    var mime: String
    var caption: String
    /// A picture still in the composer: its own file or bytes (nothing to download).
    var local: URL?
    var data: Data?
    var key = ""
    static func == (a: LightboxItem, b: LightboxItem) -> Bool { a.id == b.id && a.name == b.name && a.caption == b.caption }
}

@MainActor @Observable final class LightboxModel {
    static let shared = LightboxModel()
    var items: [LightboxItem] = []
    var index = 0
    var shown = false
    var folded = false  // a tap on the picture folds the bars away, and back
    /// The picture shown at its own size (nil: on its way, or a video).
    private(set) var image: CGImage?
    private(set) var failed = false
    var zoom = PictureZoom()
    /// The video shown, while there is one.
    @ObservationIgnored weak var video: BlobPlayer?

    var current: LightboxItem? { items.indices.contains(index) ? items[index] : nil }
    var isVideo: Bool { current.map { Media.isVideo($0.mime) } ?? false }

    func open(_ list: [LightboxItem], at i: Int) {
        items = list
        index = max(0, min(list.count - 1, i))
        clear()
        folded = false
        shown = !list.isEmpty
    }

    /// (a long picture is a lot of memory to keep)
    func close() { shown = false; items = []; index = 0; folded = false; clear() }

    func step(_ d: Int) {
        let to = max(0, min(items.count - 1, index + d))
        guard to != index else { return }
        index = to
        clear()
    }

    private func clear() { image = nil; failed = false; zoom.show(.zero) }

    /// Loads the picture shown, at its own size.
    func load(_ item: LightboxItem, client: APIClient?) async {
        guard !Media.isVideo(item.mime) else { return }
        var got: CGImage?
        if !item.sha.isEmpty {
            guard let client else { failed = true; return }
            got = try? await Pictures.full(item.sha, client: client)
        } else {
            let url = item.local, data = item.data
            got = await Task.detached { data.flatMap { Pictures.decode($0) } ?? url.flatMap { Pictures.decode($0) } }.value
        }
        guard !Task.isCancelled, current == item else { return }
        image = got; failed = got == nil
        if let got { zoom.show(CGSize(width: got.width, height: got.height)) }
    }

    /// Esc closes, Left and Right step, Space plays a video; the rest are the picture's zoom.
    func key(_ code: UInt16, _ characters: String) -> Bool {
        switch code {
        case 53: close()
        case 123: step(-1)
        case 124: step(1)
        case 49 where isVideo:
            guard let v = video, v.state == .ready else { return true }
            if v.player.timeControlStatus == .paused { v.play() } else { v.pause() }
        default: return !isVideo && zoom.key(code, characters)
        }
        return true
    }
}

enum MediaViewer {
    /// The viewer on one of a run's items: pictures and videos step through together.
    @MainActor static func open(_ files: [JSON], at i: Int) {
        LightboxModel.shared.open(files.map { LightboxItem(sha: $0["sha"].string, name: $0["name"].string, mime: $0["mime"].string, caption: $0["caption"].string) }, at: i)
    }

    /// The composer's pictures, before they are sent.
    @MainActor static func open(_ files: [PendingFile], at f: PendingFile) {
        let pics = files.filter(\.isPicture)
        LightboxModel.shared.open(pics.map { LightboxItem(sha: "", name: $0.name, mime: $0.mime, caption: "", local: $0.path, data: $0.data, key: $0.id.uuidString) },
                                  at: pics.firstIndex { $0.id == f.id } ?? 0)
    }
}

/// The picture viewer: the row's pictures and videos, zoom and pan (client contract, "The viewer"),
/// step, download. Only the dark background, the close button and Esc close it.
struct LightboxView: View {
    @Environment(AppStore.self) private var store
    @Bindable var model = LightboxModel.shared
    @State private var foot: CGFloat = 60

    static let top: CGFloat = 52

    var body: some View {
        if model.shown, let item = model.current {
            GeometryReader { geo in
                ZStack {
                    Color.black.opacity(0.88).ignoresSafeArea().onTapGesture { model.close() }
                    if model.isVideo {
                        LightboxVideo(item: item).padding(.horizontal, PictureCanvas.side + 8).padding(.top, Self.top + 8).padding(.bottom, foot + 8)
                    } else {
                        if model.image == nil { waiting(item).padding(.top, Self.top).padding(.bottom, foot) }
                        PictureCanvas(image: model.image, zoom: $model.zoom,
                                      insets: NSEdgeInsets(top: Self.top, left: 0, bottom: foot, right: 0),
                                      onPicture: { fold() }, onBackground: { model.close() })
                            .accessibilityElement()
                            .accessibilityLabel("Picture \(item.name)")
                            .accessibilityValue(model.zoom.ready ? "\(model.zoom.percent)%" : "")
                            .accessibilityAdjustableAction { d in if d == .increment { model.zoom.zoomIn() } else { model.zoom.zoomOut() } }
                            .accessibilityAction(named: model.folded ? "Show the bars" : "Hide the bars") { fold() }
                    }
                    bars(item, height: geo.size.height)
                        .opacity(model.folded ? 0 : 1)
                        .allowsHitTesting(!model.folded)  // (a folded button doesn't take the click meant for the viewer)
                }
            }
            .background { WindowKeys { model.key($0.keyCode, $0.characters ?? "") } }
            .task(id: "\(model.index) \(item.id)") { await model.load(item, client: store.client) }
            .transition(.opacity)
        }
    }

    private func fold() { withAnimation(.easeInOut(duration: 0.18)) { model.folded.toggle() } }

    /// Until the picture is here at its own size: its tile, a spinner, or that it won't load.
    @ViewBuilder private func waiting(_ item: LightboxItem) -> some View {
        if model.failed {
            VStack(spacing: 10) {
                Image(systemName: "exclamationmark.circle").font(.title2)
                Text("This picture couldn't be loaded")
            }
            .foregroundStyle(.white)
        } else if let small = Pictures.madeTile(item.sha) {
            Image(nsImage: small).resizable().scaledToFit().padding(.horizontal, PictureCanvas.side).padding(PictureZoom.margin)
        } else {
            ProgressView().tint(.white).environment(\.colorScheme, .dark)
        }
    }

    private func bars(_ item: LightboxItem, height: CGFloat) -> some View {
        VStack(spacing: 0) {
            ZStack {
                if model.items.count > 1 {
                    Text("\(model.index + 1) / \(model.items.count)").fontWeight(.semibold).monospacedDigit()
                }
                HStack(spacing: 10) {
                    Spacer()
                    if !model.isVideo { zoomButtons }
                    if !item.sha.isEmpty {
                        Button { store.saveBlob(sha: item.sha, name: item.name, mime: item.mime) } label: { Image(systemName: "arrow.down") }
                            .help("Download").accessibilityLabel("Download")
                    }
                    Button { model.close() } label: { Image(systemName: "xmark") }
                        .help("Close (Esc)").accessibilityLabel("Close")
                }
                .buttonStyle(OverPicture())
                .padding(.horizontal, 14)
            }
            .frame(height: Self.top).frame(maxWidth: .infinity)
            .background(.black.opacity(0.82))  // (a zoomed picture goes under it)
            .contentShape(Rectangle()).onTapGesture {}
            Spacer(minLength: 0)
            VStack(spacing: 4) {
                if !item.name.isEmpty { Text(item.name).fontWeight(.semibold).lineLimit(1).truncationMode(.middle) }
                if !item.caption.isEmpty {
                    // a long caption scrolls, within 30% of the window
                    ViewThatFits(in: .vertical) {
                        caption(item)
                        ScrollView { caption(item) }
                    }
                    .frame(maxHeight: height * 0.3)
                }
            }
            .frame(maxWidth: 860).padding(.horizontal, 24).padding(.vertical, 12)
            .frame(maxWidth: .infinity)
            .fixedSize(horizontal: false, vertical: true)
            .background(.black.opacity(0.82))
            .contentShape(Rectangle()).onTapGesture {}
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { foot = $0 }
        }
        .foregroundStyle(.white)
        .overlay {
            if model.items.count > 1 {
                HStack {
                    Button { model.step(-1) } label: { Image(systemName: "chevron.left") }
                        .disabled(model.index == 0).help("Previous (←)").accessibilityLabel("Previous")
                    Spacer()
                    Button { model.step(1) } label: { Image(systemName: "chevron.right") }
                        .disabled(model.index >= model.items.count - 1).help("Next (→)").accessibilityLabel("Next")
                }
                .buttonStyle(OverPicture())
                .padding(.horizontal, 14).padding(.top, Self.top).padding(.bottom, foot)
            }
        }
    }

    private func caption(_ item: LightboxItem) -> some View {
        Text(item.caption).font(.callout).foregroundStyle(.white.opacity(0.82)).textSelection(.enabled)
    }

    private var zoomButtons: some View {
        let z = model.zoom
        return HStack(spacing: 0) {
            Button { model.zoom.zoomOut() } label: { Image(systemName: "minus") }
                .disabled(!z.ready || z.zoom <= z.least).help("Zoom out (−)").accessibilityLabel("Zoom out")
            Button { model.zoom.zoom(to: z.actual) } label: { Text(z.ready ? "\(z.percent)%" : " ").font(.callout).monospacedDigit().frame(width: 44) }
                .disabled(!z.ready).help("Actual size (1)").accessibilityLabel("Zoom \(z.percent)%, actual size")
            Button { model.zoom.zoomIn() } label: { Image(systemName: "plus") }
                .disabled(!z.ready || z.zoom >= z.greatest).help("Zoom in (+)").accessibilityLabel("Zoom in")
            Button { model.zoom.fit() } label: { Image(systemName: "arrow.up.left.and.down.right.magnifyingglass") }
                .disabled(!z.ready || z.zoom == 1).help("Fit (0)").accessibilityLabel("Fit")
        }
        .buttonStyle(OverPicture(flat: true))
        .background(OverPicture.rest, in: Capsule())
    }
}

/// A round button over the dark backdrop: white, whatever the theme.
private struct OverPicture: ButtonStyle {
    var flat = false  // (one of a group on its own ground)
    static let rest = Color(white: 0.17).opacity(0.85)  // (shows on a white picture too)

    func makeBody(configuration: Configuration) -> some View { Look(configuration: configuration, flat: flat) }

    private struct Look: View {
        let configuration: ButtonStyleConfiguration
        let flat: Bool
        @Environment(\.isEnabled) private var enabled
        @State private var hover = false
        var body: some View {
            configuration.label.font(.system(size: 14, weight: .semibold)).foregroundStyle(.white)
                .frame(minWidth: 34, minHeight: 34)
                .background(enabled && (hover || configuration.isPressed) ? Color(white: 0.32).opacity(0.95) : flat ? .clear : OverPicture.rest, in: Capsule())
                .opacity(enabled ? 1 : 0.35)
                .contentShape(Capsule())
                .onHover { hover = $0 }
        }
    }
}

/// A video in the viewer: fetched when it's shown, and playing while it comes.
struct LightboxVideo: View {
    @Environment(AppStore.self) private var store
    let item: LightboxItem
    @State private var blob = BlobPlayer()

    var body: some View {
        BlobVideo(blob: blob, large: true)
            .task(id: item.sha) {
                guard let c = store.client else { return }
                LightboxModel.shared.video = blob
                blob.open(.init(sha: item.sha, name: item.name, mime: item.mime), client: c, play: true)
            }
            .onDisappear { blob.close() }
    }
}
