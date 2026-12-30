import SwiftUI

/// One piece of work in full: what came of it, its question, its proof, its requests, who checked
/// it, the agent's report, its artifacts and what is new since the user last looked.
struct WorkDetail: View {
    @Environment(AppStore.self) private var store
    let card: WorkCard
    let since: Int64
    let sinceAt: Int64
    /// A way back, when it stands in the list's (or the Dashboard's) place.
    var backTitle: String? = nil
    var onBack: () -> Void = {}
    /// The project it belongs to (an artifact opens among its own project's).
    var project = ""

    /// News after the mark as it was at the opening, else the latest few.
    static func news(_ c: WorkCard, since: Int64) -> (list: [JSON], fresh: Bool) {
        let fresh = c.news.filter { $0["id"].int64 > since }
        return fresh.isEmpty ? (Array(c.news.prefix(5)), false) : (Array(fresh.prefix(10)), true)
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { t in
            GeometryReader { g in
                let edge: CGFloat = g.size.width < 640 ? 20 : 32
                let width = max(100, min(880, g.size.width - 2 * edge))
                VStack(alignment: .leading, spacing: 0) {
                    header.frame(width: width).padding(.horizontal, edge).padding(.top, 14).padding(.bottom, 8)
                    ScrollView {
                        content(now: t.date, width: width).frame(width: width, alignment: .leading)
                            .padding(.horizontal, edge).padding(.top, 4).padding(.bottom, 32)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .id(card.id)  // (another card starts at its top)
                }
            }
        }
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 8) {
            if let backTitle {
                Button(action: onBack) { Image(systemName: "chevron.left") }.buttonStyle(.borderless).help(backTitle).accessibilityLabel(backTitle)
                    .keyboardShortcut(.cancelAction).padding(.top, 5)
            }
            Text(verbatim: card.title).font(.title2.weight(.semibold)).lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
            Button { store.openChat(card.id) } label: { Label("Open Chat", systemImage: "bubble.left") }
                .disabled(store.threads[card.id] == nil)
            if store.op.supported {
                Menu { Button("Ask Operator about this chat", systemImage: "headset") { store.op.askAbout(card.id) } } label: { Text(verbatim: "•••") }  // (letters: with an image alone the button is lower than its neighbour)
                    .menuIndicator(.hidden).fixedSize().accessibilityLabel("More")
            }
        }
    }

