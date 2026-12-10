import UniformTypeIdentifiers
import AppKit
import Foundation

@MainActor extension AppStore {
    // MARK: - Inbox

    func answerInbox(_ id: String, body: JSON) async {
        guard let c = client else { return }
        do {
            try await c.call("POST", "/inbox/\(id)/answer", body: body)
        } catch let e as AppError where e.status == 409 || e.status == 404 {
            // answered elsewhere, or gone: not an error
        } catch {
            toast(error.localizedDescription, error: true)
        }
        await loadInbox()
    }

    func inboxItem(_ id: String) -> InboxItem? { inbox.first { $0.id == id } }

    /// "Push chat_branch of repo as branch" and the like.
    func approvalText(_ b: JSON) -> String {
        switch b["action"].string {
        case "push_branch":
            var s = "Push \(b["chat_branch"].string) of \(b["repo"].string)"
            if !b["branch"].string.isEmpty { s += " as \(b["branch"].string)" }
            return s
        case "open_pull_request":
            return "Open a pull request “\(b["title"].string)” from \(b["chat_branch"].string) in \(b["repo"].string)"
        case "tool":
            return b["detail"].string.isEmpty ? b["title"].string : b["detail"].string
        case "mcp_call":
            return "\(b["server_name"].string): \(b["title"].string.isEmpty ? b["tool"].string : b["title"].string)"
        case "skill_save", "skill_import", "skill_delete":
            return "/" + b["name"].string
        default:
            return b["title"].string
        }
    }

    // MARK: - Chats

    func setArchived(_ id: String, _ archived: Bool) {
        Task {
            do {
                let t = ChatThread(try await api().call("PATCH", "/threads/\(id)", body: ["archived": .bool(archived)]))
                if !t.id.isEmpty { var x = t; x.unread = threads[id]?.unread ?? false; threads[id] = x }
            } catch { toast(error.localizedDescription, error: true) }
        }
    }

    func deleteChat(_ id: String) {
        Task {
            do {
                try await api().call("DELETE", "/threads/\(id)")
                toast("Chat deleted")
            } catch { toast(error.localizedDescription, error: true) }
        }
    }

    func rename(_ id: String, _ title: String) {
        Task {
            do { try await api().call("PATCH", "/threads/\(id)", body: ["title": .string(title)]) } catch {
                toast(error.localizedDescription, error: true)
            }
        }
    }

    func markDone(_ id: String) {
        Task {
            do { try await api().call("POST", "/threads/\(id)/done") } catch {
                toast(error.localizedDescription, error: true)
            }
        }
    }

    func dropPending(_ id: String) {
        pendingSpawns.removeAll { $0.id == id }
        Task {
            do { try await api().call("DELETE", "/pending-spawns/\(id)") } catch let e as AppError where e.status == 404 {
            } catch { toast(error.localizedDescription, error: true) }
            await loadPendingSpawns()
        }
    }

    func deleteArchived(projectID: String, olderThanDays: Int) {
        Task {
            do {
                let j = try await api().call("POST", "/projects/\(projectID)/archive/delete", body: ["older_than_days": .num(olderThanDays)])
                let n = j["deleted"].exists ? (j["deleted"].array.isEmpty ? j["deleted"].int : j["deleted"].array.count) : 0
                var t = n == 0 ? "No archived chats to delete" : n == 1 ? "Deleting 1 archived chat" : "Deleting \(n) archived chats"
                let sk = j["skipped"].array
                if sk.count == 1 { t += " · 1 kept: " + sk[0]["reason"].string }
                else if sk.count > 1 { t += " · \(sk.count) kept (working, or not archived)" }
                toast(t)
            } catch { toast(error.localizedDescription, error: true) }
        }
    }

    /// Opens the previous / next chat in the sidebar's order.
    func stepChat(_ delta: Int) {
        let order = sidebarOrder()
        guard !order.isEmpty else { return }
        let i = order.firstIndex(of: openThreadID ?? "") ?? -1
        let n = max(0, min(order.count - 1, i + delta))
        openChat(order[n])
    }

    // MARK: - Projects

    func createProject(_ body: JSON) async throws -> Project {
        let p = Project(try await api().call("POST", "/projects", body: body))
        if !projects.contains(where: { $0.id == p.id }) { projects.append(p) }
        openProject(p.id)
        return p
    }

