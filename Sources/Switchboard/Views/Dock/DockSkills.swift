import SwiftUI

/// The Skills panel (client contract, "Skills and the `/` picker", "The Skills view"): the
/// project's skills and the built-ins; read one, use it in the chat, create, edit, copy a
/// built-in to the project, delete, import from GitHub.
struct DockSkills: View {
    @Environment(AppStore.self) private var store
    @State private var skills: [JSON] = []
    @State private var error = ""
    @State private var page: Page = .list

    enum Page: Equatable {
        case list
        case skill(name: String, source: String)
        case edit(name: String, copy: Bool)  // name "" = new skill
        case importer
    }

    var body: some View {
        Group {
            switch page {
            case .list: list
            case .skill(let name, let source):
                DockSkillDetail(name: name, source: source, skills: skills, page: $page, changed: changed)
            case .edit(let name, let copy):
                DockSkillEditor(name: name, copy: copy, skills: skills, page: $page, changed: changed)
            case .importer:
                DockSkillImport(page: $page, changed: changed)
            }
        }
        .task { await load() }
        .onReceive(NotificationCenter.default.publisher(for: .dockEvent)) { n in
            guard let e = (n.object as? DockEventBox)?.event, e.type == "skill_saved" || e.type == "skill_deleted" else { return }
            Task { await load() }
        }
    }

    private func changed() {
        NotificationCenter.default.post(name: .skillsChanged, object: nil)
        Task { await load() }
    }

    private var list: some View {
        let project = skills.filter { $0["source"].string == "project" }
        let builtIn = skills.filter { $0["source"].string != "project" }
        return VStack(spacing: 0) {
            DockHeader(title: "Skills") {
                Menu {
                    Button("New skill") { page = .edit(name: "", copy: false) }
                    Button("Import from GitHub") { page = .importer }
                } label: { Label("New skill", systemImage: "plus") } primaryAction: { page = .edit(name: "", copy: false) }
                    .controlSize(.small).fixedSize()
                DockIconButton(label: "Reload", symbol: "arrow.clockwise") { Task { await load() } }
            }
            Text("Instructions agents load when a task matches one. Run one yourself by starting a message with /name.")
                .font(.caption).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 14).padding(.bottom, 6)
            if !error.isEmpty { Text(error).font(.caption).foregroundStyle(.red).padding(.horizontal, 14) }
            List {
                Section("Project") {
                    if project.isEmpty {
                        Text("This project has no skills yet.").foregroundStyle(.secondary)
                    }
                    ForEach(Array(project.enumerated()), id: \.offset) { _, s in row(s) }
                }
                Section("Built-in") {
                    ForEach(Array(builtIn.enumerated()), id: \.offset) { _, s in row(s) }
                }
            }
            .listStyle(.inset)
        }
    }

    private func row(_ s: JSON) -> some View {
        Button { page = .skill(name: s["name"].string, source: s["source"].string) } label: {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: s["source"].string == "project" ? "wand.and.stars" : "shippingbox")
                    .foregroundStyle(s["source"].string == "project" ? Color.accentColor : Color.secondary)
                    .frame(width: 18)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text("/" + s["name"].string).font(.body.monospaced()).lineLimit(1)
                        if !s["arguments"].string.isEmpty {
                            Text(s["arguments"].string).italic().font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                    Text(s["description"].string).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    HStack(spacing: 4) {
                        SkillChip(text: Self.sourceWord(s))
                        let n = s["files"].array.count
                        if n > 0 { SkillChip(text: n == 1 ? "1 file" : "\(n) files") }
                    }
                }
                Spacer(minLength: 0)
            }
            .opacity(s["shadowed"].bool ? 0.6 : 1)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    static func sourceWord(_ s: JSON) -> String {
        if s["source"].string == "project" { return s["overrides"].bool ? "project · replaces built-in" : "project" }
        return s["shadowed"].bool ? "built-in · replaced" : "built-in"
    }

    private func load() async {
        guard let c = store.client, let pid = store.currentProjectID else { return }
        do {
            skills = try await c.get("/projects/\(pid)/skills").array
            error = ""
        } catch { self.error = error.localizedDescription }
    }
}

