import SwiftUI

/// A design canvas's comment pop-up (the desktop's CanvasComposer): over the part the user
/// picked with the page's comment tool, above it (below when there's no room), following it as
/// the canvas pans and zooms. Enter sends, Esc puts it away with its text kept for that part.
struct CanvasCommentOverlay: View {
    @Bindable var model: ArtifactViewerModel
    @FocusState private var focused: Bool
    @State private var cardHeight: CGFloat = 170
    @State private var showAll = false
    private let width: CGFloat = 320

    var body: some View {
        GeometryReader { geo in
            if let p = model.pick {
                card(p)
                    .frame(width: width)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { cardHeight = $0 }
                    .position(place(in: geo.size))
                    .id(p.id)
            }
        }
    }

    /// Above the part (its centre), below it when there's no room; inside the view always.
    private func place(in size: CGSize) -> CGPoint {
        let h = cardHeight, gap: CGFloat = 10
        guard let r = model.pickRect else { return CGPoint(x: size.width / 2, y: size.height - h / 2 - 16) }
        let x = min(max(CGFloat(r[0] + r[2] / 2), width / 2 + 8), size.width - width / 2 - 8)
        let top = CGFloat(r[1]), bottom = CGFloat(r[1] + r[3])
        var y = top - gap - h / 2
        if top - gap - h < 0 { y = bottom + gap + h / 2 }
        if y + h / 2 > size.height { y = min(max(h / 2 + 8, size.height / 2), size.height - h / 2 - 8) }
        return CGPoint(x: x, y: y)
    }

    private func subject(_ p: ArtifactViewerModel.Pick) -> String {
        if p.id.count == 1 { return "\(p.label.isEmpty ? p.id : p.label) · whole artboard" }
        return p.label.isEmpty ? "Region \(p.id)" : p.label
    }

    @ViewBuilder private func card(_ p: ArtifactViewerModel.Pick) -> some View {
        let history = model.history
        let draft = Binding(get: { model.drafts[p.id] ?? "" }, set: { model.setDraft($0) })
        let target = model.commentTarget
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text(p.id).font(.caption.monospaced().weight(.semibold))
                    .padding(.horizontal, 5).padding(.vertical, 1)
                    .background(Color.sbAccent.opacity(0.18), in: RoundedRectangle(cornerRadius: 4))
                Text(subject(p)).font(.callout.weight(.semibold)).lineLimit(1)
                Spacer()
                Button { model.closeComposer(byUser: true) } label: { Image(systemName: "xmark") }
                    .buttonStyle(.borderless).help("Close (Esc)").accessibilityLabel("Close")
            }
            if !history.isEmpty {
                let shown = showAll || history.count <= 2 ? history : Array(history.suffix(2))
                if shown.count < history.count {
                    Button(history.count - shown.count == 1 ? "1 earlier" : "\(history.count - shown.count) earlier") { showAll = true }
                        .buttonStyle(.link).font(.caption)
                        .accessibilityLabel("Show \(history.count - shown.count) earlier comments")
                }
                ForEach(Array(shown.enumerated()), id: \.offset) { _, s in
                    Text(s.text).font(.callout).foregroundStyle(.secondary).lineLimit(4).textSelection(.enabled)
                }
                Text(history.count == 1 ? "Sent on v\(history[0].version)" : "\(history.count) sent")
                    .font(.caption2).foregroundStyle(.tertiary)
            }
            let note = model.pickMissing.isEmpty
                ? (model.doc.map { $0.version != p.version ? "On v\(p.version), where it was picked." : "" } ?? "")
                : model.pickMissing
            if !note.isEmpty {
                Text(note).font(.caption).foregroundStyle(.sbYellow)
            }
            TextField(history.isEmpty ? "Add a comment…" : "Add a follow-up…", text: draft, axis: .vertical)
                .textFieldStyle(.plain)
                .lineLimit(1...8)
                .focused($focused)
                .disabled(model.commentBusy || model.commentSent)
                .onSubmit { model.sendComment() }
                .accessibilityLabel("Comment on \(p.id)")
                .padding(8)
                .background(.background, in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.quaternary))
            if !model.commentError.isEmpty {
                Text(model.commentError).font(.caption).foregroundStyle(.sbRed).textSelection(.enabled)
            }
            HStack {
                Text(target.map { "to \($0.title)" } ?? "No chat to send to")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                Spacer()
                Button {
                    model.sendComment()
                } label: {
                    if model.commentSent {
                        Label("Sent", systemImage: "checkmark")
                    } else if model.commentBusy {
                        ProgressView().controlSize(.small)
                    } else {
                        Text(model.commentError.isEmpty ? "Send" : "Retry")
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(target == nil || model.commentBusy || model.commentSent
                          || (model.drafts[p.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .help("Send (Return)")
                .accessibilityLabel(model.commentSent ? "Sent" : model.commentBusy ? "Sending" : model.commentError.isEmpty ? "Send" : "Retry")
            }
        }
        .padding(12)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.quaternary))
        .shadow(color: .black.opacity(0.2), radius: 14, y: 6)
        .onAppear { showAll = false; focused = true }
        .onKeyPress(.escape) { model.closeComposer(byUser: true); return .handled }
    }
}
