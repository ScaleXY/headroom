import Foundation

/// Folds task events into runs: a pure function of the events, the clock, the stale and abandon
/// thresholds and the token calibration.
///
/// Leaf states, in order of precedence:
/// 1. A declared terminal state (done, failed, skipped, cancelled) wins over liveness. A new
///    attempt, or a `start`, after it reopens the task and counts a retry.
/// 2. Any active attempt makes the leaf `running`, unless a wait declared after that attempt
///    started holds. A wait is cleared by a later `start` or `progress`, or by later activity on
///    the task's attempts; a wait an agent or a person declared only by activity a minute after it
///    (the call that declared it shows up as activity of its own).
/// 3. With every attempt ended and nothing declared since: the last attempt's `error` gives
///    `failed`, `interrupted` gives `parked` (cut short: the session ended, or the agent was silent
///    for `abandonAfter`), anything else `done`; all three flagged unconfirmed.
/// 4. Otherwise the declared mark: planned, running (`start`, `progress`) or waiting. A task the
///    orchestrator was doing itself is `parked` once the session has ended or gone silent.
///
/// Parents are always derived from their children (a terminal op on a parent closes its open
/// descendants instead). A parent weighs what its counted children weigh together, unless an
/// effort was declared for it. An agent nobody tagged gets an implicit `~` task under the task its
/// spawning attempt works on; once there is a plan such helpers are shown but never count, so they
/// can't dilute it. In a run with no plan the agents are the plan, and an agent that spawned others
/// counts as one unit beside them. A `session` attempt is the orchestrator itself: it adds activity
/// to the run, and its tokens and working time go to the tasks it is doing itself (running, with no
/// agent on them), split by effort.
///
/// The plan is what an agent or a person declared; failing that, the harness's own plan list
/// (`plan.mirror`), one task per item under `~plan/`, until anything is declared. Agents seen before
/// the first declaration keep counting, grouped under `~earlier` beside the plan, so declaring late
/// doesn't throw away what they did. A tag naming a task the plan doesn't have makes a helper
/// under the deepest task it does have.
///
/// `progress.done` is closed work with a confirmed outcome, plus the steps or fraction agents
/// reported on open tasks. `progress.estimate` is the best guess: it adds agents that ended without
/// a word (inferred done) and partial credit for running tasks from, in order of trust, reported
/// progress, tokens against the calibrated tokens per effort unit, and working time against what
/// the run's finished tasks took per unit of effort, capped at `maxGuess`.
public enum TaskFold {
    /// How soon after a failure that says it's going another way the next task added is taken as
    /// its replacement.
    public static let pivotWindow: TimeInterval = 120

    /// A failure reason that says the agent is working around it ("…, doing X instead").
    public static func pivots(_ reason: String?) -> Bool {
        guard let r = reason?.lowercased() else { return false }
        return ["instead", "workaround", "work around", "worked around", "fallback", "fall back", "falling back", "alternative",
                "switching to", "switched to", "rather than", "replaced by", "replacing it", "pivot"].contains { r.contains($0) }
    }

    public static let defaultStaleAfter: TimeInterval = 15 * 60
    /// With no activity for this long an agent counts as cut short, and the run as stopped (left,
    /// unless its turn ended cleanly: then it waits `leftAfterTurn`).
    public static let defaultAbandonAfter: TimeInterval = 2 * 3600
    /// A turn that ended with work open is the person's move for this long; then the run is left.
    public static let leftAfterTurn: TimeInterval = 12 * 3600
    /// The group holding the jobs a session finished before the one it is on.
    public static let sessionID = "~session"
    public static let sessionTitle = "This session"
    /// A title declared this soon before a new job's first task names that job.
    static let jobTitleGrace: TimeInterval = 120
    /// How much working time the forecast's recent rate looks back over.
    public static let forecastWindow: TimeInterval = 45 * 60
    /// Activity closer together than this is one stretch of work.
    public static let workingGap: TimeInterval = 5 * 60
    /// How much working time the recent token rate looks back over…
    public static let recentWindow: TimeInterval = 30 * 60
    /// …and never further back than this on the clock.
    public static let recentLookback: TimeInterval = 3 * 3600
    /// An agent's or a person's own wait isn't cleared by activity sooner than this after it.
    public static let waitGrace: TimeInterval = 60
    /// Partial credit for a running task never goes past this without a report saying so.
    public static let maxGuess = 0.9
    /// A run that isn't finished never reads as all done.
    static let openCap = 0.99
    /// The group holding agents that worked before anything was declared.
    public static let earlierID = "~earlier"
    public static let earlierTitle = "Earlier work"
    /// Mirrored plan items: `~plan/<item id made path-safe>`. Never created as a node of its own.
    public static let planPrefix = "~plan/"

