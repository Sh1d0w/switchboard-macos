import SwiftUI

/// The open artifact (`store.openArtifactID`; nil shows nothing): read it, step through its
/// versions, edit and save, copy, download, delete, close. Markdown and plans without a page
/// render natively, code as source; HTML, mermaid diagrams and plans' pages in the sandbox, with
/// their source a click away; a design canvas gets the app's comment pop-up over it.
struct ArtifactPanel: View {
    @Environment(AppStore.self) private var store
    @State private var model = ArtifactViewerModel.shared

    var body: some View {
        Group {
            if let d = model.doc {
                VStack(spacing: 0) {
                    ArtifactHeader(model: model, doc: d)
                    Divider()
                    if model.isOlder && !model.editing {
                        Button { model.toLatest() } label: {
                            Text(model.ready == model.latestVersion ? "Version \(model.ready) is ready · Show"
                                 : d.kind == "video" ? "Viewing an older version, newest is v\(model.latestVersion). Only the newest keeps its full-quality file."
                                 : "Viewing an older version — newest is v\(model.latestVersion)")
                                .font(.callout).frame(maxWidth: .infinity).padding(.vertical, 7)
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(.tint)
                        .background(Color.sbAccent.opacity(0.12))
                        .help("Show the newest version")
                    }
                    if !model.notice.isEmpty {
                        HStack(spacing: 8) {
                            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.sbYellow)
                            Text(model.notice).font(.callout).textSelection(.enabled)
                            Spacer()
                            Button { model.notice = "" } label: { Image(systemName: "xmark") }
                                .buttonStyle(.borderless).accessibilityLabel("Dismiss").help("Dismiss")
                        }
                        .padding(.horizontal, 14).padding(.vertical, 8)
                        .background(.background.secondary)
                    }
                    ArtifactContent(model: model, doc: d)
                    if let link = model.pendingLink {
                        Divider()
                        HStack(spacing: 10) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("The page wants to open:").font(.caption).foregroundStyle(.secondary)
                                Text(link.absoluteString).font(.callout.monospaced()).lineLimit(1).truncationMode(.middle)
                                    .textSelection(.enabled)
                            }
                            Spacer()
                            Button("Open in Browser") { model.pendingLink = nil; store.openLink(link) }
                                .buttonStyle(.borderedProminent)
                            Button { model.pendingLink = nil } label: { Image(systemName: "xmark") }
                                .buttonStyle(.borderless).accessibilityLabel("Ignore").help("Ignore")
                        }
                        .padding(.horizontal, 14).padding(.vertical, 8)
                        .background(.background.secondary)
                    }
                }
            } else if model.openingID != nil {
                let title = store.artifacts.first { $0.id == model.openingID }?.title ?? ""
                VStack(spacing: 10) {
                    ProgressView()
                    Text(title.isEmpty ? "Opening…" : "Opening “\(title)”…").foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if !model.loadError.isEmpty {
                ContentUnavailableView {
                    Label("Couldn't open the artifact", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(model.loadError)
                } actions: {
                    Button("Try Again") { model.follow(store.openArtifactID) }
                    Button("Close") { model.close() }
                }
            } else {
                Color.clear
            }
        }
        .frame(minWidth: 420, minHeight: 320)
        .task(id: store.openArtifactID) { model.follow(store.openArtifactID) }
        .onChange(of: store.artifacts) { _, rows in model.listChanged(rows) }
        .onExitCommand { model.escape() }
    }
}

private struct ArtifactHeader: View {
    @Environment(AppStore.self) private var store
    @Bindable var model: ArtifactViewerModel
    let doc: ArtifactDoc

