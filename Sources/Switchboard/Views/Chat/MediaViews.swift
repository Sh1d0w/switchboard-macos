import AVKit
import PDFKit
import SwiftUI


/// A picture from the server's blobs (never any other URL).
struct BlobImage: View {
    @Environment(AppStore.self) private var store
    let sha: String
    @State private var image: NSImage? = nil
    @State private var failed = false

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image).resizable().scaledToFill()
            } else if failed {
                Image(systemName: "photo.badge.exclamationmark").foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Rectangle().fill(.quaternary).overlay(ProgressView().controlSize(.small))
            }
        }
        .task(id: sha) {
            guard let c = store.client else { return }
            do {
                let d = try await BlobCache.shared.data(sha: sha, client: c)
                image = NSImage(data: d)
                failed = image == nil
            } catch { failed = true }
        }
    }
}

struct LightboxItem: Identifiable, Equatable {
    var id: String { sha }
    var sha: String
    var name: String
    var mime: String
    var caption: String
}

@MainActor @Observable final class LightboxModel {
    static let shared = LightboxModel()
    var items: [LightboxItem] = []
    var index = 0
    var shown = false
}

/// Pictures and files above a user's bubble, or an agent's files in the main chat.
struct AttachmentGrid: View {
    @Environment(AppStore.self) private var store
    let files: [JSON]
    let chat: ChatSession?
    var maxColumns = 3
    var alignTrailing = false
    var captions = false
    /// An agent's videos play in place with their poster (TRANS-005); a video you sent stays a file.
    var videos = false
    /// The message's text: a video review's notes file shows as "3 changes · version 3" (VideoReview.chip).
    var messageText = ""

    var body: some View {
        let review = VideoReview.reviewLine(messageText)
        let pics = files.filter { Media.isImage($0["mime"].string) && APIClient.validSha($0["sha"].string) }
        let others = files.filter { !(Media.isImage($0["mime"].string) && APIClient.validSha($0["sha"].string)) }
        VStack(alignment: alignTrailing ? .trailing : .leading, spacing: 6) {
            if pics.count == 1 {
                PictureTile(file: pics[0], all: pics, index: 0, single: true)
                if captions, !pics[0]["caption"].string.isEmpty { Text(pics[0]["caption"].string).font(.caption).foregroundStyle(.secondary).lineLimit(3) }
            } else if !pics.isEmpty {
                let cols = (pics.count == 2 || pics.count == 4 || maxColumns == 2) ? 2 : 3
                let side: CGFloat = cols == 2 ? 160 : 124
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(side), spacing: 6), count: cols), spacing: 6) {
                    ForEach(Array(pics.enumerated()), id: \.offset) { i, f in
                        VStack(alignment: .leading, spacing: 2) {
                            PictureTile(file: f, all: pics, index: i, single: false).frame(width: side, height: side)
                            if captions, !f["caption"].string.isEmpty { Text(f["caption"].string).font(.caption2).foregroundStyle(.secondary).lineLimit(3) }
                        }
                    }
                }
            }
            ForEach(Array(others.enumerated()), id: \.offset) { _, f in
                if let r = review, VideoReview.isNotesFile(f["name"].string, version: r.version) {
                    Button { store.openArtifact(r.id, version: r.version) } label: {
                        Label("\(r.count) \(r.count == 1 ? "change" : "changes") · version \(r.version)", systemImage: "film")
                            .font(.callout).padding(.horizontal, 10).padding(.vertical, 6)
                            .background(.background.secondary, in: Capsule())
                            .overlay(Capsule().strokeBorder(.quaternary))
                    }
                    .buttonStyle(.plain)
                    .help("Open the video at version \(r.version)")
                } else if videos, Media.isVideo(f["mime"].string), APIClient.validSha(f["sha"].string) {
                    InlineVideo(media: f)
                } else if DocumentCard.isDocument(f, previews: chat?.previews ?? [:]) {
                    DocumentCard(file: f, chat: chat)
                } else {
                    FileChip(name: f["name"].string, mime: f["mime"].string, size: f["size"].int, sha: f["sha"].string)
                }
                if captions, !f["caption"].string.isEmpty { Text("\(f["name"].string): \(f["caption"].string)").font(.caption).foregroundStyle(.secondary) }
            }
        }
    }
}

struct PictureTile: View {
    @Environment(AppStore.self) private var store
    let file: JSON
    let all: [JSON]
    let index: Int
    let single: Bool
    @State private var hover = false

