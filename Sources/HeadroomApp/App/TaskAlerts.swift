import Foundation
import HeadroomKit

/// Decides which task-run notifications are due: each once per episode, an episode being a
/// stretch in which the condition holds (a run needing input, an agent's turn ended after real
/// work, a critical task failed, a run gone quiet, a run finished). What already held at launch is
/// taken as seen, so a restart never repeats one. Hidden runs never alert; a closed run doesn't
/// "finish", and a session that simply ends (a left run) says nothing.
struct TaskAlerts {
    struct Alert: Equatable, Sendable {
        var kind: TaskNotificationKind
        /// One per episode: what the delivered ledger remembers.
        var id: String
        /// The notification's identifier: a later alert with the same one replaces it on screen.
        var request: String
        var run: String
        var title: String
        var body: String
        var sound: Bool
        /// The app can bring the run's session forward ("Open Session").
        var openable: Bool
    }

    /// What can hold of a run; an episode starts when one that didn't hold does.
    private enum Condition: Hashable {
        /// `turn`: the agent's turn ended with work open and the session still there.
        case input, turn, stale, finished
        case failedCritical(String)
    }

    /// Another prompt from the same run this soon replaces the last one, without a sound.
    private static let repeatWindow: TimeInterval = 120
    /// A run that finishes (or stops) again this soon with the same outcome isn't news.
    private static let againWindow: TimeInterval = 30 * 60

    private var held: [String: Set<Condition>]?
    /// When each run last asked, stopped or finished (and how), by kind and run.
    private var last: [String: (at: Date, outcome: TaskRunState?)] = [:]

    /// The alerts that became due, for the kinds `enabled` allows. Episodes of disabled kinds are
    /// still tracked, so turning one on later doesn't fire for something old. `quietAfter` is the
    /// threshold the fold used for `stale`, for the alert's wording.
    mutating func evaluate(_ runs: [TaskRun], now: Date, quietAfter: TimeInterval = TaskFold.defaultStaleAfter,
                           enabled: (TaskNotificationKind) -> Bool) -> [Alert] {
        let current = Dictionary(runs.filter { $0.isActive(now: now) }.map { ($0.id, Self.conditions($0)) }, uniquingKeysWith: { a, _ in a })
        let previous = held
        held = current
        // Forget runs gone from view once their windows have passed.
        last = last.filter { now.timeIntervalSince($0.value.at) < Self.againWindow }
        guard let previous else { return [] }
        var out: [Alert] = []
        for r in runs where !r.hidden {
            guard let started = current[r.id]?.subtracting(previous[r.id] ?? []), !started.isEmpty else { continue }
            let name = RunsPresenter(now: now).label(r)
            func alert(_ kind: TaskNotificationKind, _ event: String, request: String? = nil, _ title: String, _ body: String, sound: Bool = false) {
                let id = "task.\(event).\(Int(r.updatedAt.timeIntervalSince1970))"
                out.append(Alert(kind: kind, id: id, request: request ?? id, run: r.id, title: title, body: body, sound: sound,
                                 openable: r.host != nil || r.cwd != nil))
            }
            /// Whether the run did this within `window`, with the same outcome.
            func recently(_ kind: TaskNotificationKind, _ outcome: TaskRunState? = nil, within window: TimeInterval) -> Bool {
                last[kind.rawValue + r.id].map { now.timeIntervalSince($0.at) < window && $0.outcome == outcome } ?? false
            }
            func note(_ kind: TaskNotificationKind, _ outcome: TaskRunState? = nil) { last[kind.rawValue + r.id] = (now, outcome) }
            if started.contains(.input) {
                // Permission prompts come in bursts: one notification per run, sounding once.
                alert(.needsInput, "input.\(r.id)", request: "task.input.\(r.id)", RunWords.alertNeedsInput(name), Self.question(r),
                      sound: !recently(.needsInput, within: Self.repeatWindow))
                note(.needsInput)
            }
            for node in r.nodes.sorted(by: { $0.id < $1.id }) where started.contains(.failedCritical(node.id)) {
                alert(.criticalFailed, "critical.\(r.id).\(node.id)", RunWords.alertCriticalFailed(name), node.title)
            }
            // A session's own plan list is tracked for every session that keeps one: only the ones
            // with real work behind them (the ones the Runs tab lists on their own) say when they go
            // quiet, stop or finish.
            guard RunsPresenter.worthWatching(r) else { continue }
            if started.contains(.stale) {
                alert(.stale, "stale.\(r.id)", RunWords.alertQuiet(name), "No agent activity for \(Self.span(quietAfter)).")
            }
            let (done, total, words) = Self.counts(r)
            let progress = "\(done) of \(words) done."
            // Only a turn that did real work is news; a quick reply, or a session ending, isn't.
            if started.contains(.turn), let worked = r.turnSeconds, worked >= RunsPresenter.turnAlertWork,
               !recently(.stopped, within: Self.againWindow) {
                note(.stopped)
                alert(.stopped, "stopped.\(r.id)", RunWords.alertTurnEnded(name, after: RunsPresenter.duration(worked)), progress)
            }
            if started.contains(.finished), !r.abandoned, !recently(.finished, r.state, within: Self.againWindow) {
                note(.finished, r.state)
                let (title, body) = switch r.state {
                case .done: (RunWords.alertFinished(name), total == 0 ? "Everything is done." : "\(words) done.")
                case .partial: (RunWords.alertPartial(name), progress)
                default: (RunWords.alertFailed(name), "A critical task failed. \(progress)")
                }
                alert(.finished, "finished.\(r.id)", title, body)
            }
        }
        return out.filter { enabled($0.kind) }
    }

