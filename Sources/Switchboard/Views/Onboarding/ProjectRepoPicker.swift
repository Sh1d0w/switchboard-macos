import SwiftUI

/// Add a repository to a project: picked from a connected GitHub or GitLab account (searched),
/// or any git URL. A repository of a connection already in the project shows a check, and
/// picking it again takes it out.
struct ProjectRepoPicker: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let added: [String]  // normalized URLs already in the form
    let picked: (_ name: String, _ url: String, _ conn: String) -> Void

    @State private var source = ""  // a connection id, or "" for a Git URL
    @State private var chosen = false
    @State private var query = ""
    @State private var repos: [JSON] = []
    @State private var loading = false
    @State private var err = ""
    @State private var seq = 0
    @State private var url = ""
    @State private var name = ""

    private var ready: [GitConnection] { store.gitConnections.filter { $0.raw["ready"].boolOrNil ?? true } }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Add a repository").font(.title3.weight(.semibold))
                Spacer()
                Button { dismiss() } label: { Image(systemName: "xmark.circle.fill").font(.title3) }
                    .buttonStyle(.plain).foregroundStyle(.secondary)
                    .keyboardShortcut(.cancelAction)
                    .accessibilityLabel("Close")
                    .help("Close")
            }
            Picker("Source", selection: $source) {
                ForEach(ready) { c in Text(label(c)).tag(c.id) }
                Text("Git URL").tag("")
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .onChange(of: source) { chosen = true; load() }

            if source.isEmpty {
                urlForm
            } else {
                TextField("Search repositories", text: $query, prompt: Text("Search repositories"))
                    .textFieldStyle(.roundedBorder)
                    .task(id: query) {
                        try? await Task.sleep(for: .milliseconds(300))
                        if !Task.isCancelled { load() }
                    }
                ZStack {
                    List(repos, id: \.self) { r in
                        let on = added.contains(ProjectForm.normURL(r["url"].string))
                        Button {
                            picked(r["name"].string, r["url"].string, source)
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: on ? "checkmark.circle.fill" : "folder")
                                    .foregroundStyle(on ? Color.sbGreen : .secondary)
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 4) {
                                        Text(r["full_name"].string)
                                        if r["private"].bool {
                                            Image(systemName: "lock.fill").imageScale(.small).foregroundStyle(.secondary)
                                                .accessibilityLabel("private")
                                        }
                                    }
                                    if !r["description"].string.isEmpty {
                                        Text(r["description"].string).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                    }
                                }
                                Spacer()
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                    if loading {
                        ProgressView()
                    } else if repos.isEmpty {
                        Text(err.isEmpty ? "No repositories found." : err)
                            .foregroundStyle(err.isEmpty ? AnyShapeStyle(.secondary) : AnyShapeStyle(.sbRed))
                    }
                }
                .frame(minHeight: 280)
            }
        }
        .padding(20)
        .frame(width: 560)
        .onAppear {
            source = ready.first?.id ?? ""
            load()
            Task { await store.loadConnections() }
        }
        .onChange(of: store.gitConnections) {
            if !chosen || (!source.isEmpty && !ready.contains { $0.id == source }) { source = ready.first?.id ?? "" }
        }
    }

    private func label(_ c: GitConnection) -> String {
        let k = c.kind == "gitlab" ? "GitLab" : c.kind == "github" ? "GitHub" : c.kind
        return c.name.isEmpty ? (c.account.isEmpty ? k : "\(k) · \(c.account)") : c.name
    }

    private var urlForm: some View {
        let u = url.trimmingCharacters(in: .whitespaces)
        let dup = !u.isEmpty && added.contains(ProjectForm.normURL(u))
        return VStack(alignment: .leading, spacing: 8) {
            TextField("URL", text: $url, prompt: Text(verbatim: "https://host/org/repo.git"))
                .textFieldStyle(.roundedBorder)
                .font(.body.monospaced())
                .onSubmit(add)
            Text("An https:// or ssh:// address on a public host or one of your private git hosts, or a path inside a local repository folder (Settings → Connections → Repositories). It's cloned without this computer's SSH keys or saved passwords. "
                 + (store.gitConnections.isEmpty ? "For private repositories, connect GitHub or GitLab in Settings." : "Pick private repositories from a connection above."))
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if dup {
                Label("This repository is already in the project.", systemImage: "checkmark.circle").foregroundStyle(.secondary)
            }
            HStack {
                TextField("Name", text: $name, prompt: Text("Name (optional)"))
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(add)
                Button("Add", action: add)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(u.isEmpty || dup)
            }
        }
    }

    private func add() {
        let u = url.trimmingCharacters(in: .whitespaces)
        guard !u.isEmpty, !added.contains(ProjectForm.normURL(u)) else { return }
        let n = name.trimmingCharacters(in: .whitespaces)
        picked(n.isEmpty ? ProjectForm.repoName(u) : n, u, "")
        dismiss()
    }

    private func load() {
        seq += 1
        let my = seq
        repos = []
        err = ""
        loading = !source.isEmpty
        guard !source.isEmpty, let c = store.client else { return }
        let src = source, q = query.trimmingCharacters(in: .whitespaces)
        Task {
            do {
                let r = try await c.get("/connections/\(src)/repos", query: ["q": q])
                guard my == seq else { return }
                repos = r.array
            } catch {
                guard my == seq else { return }
                err = error.localizedDescription
            }
            loading = false
        }
    }
}