    private var editedBy: String {
        if doc.author == "user" { return "you" }
        if let t = store.threads[doc.author] { return store.chatLabel(t) }
        return "an agent"
    }

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: ArtifactKind.symbol(doc.kind)).font(.title3).foregroundStyle(.tint).frame(width: 24)
            VStack(alignment: .leading, spacing: 1) {
                Text(doc.title.isEmpty ? "Untitled" : doc.title).font(.headline).lineLimit(1).truncationMode(.tail)
                Text(video.map { m in
                    let file = m.file != nil && !m.fileRemoved && !model.isOlder ? (m.file!.size > 0 ? UploadText.fileSize(m.file!.size) : "") : "preview only"
                    return (["Video", VideoManifest.length(m.duration), "\(m.width)×\(m.height)", file].filter { !$0.isEmpty } + ["by \(editedBy)"]).joined(separator: " · ") }
                     ?? "\(model.canvas ? "Design canvas" : doc.kind) · edited by \(editedBy)")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            .layoutPriority(1)
            Spacer(minLength: 8)
            if model.editing {
                Button { model.discardEdit() } label: { Label("Discard", systemImage: "xmark") }
                    .labelStyle(.iconOnly).disabled(model.saving)
                    .help("Discard your changes").accessibilityLabel("Discard your changes")
                Button { model.toggleEdit() } label: {
                    if model.saving { ProgressView().controlSize(.small) } else { Text("Save") }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut("s", modifiers: .command)
                .disabled(model.saving)
                .help("Save (⌘S)")
            } else if model.deleteArmed {
                Button(role: .destructive) { model.delete() } label: {
                    if model.deleting { ProgressView().controlSize(.small) } else { Text("Delete for good") }
                }
                .buttonStyle(.borderedProminent).tint(.sbRed)
                Button("Cancel") { model.deleteArmed = false }
            } else {
                controls
            }
            Button { model.close() } label: { Image(systemName: "xmark") }
                .buttonStyle(.borderless)
                .disabled(model.commentBusy || model.editing)
                .help("Close")
                .accessibilityLabel("Close")
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
    }

    private var video: VideoManifest? { doc.kind == "video" ? VideoManifest.parse(doc.content) : nil }

    @ViewBuilder private var controls: some View {
        if doc.previewable {
            Toggle(isOn: $model.showSource) { Image(systemName: "chevron.left.forwardslash.chevron.right") }
                .toggleStyle(.button)
                .help(model.showSource ? "Show the preview" : "Show the source")
                .accessibilityLabel(model.showSource ? "Show the preview" : "Show the source")
        }
        ControlGroup {
            Button { model.older() } label: { Image(systemName: "chevron.left") }
                .disabled(doc.version <= 1).help("Older version").accessibilityLabel("Older version")
            Menu {
                ForEach((1...max(1, model.latestVersion)).reversed(), id: \.self) { v in
                    Button { model.version(v) } label: {
                        if v == doc.version { Label("Version \(v)", systemImage: "checkmark") } else { Text("Version \(v)") }
                    }
                }
            } label: {
                Text(doc.version < model.latestVersion ? "v\(doc.version) / \(model.latestVersion)" : "v\(doc.version)")
                    .monospacedDigit()
            }
            .help("Version history")
            Button { model.newer() } label: { Image(systemName: "chevron.right") }
                .disabled(doc.version >= model.latestVersion).help("Newer version").accessibilityLabel("Newer version")
        }
        .fixedSize()
        if model.canvas && model.canvasImage && !model.showSource {
            Menu {
                Button("Copy the artboard in view as an image") { model.copyImage(brand: false) }
                Button("Copy it with the Switchboard mark") { model.copyImage(brand: true) }
            } label: {
                if model.imageBusy { ProgressView().controlSize(.small) } else { Image(systemName: "photo") }
            }
            .menuIndicator(.hidden).fixedSize()
            .help("Copy an artboard as an image").accessibilityLabel("Copy an artboard as an image")
        }
        if let v = video {
            VideoDownloadMenu(manifest: v, newest: !model.isOlder)
            Button { model.armDelete() } label: { Image(systemName: "trash") }
                .help("Delete this artifact").accessibilityLabel("Delete this artifact")
        } else {
            fileControls
        }
    }

    @ViewBuilder private var fileControls: some View {
        Button { model.copySource() } label: { Image(systemName: "doc.on.doc") }
            .help("Copy the source").accessibilityLabel("Copy the source")
        Menu {
            ForEach(model.formats(), id: \.self) { f in
                Button(f.label) { model.download(f) }
            }
            Divider()
            Button("Save As…") { model.saveAs() }
        } label: { Image(systemName: "arrow.down.circle") }
            .menuIndicator(.hidden).fixedSize()
            .help("Download").accessibilityLabel("Download")
        Button { model.armDelete() } label: { Image(systemName: "trash") }
            .help("Delete this artifact").accessibilityLabel("Delete this artifact")
        Button { model.toggleEdit() } label: { Image(systemName: "pencil") }
            .help("Edit").accessibilityLabel("Edit")
    }
}

private struct ArtifactContent: View {
    @Bindable var model: ArtifactViewerModel
    let doc: ArtifactDoc

