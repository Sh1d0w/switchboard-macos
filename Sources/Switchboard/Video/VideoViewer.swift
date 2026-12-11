import SwiftUI

/// A video artifact's version: the player, the mark tools, and beside it what the agent says
/// about the version and the review notes (client contract, "Videos and review notes"). Every
/// string from the manifest is the agent's: plain text.
struct VideoViewer: View {
    let doc: ArtifactDoc
    let manifest: VideoManifest
    @Bindable var artifact: ArtifactViewerModel
    @State private var model: VideoViewerModel?

    var body: some View {
        Group {
            if let model {
                VideoViewerBody(model: model, artifact: artifact)
            } else {
                Color.black
            }
        }
        .onAppear {
            if model == nil {
                let m = VideoViewerModel(doc: doc, manifest: manifest, latest: artifact.latestVersion)
                model = m
                m.startLoading()
                VideoViewerModel.current = m
            }
        }
        .onChange(of: doc) { _, d in
            if let m = VideoManifest.parse(d.content) { model?.show(d, m) }
        }
        .onChange(of: artifact.latestVersion) { _, v in model?.latestVersion = max(model?.latestVersion ?? 0, v) }
        .onDisappear {
            model?.stop()
            if VideoViewerModel.current === model { VideoViewerModel.current = nil }
        }
    }
}

private struct VideoViewerBody: View {
    @Environment(AppStore.self) private var store
    @Bindable var model: VideoViewerModel
    @Bindable var artifact: ArtifactViewerModel
    @FocusState private var noteFocused: Bool
    @FocusState private var stageFocused: Bool
    @State private var wide = false  // F: the sidebar hidden, the picture as big as the window allows

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                VideoStage(model: model)
                    .frame(minWidth: 480, minHeight: 270)
                VStack(spacing: 8) {
                    VideoTransport(model: model)
                    markBar
                }
                .padding(.horizontal, 14).padding(.vertical, 10)
            }
            if !wide {
                Divider()
                VideoSidebar(model: model, noteFocused: $noteFocused) {
                    noteFocused = false
                    Task { @MainActor in stageFocused = true }  // (after the field has let go: the video's keys again)
                }
                    .frame(width: 320)
            }
        }
        .focusable()
        .focused($stageFocused)
        .focusEffectDisabled()
        .onAppear { stageFocused = true }  // the keys work as it opens
        .onKeyPress(phases: .down) { k in noteFocused ? .ignored : key(k) }
    }

    private var markBar: some View {
        HStack(spacing: 8) {
            Toggle(isOn: Binding(get: { model.tool == .point }, set: { _ in model.choose(.point) })) {
                Label("Point", systemImage: "scope")
            }
            .help("Point at something (P)")
            .disabled(!model.canNote)
            Toggle(isOn: Binding(get: { model.tool == .area }, set: { _ in model.choose(.area) })) {
                Label("Area", systemImage: "rectangle.dashed")
            }
            .help("Mark an area (A)")
            .disabled(!model.canNote)
            Divider().frame(height: 16)
            Button { model.markIn() } label: { Text("In").monospacedDigit() }.help("Range starts here (I)").disabled(!model.canNote)
            Button { model.markOut() } label: { Text("Out") }.help("Range ends here (O)")
                .disabled(!model.canNote)
            if let a = model.rangeIn {
                Text("\(VideoReview.clock(a)) – \(model.rangeOut.map(VideoReview.clock) ?? "…")")
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                Button { model.clearRange() } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.borderless).help("Clear the range (X)").accessibilityLabel("Clear the range")
            }
            Spacer()
            if !model.manifest.chapters.isEmpty {
                Menu {
                    ForEach(model.manifest.chapters, id: \.t) { c in
                        Button(VideoReview.clock(c.t) + "  " + c.title) { model.seek(c.t) }
                    }
                } label: { Label("Chapters", systemImage: "list.bullet") }
                    .menuStyle(.borderlessButton).fixedSize()
            }
            Button { wide.toggle() } label: { Image(systemName: wide ? "sidebar.right" : "arrow.up.left.and.arrow.down.right") }
                .buttonStyle(.borderless)
                .help(wide ? "Show the notes (F)" : "Larger picture (F)")
                .accessibilityLabel(wide ? "Show the notes" : "Larger picture")
        }
        .toggleStyle(.button)
        .controlSize(.small)
    }

    private func key(_ k: KeyPress) -> KeyPress.Result {
        let shift = k.modifiers.contains(.shift), alt = k.modifiers.contains(.option)
        if k.modifiers.contains(.control) && k.key == .return { model.send(); return .handled }  // Ctrl+Return sends
        if k.modifiers.contains(.command) || k.modifiers.contains(.control) { return .ignored }
        switch k.key {
        case .space: model.togglePlay(); return .handled
        case .leftArrow:
            if alt { artifact.older() } else if model.hasMark { model.nudge(dx: -0.01, dy: 0, resize: shift) } else { model.jump(shift ? -1 : -5) }
            return .handled
        case .rightArrow:
            if alt { artifact.newer() } else if model.hasMark { model.nudge(dx: 0.01, dy: 0, resize: shift) } else { model.jump(shift ? 1 : 5) }
            return .handled
        case .upArrow where model.hasMark: model.nudge(dx: 0, dy: -0.01, resize: shift); return .handled
        case .downArrow where model.hasMark: model.nudge(dx: 0, dy: 0.01, resize: shift); return .handled
        case .home: model.seek(0); return .handled
        case .end: model.pause(); model.seekFrame(model.lastFrame); return .handled
        case .return where model.canNote: model.markMiddle(); noteFocused = true; return .handled
        case .escape: return model.escape() ? .handled : .ignored
        default: break
        }
        switch k.characters.lowercased() {
        case "k": model.togglePlay()
        case ",": model.step(-1)
        case ".": model.step(1)
        case "j": model.slower()
        case "l": model.faster()
        case "[": model.neighbour(-1)
        case "]": model.neighbour(1)
        case "p" where model.canNote: model.choose(.point)
        case "a" where model.canNote: model.choose(.area)
        case "i" where model.canNote: model.markIn()
        case "o" where model.canNote: model.markOut()
        case "x": model.clearRange()
        case "n": model.pause(); noteFocused = true
        case "m": model.muted.toggle()
        case "f": wide.toggle()
        default: return .ignored
        }
        return .handled
    }
}