    var body: some View {
        let w = file["w"].int > 0 ? file["w"].int : file["width"].int, h = file["h"].int > 0 ? file["h"].int : file["height"].int
        let ratio: CGFloat = (w > 0 && h > 0) ? min(3, max(0.4, CGFloat(h) / CGFloat(w))) : 0.75
        BlobImage(sha: file["sha"].string)
            .frame(width: single ? (ratio > 1 ? 240 / ratio : 240) : nil, height: single ? (ratio > 1 ? 240 : 240 * ratio) : nil)
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .overlay(alignment: .topTrailing) {
                if hover {
                    Button { store.saveBlob(sha: file["sha"].string, name: file["name"].string, mime: file["mime"].string) } label: {
                        Image(systemName: "arrow.down").font(.system(size: 12, weight: .semibold)).foregroundStyle(.white)
                            .frame(width: 28, height: 28).background(.black.opacity(0.55), in: Circle())
                    }
                    .buttonStyle(.plain).padding(6)
                    .accessibilityLabel("Download \(file["name"].string)")
                }
            }
            .contentShape(Rectangle())
            .onHover { hover = $0 }
            .onTapGesture { open() }
            .accessibilityLabel("Picture \(file["name"].string)")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { open() }  // (VoiceOver's press opens it too, not only a click)
    }

    private func open() {
        let lb = LightboxModel.shared
        lb.items = all.map { LightboxItem(sha: $0["sha"].string, name: $0["name"].string, mime: $0["mime"].string, caption: $0["caption"].string) }
        lb.index = index
        lb.shown = true
    }
}

struct FileChip: View {
    @Environment(AppStore.self) private var store
    let name: String
    let mime: String
    let size: Int
    let sha: String

    var body: some View {
        Button { if APIClient.validSha(sha) { store.openBlob(sha: sha, name: name) } } label: {
            HStack(spacing: 8) {
                Text(ext).font(.caption2.weight(.bold)).foregroundStyle(.white)
                    .frame(width: 34, height: 34).background(Color.sbAccent.gradient, in: RoundedRectangle(cornerRadius: 7))
                VStack(alignment: .leading, spacing: 1) {
                    Text(name).lineLimit(1).truncationMode(.middle)
                    Text(ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file)).font(.caption).foregroundStyle(.secondary)
                }
            }
            .padding(8).frame(maxWidth: 280, alignment: .leading)
            .background(.background.secondary, in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.quaternary))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("File \(name)")
    }

    private var ext: String {
        let e = (name as NSString).pathExtension.uppercased()
        return e.isEmpty ? "FILE" : String(e.prefix(4))
    }
}

struct MediaRow: View {
    let row: Row
    let chat: ChatSession

    var body: some View {
        let p = row.payload
        let mime = p["mime"].string
        VStack(alignment: .leading, spacing: 6) {
            if Media.isVideo(mime) {
                InlineVideo(media: p)
            } else if Media.isImage(mime) && APIClient.validSha(p["sha"].string) {
                PictureTile(file: p, all: [p], index: 0, single: true)
            } else if DocumentCard.isDocument(p, previews: chat.previews) {
                DocumentCard(file: p, chat: chat)
            } else {
                FileChip(name: p["name"].string, mime: mime, size: p["size"].int, sha: p["sha"].string)
            }
            if !row.text.isEmpty { Text(row.text).font(.callout).foregroundStyle(.secondary).lineLimit(3).textSelection(.enabled) }
        }
    }
}

struct AgentFilesRow: View {
    @Environment(AppStore.self) private var store
    let row: Row
    let chat: ChatSession

    var body: some View {
        let p = row.payload
        let title = store.threads[row.linkThread]?.title.isEmpty == false ? store.threads[row.linkThread]!.title
            : (p["title"].string.isEmpty ? p["role"].string : p["title"].string)
        let allPics = row.files.allSatisfy { Media.isImage($0["mime"].string) }
        let allVideos = row.files.allSatisfy { Media.isVideo($0["mime"].string) }
        let many = row.files.count > 1
        VStack(alignment: .leading, spacing: 8) {
            Button { if store.threads[row.linkThread] != nil { store.openChat(row.linkThread) } } label: {
                HStack(spacing: 6) {
                    Image(systemName: "cpu").foregroundStyle(.tint)
                    Text((allPics ? (many ? "Screenshots from " : "Screenshot from ") : allVideos ? (many ? "Videos from " : "Video from ")
                          : (many ? "Files from " : "File from ")) + title)
                        .fontWeight(.semibold)
                }
            }
            .buttonStyle(.plain)
            AttachmentGrid(files: row.files, chat: chat, maxColumns: 2, captions: true, videos: true)
                .frame(maxWidth: 520, alignment: .leading)
        }
    }
}

