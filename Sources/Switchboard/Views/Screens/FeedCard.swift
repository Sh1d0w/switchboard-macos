import SwiftUI

/// The Dashboard's Feed card (CHAT-021): what the agents and automations posted, beside On it
/// now and the same fixed height, scrolling inside itself. Needs a look, Pinned, then a day
/// each; read items fold to one line; pin, read and dismiss on hover.
struct FeedCard: View {
    @Environment(AppStore.self) private var store
    let scope: String
    let now: Date
    let projectName: (String) -> String

    private var feed: FeedModel { store.feed }
    private var supported: Bool { store.whoami["feed"].bool }

    static func icon(_ kind: String) -> String {
        ["digest": "book.pages", "list": "tag", "alert": "exclamationmark.triangle",
         "reminder": "alarm", "note": "text.bubble"][kind] ?? "book.pages"
    }

    static func tint(_ kind: String) -> Color {
        ["digest": .sbAccent, "list": .sbTeal, "alert": .sbRed, "reminder": .sbYellow][kind] ?? .secondary
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 2) { content }
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .cardSurface()
    }

    private var header: some View {
        HStack(spacing: 9) {
            IconTile(symbol: "newspaper", color: .sbAccent, size: 24)
            Text("Feed").font(.headline)
            let n = feed.newCount(for: scope)
            if supported && n > 0 {
                Text("\(n) new").font(.caption.weight(.semibold)).foregroundStyle(.tint)
                    .padding(.horizontal, 6).padding(.vertical, 1)
                    .background(Color.sbAccent.opacity(0.16), in: RoundedRectangle(cornerRadius: 4))
            }
            Spacer()
            if supported {
                Picker("Show", selection: Binding(get: { store.feed.unreadOnly }, set: { store.feed.unreadOnly = $0 })) {
                    Text("All").tag(false)
                    Text("Unread").tag(true)
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize().controlSize(.small)
                Button("Mark all read") { feed.readAll(store) }
                    .buttonStyle(.borderless).font(.caption)
                    .disabled(feed.newCount(for: scope) == 0)
            }
        }
        .padding(.horizontal, 14).frame(height: 44)
    }

    @ViewBuilder private var content: some View {
        if !supported {
            note(symbol: "arrow.up.circle", title: "The feed needs a newer server",
                 text: "Update the server to read what your agents post here.")
        } else if !feed.error.isEmpty && feed.items.isEmpty {
            VStack(spacing: 8) {
                note(symbol: "exclamationmark.triangle", title: "The feed couldn't be read", text: feed.error)
                Button("Try again") { Task { await feed.load(store, scope: scope) } }
            }
            .frame(maxWidth: .infinity)
        } else if !feed.loaded {
            ForEach(0..<3, id: \.self) { _ in placeholderRow }
        } else {
            let groups = FeedModel.groups(feed.items, unreadOnly: feed.unreadOnly)
            if groups.isEmpty {
                empty
            } else {
                ForEach(groups) { g in
                    groupHeader(g)
                    ForEach(g.items) { it in
                        FeedRow(item: it, now: now, source: source(it))
                    }
                }
                HStack(spacing: 6) {
                    Image(systemName: "book.pages").font(.caption2)
                    Text("Posted by your agents and automations · read items go after 30 days, unread after 90")
                        .lineLimit(1).truncationMode(.tail)
                    Spacer()
                    if !feed.next.isEmpty {
                        Button("Older") { Task { await feed.loadMore(store) } }.buttonStyle(.borderless)
                    }
                }
                .font(.caption2).foregroundStyle(.secondary)
                .padding(.horizontal, 8).padding(.top, 10)
            }
        }
    }

    private func source(_ it: FeedItem) -> String {
        let s = it.fromOperator ? "from Operator" : it.source
        return scope.isEmpty && !it.projectID.isEmpty ? s + " · " + projectName(it.projectID) : s
    }

    private func groupHeader(_ g: FeedModel.Group) -> some View {
        let (label, tone): (String, Color) = switch g.kind {
        case .looks: ("NEEDS A LOOK", .sbRed)
        case .pinned: ("PINNED", .sbAccent)
        case .day: (Self.dayLabel(g.day, now: now), .secondary)
        }
        return HStack(spacing: 8) {
            Text(label).font(.caption2.weight(.semibold)).tracking(0.8).foregroundStyle(tone)
            VStack { Divider() }
            Text("\(g.items.count)").font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 8).padding(.top, 8).padding(.bottom, 2)
    }

    static func dayLabel(_ day: Date, now: Date, calendar: Calendar = .current) -> String {
        if calendar.isDate(day, inSameDayAs: now) { return "TODAY" }
        if let y = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(day, inSameDayAs: y) { return "YESTERDAY" }
        return day.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated)).uppercased()
    }

    private var empty: some View {
        VStack(spacing: 8) {
            SoftIcon(symbol: "newspaper", color: .sbAccent, size: 38)
            Text(feed.unreadOnly ? "Nothing unread" : "Nothing posted yet").font(.callout.weight(.medium))
            Text("Your agents and automations post here: a morning digest, a list of what to look at, a reminder. Ask one to “post the repo digest to the feed”.")
                .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Ask in your chat") {
                    store.showDashboard = false
                    let cur = store.currentProjectID ?? ""
                    if let p = cur.isEmpty ? store.projects.first?.id : cur,
                       let main = store.mainChat(of: p) { store.openChat(main.id) }
                }
                Button("Automations") { store.showDashboard = false; store.showAutomations = true }
            }
            .controlSize(.small)
        }
        .frame(maxWidth: .infinity).padding(.vertical, 24).padding(.horizontal, 12)
    }

    private func note(symbol: String, title: String, text: String) -> some View {
        VStack(spacing: 8) {
            SoftIcon(symbol: symbol, color: .secondary, size: 38)
            Text(title).font(.callout.weight(.medium))
            Text(text).font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity).padding(.vertical, 28).padding(.horizontal, 12)
    }

    private var placeholderRow: some View {
        HStack(alignment: .top, spacing: 10) {
            RoundedRectangle(cornerRadius: 6).fill(.quaternary).frame(width: 22, height: 22)
            VStack(alignment: .leading, spacing: 6) {
                RoundedRectangle(cornerRadius: 3).fill(.quaternary).frame(width: 180, height: 10)
                RoundedRectangle(cornerRadius: 3).fill(.quaternary.opacity(0.6)).frame(height: 8)
                RoundedRectangle(cornerRadius: 3).fill(.quaternary.opacity(0.6)).frame(width: 220, height: 8)
            }
        }
        .padding(10)
        .accessibilityHidden(true)
    }
}

