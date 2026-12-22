import Foundation

/// Workflows and the Control Room (WF-001..004; switchboard-core: docs/site/reference/workflows.md):
/// every project's runs, the questions they wait on, the workflows, and which of them is open.
/// Shown only while /whoami says `"workflows": true`.
@MainActor @Observable final class WorkflowStore {
    weak var store: AppStore?

    var supported: Bool { store?.whoami["workflows"].bool == true }

    /// The ControlRoom: live, recent, questions, counts.
    var cr: JSON = .null
    var workflows: [JSON] = []
    var run: JSON = .null
    var error = ""

    enum Section: String { case runs, questions, workflows }
    var section: Section = .runs
    /// The open run, and the workflow open in the editor.
    var runID = ""
    var editID = ""
    /// Where a run's back and Esc go: the list it was opened from.
    var backTo: Section = .runs
    var projectFilter = ""
    var allChats = false
    /// The Run a workflow sheet (its workflow, "" for the first runnable).
    var starting: String? = nil
    /// Bumped by a workflow event for the open editor (id, rev, deleted).
    var savedElsewhere: (id: String, rev: Int, deleted: Bool)? = nil

    @ObservationIgnored private var soon: Task<Void, Never>?

    // MARK: What the views read

    var runs: [JSON] {
        (cr["live"].array + cr["recent"].array).filter { projectFilter.isEmpty || $0["project_id"].string == projectFilter }
    }
    var questions: [JSON] {
        let ids = Set(runs.map { $0["id"].string })
        return cr["questions"].array.filter { projectFilter.isEmpty || ids.contains($0["run_id"].string) }
    }
    /// The chats' own questions (All chats): a run question's card is left out, its question is listed once.
    var chatQuestions: [InboxItem] {
        (store?.inbox ?? []).filter { $0.kind == "question" && !$0.ask["workflow_question"].exists && (projectFilter.isEmpty || $0.projectID == projectFilter) }
    }
    var shownWorkflows: [JSON] { workflows.filter { projectFilter.isEmpty || $0["project_id"].string == projectFilter } }
    func runnable(project: String? = nil) -> [JSON] {
        shownWorkflows.filter { $0["problems"].array.isEmpty && (project == nil || $0["project_id"].string == project) }
    }
    /// The badge: questions waiting; the lamp: a run at work.
    var waiting: Int { cr["questions"].array.count }
    var running: Int { cr["live"].array.filter { $0["status"].string == "running" }.count }

    // MARK: Loading

    func reload() async {
        guard supported, let c = store?.client else { return }
        do { cr = try await c.get("/control-room"); error = "" } catch { if !(error is CancellationError) { self.error = error.localizedDescription } }
        if let j = try? await c.get("/workflows") { workflows = j["workflows"].array }
        if !runID.isEmpty { await loadRun() }
    }

    func loadRun() async {
        let id = runID
        guard !id.isEmpty, let c = store?.client, let j = try? await c.get("/workflow-runs/\(id)"), runID == id else { return }
        run = j
    }

    /// A workflow_* event: the open run's step in place, the rest read again shortly.
    func handle(_ e: StreamEvent) {
        let p = e.payload
        if e.type == "workflow_step", run["id"].string == p["run_id"].string, !runID.isEmpty {
            var steps = run["steps"].array
            if let i = steps.firstIndex(where: { $0["id"].string == p["id"].string }) { steps[i] = p } else { steps.append(p) }
            var o = run.object; o["steps"] = .array(steps); run = .object(o)
        }
        if e.type == "workflow" { savedElsewhere = (p["id"].string, p["rev"].int, p["deleted"].bool) }
        soon?.cancel()
        soon = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            if !Task.isCancelled { await self?.reload() }
        }
    }

    // MARK: Moving around

    func open(_ s: Section, run id: String = "", workflow wid: String = "") {
        if !id.isEmpty {
            if runID.isEmpty { backTo = editID.isEmpty ? section : .workflows }
            section = .runs; editID = ""; run = .null; runID = id
            Task { await loadRun() }
        } else if !wid.isEmpty {
            section = .workflows; runID = ""; editID = wid
        } else {
            section = s; runID = ""; editID = ""
        }
        store?.showControlRoom = true
        store?.showOperator = false
        store?.showDashboard = false
    }

    func back() { open(backTo) }

    // MARK: Doing

    func startRun(_ wf: String, task: String) async {
        guard let c = store?.client else { return }
        do {
            let r = try await c.call("POST", "/workflows/\(wf)/runs", body: ["task": .string(task)])
            await reload()
            open(.runs, run: r["id"].string)
        } catch { store?.toast("The run didn't start: \(error.localizedDescription)", error: true) }
    }

    func answer(_ q: JSON, option: String, note: String) async {
        guard let c = store?.client else { return }
        do { _ = try await c.call("POST", "/workflow-questions/\(q["id"].string)/answer", body: ["answer": .string(option), "note": .string(note)]) }
        catch { store?.toast("Not answered: \(error.localizedDescription)", error: true) }
        await reload()
    }

    func cancelRun() async {
        guard let c = store?.client, !runID.isEmpty else { return }
        do { _ = try await c.call("POST", "/workflow-runs/\(runID)/cancel", body: [:]) } catch { store?.toast(error.localizedDescription, error: true) }
        await reload()
    }

    /// A new workflow: the Feature dev starter, or a blank one (a start and an end).
    func create(preset: Bool, project pid: String) async {
        guard let c = store?.client, !pid.isEmpty else { return }
        let n = workflows.filter { $0["project_id"].string == pid }.count + 1
        let body: JSON = preset ? ["project_id": .string(pid), "preset": "feature-dev"]
            : ["project_id": .string(pid), "name": .string("Workflow \(n)"), "description": "",
               "graph": ["blocks": [["id": "start", "kind": "start", "title": "Start", "x": 40, "y": 160],
                                    ["id": "end", "kind": "end", "title": "End", "x": 420, "y": 160, "actions": ["report"]]],
                         "edges": []]]
        do {
            let w = try await c.call("POST", "/workflows", body: body)
            await reload()
            open(.workflows, workflow: w["id"].string)
        } catch { store?.toast(error.localizedDescription, error: true) }
    }

    func reset() { cr = .null; workflows = []; run = .null; runID = ""; editID = ""; error = "" }
}
