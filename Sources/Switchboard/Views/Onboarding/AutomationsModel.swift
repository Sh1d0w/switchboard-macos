import Foundation
import Observation

/// The Automations screen's state (AUTO-001…010): what's selected, the draft being edited
/// against the version it started from, the timetable's preview and the run history. Saving
/// sends only what changed, with `if_rev`; a 409 offers Reload or Overwrite.
@MainActor @Observable
final class OnbAutomationsModel {
    let store: AppStore

    var projectFilter = ""  // "" every project
    var query = ""
    var selectedID: String? = nil
    var isNew = false
    var draft: AutomationDraft? = nil
    var base: AutomationDraft? = nil
    var baseRev = -1
    var conflict = false
    var saveError = ""
    var saving = false
    var escArmed = false
    var nudged = 0  // bumped to shake the save bar
    var serverTZ = ""

    var spec = Timetable.Spec()
    var onceDate = Date()
    var preview: JSON = .null
    var previewing = false
    var hasTools = false
    private var toolsFor = ""

    var tab = "setup"
    var runs: [JSON] = []
    var runsError = ""
    var startedThread: String? = nil
    /// The agent's proposal (an inbox id) this draft answers: saving it sends `resolves`, and the
    /// server declines the proposal as "you saved your own version" (AUTO-008).
    var resolves = ""

    init(store: AppStore) { self.store = store }

    var dirty: Bool {
        guard let d = draft else { return false }
        if isNew { return true }
        guard let b = base else { return false }
        return d.differs(from: b)
    }

    var timetableValid: Bool {
        guard let d = draft else { return false }
        if d.onceAt == 0 && d.cron.isEmpty { return false }
        return preview["error"].string.isEmpty
    }

    var canSave: Bool { draft != nil && draft?.problem == nil && timetableValid }

    var problemText: String {
        if conflict { return saveError }
        if escArmed { return "Discard changes? Press Esc again to close without saving" }
        if let p = draft?.problem { return p }
        if !timetableValid { return "Fix the timetable" }
        if !saveError.isEmpty { return saveError }
        return isNew ? "New automation, not saved yet" : "Unsaved changes"
    }

    func live(_ id: String?) -> Automation? { store.automations.first { $0.id == id } }

    // MARK: - The list

    func sorted(_ xs: [Automation]) -> [Automation] {
        func key(_ a: Automation) -> (Int, Int64, String) {
            let running = !a.raw["running_thread"].string.isEmpty
            if running { return (0, 0, a.name.lowercased()) }
            if !a.enabled { return (2, 0, a.name.lowercased()) }
            let n = a.raw["next"].array.first?.int64 ?? Int64.max
            return (1, n, a.name.lowercased())
        }
        return xs.sorted { key($0) < key($1) }
    }