/// A PDF, Word or PowerPoint file shown by its pages (client contract §4, "Document previews").
struct DocumentCard: View {
    @Environment(AppStore.self) private var store
    let file: JSON
    let chat: ChatSession?
    @State private var page: NSImage? = nil
    @State private var pageCount = 0
    @State private var failed = ""
    @State private var askLarge = false
    @State private var showViewer = false

    static let extensions = ["pdf", "docx", "pptx", "doc", "ppt", "odt", "odp", "rtf"]

    static func isDocument(_ f: JSON, previews: [String: JSON]) -> Bool {
        let ext = (f["name"].string as NSString).pathExtension.lowercased()
        return extensions.contains(ext) && (f["preview"].exists || previews[f["sha"].string] != nil)
    }

    var preview: JSON { chat?.previews[file["sha"].string] ?? file["preview"] }

    var body: some View {
        let pv = preview
        let state = pv["state"].string
        let unit = pv["unit"].string == "slide" ? "slide" : "page"
        HStack(alignment: .top, spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 6).fill(.background.secondary)
                if let page { Image(nsImage: page).resizable().scaledToFit() }
                else if state == "pending" { ProgressView().controlSize(.small) }
                else if askLarge {
                    Button("Show the preview (\(ByteCountFormatter.string(fromByteCount: Int64(pv["size"].int), countStyle: .file)))") {
                        askLarge = false; Task { await load(force: true) }
                    }.buttonStyle(.link).font(.caption)
                }
                else { Image(systemName: "doc.richtext").font(.largeTitle).foregroundStyle(.secondary) }
            }
            .frame(width: 120, height: 150)
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.quaternary))
            VStack(alignment: .leading, spacing: 4) {
                Text(file["name"].string).fontWeight(.medium).lineLimit(2)
                switch state {
                case "pending": Text("Preparing preview…").font(.caption).foregroundStyle(.secondary)
                case "ready":
                    let n = pv["pages"].int > 0 ? pv["pages"].int : pageCount
                    if n > 0 { Text("\(n) \(unit)\(n == 1 ? "" : "s")").font(.caption).foregroundStyle(.secondary) }
                    if !failed.isEmpty { Text("No preview: " + failed).font(.caption).foregroundStyle(.secondary) }
                default: Text("No preview: " + (pv["error"].string.isEmpty ? "it couldn't be made" : pv["error"].string)).font(.caption).foregroundStyle(.secondary)
                }
                HStack {
                    if page != nil { Button("Open Pages") { showViewer = true }.controlSize(.small) }
                    Button("Open File") { store.openBlob(sha: file["sha"].string, name: file["name"].string) }.controlSize(.small)
                }
            }
        }
        .padding(10)
        .frame(maxWidth: 420, alignment: .leading)
        .background(.background.secondary.opacity(0.5), in: RoundedRectangle(cornerRadius: 12))
        .task(id: pv["sha"].string + state) { await load(force: false) }
        .sheet(isPresented: $showViewer) {
            DocumentViewer(file: file, pdfSha: pv["sha"].string.isEmpty ? file["sha"].string : pv["sha"].string,
                           unit: unit, chat: chat)
        }
    }

    private func load(force: Bool) async {
        let pv = preview
        guard pv["state"].string == "ready", let c = store.client else { return }
        let sha = pv["sha"].string.isEmpty ? file["sha"].string : pv["sha"].string
        if !force && pv["size"].int > 25 * 1024 * 1024 { askLarge = true; return }
        do {
            let d = try await BlobCache.shared.data(sha: sha, client: c)
            guard let doc = PDFDocument(data: d), let p = doc.page(at: 0) else { failed = "this PDF can't be opened"; return }
            pageCount = doc.pageCount
            page = p.thumbnail(of: CGSize(width: 480, height: 600), for: .cropBox)
        } catch { failed = error.localizedDescription }
    }
}

