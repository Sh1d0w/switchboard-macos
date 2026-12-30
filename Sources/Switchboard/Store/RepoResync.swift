import Foundation
import Observation

/// Resync: the server checks its shared copy of a project's repository thoroughly and repairs it.
/// The answers stay while the app runs (it may take minutes, longer than the page is open).
@MainActor @Observable final class RepoResync {
    static let shared = RepoResync()

    struct Answer: Equatable {
        var busy = false, ok = true, message = "", problems: [String] = []
        var text: String {
            if busy { return "Resyncing. A large repository takes a few minutes." }
            if !ok { return "Resync failed: " + message }
            return (["Resynced: " + (message.isEmpty ? "The server's copy is complete" : message)] + problems).joined(separator: "\n")
        }
    }
    /// By project id + "/" + the repository's name.
    private(set) var answers: [String: Answer] = [:]

    nonisolated static func capital(_ s: String) -> String { s.prefix(1).uppercased() + s.dropFirst() }

    func run(_ project: String, _ repo: String, ask: (String) async throws -> JSON) async {
        let key = project + "/" + repo
        if answers[key]?.busy == true { return }
        answers[key] = Answer(busy: true)
        let name = repo.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(.init(charactersIn: "-._~"))) ?? repo
        do {
            let r = try await ask("/projects/\(project)/repos/\(name)/resync")
            answers[key] = Answer(message: Self.capital(r["message"].string), problems: r["problems"].strings.map(Self.capital))
        } catch { answers[key] = Answer(ok: false, message: Self.capital(error.localizedDescription)) }
    }
}