/// What the agent says about this version, the notes for it, and Send.
private struct VideoSidebar: View {
    @Environment(AppStore.self) private var store
    @Bindable var model: VideoViewerModel
    var noteFocused: FocusState<Bool>.Binding
    /// Out of the note field, back to the video's keys.
    var leaveField: () -> Void
    @State private var notes = VideoNotesStore.shared
    @State private var selection: TextSelection?
    @State private var mention = MentionField()

    /// A model picked from the @ list: its token in the words, kept with the note.
    private func put(_ text: String, _ t: ModelMention.Token) {
        model.text = text
        selection = TextSelection(insertionPoint: text.endIndex)
        var ts = model.tokens.filter { text.contains($0.token) }
        if !ts.contains(t) { ts.append(t) }
        model.tokens = ts
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    agentSection
                    notesSection
                    sentSection
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Divider()
            composer.padding(12)
        }
        .background(.background.secondary)
    }

    @ViewBuilder private var agentSection: some View {
        let m = model.manifest
        if !m.summary.isEmpty || !m.changes.isEmpty || m.fromNotes != nil || !m.checks.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                if let f = m.fromNotes {
                    Text("Made from \(f.count) \(f.count == 1 ? "note" : "notes") on version \(f.version)")
                        .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                }
                if !m.summary.isEmpty {
                    Text(verbatim: m.summary).font(.callout).textSelection(.enabled)
                }
                ForEach(Array(m.changes.enumerated()), id: \.offset) { _, c in
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Image(systemName: c.status == "done" ? "checkmark.circle.fill" : c.status == "partly" ? "circle.lefthalf.filled" : "minus.circle")
                            .foregroundStyle(c.status == "done" ? Color.sbGreen : c.status == "partly" ? Color.sbYellow : Color.secondary)
                            .accessibilityLabel(c.status == "done" ? "Done" : c.status == "partly" ? "Partly done" : "Skipped")
                        VStack(alignment: .leading, spacing: 1) {
                            Text(verbatim: "\(c.n). " + c.text).font(.callout).textSelection(.enabled)
                            if let at = c.at {
                                Button(VideoReview.clock(at)) { model.pause(); model.seek(at) }
                                    .buttonStyle(.link).font(.caption.monospacedDigit())
                            }
                        }
                    }
                }
                ForEach(Array(m.checks.enumerated()), id: \.offset) { _, c in
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Image(systemName: c.ok ? "checkmark.seal" : "exclamationmark.triangle.fill")
                            .foregroundStyle(c.ok ? Color.secondary : Color.sbYellow)
                        Text(verbatim: c.text.isEmpty ? c.name : c.text).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            Divider()
        }
    }

    @ViewBuilder private var notesSection: some View {
        let list = model.drafts
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(list.isEmpty ? "Your notes" : "Your notes · \(list.count)").font(.headline)
                Spacer()
                if let u = model.undo {
                    Button("Undo delete") { model.undoDelete() }.buttonStyle(.link).font(.caption)
                        .help("Bring back “\(u.note.text.prefix(40))”")
                }
            }
            if model.isOlder && !list.isEmpty {
                Text("These notes are on version \(model.doc.version); the agent will match them to the newest.")
                    .font(.callout).foregroundStyle(.secondary)
            } else if model.isOlder {
                Text("New notes go on the newest version (v\(model.latestVersion)).").font(.callout).foregroundStyle(.secondary)
            } else if list.isEmpty {
                Text("Pause where something should change, mark it with Point or Area if it helps, and say what to do.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            ForEach(Array(list.enumerated()), id: \.element.id) { i, n in
                NoteRow(n: n, index: i + 1, count: list.count, model: model, noteFocused: noteFocused)
            }
            let waiting = notes.draftVersions(model.artifactID).filter { $0 != model.doc.version }
            if !waiting.isEmpty && !model.isOlder {
                Text("Notes on version \(waiting.map(String.init).joined(separator: ", ")) are still waiting there: open it to send them.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private var sentSection: some View {
        let sent = notes.entry(model.artifactID).sent
        if !sent.isEmpty {
            Divider()
            VStack(alignment: .leading, spacing: 6) {
                Text("Sent").font(.headline)
                ForEach(sent.reversed()) { g in
                    DisclosureGroup {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(Array(g.notes.enumerated()), id: \.offset) { i, n in
                                Text(verbatim: "\(i + 1). \(VideoReview.clock(n.at)) · \(n.text)")
                                    .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                            }
                        }
                    } label: {
                        Text("\(g.notes.count) \(g.notes.count == 1 ? "change" : "changes") · version \(g.version) · \(g.at.formatted(date: .abbreviated, time: .shortened))")
                            .font(.callout)
                    }
                }
            }
        }
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 8) {
            if model.canNote || model.editing != nil {
                HStack(spacing: 6) {
                    Text(model.rangeOut.map { "From \(VideoReview.clock(model.rangeIn ?? 0)) to \(VideoReview.clock($0))" }
                         ?? "At \(VideoReview.clock(model.rangeIn ?? model.frameTime))")
                        .font(.caption.monospacedDigit())
                    if model.point != nil { Label("point", systemImage: "scope").font(.caption) }
                    if model.area != nil { Label("area", systemImage: "rectangle.dashed").font(.caption) }
                    Spacer()
                    if model.editing != nil {
                        Button("Cancel") { model.endEdit(); model.clearMark(); model.tool = .none }
                            .buttonStyle(.link).font(.caption)
                    }
                }
                .foregroundStyle(.secondary)
                if let o = mention.open(model.text, store: store) {
                    let t = model.target
                    ModelMentionList(models: o.models, highlight: min(mention.highlight, o.models.count - 1),
                                     note: ModelMention.note(coordinator: t.map { $0.kind == "orchestrator" && $0.parentID.isEmpty } ?? false)) { m in
                        mention.choose(m, at: o.at, text: model.text, store: store, put: put)
                        noteFocused.wrappedValue = true
                    }
                }
                TextField(model.editing != nil ? "Change the note" : "What should change here?", text: $model.text,
                          selection: $selection, axis: .vertical)
                    .lineLimit(2...6)
                    .textFieldStyle(.roundedBorder)
                    .focused(noteFocused)
                    // focused, the caret goes after the words (typing goes on; it never replaces them)
                    .onChange(of: noteFocused.wrappedValue) { _, on in
                        if on { Task { @MainActor in selection = TextSelection(insertionPoint: model.text.endIndex) } }
                    }
                    .onKeyPress(phases: .down) { press in
                        mention.key(press, text: model.text, store: store, put: put)
                    }
                    .onChange(of: model.text) { old, new in
                        // Backspace touching a token takes all of it out
                        if let whole = ModelMention.wholeTokenRemoved(old: old, new: new, tokens: model.tokens) {
                            model.text = whole
                            selection = TextSelection(insertionPoint: whole.endIndex)
                        }
                    }
                    .onSubmit { if mention.open(model.text, store: store) == nil { model.addNote() } }
                    .onKeyPress(.escape) {
                        if mention.escape(model.text, store: store) { return .handled }  // the @ list first
                        leaveField(); return .handled
                    }
                    .onKeyPress(.return, phases: .down) { k in
                        guard k.modifiers.contains(.control) else { return .ignored }
                        model.send()  // Ctrl+Return sends from the field too
                        return .handled
                    }
                    .accessibilityLabel("Note")
                HStack {
                    Text("Return adds it · Option-Return for a new line").font(.caption2).foregroundStyle(.tertiary)
                    Spacer()
                    Button(model.editing != nil ? "Save Note" : "Add Note") { model.addNote() }
                        .disabled(model.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            sendButton
        }
    }

    @ViewBuilder private var sendButton: some View {
        let n = model.sendCount
        let to = model.target
        if !model.sendError.isEmpty {
            Text(model.sendError).font(.callout).foregroundStyle(Color.sbRed)
        }
        if n > 0 {
            Button { model.send() } label: {
                HStack {
                    if model.sending { ProgressView().controlSize(.small) }
                    Text(to.map { "Send \(n) \(n == 1 ? "change" : "changes") to \(store.chatLabel($0))" } ?? "Send \(n) \(n == 1 ? "change" : "changes")")
                        .lineLimit(1).truncationMode(.middle)
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .disabled(to == nil || model.sending)
            .help(to == nil ? "Open a chat in this project to send them" : "Send (Control-Return)")
        }
    }
}

private struct NoteRow: View {
    let n: VideoNote
    let index: Int
    let count: Int
    @Bindable var model: VideoViewerModel
    var noteFocused: FocusState<Bool>.Binding
    @State private var hover = false

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Text("\(index).").font(.callout.monospacedDigit()).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 4) {
                    Text(n.to.map { VideoReview.clock(n.at) + "–" + VideoReview.clock($0) } ?? VideoReview.clock(n.at))
                        .font(.caption.monospacedDigit())
                    if n.mark == "point" { Image(systemName: "scope").font(.caption2) }
                    if n.mark == "area" { Image(systemName: "rectangle.dashed").font(.caption2) }
                }
                .foregroundStyle(.secondary)
                Text(verbatim: n.text).font(.callout).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            if hover {
                VStack(spacing: 2) {
                    Button { model.move(n, by: -1) } label: { Image(systemName: "chevron.up") }.disabled(index == 1)
                        .accessibilityLabel("Move up")
                    Button { model.move(n, by: 1) } label: { Image(systemName: "chevron.down") }.disabled(index == count)
                        .accessibilityLabel("Move down")
                }
                .buttonStyle(.borderless).font(.caption)
                Button { model.edit(n); noteFocused.wrappedValue = true } label: { Image(systemName: "pencil") }
                    .buttonStyle(.borderless).help("Change it").accessibilityLabel("Change the note")
                Button { model.delete(n) } label: { Image(systemName: "trash") }
                    .buttonStyle(.borderless).help("Delete it").accessibilityLabel("Delete the note")
            }
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 8).fill(n.id == model.selected ? Color.sbAccent.opacity(0.14) : Color.clear))
        .contentShape(Rectangle())
        .onTapGesture { model.goTo(n) }
        .onHover { hover = $0 }
        .accessibilityElement(children: .combine)
        .accessibilityAction(named: "Change") { model.edit(n) }
        .accessibilityAction(named: "Delete") { model.delete(n) }
    }
}
