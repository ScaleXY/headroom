import Foundation

// Runs as the iPhone, iPad and Watch know them: what a Mac synced (structure and state, names only
// when the Mac shares them), turned into the same cards and words the Mac's Runs tab uses.

/// A run's work counted by state: a declared plan's leaves, or every agent of an observed run
/// (the compacted ones as done). The finished share is what the observed headline counts.
public struct RunCounts: Codable, Sendable, Hashable {
    public var running: Int
    public var needsInput: Int
    /// Waiting on a limit or on another task.
    public var waiting: Int
    /// Failed, or finished with failures.
    public var failed: Int
    /// Done, skipped or cancelled.
    public var done: Int
    /// Planned, or paused with work left.
    public var planned: Int

    public init(running: Int = 0, needsInput: Int = 0, waiting: Int = 0, failed: Int = 0, done: Int = 0, planned: Int = 0) {
        self.running = running; self.needsInput = needsInput; self.waiting = waiting; self.failed = failed; self.done = done; self.planned = planned
    }

    /// Missing counts read as zero, so a newer or older writer never drops the run.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func n(_ k: CodingKeys) -> Int { max(0, ((try? c.decodeIfPresent(Int.self, forKey: k)) ?? nil) ?? 0) }
        self.init(running: n(.running), needsInput: n(.needsInput), waiting: n(.waiting), failed: n(.failed), done: n(.done), planned: n(.planned))
    }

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

/// One run as a reader knows it: what its Mac synced, and whether that Mac is still around.
public struct RunDigest: Sendable, Hashable, Identifiable {
    /// One of the run's most pressing rows, synced only when the Mac includes task names.
    public struct Row: Sendable, Hashable {
        public var title: String
        public var state: TaskState
        public var waitReason: TaskWaitReason?
        public var stale: Bool
        /// 0…2, as the Mac shows it.
        public var depth: Int
        /// Declared steps, or finished of the work rolled into this row.
        public var steps: TaskSteps?
        public var importance: TaskImportance
        /// Doesn't count toward the run.
        public var quiet: Bool
        /// When it started, finished and last moved, and how far along it is: what a run page's
        /// lanes draw. Older Macs leave them empty.
        public var startedAt: Date?
        public var endedAt: Date?
        public var lastActivityAt: Date?
        public var estimate: Double?

        public init(title: String, state: TaskState, waitReason: TaskWaitReason? = nil, stale: Bool = false, depth: Int = 0, steps: TaskSteps? = nil,
                    importance: TaskImportance = .normal, quiet: Bool = false, startedAt: Date? = nil, endedAt: Date? = nil,
                    lastActivityAt: Date? = nil, estimate: Double? = nil) {
            self.title = title; self.state = state; self.waitReason = waitReason; self.stale = stale; self.depth = depth; self.steps = steps
            self.importance = importance; self.quiet = quiet
            self.startedAt = startedAt; self.endedAt = endedAt; self.lastActivityAt = lastActivityAt; self.estimate = estimate
        }
    }

    /// One block of the task map: a counted leaf (or a few, when the plan is long). Structure only.
    public struct Segment: Sendable, Hashable {
        /// Share of the run; a card's weights sum to 1.
        public var weight: Double
        /// How far along, 0…1.
        public var fill: Double
        public var state: TaskState
        public var waitReason: TaskWaitReason?
        public var stale: Bool
        public var importance: TaskImportance

        public init(weight: Double, fill: Double, state: TaskState, waitReason: TaskWaitReason? = nil, stale: Bool = false,
                    importance: TaskImportance = .normal) {
            self.weight = weight; self.fill = fill; self.state = state; self.waitReason = waitReason; self.stale = stale; self.importance = importance
        }
    }

    /// The question a run waits on. Synced only when the Mac shares task names and question wording.
    public struct Question: Sendable, Hashable {
        public var text: String
        public var options: [String]
        /// The title of the task asking; nil when the orchestrator asked.
        public var asker: String?

        public init(text: String, options: [String] = [], asker: String? = nil) { self.text = text; self.options = options; self.asker = asker }
    }

    /// What a finished run's receipt is built from.
    public struct Receipt: Sendable, Hashable {
        /// Start to finish.
        public var seconds: Double
        /// Tokens by model, for pricing.
        public var tokensByModel: [String: Int64]
        public var time: TaskTimeSplit
        /// Failed tasks that were optional.
        public var optionalFailed: Int
        /// Tasks added, or efforts changed, after the run started.
        public var scopeChanges: Int
        public var retries: Int