    @ViewBuilder private func content(now: Date, width: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 22) {
            VStack(alignment: .leading, spacing: 8) {
                if !card.outcome.isEmpty && card.outcome != card.error {
                    Text(verbatim: card.outcome).font(.title3).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                }
                FlowChips(spacing: 10) {
                    if let s = stateLook { StatusCapsule(text: s.0, color: s.2, symbol: s.1) }
                    Text(meta(now)).font(.callout).foregroundStyle(.secondary)
                }
            }
            ForEach(card.asks) { ask($0) }
            if !card.proof.isEmpty { proof(width) }
            if !card.pulls.isEmpty {
                section(card.pulls.count == 1 ? "Pull request" : "Pull requests") { ForEach(card.pulls, id: \.self) { pull($0) } }
            }
            if !card.checkedBy.isEmpty {
                FlowChips(spacing: 20) { ForEach(Array(card.checkedBy.enumerated()), id: \.offset) { _, c in check(c) } }
            }
            report
            if !card.artifacts.isEmpty {
                section(card.artifacts.count == 1 ? "Artifact" : "Artifacts") {
                    box(card.artifacts) { a in
                        Button { openArtifact(a["id"].string) } label: {
                            line(ArtifactKind.symbol(a["kind"].string), .sbAccent, a["title"].string,
                                 (a["version"].int > 1 ? "v\(a["version"].int) · " : "") + ago(a["updated"].int64, now))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            let n = Self.news(card, since: since)
            if !n.list.isEmpty {
                section(!n.fresh ? "Latest" : sinceAt > 0 ? "New since " + WorkLogic.moment(sinceAt, now: now) : "New") {
                    box(n.list) { x in
                        let l = WorkLook.news(x)
                        line(l.symbol, l.tint, x["text"].string, ago(x["ts"].timeMs, now))
                    }
                }
            }
        }
    }

    private var stateLook: (String, String?, Color)? {
        switch card.group {
        case "needs": return ("Needs you", "exclamationmark.circle", .sbRed)
        case "ready": return ("Ready to merge", "arrow.triangle.merge", .sbGreen)
        case "working": return ("Working", nil, .sbAccent)
        case "earlier" where card.status == "stopped" && card.outcome.isEmpty: return ("Stopped", nil, .secondary)
        default: return nil
        }
    }

    private func meta(_ now: Date) -> String {
        let started = card.raw["started"].int64, model = card.raw["model_id"].string
        return [model.isEmpty ? "" : store.modelLabel(model), started > 0 ? "started " + WorkLogic.moment(started, now: now) : "",
                card.steps["total"].int > 0 ? "\(card.steps["done"].int) of \(card.steps["total"].int) steps" : ""].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private func ago(_ ms: Int64, _ now: Date) -> String {
        guard ms > 0 else { return "" }
        let a = Steps.ago(ms, now: Int64(now.timeIntervalSince1970 * 1000))
        return a.isEmpty ? "now" : a
    }

    // MARK: Pieces

    private func section<C: View>(_ title: String, @ViewBuilder _ c: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.caption.weight(.medium)).foregroundStyle(.secondary).accessibilityAddTraits(.isHeader)
            c()
        }
    }

    private func box<C: View>(_ rows: [JSON], @ViewBuilder _ row: @escaping (JSON) -> C) -> some View {
        VStack(spacing: 0) { ForEach(Array(rows.enumerated()), id: \.offset) { _, r in row(r) } }
            .padding(4).frame(maxWidth: .infinity, alignment: .leading).cardSurface(radius: 10)
    }

    private func line(_ symbol: String, _ tint: Color, _ text: String, _ end: String) -> some View {
        HStack(spacing: 9) {
            Image(systemName: symbol).foregroundStyle(tint).frame(width: 18)
            Text(verbatim: text).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
            Text(end).font(.callout).foregroundStyle(.secondary).monospacedDigit()
        }
        .padding(.horizontal, 8).padding(.vertical, 6).contentShape(Rectangle())
        .help(text)
    }

    @ViewBuilder private func ask(_ i: InboxItem) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if i.kind == "question" {
                NetworkHostLine(ask: i.ask)
                QuestionText(text: i.bodyText, project: project, weight: .semibold)
                AskCard(inboxID: i.id, ask: i.ask.exists ? i.ask : ["kind": "text", "allow_other": true], pending: true, answer: "", answered: false)
            } else {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.shield").foregroundStyle(.sbOrange)
                    Text(store.inboxTitle(i)).fontWeight(.semibold).frame(maxWidth: .infinity, alignment: .leading)
                    Button("Review") { store.openNeeds(i.id) }.buttonStyle(.borderedProminent)
                }
            }
        }
        .padding(14).frame(maxWidth: .infinity, alignment: .leading).cardSurface(radius: 10)
    }

    /// The newest large, the second beside it, the others under them.
    private func proof(_ width: CGFloat) -> some View {
        let n = card.proof.count, total = card.raw["proof_total"].int
        let tall = min(290, width * (n > 1 ? 0.37 : 0.6)).rounded()
        let small = ((width - 36) / 4).rounded(.down)
        return VStack(alignment: .leading, spacing: 8) {
            if total > n { Text("Proof · the latest \(n) of \(total)").font(.caption.weight(.medium)).foregroundStyle(.secondary) }
            HStack(spacing: 12) {
                WorkPic(media: card.proof[0]) { openMedia(0) }
                    .frame(width: n == 1 ? min(width, 480) : ((width - 12) * 0.61).rounded(.down), height: tall)
                if n > 1 { WorkPic(media: card.proof[1]) { openMedia(1) }.frame(width: ((width - 12) * 0.39).rounded(.down), height: tall) }
            }
            if n > 2 {
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(small), spacing: 12), count: 4), alignment: .leading, spacing: 12) {
                    ForEach(2..<n, id: \.self) { i in WorkPic(media: card.proof[i]) { openMedia(i) }.frame(width: small, height: (small * 0.62).rounded()) }
                }
                .padding(.top, 4)
            }
        }
    }

    private func pull(_ pr: JSON) -> some View {
        let look = ScreensLogic.prLook(state: pr["state"].string, draft: pr["draft"].bool)
        let g = pr["state"].string == "open" ? DockPRChips.glyph(pr) : nil
        let ready = pr["ready"].bool
        return HStack(spacing: 10) {
            DockPRChips.stateIcon(pr)
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: pr["title"].string.isEmpty ? "Untitled request" : pr["title"].string).fontWeight(.medium).lineLimit(1)
                HStack(spacing: 6) {
                    Text("\(pr["repo"].string) #\(pr["number"].int)").font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1)
                    if let g { Label(g.word, systemImage: g.symbol).font(.caption).foregroundStyle(g.color) }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if ready { Button("Review and Merge") { store.openPull(pr, project: project) }.buttonStyle(.borderedProminent) } else { Tag(text: look.text) }
        }
        .padding(.horizontal, 12).padding(.vertical, 10).cardSurface(radius: 10)
        .contentShape(Rectangle())
        .onTapGesture { store.openPull(pr, project: project) }
        .accessibilityElement(children: .contain)
        .accessibilityAction(named: "Open") { store.openPull(pr, project: project) }
    }

    private func check(_ c: JSON) -> some View {
        let tid = c["thread_id"].string
        return Button { store.openChat(tid) } label: {
            HStack(spacing: 7) {
                StageIcon(state: c["state"].string)
                Text(WorkLogic.stageName(c["stage"].string) + " " + WorkLogic.stageWord(c["state"].string))
            }
        }
        .buttonStyle(.plain).disabled(store.threads[tid] == nil).help(c["detail"].string)
    }

    @ViewBuilder private var report: some View {
        let now = card.group == "working" ? card.steps["now"].string : ""
        if !card.report.isEmpty || !card.error.isEmpty || !now.isEmpty {
            section(card.report.isEmpty && card.group == "working" ? "Now" : ["working", "needs"].contains(card.group) ? "Result so far" : "What changed") {
                if !card.error.isEmpty { Text(verbatim: card.error).foregroundStyle(.sbRed).textSelection(.enabled).fixedSize(horizontal: false, vertical: true) }
                if card.report.isEmpty {
                    if !now.isEmpty { Text(verbatim: now).fixedSize(horizontal: false, vertical: true) }
                } else {
                    MarkdownView(text: card.report, onLink: { u in openLink(u) })
                    if card.raw["report_cut"].bool { Button("The rest is in its chat") { store.openChat(card.id) }.buttonStyle(.link) }
                }
            }
        }
    }

    // MARK: Opening

    private func openMedia(_ i: Int) {
        let m = card.proof[i]
        guard Media.tileable(m["mime"].string) else { store.openChat(card.id); return }  // (a document is read in its chat)
        let seen = card.proof.enumerated().filter { Media.tileable($0.element["mime"].string) }
        MediaViewer.open(seen.map(\.element), at: seen.firstIndex { $0.offset == i } ?? 0)
    }

    private func openArtifact(_ id: String) {
        store.selectProjectBehind(project)
        store.openArtifact(id)
    }

    private func openLink(_ u: URL) {
        if u.absoluteString.lowercased().hasPrefix("artifact:") { store.selectProjectBehind(project) }
        store.openLink(u)
    }
}

