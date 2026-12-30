import AppKit
import SwiftUI

/// Settings → Export: chats active in a time range, optionally only some projects or models, as
/// a zip of JSON Lines files, with a training dataset made from the same chats on a server that
/// writes one (SET-007, /whoami `export_training`).
struct ExportPane: View {
    @Environment(AppStore.self) private var store
    @State private var range = "7"     // 1, 7, 30, custom
    @State private var from = Calendar.current.date(byAdding: .day, value: -7, to: Date()) ?? Date()
    @State private var to = Date()
    @State private var projects: [String] = []
    @State private var models: [String] = []
    @State private var preview: JSON = .null
    @State private var loaded = false
    @State private var err = ""
    @State private var bytes: Int64 = 0
    @State private var saving: Task<Void, Never>? = nil
    @State private var saved: URL? = nil
    @State private var now = Date()      // a preset counts back from here (reset when the range changes)

    /// The range in unix ms: a preset counts back from now; a custom one runs from the start of
    /// its first day to the end of its last.
    static func bounds(_ range: String, from: Date, to: Date, now: Date = Date(), cal: Calendar = .current) -> (Int64, Int64) {
        if let d = Int(range) {
            return (Int64(now.addingTimeInterval(-Double(d) * 86400).timeIntervalSince1970 * 1000), Int64(now.timeIntervalSince1970 * 1000))
        }
        let a = cal.startOfDay(for: from)
        let b = cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: to)) ?? to
        return (Int64(a.timeIntervalSince1970 * 1000), Int64(b.timeIntervalSince1970 * 1000) - 1)
    }

    /// The query string, with repeated project= and model= parameters.
    static func query(from: Int64, to: Int64, projects: [String], models: [String]) -> String {
        var c = URLComponents()
        c.queryItems = [URLQueryItem(name: "from", value: "\(from)"), URLQueryItem(name: "to", value: "\(to)")]
            + projects.map { URLQueryItem(name: "project", value: $0) } + models.map { URLQueryItem(name: "model", value: $0) }
        return (c.percentEncodedQuery ?? "").replacingOccurrences(of: "+", with: "%2B")
    }

    /// What the zip holds, and what was masked in it: with the training dataset when the server writes it.
    static func holds(training: Bool) -> String {
        let events = "A zip with an events.jsonl per chat (one JSON object per line: every event, with reasoning, tool calls, model changes, errors, compactions and usage)"
        return training ? events + ", a manifest, and a training dataset (training/train.jsonl, eval.jsonl and stats.json: single-turn user → assistant examples, ready for fine-tuning)."
            : events + " and a manifest."
    }
    static func masked(training: Bool) -> String {
        training ? "Secret values were masked when the chats were recorded; nothing else is removed from the events.jsonl files. The training dataset is redacted further (secrets, home paths and internal ids in the text). Check the export before you share it."
            : "Secret values were masked when the chats were recorded; nothing else is removed. Check the export before you share it."
    }
    private var training: Bool { store.whoami["export_training"].bool }

    var q: String {
        let (a, b) = Self.bounds(range, from: from, to: to, now: now)
        return Self.query(from: a, to: b, projects: projects, models: models)
    }

    var body: some View {
        Form {
            Section {
                Picker("", selection: $range) {
                    Text("24 hours").tag("1"); Text("7 days").tag("7"); Text("30 days").tag("30"); Text("Custom").tag("custom")
                }
                .pickerStyle(.segmented).labelsHidden()
                .onChange(of: range) { now = Date() }
                if range == "custom" {
                    HStack {
                        DatePicker("From", selection: $from, displayedComponents: .date)
                        DatePicker("to", selection: $to, in: from..., displayedComponents: .date)
                    }
                }
            } header: { Text("Range") } footer: {
                Text("Chats active in this time: made before its end, and active after its start.").font(.caption).foregroundStyle(.secondary)
            }
            pickSection("Projects", picked: $projects, offered: preview["projects"].array,
                        name: { store.project($0)?.name ?? $0 },
                        all: "All projects. Pick some to export only theirs.", some: "Only chats in the projects picked.")
            pickSection("Models", picked: $models, offered: preview["models"].array,
                        name: { store.modelLabel($0) },
                        all: "All models. Pick some to export only the chats that used them.", some: "Only chats that used a model picked, at any point.")
            Section {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(!loaded ? "Counting…" : preview["chats"].int == 0 ? "Nothing to export"
                             : "\(preview["chats"].int) chat\(preview["chats"].int == 1 ? "" : "s") · \(preview["events"].int) event\(preview["events"].int == 1 ? "" : "s")")
                            .fontWeight(.medium)
                        Text(Self.holds(training: training))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if saving != nil {
                        ProgressView().controlSize(.small)
                        Text(bytes > 0 ? "Saving… \(Fmt.bytes(bytes))" : "Saving…").monospacedDigit()
                        Button("Cancel") { saving?.cancel() }
                    } else {
                        Button("Export…", systemImage: "square.and.arrow.down", action: exportZip).buttonStyle(.borderedProminent)
                            .disabled(!loaded || preview["chats"].int == 0)
                    }
                }
                if let saved {
                    HStack {
                        Label("Saved \(saved.lastPathComponent)", systemImage: "checkmark.circle.fill").foregroundStyle(.sbGreen)
                        Spacer()
                        Button("Show in Finder", systemImage: "folder") { NSWorkspace.shared.activateFileViewerSelecting([saved]) }
                    }
                }
                Text(Self.masked(training: training))
                    .font(.caption).foregroundStyle(.secondary)
                ErrorLine(text: $err)
            }
        }
        .formStyle(.grouped)
        .task(id: q) {
            try? await Task.sleep(for: .milliseconds(250))
            if Task.isCancelled { return }
            await loadPreview()
        }
    }

    private func pickSection(_ title: String, picked: Binding<[String]>, offered: [JSON], name: @escaping (String) -> String,
                             all: String, some: String) -> some View {
        // what's active in the range, and what's picked though no longer offered
        let list = offered.map { ($0["id"].string, $0["chats"].int) } + picked.wrappedValue.filter { id in !offered.contains { $0["id"].string == id } }.map { ($0, 0) }
        return Section {
            if list.isEmpty && loaded { Text("No chats in this range.").foregroundStyle(.secondary) }
            ForEach(list, id: \.0) { id, chats in
                Toggle(isOn: Binding(get: { picked.wrappedValue.contains(id) },
                                     set: { on in if on { picked.wrappedValue.append(id) } else { picked.wrappedValue.removeAll { $0 == id } } })) {
                    HStack {
                        Text(name(id))
                        Spacer()
                        Text("\(chats) chat\(chats == 1 ? "" : "s")").foregroundStyle(.secondary).monospacedDigit()
                    }
                }
                .toggleStyle(.checkbox)
            }
        } header: { Text(title) } footer: {
            Text(picked.wrappedValue.isEmpty ? all : some).font(.caption).foregroundStyle(.secondary)
        }
    }

    private func loadPreview() async {
        guard let c = store.client else { return }
        do { preview = try await c.get("/export/preview?" + q); err = "" } catch { err = error.localizedDescription }
        loaded = true
    }

    private func exportZip() {
        guard let c = store.client else { return }
        now = Date()
        let (a, b) = Self.bounds(range, from: from, to: to, now: now)
        let panel = NSSavePanel()
        panel.title = "Export chats"
        panel.allowedContentTypes = [.zip]
        panel.nameFieldStringValue = "switchboard-export-\(a)-\(b).zip"
        guard panel.runModal() == .OK, let dest = panel.url else { return }
        saved = nil; bytes = 0; err = ""
        let path = "/export?" + Self.query(from: a, to: b, projects: projects, models: models)
        saving = Task {
            do {
                try await ExportDownload.run(client: c, path: path, to: dest) { n in bytes = n }
                saved = dest
            } catch is CancellationError {
            } catch { err = error.localizedDescription }
            saving = nil
        }
    }
}

