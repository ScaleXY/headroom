import Foundation
import HeadroomCore
import HeadroomKit

/// Receipts of finished runs, kept after their event files are pruned, for the Activity tab's
/// recent runs. `TaskTracker` calls `record` after every fold; it writes only when a run finished,
/// changed or aged out, so a fold with nothing new touches no file.
@MainActor
final class RunHistory {
    static let shared = RunHistory()

    /// Two weeks, at most fifty runs.
    static let keep: TimeInterval = 14 * 86400
    static let cap = 50

    let url: URL
    /// Newest first.
    private lazy var kept = Self.newest((try? Data(contentsOf: url)).flatMap { try? SnapshotFile.decoder().decode([RunRecord].self, from: $0) } ?? [])

    init(directory: URL = SnapshotFile.directory) {
        url = directory.appendingPathComponent("run-history.json")
    }

    /// Every fold's runs; keeps a small summary of each that finished, was closed or was left. A
    /// run that's open again (a left session resumed, a finished one given new work) loses its
    /// record until it settles again, so it is never counted twice.
    func record(_ runs: [TaskRun], now: Date = Date()) {
        var records = Dictionary(kept.map { ($0.id, $0) }, uniquingKeysWith: { $1 })
        for r in runs {
            guard RunsPresenter.isFinished(r) else { records[r.id] = nil; continue }
            let new = RunRecord(r)
            // Dates are whole seconds on disk, hence the tolerance: the fold moves `updatedAt` on every change.
            if let old = records[r.id], abs(old.endedAt.timeIntervalSince(r.updatedAt)) < 1, old.hidden == r.hidden,
               old.abandoned == r.abandoned, old.state == r.state, (old.left ?? false) == r.left, old.title == new.title { continue }
            records[r.id] = new
        }
        let newest = Array(Self.newest(records.values.filter { Self.isRecent($0, now) }).prefix(Self.cap))
        guard newest != kept else { return }
        kept = newest
        if let data = try? SnapshotFile.encoder().encode(kept) { try? writeAtomically(data, to: url, as: "run-history", mode: 0o644) }
    }

    /// Kept runs, newest first, hidden ones included (surfaces leave them out).
    func records(now: Date = Date()) -> [RunRecord] { kept.filter { Self.isRecent($0, now) } }

    private static func isRecent(_ r: RunRecord, _ now: Date) -> Bool { now.timeIntervalSince(r.endedAt) < keep }

    private static func newest(_ records: [RunRecord]) -> [RunRecord] { records.sorted { ($0.endedAt, $1.id) > ($1.endedAt, $0.id) } }
}
