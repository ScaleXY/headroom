import CryptoKit
import Foundation
import HeadroomKit

/// A run as it's synced: `RunDigest`, before a reader knows which Mac sent it.
public typealias RunSummaryPayload = RunDigest

/// Builds a Mac's run summaries from its folded runs.
public enum RunSummaryBuilder {
    public static let maxRuns = 8
    /// Finished runs sync this long after they end; readers drop them after it too.
    public static let finishedWindow: TimeInterval = 86400

    /// Live runs first (most pressing first), then those finished in the last day (newest
    /// first), at most `maxRuns`. Hidden runs never go. Nil when there are none, so the device
    /// payload stays as it was. `includeQuestion` sends a pending question's wording, and only
    /// counts with `includeNames`.
    public static func summaries(_ runs: [TaskRun], includeNames: Bool, includeQuestion: Bool = false, now: Date) -> [RunSummaryPayload]? {
        let runs = runs.filter { !$0.hidden }
        let live = runs.sortedForDisplay().filter { !$0.isSettled && $0.isActive(now: now) }
        let finished = runs.filter { $0.isSettled && now.timeIntervalSince($0.updatedAt) < finishedWindow }
            .sorted { ($0.updatedAt, $1.id) > ($1.updatedAt, $0.id) }
        let chosen = (live + finished).prefix(maxRuns), presenter = RunsPresenter(now: now)
        return chosen.isEmpty ? nil : chosen.map { presenter.digest($0, id: hashedID($0.id), names: includeNames, question: includeQuestion) }
    }

    /// The first 16 hex digits of SHA-256 over the run ID.
    public static func hashedID(_ id: String) -> String {
        SHA256.hash(data: Data(("headroom-run:" + id).utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
    }
}

extension RunDigest {
    /// Whether a change from `old` (the same run) is one readers should hear about within a
    /// minute: it finished, failed, needs input, hit a limit, went quiet, was given up on, or
    /// names were switched. Anything else is progress.
    func sameState(as old: RunDigest) -> Bool {
        id == old.id && state == old.state && waitReason == old.waitReason && stale == old.stale && warning == old.warning
            && includesNames == old.includesNames && abandoned == old.abandoned && question == old.question && left == old.left
    }
}

/// Holds run summaries back so the device record isn't rewritten on every tick: a state change
/// (a run started, finished, failed, needs input, hit a limit) goes out at most once a minute,
/// progress alone at most every 5 minutes. Turning task names off goes out at once. Runs are
/// matched by ID, so two live runs swapping places is not a change.
public struct RunPublishGate: Sendable {
    public static let stateInterval: TimeInterval = 60
    public static let progressInterval: TimeInterval = 300

    public private(set) var published: [RunSummaryPayload]?
    public private(set) var lastWrite = Date.distantPast

    public init() {}

    /// The runs to put in the device payload now, and, when a newer version is being held back,
    /// how long until it may go.
    public mutating func pass(_ fresh: [RunSummaryPayload]?, now: Date,
                              force: Bool = false) -> (runs: [RunSummaryPayload]?, retryAfter: TimeInterval?) {
        guard fresh != published else { return (published, nil) }
        let old = published ?? [], new = fresh ?? []
        let namesRemoved = old.contains(where: \.includesNames) && !new.contains(where: \.includesNames)
        let interval = Self.stateChanged(from: old, to: new) ? Self.stateInterval : Self.progressInterval
        let elapsed = now.timeIntervalSince(lastWrite)
        if force || namesRemoved || elapsed >= interval {
            published = fresh
            lastWrite = now
            return (fresh, nil)
        }
        return (published, interval - elapsed)
    }

    /// A run came or went, or one changed state; order alone is not a change.
    static func stateChanged(from old: [RunSummaryPayload], to new: [RunSummaryPayload]) -> Bool {
        let before = Dictionary(old.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        guard Set(before.keys) == Set(new.map(\.id)) else { return true }
        return new.contains { n in before[n.id].map { !n.sameState(as: $0) } ?? true }
    }

    /// Picks up what is already in iCloud, so a relaunch doesn't count as a change.
    public mutating func seed(_ runs: [RunSummaryPayload]?, at: Date) {
        published = runs
        lastWrite = at
    }
}