    private static func conditions(_ r: TaskRun) -> Set<Condition> {
        var out = Set(r.nodes.filter { $0.importance == .critical && $0.state == .failed && $0.replacedBy == nil }.map { Condition.failedCritical($0.id) })
        if r.needsInput || (!r.state.isTerminal && r.nodes.contains { $0.state == .waiting && $0.waitReason == .input }) { out.insert(.input) }
        if r.yourTurn { out.insert(.turn) }
        if r.stale { out.insert(.stale) }
        if r.state.isTerminal { out.insert(.finished) }
        return out
    }

    /// What the run is asking, in its own words when known.
    static func question(_ r: TaskRun) -> String {
        if let q = r.question?.text.trimmingCharacters(in: .whitespacesAndNewlines), !q.isEmpty { return q }
        let waiting = r.nodes.first { $0.state == .waiting && $0.waitReason == .input }
        if let note = waiting?.waitNote?.trimmingCharacters(in: .whitespacesAndNewlines), !note.isEmpty { return note }
        return waiting.map { "\($0.title) is waiting for your answer." } ?? "An agent is waiting for your answer."
    }

    /// Done leaves, counted ones and those with their unit ("5 tasks"); compacted leaves were done.
    private static func counts(_ r: TaskRun) -> (done: Int, total: Int, words: String) {
        let leaves = r.nodes.filter { $0.leaf && $0.counted }, earlier = r.finishedEarlier ?? 0
        let total = leaves.count + earlier
        return (leaves.filter { $0.state == .done }.count + earlier, total, "\(total) \(r.hasDeclaredTasks ? "task" : "agent")\(total == 1 ? "" : "s")")
    }

    /// "15 minutes", "an hour", "2 hours".
    static func span(_ seconds: TimeInterval) -> String {
        let minutes = max(1, Int((seconds / 60).rounded()))
        guard minutes >= 60, minutes % 60 == 0 else { return "\(minutes) minute\(minutes == 1 ? "" : "s")" }
        return minutes == 60 ? "an hour" : "\(minutes / 60) hours"
    }
}