struct SkillChip: View {
    let text: String
    var color: Color = .secondary
    var body: some View {
        Text(text).font(.caption2.weight(.medium))
            .padding(.horizontal, 6).padding(.vertical, 1)
            .background(color.opacity(0.14), in: .capsule)
            .foregroundStyle(color)
    }
}

/// One skill: its source, files and instructions, with Use in the chat, Edit, Delete, Copy to project.
struct DockSkillDetail: View {
    @Environment(AppStore.self) private var store
    let name: String
    let source: String
    let skills: [JSON]
    @Binding var page: DockSkills.Page
    let changed: () -> Void
    @State private var skill: JSON = .null
    @State private var error = ""

    private var isProject: Bool { source == "project" }
    private var projectCopy: JSON? { skills.first { $0["name"].string == name && $0["source"].string == "project" } }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                DockIconButton(label: "All skills", symbol: "chevron.left") { page = .list }
                Text("/" + name).font(.headline.monospaced()).lineLimit(1)
                Spacer()
            }
            .padding(.horizontal, 12).padding(.top, 8)
            HStack(spacing: 6) {
                Button("Use in the chat") { use() }.disabled(store.chat == nil)
                if isProject {
                    Button("Edit") { page = .edit(name: name, copy: false) }
                    DockArmedButton(title: "Delete", armedTitle: skill["overrides"].bool ? "Delete? The built-in returns" : "Delete?") {
                        Task { await remove() }
                    }
                } else if projectCopy != nil {
                    Button("Edit the project's copy") { page = .edit(name: name, copy: false) }
                } else {
                    Button("Copy to project") { page = .edit(name: name, copy: true) }
                }
                Spacer()
            }
            .controlSize(.small)
            .padding(.horizontal, 12).padding(.vertical, 6)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if !error.isEmpty { Text(error).font(.caption).foregroundStyle(.red).textSelection(.enabled) }
                    Text(skill["description"].string).textSelection(.enabled)
                    FlowChips {
                        SkillChip(text: isProject ? (skill["overrides"].bool ? "replaces the built-in" : "project")
                                                  : (skill["shadowed"].bool ? "replaced by the project's" : "built-in, read-only"))
                        if !skill["arguments"].string.isEmpty { SkillChip(text: "arguments: " + skill["arguments"].string) }
                    }
                    if let o = DockRules.skillOrigin(skill["origin"].string) {
                        Button {
                            if let u = o.url { store.openLink(u) }
                        } label: {
                            Label("from " + o.label + (skill["adapted"].bool ? " · adapted" : ""), systemImage: "link")
                                .font(.caption)
                        }
                        .buttonStyle(.link)
                        .help(skill["adapted"].bool ? "Imported from \(o.label), and changed since. Open the original on GitHub" : "Imported from \(o.label). Open it on GitHub")
                    }
                    if isProject && !skill["updated_by"].string.isEmpty {
                        Text(skill["updated_by"].string == "user" ? "last changed by you"
                             : "last changed by an agent (\(store.threads[skill["updated_by"].string].map(store.chatLabel) ?? skill["updated_by"].string)), with your approval")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    let files = skill["files"].array
                    if !files.isEmpty { SkillFileList(files: files) }
                    Text(skill["body"].string)
                        .font(.callout.monospaced())
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10)
                        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 12))
                }
                .padding(14)
            }
        }
        .task(id: name + source) { await load() }
        // an agent saved this skill: show the new text
        .onReceive(NotificationCenter.default.publisher(for: .dockEvent)) { n in
            guard let e = (n.object as? DockEventBox)?.event, e.type == "skill_saved", e.payload["name"].string == name else { return }
            Task { await load() }
        }
    }

    private func load() async {
        guard let c = store.client, let pid = store.currentProjectID else { return }
        do {
            skill = try await c.get("/projects/\(pid)/skills/\(DockRules.segment(name))", query: ["source": source])
            error = ""
        } catch { self.error = error.localizedDescription }
    }

    /// Puts `/name ` before what the composer holds (a `/word` already at the start gives way).
    private func use() {
        guard let chat = store.chat else { return }
        if chat.sendQueued { return }
        var rest = chat.draft
        if rest.hasPrefix("/") {
            let word = rest.prefix { !$0.isWhitespace }
            rest = String(rest.dropFirst(word.count)).trimmingCharacters(in: .whitespaces)
        }
        chat.draft = "/\(name) " + rest
    }

    private func remove() async {
        guard let c = store.client, let pid = store.currentProjectID else { return }
        do {
            try await c.call("DELETE", "/projects/\(pid)/skills/\(DockRules.segment(name))")
            changed()
            page = .list
        } catch { self.error = error.localizedDescription }
    }
}