/// A piece of proof: the picture, or a video's poster; anything else by its name.
struct WorkPic: View {
    let media: JSON
    var onOpen: () -> Void
    @State private var posterFailed = false
    @State private var hover = false

    var body: some View {
        let mime = media["mime"].string, video = Media.isVideo(mime), poster = media["poster"]["sha"].string
        Button(action: onOpen) {
            ZStack {
                Rectangle().fill(.background.secondary)
                if Media.isImage(mime) {
                    Color.clear.overlay { BlobImage(sha: media["sha"].string) }
                } else if video, APIClient.validSha(poster), !posterFailed {
                    Color.clear.overlay { PosterImage(sha: poster, failed: $posterFailed) }
                    Image(systemName: "play.fill").foregroundStyle(.white).offset(x: 1).frame(width: 38, height: 38).background(.black.opacity(0.55), in: Circle())
                } else {
                    VStack(spacing: 6) {
                        Image(systemName: video ? "film" : "doc.text").font(.title2).foregroundStyle(.secondary)
                        Text(verbatim: media["name"].string).font(.caption).foregroundStyle(.secondary).lineLimit(1).padding(.horizontal, 8)
                    }
                }
                Color.white.opacity(hover ? 0.07 : 0)
            }
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.quaternary))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .help(media["caption"].string.isEmpty ? media["name"].string : media["caption"].string)
        .accessibilityLabel(media["caption"].string.isEmpty ? media["name"].string : media["caption"].string)
    }
}
