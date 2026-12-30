import SwiftUI

/// ⌘E and ⌘P, the desktop's Ctrl+E and Ctrl+P: a filter over a grouped list, ↑↓ to move, Return
/// to go, Esc to close. ⌘E goes to any project's coordinator or one of its agents at work; ⌘P
/// runs one of the open project's and chat's actions (the ••• menu's).
enum PaletteKind: String, Identifiable { case switcher, actions; var id: String { rawValue } }

struct PaletteRow: Identifiable, Equatable {
    var id: String
    var group: String       // (a project's id, or the action's section)
    var title: String
    var detail = ""
    var symbol = ""
    var depth = 0
    var danger = false
    var here = false
}

enum PaletteLogic {
    /// Every project's coordinator and its agents at work (working, needs you, queued, waiting),
    /// the open project first. The filter keeps a project whose name matches whole, the
    /// coordinator by "coordinator", an agent by its title and role.
    @MainActor static func switcherRows(_ store: AppStore, query: String) -> (rows: [PaletteRow], all: [PaletteRow]) {
        let cur = store.currentProjectID ?? ""
        var all: [PaletteRow] = []
        let tree = store.sidebar()
        for sp in tree.filter({ $0.id == cur }) + tree.filter({ $0.id != cur }) {
            if let m = sp.main {
                all.append(PaletteRow(id: m.id, group: sp.id, title: "Coordinator", detail: store.stateOf(m).word, symbol: "point.3.connected.trianglepath.dotted",
                                      here: m.id == store.openThreadID))
            }
            for r in sp.rows {
                guard let t = r.thread else { continue }
                let st = store.stateOf(t)
                guard [.working, .starting, .needs, .queued, .waiting].contains(st) else { continue }
                all.append(PaletteRow(id: t.id, group: sp.id, title: t.label, detail: [t.role, st.word].filter { !$0.isEmpty }.joined(separator: " · "),
                                      symbol: "cpu", depth: max(1, r.depth), here: t.id == store.openThreadID))
            }
        }
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return (all, all) }
        let rows = all.filter { r in
            if (store.project(r.group)?.name ?? "").lowercased().contains(q) { return true }
            if r.symbol == "cpu" { return (r.title + " " + (store.threads[r.id]?.role ?? "")).lowercased().contains(q) }
            return "coordinator".contains(q)
        }
        return (rows, all)
    }

    /// The row after the open chat (the open one is a keypress away already).
    static func startIndex(_ rows: [PaletteRow]) -> Int {
        guard let i = rows.firstIndex(where: \.here) else { return 0 }
        return (i + 1) % rows.count
    }

    /// The open project's views and the open chat's actions.
    @MainActor static func actionRows(_ store: AppStore, query: String) -> (rows: [PaletteRow], all: [PaletteRow]) {
        let t = store.chat?.thread
        let has = t != nil
        let helper = !(t?.parentID.isEmpty ?? true)
        let lean = t?.isCoordinator ?? false
        let working = t.map { $0.isWorking && $0.consult != "ended" } ?? false
        let p = "This project", c = "This chat"
        var all: [PaletteRow] = []
        func add(_ on: Bool, _ g: String, _ id: String, _ title: String, _ symbol: String, _ detail: String = "", danger: Bool = false) {
            if on { all.append(PaletteRow(id: id, group: g, title: title, detail: detail, symbol: symbol, danger: danger)) }
        }
        add(has, p, "pulls", "Pull requests", "arrow.triangle.pull")
        add(has, p, "artifacts", "Artifacts", "square.stack.3d.up")
        add(has, p, "memory", "Memory", "book")
        add(has, p, "skills", "Skills", "wand.and.stars")
        add(true, p, "tools", "Connected tools", "powerplug")
        add(true, p, "archived", "Archived chats", "archivebox")
        add(true, p, "project", "Project settings…", "gearshape")
        add(true, p, "coordinator", "Ask coordinator", "point.3.connected.trianglepath.dotted", "write in its chat")
        add(has && (t?.consult.isEmpty ?? true), c, "model", "Switch model…", "sparkles")
        add(has && store.op.supported, c, "operator", "Ask Operator about this chat", "headset")
        add(has && working, c, "stop", helper ? "Stop" : "Stop chat and its agents", "stop.fill", danger: true)
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        return (q.isEmpty ? all : all.filter { $0.title.lowercased().contains(q) }, all)
    }

    /// What an action row does: what the ••• menu's row does.
    @MainActor static func run(_ id: String, _ store: AppStore) {
        let pid = store.currentProjectID ?? ""
        func panel(_ p: DockPanel) {
            guard store.chat != nil else { return }
            store.showDashboard = false; store.showOperator = false
            if let held = DockStore.shared.editHolds, held != p, store.dock == held { store.toast("Save or cancel the edit first."); return }
            store.dock = p
        }
        switch id {
        case "pulls": panel(.pulls)
        case "artifacts": panel(.artifacts)
        case "memory": panel(.memory)
        case "skills": panel(.skills)
        case "tools": if let p = store.project(pid) { store.projectSettingsSection = .network; store.projectSettingsFor = p }
        case "archived": store.openArchived(pid)
        case "project": if let p = store.project(pid) { store.projectSettingsFor = p }
        case "coordinator": if let m = store.mainChat(of: pid) { store.openChat(m.id) }
        case "model": store.showModelPicker = true
        case "operator": if let id = store.chat?.threadID { store.op.askAbout(id) }
        case "stop": if let ch = store.chat, let t = ch.thread { ch.stop(tree: t.parentID.isEmpty) }
        default: break
        }
    }
}