    var visible: [Automation] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        return sorted(store.automations.filter { a in
            (projectFilter.isEmpty || a.projectID == projectFilter)
                && (q.isEmpty || a.name.lowercased().contains(q) || a.raw["task"].string.lowercased().contains(q))
        })
    }

    func load() async {
        guard let c = store.client else { return }
        if let j = try? await c.get("/automations") {
            serverTZ = j["server_tz"].string
            let arr = j["automations"].exists ? j["automations"].array : j.array
            store.automations = arr.map(Automation.init)
        }
        liveChanged()
    }

    /// The list changed (an event, a save): a clean draft follows the version there is now.
    func liveChanged() {
        guard !isNew, let id = selectedID else { return }
        guard let a = live(id) else {
            if !dirty { selectedID = nil; draft = nil; base = nil }
            return
        }
        let rev = a.raw["rev"].int
        if rev != baseRev && !dirty && !saving {
            base = AutomationDraft(a.raw); draft = base; baseRev = rev
            loadSpec()
        }
        if tab == "runs" { Task { await loadRuns() } }
    }

    // MARK: - Selection, never losing a draft

    @discardableResult
    func select(_ id: String) -> Bool {
        if id == selectedID && !isNew { return true }
        if dirty { nudged += 1; return false }
        guard let a = live(id) else { return false }
        isNew = false
        selectedID = id
        base = AutomationDraft(a.raw)
        draft = base
        baseRev = a.raw["rev"].int
        conflict = false; saveError = ""; escArmed = false; startedThread = nil; resolves = ""
        runs = []; runsError = ""
        loadSpec()
        if tab == "runs" { Task { await loadRuns() } }
        return true
    }

    @discardableResult
    func newAutomation(from: AutomationDraft? = nil) -> Bool {
        if dirty { nudged += 1; return false }
        let pid = !projectFilter.isEmpty ? projectFilter : (store.currentProjectID ?? store.projects.first?.id ?? "")
        selectedID = nil
        isNew = true
        base = nil
        draft = from ?? AutomationDraft.template(projectID: pid)
        baseRev = -1
        conflict = false; saveError = ""; escArmed = false; startedThread = nil; resolves = ""
        tab = "setup"
        loadSpec()
        return true
    }

    /// Discard (and Reload after a conflict: the version there is now).
    func discard() {
        saveError = ""; conflict = false; escArmed = false; resolves = ""
        if isNew { isNew = false; draft = nil; base = nil; selectedID = nil; return }
        if let a = live(selectedID) {
            base = AutomationDraft(a.raw); draft = base; baseRev = a.raw["rev"].int
        } else {
            base = nil; draft = nil
        }
        loadSpec()
    }

    /// Overwrite after a conflict: this draft, whole, over the version there is now.
    func overwrite() {
        guard let a = live(selectedID) else { conflict = false; saveError = "It was deleted meanwhile"; return }
        base = AutomationDraft(a.raw)
        baseRev = a.raw["rev"].int
        conflict = false
        saveError = ""
        if dirty { save() }
    }

    /// Review in editor: the agent's proposal as a draft of the user's own (a draft already there
    /// is never replaced). A change goes over the automation as it is, keeping the user's
    /// permissions and its switch; a new one starts with push, pull requests and 'Ask' tools off.
    @discardableResult
    func review(_ ap: JSON) -> Bool {
        if dirty { nudged += 1; return false }
        var d = AutomationDraft(ap["proposal"])
        if d.projectID.isEmpty { d.projectID = ap["project_id"].string }
        let id = ap["automation_id"].string
        if ap["op"].string == "edit" && !id.isEmpty {
            if let a = live(id), !projectFilter.isEmpty, projectFilter != a.projectID { projectFilter = a.projectID }
            guard select(id), let b = base else { return false }
            d.projectID = b.projectID
            d.allowPush = b.allowPush; d.allowPR = b.allowPR; d.allowMcpAsk = b.allowMcpAsk; d.enabled = b.enabled
            draft = d
        } else {
            if !projectFilter.isEmpty && projectFilter != d.projectID { projectFilter = d.projectID }
            d.allowPush = false; d.allowPR = false; d.allowMcpAsk = false
            guard newAutomation(from: d) else { return false }
        }
        tab = "setup"
        loadSpec()
        resolves = ap["id"].string
        return true
    }

    func duplicate() {
        guard let d = draft else { return }
        if dirty { nudged += 1; return }
        newAutomation(from: d.duplicate)
    }

    // MARK: - The timetable

    func loadSpec() {
        guard let d = draft else { return }
        spec = Timetable.parse(d.cron, onceAt: d.onceAt, tz: d.tz)
        onceDate = d.onceAt > 0 ? Timetable.date(d.onceAt) : nextMoment(hour: spec.hour, minute: spec.minute, tz: d.tz)
        Task { await refreshPreview() }
        checkTools()
    }

    func nextMoment(hour: Int, minute: Int, tz: String) -> Date {
        let cal = Timetable.calendar(tz)
        var c = cal.dateComponents([.year, .month, .day], from: Date())
        c.hour = hour; c.minute = minute
        let t = cal.date(from: c) ?? Date()
        return t > Date() ? t : (cal.date(byAdding: .day, value: 1, to: t) ?? t)
    }

    /// The spec or the moment changed: into the draft, and a new preview.
    func applySpec() {
        guard draft != nil else { return }
        if spec.preset == .once {
            draft?.cron = ""
            draft?.onceAt = Int64(onceDate.timeIntervalSince1970 * 1000)
        } else {
            draft?.onceAt = 0
            draft?.cron = Timetable.compose(spec)
        }
        touched()
        schedulePreview()
    }

    func setPreset(_ p: Timetable.Preset) {
        guard p != spec.preset else { return }
        if p == .once {
            onceDate = nextMoment(hour: spec.hour, minute: spec.minute, tz: draft?.tz ?? "")
        } else if spec.preset == .once {
            let c = Timetable.calendar(draft?.tz ?? "").dateComponents([.hour, .minute], from: onceDate)
            spec.hour = c.hour ?? spec.hour; spec.minute = c.minute ?? spec.minute
        }
        if p == .cron && spec.cron.isEmpty { spec.cron = Timetable.compose(spec) }
        spec.preset = p
        applySpec()
    }

    func setZone(_ tz: String) {
        draft?.tz = tz
        applySpec()
    }

    private var previewTask: Task<Void, Never>? = nil

    func schedulePreview() {
        previewTask?.cancel()
        previewTask = Task {
            try? await Task.sleep(for: .milliseconds(300))
            if Task.isCancelled { return }
            await refreshPreview()
        }
    }

    func refreshPreview() async {
        guard let d = draft, let c = store.client else { return }
        if d.onceAt == 0 && d.cron.isEmpty { preview = .null; return }
        var b: [String: JSON] = ["tz": .string(d.tz)]
        if d.onceAt > 0 { b["once_at"] = .num64(d.onceAt) } else { b["cron"] = .string(d.cron) }
        previewing = true
        defer { previewing = false }
        if let r = try? await c.call("POST", "/automations/preview", body: .object(b)) {
            if draft?.cron == d.cron && draft?.onceAt == d.onceAt && draft?.tz == d.tz { preview = r }
        }
    }

    /// Its project's agents get connected tools (the 'Ask' switch is shown then).
    func checkTools() {
        guard let pid = draft?.projectID, pid != toolsFor else { return }
        toolsFor = pid
        hasTools = false
        guard !pid.isEmpty, let c = store.client else { return }
        Task {
            if let r = try? await c.get("/projects/\(pid)/mcp"), toolsFor == pid {
                hasTools = r["network"].string != "none" && r["servers"].array.contains { $0["enabled"].bool }
            }
        }
    }

    func touched() {
        if !conflict { saveError = "" }
        escArmed = false
    }

    // MARK: - Talking to the server

    func save() {
        guard dirty, canSave, !saving, let d = draft, let c = store.client else {
            if dirty && !canSave { nudged += 1 }
            return
        }
        saving = true
        saveError = ""
        let creating = isNew
        var body = creating ? d.createBody : d.patchBody(base: base ?? d, rev: baseRev, now: Timetable.nowMs())
        if !resolves.isEmpty, case .object(var o) = body { o["resolves"] = .string(resolves); body = .object(o) }
        let id = selectedID ?? ""
        Task {
            defer { saving = false }
            do {
                let a = creating ? try await c.call("POST", "/automations", body: body)
                                 : try await c.call("PATCH", "/automations/\(id)", body: body)
                isNew = false
                resolves = ""
                selectedID = a["id"].string
                base = AutomationDraft(a); baseRev = a["rev"].int
                // edits typed while it saved stay; otherwise show what the server kept
                if draft == d { draft = base }
                conflict = false; escArmed = false
                upsert(a)
                loadSpec()
            } catch let e as AppError where e.status == 409 {
                conflict = true
                saveError = "Changed elsewhere since you opened it: reload or overwrite"
                nudged += 1
            } catch {
                saveError = error.localizedDescription
            }
        }
    }

    private func upsert(_ a: JSON) {
        let x = Automation(a)
        if let i = store.automations.firstIndex(where: { $0.id == x.id }) { store.automations[i] = x } else { store.automations.append(x) }
    }

    /// The switch: changes only `enabled`, at once, without touching unsaved edits.
    func setEnabled(_ id: String, _ on: Bool) {
        guard let c = store.client else { return }
        Task {
            do {
                let a = try await c.call("PATCH", "/automations/\(id)", body: ["enabled": .bool(on)])
                if id == selectedID && !isNew {
                    // (the switch bumps the revision; a draft that was in step stays in step)
                    if a["rev"].int - 1 == baseRev || !dirty { baseRev = a["rev"].int }
                    base?.enabled = on; draft?.enabled = on
                }
                upsert(a)
            } catch {
                store.toast(error.localizedDescription, error: true)
            }
        }
    }

    func runNow(_ id: String) {
        guard let c = store.client else { return }
        Task {
            do {
                let r = try await c.call("POST", "/automations/\(id)/run")
                let t = r["thread"]
                if !t["id"].string.isEmpty {
                    store.threads[t["id"].string] = store.threads[t["id"].string] ?? ChatThread(t)
                    if id == selectedID && !isNew { startedThread = t["id"].string }
                }
                await load()
            } catch {
                store.toast("Couldn't start it: \(error.localizedDescription)", error: true)
            }
        }
    }

    func delete(_ id: String) {
        guard let c = store.client else { return }
        Task {
            do {
                try await c.call("DELETE", "/automations/\(id)")
                if selectedID == id { selectedID = nil; draft = nil; base = nil; isNew = false }
                store.automations.removeAll { $0.id == id }
            } catch {
                store.toast(error.localizedDescription, error: true)
            }
        }
    }

    func loadRuns() async {
        guard let id = selectedID, !isNew, let c = store.client else { runs = []; return }
        do {
            let r = try await c.get("/automations/\(id)/runs", query: ["limit": "50"])
            if selectedID == id { runs = r.array; runsError = "" }
        } catch {
            runsError = error.localizedDescription
        }
    }

    func stopRun(_ threadID: String) {
        guard let c = store.client else { return }
        Task {
            do { try await c.call("POST", "/threads/\(threadID)/stop") } catch { store.toast(error.localizedDescription, error: true) }
        }
    }
}
