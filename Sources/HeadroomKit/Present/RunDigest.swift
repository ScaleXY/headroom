import Foundation

// Runs as Macs sync them, and as the iPhone, iPad and Watch know them. They ride along in
// `DevicePayload.runs`: an optional field, so it needs no CloudKit schema change, older readers
// skip it and older payloads simply lack it. By default only structure and state sync. Run titles
// (including harness session titles) and row titles sync only when the Mac's "Include task names"
// is on; question wording also requires sharing questions. Project names, repos, branches, notes,
// failure reasons, evidence, the host app and working folders stay on the Mac. Hidden runs never
// sync. Every field added since runs first synced is `Omitted`, so a run with nothing new writes
// the same bytes as before.

extension TaskState: Unsettable { public static var unset: Self { .planned } }
extension TaskRunState: Unsettable { public static var unset: Self { .running } }
extension TaskImportance: Unsettable { public static var unset: Self { .normal } }
extension TaskProgress: Unsettable { public static var unset: Self { .zero } }
extension TaskMustHaves: Unsettable { public static var unset: Self { Self(done: 0, total: 0) } }
extension TaskTimeSplit: Unsettable { public static var unset: Self { .zero } }

/// A run's work counted by state: a declared plan's leaves, or every agent of an observed run
/// (the compacted ones as done). The finished share is what the observed headline counts.
public struct RunCounts: Unsettable, Sendable {
    @Lenient public var running = 0
    @Lenient public var needsInput = 0
    /// Waiting on a limit or on another task.
    @Lenient public var waiting = 0
    /// Failed, or finished with failures.
    @Lenient public var failed = 0
    /// Done, skipped or cancelled.
    @Lenient public var done = 0
    /// Planned, or paused with work left.
    @Lenient public var planned = 0

    public static let unset = RunCounts()
    public var total: Int { running + needsInput + waiting + failed + done + planned }
    public var finished: Int { failed + done }

    public static func of(_ r: TaskRun) -> RunCounts {
        var c = RunCounts()
        // A declared plan counts what the Mac's card counts: leaves that count toward the run.
        for n in r.nodes where !r.hasDeclaredTasks || (n.leaf && n.counted) {
            switch n.state {
            case .running: c.running += 1
            case .waiting where n.waitReason == .input: c.needsInput += 1
            case .waiting: c.waiting += 1
            case .failed, .partial: c.failed += 1
            case .done, .skipped, .cancelled: c.done += 1
            case .planned, .parked: c.planned += 1
            }
        }
        if !r.hasDeclaredTasks { c.done += r.finishedEarlier ?? 0 }
        return c
    }

    /// "3 running · 1 needs input · 12 done": every state with work in it.
    public var line: String {
        [(running, "running"), (needsInput, "needs input"), (waiting, "waiting"), (failed, "failed"), (done, "done"), (planned, "planned")]
            .filter { $0.0 > 0 }.map { "\($0.0) \($0.1)" }.joined(separator: " · ")
    }
}

/// One run: what its Mac synced and, on a reader, which Mac that is and whether it's still around.
public struct RunDigest: Codable, Sendable, Hashable, Identifiable {
    /// One of the run's most pressing rows, synced only when the Mac includes task names.
    public struct Row: Codable, Sendable, Hashable {
        public var title: String
        @Lenient public var state: TaskState
        @Omitted public var waitReason: TaskWaitReason? = nil
        @Lenient public var stale = false
        /// 0…`RunsPresenter.maxDepth`, as the Mac shows it.
        @Lenient public var depth = 0
        /// Declared steps, or finished of the work rolled into this row.
        @Omitted public var steps: TaskSteps? = nil
        @Lenient public var importance = TaskImportance.normal
        /// Doesn't count toward the run.
        @Lenient public var quiet = false
        /// When it started, finished and last moved, and how far along it is (0…1, to two places):
        /// what a run page's lanes draw. Older Macs leave them empty.
        @Omitted public var startedAt: Date? = nil
        @Omitted public var endedAt: Date? = nil
        @Omitted public var lastActivityAt: Date? = nil
        @Omitted public var estimate: Double? = nil