        public init(seconds: Double, tokensByModel: [String: Int64] = [:], time: TaskTimeSplit = .zero, optionalFailed: Int = 0, scopeChanges: Int = 0,
                    retries: Int = 0) {
            self.seconds = seconds; self.tokensByModel = tokensByModel; self.time = time; self.optionalFailed = optionalFailed
            self.scopeChanges = scopeChanges; self.retries = retries
        }
    }

    /// The Mac's device ID and the run's hashed ID: unique across Macs.
    public var id: String
    /// The Mac's computer name.
    public var mac: String
    public var harness: String?
    public var state: TaskRunState
    public var waitReason: TaskWaitReason?
    public var stale: Bool
    public var progress: TaskProgress
    public var mustHaves: TaskMustHaves
    public var etaSeconds: Double?
    public var tokens: Int64
    /// The limit warning, which names only the provider and times.
    public var warning: String?
    public var hasDeclaredTasks: Bool
    public var startedAt: Date
    public var updatedAt: Date
    public var counts: RunCounts
    /// The run's title (the agent's, else the session's own); nil unless the Mac includes task
    /// names, and never the project or repo.
    public var title: String?
    /// The most pressing rows; nil unless the Mac includes task names.
    public var rows: [Row]?
    /// Rows past the ones synced.
    public var moreRows: Int
    /// Finished rows the Mac folds into "N finished".
    public var finishedRows: Int
    /// Finished agents compacted away on the Mac.
    public var finishedEarlier: Int
    /// When the Mac was last heard from, set when it went quiet (asleep, quit, or no heartbeat)
    /// with this run still live: nobody knows how it's going since.
    public var lastSeen: Date?

    // From the second pass on task tracking. Older Macs leave every one of these empty.

    /// The task map, in plan order.
    public var segments: [Segment] = []
    /// The forecast finish, and its range, as clock times (not seconds from the last event).
    public var finishAt: Date?
    public var finishLow: Date?
    public var finishHigh: Date?
    /// Seconds of work so far (waits on a person or a limit left out).
    public var workingSeconds: Double?
    /// The plan comes from the harness's own plan list.
    public var mirrored = false
    /// A person gave up on the run.
    public var abandoned = false
    /// How the run sits against its provider's 5-hour window, while live.
    public var limit: TaskLimitOutlook?
    /// Finished runs only.
    public var receipt: Receipt?
    /// What the receipt's tokens cost, in dollars, when the reader could price them.
    public var cost: Double?
    /// What the run asks, while it needs input and the Mac shares the wording.
    public var question: Question?
    /// When the Mac's user last touched it; sent while a run waits on input.
    public var macActiveAt: Date?

    // From the run lifecycle. Older Macs leave them empty: their stopped runs read as your turn.

    /// Stopped and settled (`TaskRun.left`).
    public var left = false
    /// Seconds of work in the turn that ended, while it's the person's turn.
    public var turnSeconds: Double?

    public init(id: String, mac: String, harness: String? = nil, state: TaskRunState, waitReason: TaskWaitReason? = nil, stale: Bool = false,
                progress: TaskProgress = .zero, mustHaves: TaskMustHaves = TaskMustHaves(done: 0, total: 0), etaSeconds: Double? = nil, tokens: Int64 = 0,
                warning: String? = nil, hasDeclaredTasks: Bool, startedAt: Date, updatedAt: Date, counts: RunCounts = RunCounts(), title: String? = nil,
                rows: [Row]? = nil, moreRows: Int = 0, finishedRows: Int = 0, finishedEarlier: Int = 0, lastSeen: Date? = nil) {
        self.id = id; self.mac = mac; self.harness = harness; self.state = state; self.waitReason = waitReason; self.stale = stale
        self.progress = progress; self.mustHaves = mustHaves; self.etaSeconds = etaSeconds; self.tokens = tokens; self.warning = warning
        self.hasDeclaredTasks = hasDeclaredTasks; self.startedAt = startedAt; self.updatedAt = updatedAt; self.counts = counts; self.title = title
        self.rows = rows; self.moreRows = moreRows; self.finishedRows = finishedRows; self.finishedEarlier = finishedEarlier; self.lastSeen = lastSeen
    }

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
}

/// What a phone notification about a run says.
public struct RunAlertCopy: Sendable, Hashable {
    public var title: String
    public var body: String
}

