import SwiftUI

/// The feed (CHAT-021): what agents and automations posted, beside the Dashboard's cards (narrow,
/// under them), and out of the way while there is nothing. Needs a look, Pinned, then a day each;
/// read items fold to one line; pin, read and dismiss on hover.
struct FeedColumn: View {
    @Environment(AppStore.self) private var store
    @Bindable var model: DashboardModel
    /// Alerts that are a row of their project's card.
    let elsewhere: Set<String>

    private var feed: FeedModel { store.feed }
    private var items: [FeedItem] { feed.items.filter { !elsewhere.contains($0.id) } }

    static func wanted(_ store: AppStore, scope: String, elsewhere: Set<String>) -> Bool {
        let f = store.feed
        return store.whoami["feed"].bool && (f.items.contains { !elsewhere.contains($0.id) } || !f.next.isEmpty || !f.error.isEmpty || !scope.isEmpty || f.unreadOnly)
    }

    static func icon(_ kind: String) -> String {
        ["digest": "book.pages", "list": "tag", "alert": "exclamationmark.triangle",
         "reminder": "alarm", "note": "text.bubble"][kind] ?? "book.pages"
    }

    static func tint(_ kind: String) -> Color {
        ["digest": .sbAccent, "list": .sbTeal, "alert": .sbRed, "reminder": .sbYellow][kind] ?? .secondary
    }

    private func name(_ id: String) -> String { store.project(id).map { $0.name.isEmpty ? $0.id : $0.name } ?? id }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            header.padding(.bottom, 6)
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var header: some View {
        let n = max(0, feed.newCount(for: model.scope) - feed.items.filter { !$0.read && elsewhere.contains($0.id) }.count)
        let sub = [model.scope.isEmpty ? "" : name(model.scope), n > 0 ? "\(n) new" : "", feed.unreadOnly ? "unread only" : ""].filter { !$0.isEmpty }
        return HStack(spacing: 8) {
            Text("Feed").font(.title3.weight(.semibold))
            Text(sub.joined(separator: " · ")).font(.callout).foregroundStyle(.secondary).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
            Menu {
                Button("Mark All Read") { feed.readAll(store) }.disabled(n == 0)
                Toggle("Unread Only", isOn: Binding(get: { feed.unreadOnly }, set: { feed.unreadOnly = $0 }))
                Picker("Show", selection: $model.scope) {
                    Text("All Projects").tag("")
                    ForEach(store.projects) { p in Text(name(p.id)).tag(p.id) }
                }
                .pickerStyle(.inline)
            } label: { Image(systemName: "ellipsis") }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().accessibilityLabel("Feed options")
        }
        .frame(height: 32)
    }

    @ViewBuilder private var content: some View {
        if !feed.error.isEmpty && (store.connected || feed.items.isEmpty) {
            VStack(spacing: 8) {
                Image(systemName: "exclamationmark.circle").foregroundStyle(.sbRed)
                Text("The feed couldn't be read").fontWeight(.semibold)
                Text(feed.error).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
                Button("Try Again") { Task { await feed.load(store, scope: model.scope) } }
            }
            .frame(maxWidth: .infinity).padding(.top, 24)
        } else if feed.loaded {
            let groups = FeedModel.groups(items, unreadOnly: feed.unreadOnly)
            if groups.isEmpty {
                Text(feed.unreadOnly ? "Nothing unread" : "Nothing posted yet").foregroundStyle(.secondary).frame(maxWidth: .infinity).padding(.top, 12)
            }
            ForEach(groups) { g in
                groupHeader(g)
                ForEach(g.items) { it in FeedRow(item: it, now: model.now, source: source(it)) }
            }
            if !groups.isEmpty || !feed.next.isEmpty {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("Read items go after 30 days, unread after 90").frame(maxWidth: .infinity, alignment: .leading).fixedSize(horizontal: false, vertical: true)
                    if !feed.next.isEmpty { Button("Older") { Task { await feed.loadMore(store) } }.buttonStyle(.borderless) }
                }
                .font(.caption).foregroundStyle(.secondary).padding(.horizontal, 8).padding(.top, 10)
            }
        }
    }

    private func source(_ it: FeedItem) -> String {
        let s = it.fromOperator ? "from Operator" : it.source, p = model.scope.isEmpty && !it.projectID.isEmpty ? name(it.projectID) : ""
        return [s, p == s ? "" : p].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private func groupHeader(_ g: FeedModel.Group) -> some View {
        let (label, tone): (String, Color) = switch g.kind {
        case .looks: ("Needs a look", .sbRed)
        case .pinned: ("Pinned", .sbAccent)
        case .day: (Self.dayLabel(g.day, now: model.now), .secondary)
        }
        return HStack(spacing: 8) {
            Text(label).font(.caption.weight(.medium)).foregroundStyle(tone)
            VStack { Divider() }
            Text("\(g.items.count)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
        }
        .padding(.top, g.kind == .looks ? 2 : 8).padding(.bottom, 2)
    }

    static func dayLabel(_ day: Date, now: Date, calendar: Calendar = .current) -> String {
        if calendar.isDate(day, inSameDayAs: now) { return "Today" }
        if let y = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(day, inSameDayAs: y) { return "Yesterday" }
        return day.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated))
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
        let tone = FeedColumn.tint(item.kind)
        HStack(alignment: .top, spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 6).fill(tone.opacity(unread ? 0.16 : 0.08))
                Image(systemName: item.fromOperator ? "headset" : FeedColumn.icon(item.kind))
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
                        if !item.artifact.isEmpty { store.selectProjectBehind(item.projectID); store.openArtifact(item.artifact) }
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