/// A skill's files: "N files · size · M scripts", then a row per file (8, then Show all).
struct SkillFileList: View {
    let files: [JSON]
    @State private var all = false

    var body: some View {
        let scripts = files.filter { $0["exec"].bool }.count
        let size = files.reduce(0) { $0 + $1["size"].int }
        VStack(alignment: .leading, spacing: 4) {
            Label((files.count == 1 ? "1 file" : "\(files.count) files") + " · " + DockRules.byteSize(size)
                  + (scripts == 0 ? "" : (scripts == 1 ? " · 1 script" : " · \(scripts) scripts")), systemImage: "folder")
                .font(.caption.weight(.medium))
            ForEach(Array(files.prefix(all ? files.count : 8).enumerated()), id: \.offset) { _, f in
                HStack(spacing: 6) {
                    Image(systemName: Self.icon(f)).foregroundStyle(.secondary).frame(width: 16)
                    Text(f["path"].string).font(.caption.monospaced()).lineLimit(1).truncationMode(.middle)
                    if f["exec"].bool { SkillChip(text: "script", color: .yellow) }
                    else if !f["text"].bool { SkillChip(text: "data") }
                    if f["removed"].bool { SkillChip(text: "removed", color: .red) }
                    Spacer(minLength: 4)
                    Text(DockRules.byteSize(f["size"].int)).font(.caption2).foregroundStyle(.secondary)
                }
            }
            if files.count > 8 {
                Button(all ? "Show fewer" : "Show all \(files.count)") { all.toggle() }.buttonStyle(.link).font(.caption)
            }
        }
        .padding(10)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 12))
    }

    static func icon(_ f: JSON) -> String {
        if f["exec"].bool { return "terminal" }
        if !f["text"].bool { return "cylinder" }
        let p = f["path"].string.lowercased()
        return p.hasSuffix(".md") || p.hasSuffix(".txt") ? "doc.text" : "doc.plaintext"
    }
}

/// New skill, edit, or a built-in copied to the project; ⌘S saves with the version it started from.
struct DockSkillEditor: View {
    @Environment(AppStore.self) private var store
    let name: String
    let copy: Bool
    let skills: [JSON]
    @Binding var page: DockSkills.Page
    let changed: () -> Void
    @State private var newName = ""
    @State private var description = ""
    @State private var arguments = ""
    @State private var instructions = ""
    @State private var base = ""
    @State private var error = ""
    @State private var saving = false
    @State private var loaded = false