/// The pages of a document, with comments that go to the agent as a message.
struct DocumentViewer: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let file: JSON
    let pdfSha: String
    let unit: String
    let chat: ChatSession?
    @State private var doc: PDFDocument? = nil
    @State private var pageIndex = 0
    @State private var comment = ""
    @State private var box: CGRect? = nil
    @State private var dragStart: CGPoint? = nil
    @State private var sending = false

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(file["name"].string).font(.headline).lineLimit(1)
                Spacer()
                if let doc {
                    Button { pageIndex = max(0, pageIndex - 1); box = nil } label: { Image(systemName: "chevron.left") }.disabled(pageIndex == 0)
                    Text("\(unit.capitalized) \(pageIndex + 1) / \(doc.pageCount)").monospacedDigit()
                    Button { pageIndex = min(doc.pageCount - 1, pageIndex + 1); box = nil } label: { Image(systemName: "chevron.right") }
                        .disabled(pageIndex >= doc.pageCount - 1)
                }
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            .padding(12)
            Divider()
            GeometryReader { g in
                if let doc, let p = doc.page(at: pageIndex) {
                    let img = p.thumbnail(of: CGSize(width: min(4000, g.size.width * 2), height: g.size.height * 2), for: .cropBox)
                    let fit = fitSize(img.size, in: g.size)
                    ZStack(alignment: .topLeading) {
                        Image(nsImage: img).resizable().frame(width: fit.width, height: fit.height)
                        if let b = box {
                            Rectangle().strokeBorder(Color.sbAccent, lineWidth: 2).background(Color.sbAccent.opacity(0.12))
                                .frame(width: b.width * fit.width, height: b.height * fit.height)
                                .offset(x: b.minX * fit.width, y: b.minY * fit.height)
                        }
                    }
                    .frame(width: fit.width, height: fit.height)
                    .gesture(DragGesture(minimumDistance: 4).onChanged { v in
                        let s = CGPoint(x: v.startLocation.x / fit.width, y: v.startLocation.y / fit.height)
                        let e = CGPoint(x: v.location.x / fit.width, y: v.location.y / fit.height)
                        box = CGRect(x: min(s.x, e.x), y: min(s.y, e.y), width: abs(e.x - s.x), height: abs(e.y - s.y))
                    })
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .background(Color.secondary.opacity(0.08))
            Divider()
            HStack(alignment: .bottom) {
                TextField(box == nil ? "Comment on this \(unit)…" : "Comment on the part you marked…", text: $comment, axis: .vertical)
                    .textFieldStyle(.roundedBorder).lineLimit(1...5)
                if box != nil { Button("Clear Mark") { box = nil } }
                Button("Send") { send() }.buttonStyle(.borderedProminent)
                    .disabled(comment.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || sending || target == nil)
            }
            .padding(12)
        }
        .frame(minWidth: 720, minHeight: 640)
        .task {
            if let c = store.client, let d = try? await BlobCache.shared.data(sha: pdfSha, client: c) { doc = PDFDocument(data: d) }
        }
    }

    private func fitSize(_ s: CGSize, in box: CGSize) -> CGSize {
        let k = min(box.width / max(1, s.width), box.height / max(1, s.height))
        return CGSize(width: s.width * k, height: s.height * k)
    }

    /// The chat the comment goes to: the agent that made the file, else the chat it's in.
    private var target: String? {
        let from = file["from"].string
        if !from.isEmpty, store.threads[from] != nil { return from }
        return chat?.threadID
    }

    private func send() {
        guard let target else { return }
        let text = DocComments.message(name: file["name"].string, unit: unit, page: pageIndex + 1, box: box,
                                       path: file["path"].string.isEmpty ? (file["from"].exists ? "" : "/work/.attachments/\(String(file["sha"].string.prefix(12)))/\(file["name"].string)") : file["path"].string,
                                       comment: comment)
        sending = true
        Task {
            defer { sending = false }
            do {
                try await store.client?.call("POST", "/threads/\(target)/messages", body: [
                    "text": .string(text), "grant": ["push": false, "pr": false], "client_id": .string(UUID().uuidString),
                ])
                comment = ""; box = nil
                store.toast("Comment sent")
            } catch { store.toast("Not sent: " + error.localizedDescription, error: true) }
        }
    }
}