        enum CodingKeys: String, CodingKey {
            case title, state, waitReason, stale, depth, steps, importance, quiet, startedAt = "a", endedAt = "e", lastActivityAt = "t",
                estimate = "p"
        }
    }

    /// One block of the task map: a counted leaf (or a few, when the plan is long), in short keys.
    /// Structure only: no title.
    public struct Segment: Codable, Sendable, Hashable {
        /// Share of the run, to three places; a card's weights sum to 1.
        @Lenient public var weight: Double
        /// How far along, 0…1, to two places.
        @Lenient public var fill: Double
        @Lenient public var state: TaskState
        /// Only while waiting.
        @Omitted public var waitReason: TaskWaitReason? = nil
        @Omitted public var stale = false
        @Omitted public var importance = TaskImportance.normal

        enum CodingKeys: String, CodingKey { case weight = "w", fill = "f", state = "s", waitReason = "r", stale = "q", importance = "i" }
    }

    /// The question a run waits on. Synced only when the Mac shares task names and question wording.
    public struct Question: Codable, Sendable, Hashable {
        public var text: String
        @Omitted public var options: [String] = []
        /// The title of the task asking; nil when the orchestrator asked.
        @Omitted public var asker: String? = nil
    }

    /// What a finished run's receipt is built from. Model names and numbers only.
    public struct Receipt: Codable, Sendable, Hashable {
        /// Start to finish.
        @Lenient public var seconds: Double
        /// Tokens by model, for pricing on the reader.
        @Omitted public var tokensByModel: [String: Int64] = [:]
        @Omitted public var time = TaskTimeSplit.zero
        /// Failed tasks that were optional.
        @Omitted public var optionalFailed = 0
        /// Tasks added, or efforts changed, after the run started.
        @Omitted public var scopeChanges = 0
        @Omitted public var retries = 0

        enum CodingKeys: String, CodingKey { case seconds, tokensByModel = "models", time, optionalFailed, scopeChanges, retries }
    }

    /// A hash of the harness's session ID: stable across updates, and says nothing about the
    /// session. On a reader the Mac's device ID comes before it, so it's unique across Macs.
    public var id: String
    /// The Mac's computer name, on a reader.
    public var mac = ""
    @Omitted public var harness: String? = nil
    @Lenient public var state: TaskRunState
    @Omitted public var waitReason: TaskWaitReason? = nil
    @Lenient public var stale = false
    @Lenient public var progress = TaskProgress.zero
    @Lenient public var mustHaves = TaskMustHaves.unset
    /// Seconds to finish as the Mac's last fold had it; kept for readers from before `finishAt`.
    @Omitted public var etaSeconds: Double? = nil
    @Lenient public var tokens: Int64 = 0
    /// The limit warning, which names only the provider and times.
    @Omitted public var warning: String? = nil
    @Lenient public var hasDeclaredTasks: Bool
    @Lenient public var startedAt: Date
    public var updatedAt: Date
    @Lenient public var counts = RunCounts()
    /// The run's title (the agent's, else the session's own); nil unless the Mac includes task
    /// names, and never the project or repo.
    @Omitted public var title: String? = nil
    /// The most pressing rows, at most `RunsPresenter.syncedRows`; nil unless the Mac includes task names.
    @Omitted public var rows: [Row]? = nil
    /// Sent with the rows: how many more there were, and the finished ones folded into "N finished".
    @Omitted public var moreRows: Int? = nil
    @Omitted public var finishedRows: Int? = nil
    /// Finished agents compacted away on the Mac.
    @Omitted public var finishedEarlier: Int? = nil
    /// When the Mac was last heard from, set when it went quiet (asleep, quit, or no heartbeat)
    /// with this run still live: nobody knows how it's going since.
    public var lastSeen: Date? = nil

    // From the second pass on task tracking. Older Macs leave every one of these empty.