    private var isNew: Bool { name.isEmpty || copy }
    private var nameProblem: String? {
        guard isNew else { return nil }
        if !DockRules.validSkillName(newName) { return "1–40 lowercase letters, digits and dashes" }
        if skills.contains(where: { $0["name"].string == newName && $0["source"].string == "project" }) { return "The project already has /\(newName)" }
        return nil
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text(name.isEmpty ? "New skill" : (copy ? "Copy /\(name) to the project" : "Edit /\(name)"))
                    .font(.headline).lineLimit(1)
                Spacer()
                Button("Cancel") { page = name.isEmpty ? .list : .skill(name: name, source: copy ? "system" : "project") }
                Button("Save") { Task { await save() } }
                    .keyboardShortcut("s", modifiers: .command)
                    .buttonStyle(.borderedProminent)
                    .disabled(saving || nameProblem != nil || description.trimmingCharacters(in: .whitespaces).isEmpty
                              || description.count > 1024 || instructions.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .help("Save (⌘S)")
            }
            .controlSize(.small)
            .padding(.horizontal, 12).padding(.vertical, 8)
            Divider()
            Form {
                if copy {
                    Text("Keep the name to replace the built-in skill in this project, or pick a new one for a skill of your own.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Section {
                    if isNew {
                        TextField("Name", text: $newName)
                            .font(.body.monospaced())
                        if let p = nameProblem, !newName.isEmpty { Text(p).font(.caption).foregroundStyle(.red) }
                    } else {
                        LabeledContent("Name", value: "/" + name)
                    }
                    TextField("Description", text: $description, prompt: Text("What it does and when to use it: agents choose skills by this line"), axis: .vertical)
                        .lineLimit(2...5)
                    Text("\(description.count)/1024").font(.caption2)
                        .foregroundStyle(description.count > 1024 ? Color.red : Color.secondary)
                    TextField("Arguments (optional)", text: $arguments, prompt: Text("What may follow /name, e.g. a version number"))
                }
                Section {
                    TextEditor(text: $instructions)
                        .font(.callout.monospaced())
                        .frame(minHeight: 220)
                } header: {
                    Text("Instructions")
                } footer: {
                    Text("Plain text agents follow like your own words. Never put secrets here; refer to them by name.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if !error.isEmpty {
                    Text(error).foregroundStyle(.red).font(.callout).textSelection(.enabled)
                }
            }
            .formStyle(.grouped)
        }
        .onAppear { DockStore.shared.editHolds = .skills }
        .onDisappear { if DockStore.shared.editHolds == .skills { DockStore.shared.editHolds = nil } }
        .task {
            guard !loaded else { return }
            loaded = true
            newName = name
            guard !name.isEmpty, let c = store.client, let pid = store.currentProjectID else { return }
            do {
                let s = try await c.get("/projects/\(pid)/skills/\(DockRules.segment(name))", query: ["source": copy ? "system" : "project"])
                description = s["description"].string; arguments = s["arguments"].string; instructions = s["body"].string
                base = copy ? "" : s["version"].string
            } catch { self.error = error.localizedDescription }
        }
    }

    private func save() async {
        guard let c = store.client, let pid = store.currentProjectID, !saving else { return }
        let n = isNew ? newName : name
        saving = true
        defer { saving = false }
        do {
            // A copy that keeps the built-in's name starts a new project skill ("").
            let body: JSON = ["description": .string(description), "arguments": .string(arguments), "body": .string(instructions),
                              "base_version": .string(isNew ? "" : base)]
            try await c.call("PUT", "/projects/\(pid)/skills/\(DockRules.segment(n))", body: body)
            changed()
            page = .skill(name: n, source: "project")
        } catch { self.error = error.localizedDescription }
    }
}

/// Import from GitHub: a link, Fetch, what was fetched, Install or Cancel.
struct DockSkillImport: View {
    @Environment(AppStore.self) private var store
    @Binding var page: DockSkills.Page
    let changed: () -> Void
    @State private var url = ""
    @State private var fetching = false
    @State private var installing = false
    @State private var imp: JSON = .null
    @State private var error = ""
    @State private var gen = 0

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                DockIconButton(label: "All skills", symbol: "chevron.left") { Task { await drop(); page = .list } }
                    .disabled(installing)
                Text("Import a skill from GitHub").font(.headline)
                Spacer()
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Paste the link to the skill's folder (or its SKILL.md). Only that folder is fetched, at its current commit; you see every file before installing it.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    HStack {
                        TextField("https://github.com/owner/repo/tree/main/skills/name", text: $url)
                            .textFieldStyle(.roundedBorder)
                            .onSubmit { Task { await fetch() } }
                        Button(fetching ? "Fetching…" : "Fetch") { Task { await fetch() } }
                            .disabled(fetching || url.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                    if !error.isEmpty { Text(error).font(.callout).foregroundStyle(.red).textSelection(.enabled) }
                    if imp.exists { preview }
                }
                .padding(14)
            }
        }
    }

    private var preview: some View {
        VStack(alignment: .leading, spacing: 8) {
            FlowChips {
                SkillChip(text: "/" + imp["name"].string, color: .accentColor)
                if imp["exists"].bool { SkillChip(text: "replaces the project's", color: .yellow) }
                else if imp["overrides"].bool { SkillChip(text: "replaces the built-in", color: .yellow) }
            }
            Text(imp["description"].string).textSelection(.enabled)
            if let o = DockRules.skillOrigin(imp["origin"].string) {
                Button { if let u = URL(string: imp["url"].string) ?? o.url { store.openLink(u) } } label: {
                    Label(o.label, systemImage: "link").font(.caption)
                }
                .buttonStyle(.link)
                .help("Open this folder at this commit on GitHub")
            }
            SkillFindingsView(findings: imp["findings"].array, more: imp["findings_more"].int)
            if imp["scripts"].bool || imp["scripts"].int > 0 || imp["files"].array.contains(where: { $0["exec"].bool }) {
                Label("It has scripts. Agents can run them in their containers when the skill says to; read them first.", systemImage: "exclamationmark.triangle")
                    .font(.callout).foregroundStyle(.yellow)
                    .padding(8).frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.yellow.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
            }
            let skillMd: JSON = ["path": "SKILL.md", "size": .num((imp["raw"].stringOrNil ?? imp["body"].string).utf8.count), "text": true]
            let files = [skillMd] + imp["files"].array
            SkillFileList(files: files)
            let skipped = imp["skipped"].strings
            if !skipped.isEmpty {
                Text("Left out (hidden files): \(skipped.joined(separator: ", "))").font(.caption).foregroundStyle(.secondary)
            }
            Text(imp["raw"].stringOrNil ?? imp["body"].string)
                .font(.callout.monospaced()).textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
                .background(.background.secondary, in: RoundedRectangle(cornerRadius: 12))
            HStack {
                Spacer()
                Button("Cancel") { Task { await drop() } }.disabled(installing)
                Button(imp["exists"].bool ? "Replace /\(imp["name"].string)" : "Install") { Task { await install() } }
                    .buttonStyle(.borderedProminent).disabled(installing)
            }
        }
        .padding(12)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 12))
    }

    private func fetch() async {
        guard let c = store.client, let pid = store.currentProjectID else { return }
        await drop()
        gen += 1
        let g = gen
        fetching = true
        defer { if g == gen { fetching = false } }
        do {
            let j = try await c.call("POST", "/projects/\(pid)/skill-imports", body: ["url": .string(url.trimmingCharacters(in: .whitespaces))], timeout: 120)
            if g != gen {
                // Back, Cancel or another fetch meanwhile: drop it rather than show it.
                _ = try? await c.call("DELETE", "/projects/\(pid)/skill-imports/\(DockRules.segment(j["id"].string))")
                return
            }
            imp = j; error = ""
        } catch {
            if g == gen { self.error = error.localizedDescription }
        }
    }

    private func drop() async {
        gen += 1
        fetching = false
        guard imp.exists, let c = store.client, let pid = store.currentProjectID else { imp = .null; return }
        let id = imp["id"].string
        imp = .null
        _ = try? await c.call("DELETE", "/projects/\(pid)/skill-imports/\(DockRules.segment(id))")
    }

    private func install() async {
        guard let c = store.client, let pid = store.currentProjectID else { return }
        installing = true
        defer { installing = false }
        do {
            let j = try await c.call("POST", "/projects/\(pid)/skill-imports/\(DockRules.segment(imp["id"].string))/install")
            imp = .null
            changed()
            page = .skill(name: j["name"].stringOrNil ?? url, source: "project")
        } catch { self.error = error.localizedDescription }
    }
}