enum DocComments {
    static func message(name: String, unit: String, page: Int, box: CGRect?, path: String, comment: String) -> String {
        var n = name.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        n.removeAll { "[]`".contains($0) }
        if n.count > 120 { n = String(n.prefix(119)) + "…" }
        var head = "Feedback on \(n), \(unit) \(page)"
        var arg = "--pages \(page)"
        if let b = norm(box) {
            head += ", the part \(b.0)% from the left, \(b.1)% from the top, \(b.2)% wide, \(b.3)% high"
            arg += String(format: " --box %.2f,%.2f,%.2f,%.2f", locale: Locale(identifier: "en_US_POSIX"),
                          Double(b.0) / 100, Double(b.1) / 100, Double(b.2) / 100, Double(b.3) / 100)
        }
        if !path.isEmpty {
            let quoted = "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
            let cmd = "sbdoc text \(quoted) \(arg)"
            let longest = cmd.split(separator: "`", omittingEmptySubsequences: false).count > 1
                ? (cmd.components(separatedBy: CharacterSet(charactersIn: "`").inverted).map(\.count).max() ?? 0) : 0
            let fence = String(repeating: "`", count: longest + 1)
            head += longest > 0 ? " (\(fence) \(cmd) \(fence))" : " (`\(cmd)`)"
        }
        return head + ":\n\n" + comment.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// x, y, w, h in whole percents, always inside the page; nil for a whole page.
    static func norm(_ r: CGRect?) -> (Int, Int, Int, Int)? {
        guard let r else { return nil }
        let x = min(1, max(0, r.minX)), y = min(1, max(0, r.minY))
        let w = min(1 - x, max(0, r.width)), h = min(1 - y, max(0, r.height))
        if w < 0.01 || h < 0.01 { return nil }
        let px = Int((x * 100 + 0.5).rounded(.down)), py = Int((y * 100 + 0.5).rounded(.down))
        let pw = min(100 - px, Int((w * 100 + 0.5).rounded(.down))), ph = min(100 - py, Int((h * 100 + 0.5).rounded(.down)))
        return (px, py, pw, ph)
    }
}

/// The picture viewer: the row's pictures, zoom, step, download.
struct LightboxView: View {
    @Environment(AppStore.self) private var store
    @Bindable var model = LightboxModel.shared
    @State private var zoom: CGFloat = 1
    @State private var offset: CGSize = .zero
    @GestureState private var drag: CGSize = .zero
    @State private var folded = false  // a tap on the picture folds the bars away, and back

    var body: some View {
        if model.shown, model.items.indices.contains(model.index) {
            let item = model.items[model.index]
            ZStack {
                Color.black.opacity(0.88).ignoresSafeArea().onTapGesture { close() }
                if Media.isVideo(item.mime) {
                    LightboxVideo(item: item).padding(60)
                } else {
                BlobImage(sha: item.sha).scaledToFit()
                    .scaleEffect(zoom)
                    .offset(x: offset.width + drag.width, y: offset.height + drag.height)
                    .gesture(MagnifyGesture().onChanged { v in zoom = min(6, max(1, v.magnification)) })
                    .simultaneousGesture(DragGesture().updating($drag) { v, s, _ in if zoom > 1 { s = v.translation } }
                        .onEnded { v in if zoom > 1 { offset.width += v.translation.width; offset.height += v.translation.height } })
                    .onTapGesture(count: 2) { withAnimation { zoom = zoom > 1 ? 1 : 2.5; offset = .zero } }
                    .onTapGesture(count: 1) { withAnimation(.easeInOut(duration: 0.18)) { folded.toggle() } }
                    .accessibilityAction(named: folded ? "Show the bars" : "Hide the bars") { folded.toggle() }
                    .padding(60)
                }
                VStack {
                    HStack {
                        Text("\(model.index + 1) / \(model.items.count)").foregroundStyle(.white).monospacedDigit()
                        Spacer()
                        Button { store.saveBlob(sha: item.sha, name: item.name, mime: item.mime) } label: { Image(systemName: "arrow.down.circle.fill") }
                            .accessibilityLabel("Download")
                        Button { close() } label: { Image(systemName: "xmark.circle.fill") }
                            .keyboardShortcut(.cancelAction).accessibilityLabel("Close")
                    }
                    .font(.title2).buttonStyle(.plain).foregroundStyle(.white).padding(16)
                    Spacer()
                    HStack {
                        Button { step(-1) } label: { Image(systemName: "chevron.left.circle.fill") }
                            .keyboardShortcut(.leftArrow, modifiers: []).disabled(model.index == 0)
                        Spacer()
                        VStack {
                            Text(item.name).foregroundStyle(.white)
                            if !item.caption.isEmpty { Text(item.caption).font(.callout).foregroundStyle(.white.opacity(0.8)) }
                        }
                        Spacer()
                        Button { step(1) } label: { Image(systemName: "chevron.right.circle.fill") }
                            .keyboardShortcut(.rightArrow, modifiers: []).disabled(model.index >= model.items.count - 1)
                    }
                    .font(.largeTitle).buttonStyle(.plain).foregroundStyle(.white).padding(20)
                }
                .opacity(folded ? 0 : 1)
                .allowsHitTesting(!folded)  // (a folded button doesn't take the click meant for the viewer)
            }
            .transition(.opacity)
        }
    }

    private func step(_ d: Int) {
        model.index = max(0, min(model.items.count - 1, model.index + d)); zoom = 1; offset = .zero
    }
    private func close() { model.shown = false; zoom = 1; offset = .zero; folded = false }
}