    /// The task map, in plan order, at most `maxSegments` blocks.
    @Omitted public var segments: [Segment] = []
    /// The forecast finish, and its range, as clock times (not seconds from the last event)
    /// rounded to the minute.
    @Omitted public var finishAt: Date? = nil
    @Omitted public var finishLow: Date? = nil
    @Omitted public var finishHigh: Date? = nil
    /// Seconds of work so far (waits on a person or a limit left out).
    @Omitted public var workingSeconds: Double? = nil
    /// The plan comes from the harness's own plan list.
    @Omitted public var mirrored = false
    /// A person gave up on the run.
    @Omitted public var abandoned = false
    /// How the run sits against its provider's 5-hour window, while live.
    @Omitted public var limit: TaskLimitOutlook? = nil
    /// Finished runs only.
    @Omitted public var receipt: Receipt? = nil
    /// What the receipt's tokens cost, in dollars, when the reader could price them.
    public var cost: Double? = nil
    /// What the run asks, while it needs input and the Mac shares the wording.
    @Omitted public var question: Question? = nil
    /// When the Mac's user last touched it; sent while a run waits on input.
    public var macActiveAt: Date? = nil

    // From the run lifecycle. Older Macs leave them empty: their stopped runs read as your turn.
    // `state` stays `stopped` for both, so an older reader still reads stopped.

    /// Stopped and settled (`TaskRun.left`).
    @Omitted public var left = false
    /// Seconds of work in the turn that ended, while it's the person's turn.
    @Omitted public var turnSeconds: Double? = nil

    /// What syncs: everything but what the reader fills in (the Mac, when it was last seen or used, the cost).
    enum CodingKeys: String, CodingKey {
        case id, harness, state, waitReason, stale, progress, mustHaves, etaSeconds, tokens, warning = "limitWarning", hasDeclaredTasks, startedAt,
            updatedAt
        case counts, title, rows, moreRows, finishedRows, finishedEarlier, segments, finishAt, finishLow, finishHigh, workingSeconds = "working"
        case mirrored, abandoned, limit, receipt, question, left, turnSeconds = "turn"
    }

    public static let maxSegments = 24

    /// Unfinished, on a Mac that's still heard from.
    public var isLive: Bool { !isSettled && lastSeen == nil }
    public var needsInput: Bool { isLive && state == .waiting && waitReason == .input }
    /// Finished, closed or left.
    public var isSettled: Bool { state.isTerminal || abandoned || left }
    /// The agent ended its turn with work open, on a Mac still heard from: the person moves next.
    public var yourTurn: Bool { state == .stopped && lastSeen == nil && !abandoned && !left }
    /// A turn that did enough work to say so ended (`RunWords.alertTurnEnded`).
    public var turnWorthTelling: Bool { yourTurn && (turnSeconds ?? 0) >= RunsPresenter.turnAlertWork }
    public var includesNames: Bool { rows != nil }
    /// There's a plan to measure against: the agent's, or the session's own list.
    var planned: Bool { hasDeclaredTasks || mirrored }
    public var attention: TaskAttention { left ? .done : TaskAttention(run: state, waitReason: waitReason, stale: stale) }

    /// As readers present what a Mac sent, from the Mac named `mac`; `lastSeen` when that Mac went
    /// quiet, `activeAt` when its user last touched it. What doesn't go with the run's state is
    /// dropped, and what a payload could overstate is held to its limits.
    public func digest(deviceID: String, mac: String, lastSeen: Date?, activeAt: Date? = nil) -> RunDigest {
        func share(_ x: Double) -> Double { min(max(x, 0), 1) }
        var d = self
        d.id = deviceID + ":" + id; d.mac = mac; d.macActiveAt = activeAt
        if startedAt == .unset { d.startedAt = updatedAt }
        if isSettled { d.limit = nil } else { d.lastSeen = lastSeen; d.receipt = nil }
        if state != .waiting || waitReason != .input { d.question = nil }
        if state != .stopped || left { d.turnSeconds = nil }
        d.segments = segments.prefix(Self.maxSegments).map { s in
            var s = s
            s.weight = share(s.weight); s.fill = share(s.fill)
            return s
        }
        d.rows = rows?.map { row in
            var row = row
            row.depth = min(row.depth, RunsPresenter.maxDepth); row.estimate = row.estimate.map(share)
            return row
        }
        d.question?.text = String(question?.text.prefix(TaskQuestion.maxLength) ?? "")
        d.receipt?.seconds = max(0, receipt?.seconds ?? 0)
        return d
    }
}