struct PaletteView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let kind: PaletteKind
    @State private var query = ""
    @State private var lit = 0
    @State private var started = false
    @FocusState private var focused: Bool

    private var lists: (rows: [PaletteRow], all: [PaletteRow]) {
        kind == .switcher ? PaletteLogic.switcherRows(store, query: query) : PaletteLogic.actionRows(store, query: query)
    }

    var body: some View {
        let (rows, all) = lists
        let q = query.trimmingCharacters(in: .whitespaces)
        VStack(spacing: 0) {
            if kind == .actions, let p = store.currentProject {
                HStack(spacing: 6) {
                    Text("In").foregroundStyle(.secondary)
                    PaletteMonogram(name: p.name)
                    Text(p.name).fontWeight(.semibold)
                    if let t = store.chat?.thread {
                        Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                        Text(t.isCoordinator ? "Coordinator" : t.label).lineLimit(1)
                    }
                    Spacer()
                }
                .font(.callout).padding(.horizontal, 14).padding(.top, 12)
            }
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField(kind == .switcher ? "Go to a coordinator or agent" : "Search actions in \(store.currentProject?.name ?? "this project")", text: $query)
                    .textFieldStyle(.plain).font(.title3).focused($focused)
                    .onKeyPress(.upArrow) { if !rows.isEmpty { lit = (lit - 1 + rows.count) % rows.count }; return .handled }
                    .onKeyPress(.downArrow) { if !rows.isEmpty { lit = (lit + 1) % rows.count }; return .handled }
                    .onSubmit { choose(rows) }
                Text(kind == .switcher ? "⌘E" : "⌘P").font(.caption.monospaced()).foregroundStyle(.tertiary)
            }
            .padding(14)
            Divider()
            if rows.isEmpty {
                VStack(spacing: 6) {
                    Text(kind == .switcher ? "No coordinator or agent matches “\(q)”" : "No action matches “\(q)”").fontWeight(.semibold)
                    Text(kind == .switcher ? "This list has each project's coordinator and the agents at work. Finished and idle agents are under their project in the sidebar, and archived ones in its archive."
                         : "⌘E goes to another coordinator or agent.")
                        .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
                }
                .padding(24).frame(maxWidth: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(Array(rows.enumerated()), id: \.element.id) { i, r in
                                if i == 0 || rows[i - 1].group != r.group { header(r.group, rows: rows, all: all) }
                                row(r, on: i == lit).id(r.id)  // (by the row's own id: an index would keep a filtered-out row's view)
                                    .onTapGesture { lit = i; choose(rows) }
                                    .accessibilityElement(children: .combine)
                                    .accessibilityAddTraits(i == lit ? [.isButton, .isSelected] : .isButton)
                                    .accessibilityAction { lit = i; choose(rows) }
                            }
                        }
                        .padding(.vertical, 6)
                    }
                    .frame(maxHeight: 380)
                    .onChange(of: lit) { _, i in if rows.indices.contains(i) { proxy.scrollTo(rows[i].id) } }
                }
            }
            Divider()
            HStack {
                Text(countText(rows, all)).foregroundStyle(.secondary)
                Spacer()
                Text("↑↓ move · Return \(kind == .switcher ? "opens the chat" : "runs it") · Esc closes").foregroundStyle(.tertiary)
            }
            .font(.caption).padding(.horizontal, 14).padding(.vertical, 8)
        }
        .frame(width: 560)
        .onAppear {
            focused = true
            if kind == .switcher { lit = PaletteLogic.startIndex(rows) }
        }
        .onChange(of: query) { _, _ in lit = 0 }
    }

    private func countText(_ rows: [PaletteRow], _ all: [PaletteRow]) -> String {
        if !query.trimmingCharacters(in: .whitespaces).isEmpty { return "\(rows.count) of \(all.count) match" }
        guard kind == .switcher else { return "" }
        let coords = all.filter { $0.symbol != "cpu" }.count
        return "\(coords) coordinator\(coords == 1 ? "" : "s") · \(all.count - coords) agent\(all.count - coords == 1 ? "" : "s") at work"
    }

    @ViewBuilder private func header(_ g: String, rows: [PaletteRow], all: [PaletteRow]) -> some View {
        if kind == .switcher {
            let name = store.project(g)?.name ?? ""
            let sp = store.sidebar().first { $0.id == g }
            HStack(spacing: 8) {
                PaletteMonogram(name: name, on: g == store.currentProjectID)
                Text(name.uppercased()).font(.caption.weight(.semibold)).tracking(1.1).foregroundStyle(.secondary)
                Spacer()
                if !query.isEmpty {
                    Text("\(rows.filter { $0.group == g }.count) of \(all.filter { $0.group == g }.count)").font(.caption).foregroundStyle(.secondary)
                } else {
                    if let n = sp?.needs, n > 0 { Label("\(n)", systemImage: "exclamationmark.circle.fill").font(.caption.bold()).foregroundStyle(.sbRed) }
                    if let n = sp?.working, n > 0 { Label("\(n)", systemImage: "circle.fill").font(.caption.bold()).foregroundStyle(Color.accentColor) }
                }
            }
            .padding(.horizontal, 14).padding(.top, 10).padding(.bottom, 2)
        } else {
            Text(g.uppercased()).font(.caption2.bold()).tracking(1.1).foregroundStyle(.secondary)
                .padding(.horizontal, 14).padding(.top, 10).padding(.bottom, 4)
        }
    }

    private func row(_ r: PaletteRow, on: Bool) -> some View {
        HStack(spacing: 8) {
            Image(systemName: r.symbol).foregroundStyle(r.danger ? Color.sbRed : .secondary).frame(width: 18)
            Text(r.title).foregroundStyle(r.danger ? Color.sbRed : .primary).lineLimit(1)
            if !r.detail.isEmpty { Text(r.detail).font(.callout).foregroundStyle(.secondary).lineLimit(1) }
            Spacer()
            if r.here { Text("open").font(.caption).foregroundStyle(.tertiary) }
        }
        .padding(.leading, 14 + CGFloat(min(3, r.depth)) * 16).padding(.trailing, 14).frame(height: 32)
        .background(on ? Color.accentColor.opacity(0.16) : .clear, in: RoundedRectangle(cornerRadius: 7))
        .padding(.horizontal, 6)
        .contentShape(Rectangle())
    }

    private func choose(_ rows: [PaletteRow]) {
        guard rows.indices.contains(lit) else { return }
        let r = rows[lit]
        dismiss()
        if kind == .switcher {
            store.showDashboard = false; store.showOperator = false
            store.openChat(r.id)
        } else {
            DispatchQueue.main.async { PaletteLogic.run(r.id, store) }
        }
    }
}

private struct PaletteMonogram: View {
    let name: String
    var on = true
    var body: some View {
        Text(String(name.prefix(1)).uppercased()).font(.system(size: 10, weight: .bold))
            .foregroundStyle(on ? Color.accentColor : .primary)
            .frame(width: 18, height: 18)
            .background(on ? Color.accentColor.opacity(0.18) : Color.secondary.opacity(0.18), in: RoundedRectangle(cornerRadius: 5))
    }
}
