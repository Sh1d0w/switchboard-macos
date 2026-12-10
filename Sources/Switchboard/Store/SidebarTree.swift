import Foundation

/// The sidebar's rows, built from all projects and chats (client contract §4, "The sidebar").
struct SidebarProject: Identifiable {
    var project: Project
    var main: ChatThread?
    var rows: [SidebarRow]
    var archived: [ChatThread]
    var needs: Int
    var working: Int
    var id: String { project.id }
}

struct SidebarRow: Identifiable {
    enum Kind { case agent, pending, other }
    var kind: Kind
    var thread: ChatThread?
    var spawn: PendingSpawn?
    var depth: Int
    var id: String { thread?.id ?? "w:" + (spawn?.id ?? "") }
}

@MainActor extension AppStore {
    func sidebar() -> [SidebarProject] {
        let byProject = Dictionary(grouping: threads.values, by: \.projectID)
        var result: [SidebarProject] = []
        for p in projects.sorted(by: { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }) {
            let all = byProject[p.id] ?? []
            let main = mainChat(of: p.id)
            var rows: [SidebarRow] = []
            var archived: [ChatThread] = []
            @MainActor func shown(_ t: ChatThread) -> Bool {
                if !isArchived(t) { return true }
                let st = stateOf(t)
                return st == .working || st == .starting || st == .needs
            }
            @MainActor func walk(_ parent: String, depth: Int) {
                for c in all.filter({ $0.parentID == parent }).sorted(by: { $0.created < $1.created }) {
                    if shown(c) { rows.append(SidebarRow(kind: .agent, thread: c, depth: depth)) } else { archived.append(c) }
                    walk(c.id, depth: depth + 1)
                }
            }
            if let main { walk(main.id, depth: 1) }
            let tops = all.filter { $0.parentID.isEmpty && $0.id != main?.id }.sorted { $0.created < $1.created }
            let visibleTops = Set(tops.filter(shown).map(\.id))
            // pending spawns: the main chat's, then those of other top-level chats
            let spawns = pendingSpawns.filter { $0.projectID == p.id }.sorted { $0.created < $1.created }
            for s in spawns where s.parentID == main?.id || s.parentID.isEmpty || !visibleTops.contains(s.parentID) {
                rows.append(SidebarRow(kind: .pending, spawn: s, depth: 1))
            }
            for t in tops {
                if shown(t) { rows.append(SidebarRow(kind: .other, thread: t, depth: 0)) } else { archived.append(t) }
                walk(t.id, depth: 1)
                for s in spawns where s.parentID == t.id && visibleTops.contains(t.id) {
                    rows.append(SidebarRow(kind: .pending, spawn: s, depth: 2))
                }
            }
            let counted = ([main].compactMap { $0 }) + rows.compactMap(\.thread)
            let needs = counted.reduce(0) { n, t in n + inbox.filter { $0.threadID == t.id }.count }
            let working = counted.filter { [.working, .starting].contains(stateOf($0)) }.count
            result.append(SidebarProject(project: p, main: main, rows: rows, archived: archived.sorted { $0.created > $1.created },
                                         needs: needs, working: working))
        }
        return result
    }

    /// Chats in sidebar order, for ⌘↑ / ⌘↓.
    func sidebarOrder() -> [String] {
        var out: [String] = []
        for sp in sidebar() {
            if let m = sp.main { out.append(m.id) }
            if collapsed.contains(sp.id) && sp.id != currentProjectID { continue }
            out += sp.rows.compactMap(\.thread?.id)
        }
        return out
    }
}