/// One feed item: a rail in its kind's colour while unread, its icon, the title (never markup),
/// the source and time, the rendered body; read ones fold to one line. Pin, read and dismiss
/// show on hover.
struct FeedRow: View {
    @Environment(AppStore.self) private var store
    let item: FeedItem
    let now: Date
    let source: String
    @State private var hover = false

    var body: some View {
        let unread = !item.read
        let tone = FeedCard.tint(item.kind)
        HStack(alignment: .top, spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 6).fill(tone.opacity(unread ? 0.16 : 0.08))
                Image(systemName: item.fromOperator ? "headphones" : FeedCard.icon(item.kind))
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(unread ? tone : .secondary)
            }
            .frame(width: 22, height: 22)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(verbatim: item.title).fontWeight(unread ? .semibold : .regular)
                        .foregroundStyle(unread ? .primary : .secondary).lineLimit(1)
                    if item.kind == "alert" && !item.severity.isEmpty && item.severity != "info" {
                        Text(item.severity).font(.caption2.weight(.semibold))
                            .foregroundStyle(item.severity == "urgent" ? Color.sbRed : .sbYellow)
                            .padding(.horizontal, 5).padding(.vertical, 1)
                            .background((item.severity == "urgent" ? Color.sbRed : .sbYellow).opacity(0.14), in: Capsule())
                    }
                    Spacer(minLength: 4)
                    if hover { actions } else {
                        Text(Steps.ago(item.updated, now: Int64(now.timeIntervalSince1970 * 1000)))
                            .font(.caption.monospaced()).foregroundStyle(.secondary)
                    }
                }
                Text(source).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                if unread {
                    if !item.body.isEmpty {
                        MarkdownView(text: item.body, size: NSFont.systemFontSize)
                    }
                    extras
                }
            }
        }
        .padding(.leading, 12).padding(.trailing, 8).padding(.vertical, unread ? 8 : 4)
        .background(alignment: .leading) {
            if unread { Capsule().fill(tone).frame(width: 3).padding(.vertical, 6).padding(.leading, 2) }
        }
        .background(hover ? Color.primary.opacity(0.05) : .clear, in: RoundedRectangle(cornerRadius: 8))
        .background(item.kind == "alert" && unread ? Color.sbRed.opacity(0.05) : .clear, in: RoundedRectangle(cornerRadius: 8))
        .onHover { hover = $0 }
        .accessibilityElement(children: .contain)
        // (the hover buttons, for the keyboard and VoiceOver)
        .accessibilityAction(named: item.pinned ? "Unpin" : "Pin") { store.feed.patch(store, item.id, ["pinned": .bool(!item.pinned)]) }
        .accessibilityAction(named: item.read ? "Mark unread" : "Mark read") { store.feed.patch(store, item.id, ["read": .bool(!item.read)]) }
        .accessibilityAction(named: "Dismiss") { store.feed.dismiss(store, item) }
    }

    @ViewBuilder private var extras: some View {
        let due = FeedModel.due(item.due, now: now)
        let link = !item.fromOperator && (!item.artifact.isEmpty || !item.url.isEmpty)
        if !item.labels.isEmpty || !due.text.isEmpty || link {
            HStack(spacing: 6) {
                ForEach(item.labels, id: \.self) { l in
                    Text(l).font(.caption2).padding(.horizontal, 6).padding(.vertical, 2)
                        .background(.quaternary.opacity(0.6), in: Capsule())
                }
                if !due.text.isEmpty {
                    Label(due.text, systemImage: "alarm").font(.caption2)
                        .foregroundStyle(due.late ? Color.sbRed : .sbYellow)
                }
                if link {
                    Button {
                        if !item.artifact.isEmpty { store.showDashboard = false; store.openArtifact(item.artifact, fromLink: true) }
                        else if let u = URL(string: item.url) { store.openLink(u) }
                    } label: {
                        Label(item.artifact.isEmpty ? "Open the link" : "Open the report",
                              systemImage: item.artifact.isEmpty ? "arrow.up.right.square" : "doc.richtext")
                    }
                    .buttonStyle(.borderless).font(.caption)
                }
            }
        }
    }

    private var actions: some View {
        HStack(spacing: 2) {
            iconButton(item.pinned ? "bookmark.fill" : "bookmark",
                       help: item.pinned ? "Unpin" : "Pin: keeps it in Pinned, and it is never pruned",
                       tint: item.pinned ? .sbAccent : .secondary) {
                store.feed.patch(store, item.id, ["pinned": .bool(!item.pinned)])
            }
            iconButton(item.read ? "envelope.badge" : "envelope.open", help: item.read ? "Mark unread" : "Mark read") {
                store.feed.patch(store, item.id, ["read": .bool(!item.read)])
            }
            iconButton("xmark", help: "Dismiss") { store.feed.dismiss(store, item) }
        }
    }

    private func iconButton(_ symbol: String, help: String, tint: Color = .secondary, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 11)).foregroundStyle(tint).frame(width: 20, height: 18)
        }
        .buttonStyle(.borderless)
        .help(help)
        .accessibilityLabel(help)
    }
}