/// The export is streamed: downloaded to a temporary file through a session like the API
/// client's (no proxy, no redirects, no cookies), then moved into place. A cut connection is an
/// error, never a short zip.
enum ExportDownload {
    final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
    }
    static let session: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.connectionProxyDictionary = [:]
        cfg.httpCookieStorage = nil
        cfg.httpShouldSetCookies = false
        cfg.urlCache = nil
        cfg.timeoutIntervalForRequest = 120
        cfg.timeoutIntervalForResource = 3600
        cfg.httpAdditionalHeaders = ["Switchboard-Client-Api": "\(APIClient.clientApi)"]
        return URLSession(configuration: cfg, delegate: NoRedirect(), delegateQueue: nil)
    }()

    @MainActor static func run(client: APIClient, path: String, to dest: URL, progress: @escaping @MainActor (Int64) -> Void) async throws {
        try client.routeCheck()
        let req = client.makeRequest("GET", path, timeout: 120)
        let holder = ReleaseDownload.Current()
        let watcher = Task { @MainActor in
            while !Task.isCancelled {
                if let p = holder.progress { progress(p.completedUnitCount) }
                try? await Task.sleep(for: .milliseconds(300))
            }
        }
        defer { watcher.cancel() }
        let tmp: URL = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { cont in
                let t = session.downloadTask(with: req) { loc, resp, error in
                    if let error { cont.resume(throwing: client.mapError(error)); return }
                    guard let loc, let h = resp as? HTTPURLResponse else { cont.resume(throwing: AppError.message("No answer")); return }
                    guard h.statusCode == 200 else {
                        let j = (try? JSON(data: Data(contentsOf: loc))) ?? .null
                        cont.resume(throwing: AppError.http(h.statusCode, j["error"].stringOrNil ?? "HTTP \(h.statusCode)", j)); return
                    }
                    let keep = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".zip")
                    do { try FileManager.default.moveItem(at: loc, to: keep); cont.resume(returning: keep) } catch { cont.resume(throwing: error) }
                }
                holder.set(t)
                t.resume()
            }
        } onCancel: { holder.cancel() }
        if FileManager.default.fileExists(atPath: dest.path) { try FileManager.default.removeItem(at: dest) }
        try FileManager.default.moveItem(at: tmp, to: dest)
    }
}