    /// Every run in `events`, most recently updated first. Events apply in timestamp order, ties in
    /// the order given (pass the journal before the observed file).
    public static func fold(_ events: [TaskEvent], now: Date, staleAfter: TimeInterval = defaultStaleAfter,
                            tokensPerEffortUnit: Double? = nil, abandonAfter: TimeInterval = defaultAbandonAfter) -> [TaskRun] {
        Dictionary(grouping: events, by: \.run).map { run, events in
            let ordered = events.ordered(by: \.at)
            var builder = RunBuilder(id: run, at: ordered[0].at, abandonAfter: abandonAfter)
            for e in ordered { builder.apply(e) }
            return builder.result(now: now, staleAfter: staleAfter, tokensPerEffort: tokensPerEffortUnit)
        }.sorted { ($0.updatedAt, $1.id) > ($1.updatedAt, $0.id) }
    }

    /// Folds twice: first to learn tokens per effort unit from the finished leaves, then with it.
    public static func foldCalibrated(_ events: [TaskEvent], now: Date, staleAfter: TimeInterval = defaultStaleAfter,
                                      abandonAfter: TimeInterval = defaultAbandonAfter) -> [TaskRun] {
        let first = fold(events, now: now, staleAfter: staleAfter, abandonAfter: abandonAfter)
        guard let learned = tokensPerEffortUnit(first) else { return first }
        return fold(events, now: now, staleAfter: staleAfter, tokensPerEffortUnit: learned, abandonAfter: abandonAfter)
    }

    /// Median of tokens ÷ effort over done leaves that spent tokens.
    public static func tokensPerEffortUnit(_ runs: [TaskRun]) -> Double? {
        rate(runs.flatMap(\.nodes)) { Double($0.tokens) }
    }

    /// The median of `amount` per unit of effort, over the done leaves that have any.
    static func rate(_ nodes: [TaskNode], _ amount: (TaskNode) -> Double) -> Double? {
        median(nodes.filter { $0.leaf && $0.counted && $0.state == .done && amount($0) > 0 && $0.effort > 0 }.map { amount($0) / $0.effort })
    }

    static func median(_ values: [Double]) -> Double? {
        let v = values.sorted(), mid = v.count / 2
        guard !v.isEmpty else { return nil }
        return v.count % 2 == 1 ? v[mid] : (v[mid - 1] + v[mid]) / 2
    }
}

/// Sets of time, as sorted stretches.
extension RangeSet<Date> {
    /// Seconds in all.
    var seconds: Double { ranges.reduce(0) { $0 + $1.seconds } }

    func clipped(from: Date, to: Date) -> Self { intersection(RangeSet(from..<Swift.max(from, to))) }

    /// The last `seconds` of this time: when they began, and how many there were.
    func last(_ seconds: Double) -> (from: Date, seconds: Double) {
        var need = seconds, got = 0.0
        for r in ranges.reversed() {
            if r.seconds >= need { return (r.upperBound.addingTimeInterval(-need), got + need) }
            got += r.seconds
            need -= r.seconds
        }
        return (ranges.first?.lowerBound ?? .distantFuture, got)
    }
}

extension Range<Date> {
    var seconds: Double { upperBound.timeIntervalSince(lowerBound) }
}

extension [Range<Date>] {
    /// Activity at `t`: extends the last stretch when within `TaskFold.workingGap` of its end, else
    /// starts a new one. A time before the last end is inside work already seen.
    mutating func mark(_ t: Date) {
        guard let last, t.timeIntervalSince(last.upperBound) <= TaskFold.workingGap else { return append(t..<t) }
        if t > last.upperBound { self[count - 1] = last.lowerBound..<t }
    }
}

extension Sequence {
    /// Lowest `key` first, ties in the order they came.
    public func ordered(by key: (Element) -> some Comparable) -> [Element] {
        let all = Array(self), keys = all.map(key)
        return all.indices.sorted { (keys[$0], $0) < (keys[$1], $1) }.map { all[$0] }
    }

    func sum<T: AdditiveArithmetic>(_ value: (Element) -> T) -> T { reduce(.zero) { $0 + value($1) } }
}