extension RunsPresenter {
    /// The rows a Mac syncs when it includes task names: the first `cap` of its tasks, pressing
    /// work first at every level (by the most pressing thing beneath each row) and work deeper than
    /// `maxDepth` rolled into its ancestor; how many more there were; and how many finished rows,
    /// left out, the "N done" line stands for. Linear in the nodes apart from sorting siblings.
    public func digestRows(_ r: TaskRun, cap: Int) -> (rows: [RunDigest.Row], more: Int, finished: Int) {
        let nodes = r.nodes, index = Dictionary(nodes.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { $1 })
        var children = [[Int]](repeating: [], count: nodes.count), roots: [Int] = []
        for (i, n) in nodes.enumerated() {
            if let p = n.parent.flatMap({ index[$0] }), p != i { children[p].append(i) } else { roots.append(i) }
        }
        // Most pressing attention in each subtree; depth-first order puts children after parents.
        var beneath = nodes.map(\.attention)
        for i in nodes.indices.reversed() { for c in children[i] { beneath[i] = min(beneath[i], beneath[c]) } }

        func subtree(_ i: Int, depth: Int = 0, to limit: Int = .max) -> [Int] {
            [i] + (depth < limit ? children[i].flatMap { subtree($0, depth: depth + 1, to: limit) } : [])
        }
        var visible: [(node: Int, depth: Int)] = [], finished = 0
        func visit(_ siblings: [Int], _ depth: Int) {
            for i in siblings.sorted(by: { (beneath[$0], $0) < (beneath[$1], $1) }) {
                if beneath[i] == .done { finished += subtree(i, depth: depth, to: Self.maxDepth).count; continue }
                visible.append((i, depth))
                if depth < Self.maxDepth { visit(children[i], depth + 1) }
            }
        }
        visit(roots, 0)
        let rows = visible.prefix(cap).map { i, depth -> RunDigest.Row in
            let n = nodes[i]
            var steps = n.leaf ? n.steps : nil
            if steps == nil, depth == Self.maxDepth, case let rolled = subtree(i).dropFirst(), !rolled.isEmpty {
                steps = TaskSteps(done: rolled.count { nodes[$0].state.isTerminal }, total: rolled.count)
            }
            return RunDigest.Row(title: n.title, state: n.replacedBy != nil ? .skipped : n.state, waitReason: n.waitReason, stale: n.stale, depth: depth,
                                 steps: steps, importance: n.importance, quiet: !n.counted || n.state == .skipped || n.state == .cancelled,
                                 startedAt: n.startedAt, endedAt: n.endedAt, lastActivityAt: n.lastActivityAt,
                                 estimate: n.state.isTerminal ? nil : n.progress.estimate)
        }
        return (rows, max(0, visible.count - cap), finished)
    }

    /// A run on a Mac that now waits for an answer: the question when the Mac shares it, else
    /// where to answer it. Either way it says which Mac.
    public func needsInputAlert(_ d: RunDigest) -> RunAlertCopy {
        RunAlertCopy(title: RunWords.alertNeedsInput(RunView(self, d).title), body: d.question?.text.nonEmpty.map { "On \(d.mac): " + $0 } ?? "Answer it on \(d.mac)")
    }

    /// A run that finished, failed or finished with failures.
    public func finishedAlert(_ d: RunDigest) -> RunAlertCopy {
        let words = d.state == .failed ? RunWords.alertFailed : d.state == .partial ? RunWords.alertPartial : RunWords.alertFinished
        return RunAlertCopy(title: words(RunView(self, d).title), body: alertBody(d))
    }

    /// A run whose agent ended a turn of real work with tasks still open.
    public func turnEndedAlert(_ d: RunDigest) -> RunAlertCopy {
        RunAlertCopy(title: RunWords.alertTurnEnded(RunView(self, d).title, after: Self.duration(d.turnSeconds ?? 0)), body: alertBody(d))
    }

    /// "On MacBook Pro. 46% done · must-haves 1 of 2 · 2.31M tokens".
    private func alertBody(_ d: RunDigest) -> String {
        let facts = [RunView(self, d).percent.map { "\($0)% done" } ?? d.counts.line,
                     d.planned && d.mustHaves.total > 0 ? "must-haves \(d.mustHaves.done) of \(d.mustHaves.total)" : "",
                     d.tokens > 0 ? "\(NumberFormat.tokens(d.tokens)) tokens" : ""].filter { !$0.isEmpty }
        return (["On \(d.mac)."] + (facts.isEmpty ? [] : [facts.joined(separator: " · ")])).joined(separator: " ")
    }
}