/// The automatic checks' findings (patterns: a match can be harmless); never worded as safe.
struct SkillFindingsView: View {
    let findings: [JSON]
    var more = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if findings.isEmpty && more == 0 {
                Label("Automatic checks found nothing. They look for known patterns (hidden instructions, scripts that download and run code or reach for credentials), so read it anyway.",
                      systemImage: "checkmark.shield")
                    .font(.callout).foregroundStyle(.secondary)
            } else {
                let n = findings.count + more
                Label((n == 1 ? "Automatic checks found 1 thing to look at" : "Automatic checks found \(n) things to look at") + " (patterns: a match can be harmless)",
                      systemImage: "shield")
                    .font(.callout.weight(.medium))
                ForEach(Array(findings.enumerated()), id: \.offset) { _, f in
                    VStack(alignment: .leading, spacing: 1) {
                        Text(f["file"].string + (f["line"].int > 0 ? ":\(f["line"].int)" : "")).font(.caption.monospaced())
                        Text(f["why"].string).font(.caption).foregroundStyle(.yellow)
                        if !f["text"].string.isEmpty {
                            Text(f["text"].string).font(.caption2.monospaced()).foregroundStyle(.secondary).lineLimit(3)
                        }
                    }
                }
                if more > 0 {
                    Text("…and \(more) more, not listed here: open the files to read them.").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }
}
