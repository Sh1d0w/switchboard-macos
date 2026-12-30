import Foundation
import Observation

/// Settings → Usage's one report: read again every minute while the page shows, a newer question's
/// answer never replaced by an older one's.
@MainActor @Observable final class UsageModel {
    var days = 7
    var filter = UsageLogic.Filter()
    var metric = UsageLogic.Metric.tokens
    private(set) var report: UsageReport?
    private(set) var loaded = false
    var err = ""
    /// The server's clock (ms): the answer's `now` and the time since it arrived.
    private(set) var now: Int64 = 0
    @ObservationIgnored private var arrived: Int64 = 0
    @ObservationIgnored private var seq = 0

    typealias Ask = (_ path: String, _ query: [String: String]) async throws -> JSON

    /// `overTime`: the server has GET /usage/report (`usage_report`). `quiet`: the minute's own
    /// read, whose failure leaves what's shown.
    func fetch(overTime: Bool, quiet: Bool = false, clock: Int64 = Int64(Date().timeIntervalSince1970 * 1000), ask: Ask) async {
        if !overTime && days == 365 { days = 30 }  // (picked on another server: this one has no year)
        seq += 1
        let mine = seq, asked = days
        do {
            let j = try await ask(overTime ? "/usage/report" : "/usage", ["days": "\(asked)"])
            guard mine == seq else { return }  // (a newer question is out)
            err = ""
            arrived = Int64(Date().timeIntervalSince1970 * 1000)
            report = overTime ? UsageReport(j) : UsageReport(legacy: j, days: asked, now: clock)
            tick()
        } catch {
            guard mine == seq, !(error is CancellationError), !Task.isCancelled else { return }
            if !quiet { report = nil; err = error.localizedDescription }
        }
        loaded = true
    }

    func tick() {
        guard let report else { return }
        now = report.now + max(0, Int64(Date().timeIntervalSince1970 * 1000) - arrived)
    }

    func flip(account id: String) { Self.flip(&filter.accounts, id) }
    func flip(model name: String) { Self.flip(&filter.models, name) }
    private static func flip(_ l: inout [String], _ id: String) { if let i = l.firstIndex(of: id) { l.remove(at: i) } else { l.append(id) } }
}