    var body: some View {
        if model.editing {
            TextEditor(text: $model.editText)
                .font(.system(.body, design: .monospaced))
                .scrollContentBackground(.hidden)
                .padding(12)
                .background(.background)
        } else if doc.kind == "video", let m = VideoManifest.parse(doc.content) {
            VideoViewer(doc: doc, manifest: m, artifact: model)
                .id(doc.id)
        } else if doc.previewable && !model.showSource && (doc.kind != "mermaid" || Sandbox.hasMermaid) {
            ZStack {
                SandboxView(controller: model.sandbox, source: doc.planPage ? doc.page : doc.content,
                            kind: doc.kind == "mermaid" ? "mermaid" : "html", canvas: doc.planPage || (doc.kind == "html" && doc.canvas == 2))
                if !model.sandbox.shown && !model.sandbox.stopped {
                    ProgressView().controlSize(.small)
                        .accessibilityLabel("Loading the artifact")
                }
                if model.sandbox.stopped {
                    VStack(spacing: 10) {
                        Label("The page stopped working.", systemImage: "exclamationmark.circle").foregroundStyle(.sbYellow)
                        Button("Reload") { model.sandbox.reload() }
                    }
                    .padding(16)
                    .background(.background.secondary, in: RoundedRectangle(cornerRadius: 12))
                }
                if model.canvas, model.pick != nil {
                    CanvasCommentOverlay(model: model)
                } else if model.canvas, !model.waitingParts.isEmpty {
                    // a quiet cue: where comments wait unsent; a click brings the pop-up back
                    let n = model.waitingParts.count
                    VStack {
                        Spacer()
                        Button { model.reopenWaiting() } label: {
                            Label(n == 1 ? "A comment on \(model.waitingParts[0]) wasn't sent: click to open it"
                                         : "\(n) comments weren't sent: click to open them",
                                  systemImage: "exclamationmark.bubble")
                                .font(.callout)
                                .padding(.horizontal, 12).padding(.vertical, 6)
                                .background(.regularMaterial, in: Capsule())
                                .overlay(Capsule().strokeBorder(Color.sbYellow.opacity(0.6)))
                        }
                        .buttonStyle(.plain)
                        .help("Open the comment again")
                        .padding(.bottom, 16)
                    }
                }
            }
        } else {
            ScrollView {
                Group {
                    if doc.isMarkdown {
                        MarkdownView(text: doc.content)
                    } else {
                        if doc.kind == "mermaid" && !model.showSource {
                            Label("Diagrams can't be drawn in this build: showing the source.", systemImage: "info.circle")
                                .font(.callout).foregroundStyle(.secondary)
                        }
                        CodeBlockView(language: language, code: doc.content)
                    }
                }
                .frame(maxWidth: 980, alignment: .leading)
                .padding(28)
                .frame(maxWidth: .infinity)
            }
        }
    }

    private var language: String {
        switch doc.kind {
        case "html": return "html"
        case "mermaid": return "mermaid"
        case "plan", "markdown": return "markdown"
        default:
            let ext = ArtifactFiles.ownExtension(doc.title)
            return ext.isEmpty ? "code" : ext.lowercased()
        }
    }
}

/// A video's downloads: the full-quality file (the newest version only, while the server keeps
/// it), else the preview copy; its captions; the frame shown.
private struct VideoDownloadMenu: View {
    let manifest: VideoManifest
    let newest: Bool

    var body: some View {
        Menu {
            if newest, let f = manifest.file, !manifest.fileRemoved {
                Button("Full quality (\(f.name), \(UploadText.fileSize(f.size)))") { VideoViewerModel.current?.save(sha: f.sha, name: f.name, size: f.size) }
            } else if newest {
                Button("Full quality: no longer kept") {}.disabled(true)
            } else {
                Button("Full quality: only the newest version keeps it") {}.disabled(true)
            }
            Button("Preview copy (\(manifest.review.width)×\(manifest.review.height), \(UploadText.fileSize(manifest.review.size)))") {
                let base = VideoViewerModel.current.map { "\($0.doc.title) v\($0.doc.version) preview.mp4" } ?? "preview.mp4"
                VideoViewerModel.current?.save(sha: manifest.review.sha, name: base, size: manifest.review.size,
                                               cache: VideoViewerModel.current.map { VideoViewerModel.previewName($0.doc.version) })
            }
            ForEach(manifest.captions, id: \.sha) { c in
                Button("Captions (\(c.lang.isEmpty ? c.name : c.lang))") { VideoViewerModel.current?.save(sha: c.sha, name: c.name.isEmpty ? "captions.srt" : c.name, size: 0) }
            }
            Divider()
            Button("This Frame as a Picture") { VideoViewerModel.current?.saveFrame() }
        } label: { Image(systemName: "arrow.down.circle") }
            .menuIndicator(.hidden).fixedSize()
            .help("Download").accessibilityLabel("Download")
    }
}