    func updateProject(_ id: String, _ body: JSON) async throws {
        let p = Project(try await api().call("PATCH", "/projects/\(id)", body: body))
        if let i = projects.firstIndex(where: { $0.id == id }), !p.id.isEmpty { projects[i] = p }
    }

    func deleteProject(_ id: String) {
        Task {
            do {
                try await api().call("DELETE", "/projects/\(id)")
                projects.removeAll { $0.id == id }
                toast("Project deleted")
                if currentProjectID == id { currentProjectID = nil; openThreadID = nil; chat?.close(); chat = nil; ensureProjectOpen() }
            } catch { toast(error.localizedDescription, error: true) }
        }
    }

    // MARK: - Links

    /// Opens a link from agent content only when it's safe (client contract §1, "Protections").
    func openLink(_ url: URL) {
        let s = url.absoluteString
        if s.hasPrefix("sbcolor:") {
            let hex = HexColors.parse(String(s.dropFirst(8)))
            guard !hex.isEmpty else { return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(hex, forType: .string)
            toast("Copied " + hex)
            return
        }
        if s.lowercased().hasPrefix("artifact:") {
            let re = try! NSRegularExpression(pattern: #"^artifact:(?://)?(ar_[0-9a-f]{10})/?$"#, options: [.caseInsensitive])
            if let m = re.firstMatch(in: s, range: NSRange(location: 0, length: (s as NSString).length)) {
                openArtifact((s as NSString).substring(with: m.range(at: 1)).lowercased(), fromLink: true)
            } else {
                toast("Not an artifact link: " + s, error: true)
            }
            return
        }
        if s.lowercased().hasPrefix("thread:") || s.lowercased().hasPrefix("chat:") {
            let id = String(s.split(separator: ":").last ?? "")
            if threads[id] != nil { openChat(id) }
            return
        }
        guard let scheme = url.scheme?.lowercased(), ["http", "https", "mailto"].contains(scheme) else {
            toast("Not opening this link from agent content: " + s, error: true); return
        }
        if url.user != nil || url.password != nil {
            toast("Not opening this link from agent content: " + s, error: true); return
        }
        if scheme == "mailto", var c = URLComponents(url: url, resolvingAgainstBaseURL: false) {
            c.query = nil
            if let u = c.url { NSWorkspace.shared.open(u) }
            return
        }
        NSWorkspace.shared.open(url)
    }

    func openArtifact(_ id: String, fromLink: Bool = false, version: Int = 0) {
        if openArtifactID != id, ArtifactViewerModel.shared.holds {
            toast("Save or cancel the edit (or send the comment) first.")
            return
        }
        Task {
            do {
                let j = try await api().get("/artifacts/\(id)")
                if fromLink, j["project_id"].string != currentProjectID, !j["project_id"].string.isEmpty {
                    toast("That artifact belongs to another project.", error: true); return
                }
                // shown in the dock view showing (it takes that view's place), else on its own
                openArtifactKind = j["kind"].string
                let viewer = ArtifactViewerModel.shared
                viewer.seen(id, j["version"].int)  // (a chip opening an older version shows it as older)
                if version > 0 {
                    if openArtifactID == id { viewer.open(id, version: version) } else { viewer.wanted = (id, version) }
                }
                openArtifactID = id
            } catch let e as AppError where e.status == 404 {
                toast("This artifact was deleted.", error: true)
            } catch { toast(error.localizedDescription, error: true) }
        }
    }

    // MARK: - Models

    func testModel(_ id: String) {
        Task {
            do { try await api().call("POST", "/models/test", body: ["id": .string(id)], timeout: 600) } catch {
                toast(error.localizedDescription, error: true)
            }
            await loadModels()
        }
    }

    // MARK: - Files

    /// Downloads a blob to the cache and opens it if its type is inert; otherwise saves it and
    /// shows its folder (client contract §1, "Opening files is limited").
    func openBlob(sha: String, name: String) {
        Task {
            do {
                let url = try await BlobCache.shared.file(sha: sha, name: name, client: api())
                let inert = ["png", "jpg", "jpeg", "gif", "webp", "bmp", "pdf", "txt", "md", "csv", "log", "json"]
                if inert.contains(url.pathExtension.lowercased()) {
                    NSWorkspace.shared.open(url)
                } else {
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                    toast("Saved as " + url.lastPathComponent)
                }
            } catch { toast(error.localizedDescription, error: true) }
        }
    }

    func saveBlob(sha: String, name: String, mime: String) {
        Task {
            do {
                let data = try await api().blob(sha)
                let panel = NSSavePanel()
                panel.directoryURL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
                panel.nameFieldStringValue = BlobCache.pictureName(name, mime: mime)
                if panel.runModal() == .OK, let u = panel.url {
                    try data.write(to: u)
                    Quarantine.mark(u)
                    toast("Saved " + u.lastPathComponent, action: "Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([u]) }
                }
            } catch { toast("Not saved: " + error.localizedDescription, error: true) }
        }
    }
}

/// Marks a file the app wrote from server or agent content as downloaded, so Gatekeeper and
/// the "downloaded from the internet" check apply when it (or what it unpacks to) is opened.
enum Quarantine {
    static func mark(_ url: URL) {
        var u = url
        var v = URLResourceValues()
        v.quarantineProperties = [
            kLSQuarantineAgentNameKey as String: "Switchboard",
            kLSQuarantineTypeKey as String: kLSQuarantineTypeOtherDownload as String,
        ]
        try? u.setResourceValues(v)
    }
}

/// The download cache: `<cache>/attachments`, files named `<sha>-<name>`, dropped after 14
/// days unused.
actor BlobCache {
    static let shared = BlobCache()
    let dir: URL = {
        let d = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Switchboard/attachments", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return d
    }()
    private var memory: [String: Data] = [:]
    private var order: [String] = []

    static func safeName(_ s: String) -> String {
        let ok = s.unicodeScalars.map { CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._-").contains($0) ? Character($0) : "_" }
        return String(String(ok).suffix(80))
    }

    static func pictureName(_ name: String, mime: String) -> String {
        let ext = ["image/png": "png", "image/jpeg": "jpg", "image/gif": "gif", "image/webp": "webp", "image/bmp": "bmp"][mime]
            ?? UTType(mimeType: mime)?.preferredFilenameExtension
        var base = ArtifactFiles.clean(name).replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: ":", with: "_")
        while base.hasPrefix(".") { base.removeFirst() }
        if base.isEmpty { base = "image" }
        guard let ext else { return base }
        let cur = (base as NSString).pathExtension.lowercased()
        if cur == ext || (ext == "jpg" && cur == "jpeg") { return base }
        return base + "." + ext
    }

    func data(sha: String, client: APIClient) async throws -> Data {
        if let d = memory[sha] { return d }
        let d = try await client.blob(sha)
        memory[sha] = d
        order.append(sha)
        var total = memory.values.reduce(0) { $0 + $1.count }
        while total > 200_000_000, !order.isEmpty {
            let old = order.removeFirst(); total -= memory[old]?.count ?? 0; memory[old] = nil
        }
        return d
    }

    func file(sha: String, name: String, client: APIClient) async throws -> URL {
        guard APIClient.validSha(sha) else { throw AppError.message("Not a file of this server") }
        let url = dir.appendingPathComponent("\(sha)-\(Self.safeName(name))")
        if FileManager.default.fileExists(atPath: url.path) {
            try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
            return url
        }
        let d = try await data(sha: sha, client: client)
        try d.write(to: url, options: .atomic)
        Quarantine.mark(url)
        return url
    }

    func prune() {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey, .contentAccessDateKey]) else { return }
        let cutoff = Date().addingTimeInterval(-14 * 86400)
        for u in items {
            let v = try? u.resourceValues(forKeys: [.contentModificationDateKey, .contentAccessDateKey])
            let last = max(v?.contentModificationDate ?? .distantPast, v?.contentAccessDate ?? .distantPast)
            if last < cutoff { try? fm.removeItem(at: u) }
        }
    }
}

@MainActor extension AppStore {
    /// The client, or a plain error when there's no server (e.g. mid Change Server).
    func api() throws -> APIClient {
        guard let c = client else { throw AppError.message("Not connected to a server") }
        return c
    }
}
