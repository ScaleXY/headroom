import Foundation

/// One task in a folded run, in display order. Written to `tasks.json`.
public struct TaskNode: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var title: String
    public var parent: String?
    public var depth = 0
    public var state: TaskState
    public var waitReason: TaskWaitReason?
    /// Running with no activity anywhere beneath it for longer than the fold's threshold. An
    /// overlay on `state`, not a state.
    public var stale = false
    public var progress = TaskProgress.zero
    public var effort = TaskEffort.defaultWeight
    public var importance = TaskImportance.normal
    /// The agent named this task; false for implicit groups and for agents nobody declared.
    public var declared = true
    /// False when the state was inferred from the agents on it ending, not declared.
    public var confirmed = true
    /// Has no children that count, so its own steps, fraction and attempts make its progress.
    public var leaf = true
    /// Counts in its parent's progress (skipped tasks, failed optional ones and helper agents under
    /// a declared task don't).
    public var counted = true
    public var steps: TaskSteps?
    public var fraction: Double?
    public var note: String?
    public var waitNote: String?
    public var evidence: String?
    public var failure: String?
    public var attempts = TaskAttemptsSummary()
    /// Tokens spent on this task, its helpers and its children.
    public var tokens: Int64 = 0
    public var startedAt: Date?
    public var endedAt: Date?
    public var lastActivityAt: Date?
    /// This node's share (0…1) of the whole run's weight, for drawing the run as a map of its
    /// tasks: counted leaves' shares sum to 1. 0 for nodes that don't count. In a run with no plan,
    /// an agent that spawned others is a group that also counts as one unit of its own: that part
    /// is its share less its children's.
    public var share = 0.0
    /// Seconds of work on this task (its own and its children's activity, gaps excluded).
    public var workingSeconds = 0.0
    /// A failed task another one took over from (`task.fail --instead`, or a failure whose reason
    /// says so followed at once by a new task): that task's id. It doesn't count against the run
    /// unless its replacement fails too.
    public var replacedBy: String?

    public var attention: TaskAttention { TaskAttention(state: state, waitReason: waitReason, stale: stale) }

    enum CodingKeys: String, CodingKey {
        case id, title, parent, depth, state, stale, progress, effort, importance, declared, confirmed, leaf, counted
        case steps, fraction, note, evidence, failure, attempts, tokens
        case waitReason = "wait_reason"
        case waitNote = "wait_note"
        case startedAt = "started_at"
        case endedAt = "ended_at"
        case lastActivityAt = "last_activity_at"
        case share
        case workingSeconds = "working_seconds"
        case replacedBy = "replaced_by"
    }
}

extension TaskNode {
    /// Older feeds lack `share` and `working_seconds`: they read as 0.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(id: try c.required(.id), title: try c.required(.title), parent: try c.optional(.parent), depth: try c.required(.depth),
                  state: try c.required(.state), waitReason: try c.optional(.waitReason), stale: try c.required(.stale),
                  progress: try c.required(.progress), effort: try c.required(.effort), importance: try c.required(.importance),
                  declared: try c.required(.declared), confirmed: try c.required(.confirmed), leaf: try c.required(.leaf),
                  counted: try c.required(.counted), steps: try c.optional(.steps), fraction: try c.optional(.fraction), note: try c.optional(.note),
                  waitNote: try c.optional(.waitNote), evidence: try c.optional(.evidence), failure: try c.optional(.failure),
                  attempts: try c.required(.attempts), tokens: try c.required(.tokens), startedAt: try c.optional(.startedAt),
                  endedAt: try c.optional(.endedAt), lastActivityAt: try c.optional(.lastActivityAt), share: try c.optional(.share) ?? 0,
                  workingSeconds: try c.optional(.workingSeconds) ?? 0, replacedBy: try c.optional(.replacedBy))
    }
}

public struct TaskAttemptsSummary: Codable, Sendable, Hashable {
    public var count = 0
    public var active = 0
    /// New attempts after the first, plus reopenings after a terminal state.
    public var retries = 0
    /// The most recently started attempt.
    public var last: TaskAttempt?
}

/// One run folded from its events. Written to `tasks.json`.
public struct TaskRun: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var title: String
    public var project: String?
    public var harness: String?
    public var startedAt: Date
    public var updatedAt: Date
    public var state: TaskRunState
    public var waitReason: TaskWaitReason?
    public var stale: Bool
    public var progress: TaskProgress
    public var mustHaves: TaskMustHaves
    /// Seconds of work to finish at the recent rate (over working time, not waiting or idle); nil
    /// unless running, until two leaves are done, or while nothing moves.
    public var etaSeconds: Double?
    public var tokens: Int64
    /// Tasks added, and efforts changed, after the first task started.
    public var scopeChanges: Int
    /// Free-form, for the app to explain something odd about the run.
    public var warning: String?
    /// There is a plan: something was declared, or the harness's plan list is mirrored. Without
    /// one, the agents seen running are the plan: state and progress read as finished agents over
    /// spawned agents.
    public var hasDeclaredTasks: Bool
    public var nodes: [TaskNode]
    /// Finished leaves `TaskCompaction` dropped from `nodes`; their work is still in the progress,
    /// state and tokens. Nil when nothing was dropped.
    public var finishedEarlier: Int?

    // Added with the second pass on task tracking. Every one is optional on the wire.

    /// A person hid the run from the app (`run.hide`). Surfaces leave hidden runs out.
    public var hidden: Bool
    /// A person gave up on the run (`run.abandon`); its open tasks were cancelled.
    public var abandoned: Bool
    /// What the run is waiting on a person to answer, while it is.
    public var question: TaskQuestion?
    /// Where the run's time went.
    public var time: TaskTimeSplit
    /// The forecast as a range (seconds to finish), while there is one. `etaSeconds` sits inside it.
    public var etaLowSeconds: Double?
    public var etaHighSeconds: Double?
    /// Tokens by model name, for pricing the run.
    public var tokensByModel: [String: Int64]
    /// Tokens per hour over the recent past, while the run is live.
    public var recentTokensPerHour: Double?
    /// Tokens the run is forecast to still need, when there is a basis for it.
    public var tokensToFinish: Int64?
    /// How the run sits against its provider's limit (`TaskLimits.adjust`).
    public var limitOutlook: TaskLimitOutlook?
    /// The plan comes from the harness's own plan list (`plan.mirror`), not from the agent.
    public var mirrored: Bool
    /// The app the session runs in and its working folder (from `run.meta`). Never synced.
    public var host: String?
    public var cwd: String?
    /// The harness's title, used when the agent hasn't declared one.
    public var sessionTitle: String?
    /// The repository slug and branch. Both stay on this Mac.
    public var repo: String?
    public var branch: String?

    // Added with the run lifecycle. Every one is optional on disk.

    /// Stopped, and settled: its session ended, or nothing has happened for `TaskFold.leftAfterTurn`
    /// since its turn ended, or it went silent with nothing running. A left run sits with the
    /// finished ones ("Left at 95%"); a stopped run that isn't left is waiting on its person
    /// ("Your turn"). Resuming the session reopens it.
    public var left: Bool
    /// When the orchestrator last ended its turn, while the run is stopped.
    public var turnEndedAt: Date?
    /// Seconds of work in the turn that ended at `turnEndedAt`.
    public var turnSeconds: Double?
    /// Jobs this session did, when more than one: the plan was finished and a new one began. The
    /// title, percent and scope describe the last; the others sit under `TaskFold.sessionID`.
    public var jobs: Int?

    public init(id: String, title: String, project: String? = nil, harness: String? = nil, startedAt: Date, updatedAt: Date, state: TaskRunState,
                waitReason: TaskWaitReason? = nil, stale: Bool = false, progress: TaskProgress = .zero, mustHaves: TaskMustHaves = TaskMustHaves(done: 0, total: 0),
                etaSeconds: Double? = nil, tokens: Int64 = 0, scopeChanges: Int = 0, warning: String? = nil, hasDeclaredTasks: Bool? = nil, nodes: [TaskNode] = [], finishedEarlier: Int? = nil,
                hidden: Bool = false, abandoned: Bool = false, question: TaskQuestion? = nil, time: TaskTimeSplit = .zero, etaLowSeconds: Double? = nil,
                etaHighSeconds: Double? = nil, tokensByModel: [String: Int64] = [:], recentTokensPerHour: Double? = nil, tokensToFinish: Int64? = nil,
                limitOutlook: TaskLimitOutlook? = nil, mirrored: Bool = false, host: String? = nil, cwd: String? = nil,
                sessionTitle: String? = nil, repo: String? = nil, branch: String? = nil, left: Bool = false, turnEndedAt: Date? = nil,
                turnSeconds: Double? = nil, jobs: Int? = nil) {
        self.id = id; self.title = title; self.project = project; self.harness = harness; self.startedAt = startedAt; self.updatedAt = updatedAt
        self.state = state; self.waitReason = waitReason; self.stale = stale; self.progress = progress; self.mustHaves = mustHaves
        self.etaSeconds = etaSeconds; self.tokens = tokens; self.scopeChanges = scopeChanges; self.warning = warning
        self.hasDeclaredTasks = hasDeclaredTasks ?? nodes.contains(where: \.declared)
        self.nodes = nodes
        self.finishedEarlier = finishedEarlier
        self.hidden = hidden; self.abandoned = abandoned; self.question = question; self.time = time
        self.etaLowSeconds = etaLowSeconds; self.etaHighSeconds = etaHighSeconds; self.tokensByModel = tokensByModel
        self.recentTokensPerHour = recentTokensPerHour; self.tokensToFinish = tokensToFinish; self.limitOutlook = limitOutlook
        self.mirrored = mirrored; self.host = host; self.cwd = cwd
        self.sessionTitle = sessionTitle; self.repo = repo; self.branch = branch
        self.left = left; self.turnEndedAt = turnEndedAt; self.turnSeconds = turnSeconds; self.jobs = jobs
    }

    /// A left run is settled: it ranks with the finished ones.
    public var attention: TaskAttention { left ? .done : TaskAttention(run: state, waitReason: waitReason, stale: stale) }
    /// Finished, given up on, or left: nothing more will happen unless the session picks it up.
    public var isSettled: Bool { state.isTerminal || abandoned || left }
    /// The agent ended its turn with work open and the session is still there: the person moves next.
    public var yourTurn: Bool { state == .stopped && !left && !abandoned }
    public var needsInput: Bool { state == .waiting && waitReason == .input }
    /// Leaves that count and are running.
    public var runningCount: Int { nodes.filter { $0.leaf && $0.counted && $0.state == .running }.count }

    /// Unfinished and touched in the last day, or finished in the last ten minutes: what
    /// `headroom tasks` shows without `--all`.
    public func isActive(now: Date) -> Bool {
        let age = now.timeIntervalSince(updatedAt)
        return isSettled ? age < 600 : age < 86400
    }

    enum CodingKeys: String, CodingKey {
        case id, title, project, harness, state, stale, progress, tokens, warning, nodes
        case startedAt = "started_at"
        case updatedAt = "updated_at"
        case waitReason = "wait_reason"
        case mustHaves = "must_haves"
        case etaSeconds = "eta_seconds"
        case scopeChanges = "scope_changes"
        case hasDeclaredTasks = "has_declared_tasks"
        case finishedEarlier = "finished_earlier"
        case hidden, abandoned, question, time, mirrored, host, cwd, repo, branch
        case sessionTitle = "session_title"
        case left, jobs
        case turnEndedAt = "turn_ended_at"
        case turnSeconds = "turn_seconds"
        case etaLowSeconds = "eta_low_seconds"
        case etaHighSeconds = "eta_high_seconds"
        case tokensByModel = "tokens_by_model"
        case recentTokensPerHour = "recent_tokens_per_hour"
        case tokensToFinish = "tokens_to_finish"
        case limitOutlook = "limit_outlook"
    }

    /// Feeds written before `has_declared_tasks` existed still decode: it's read off the nodes.
    /// `finished_earlier` is optional for the same reason.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(id: try c.required(.id), title: try c.required(.title), project: try c.optional(.project), harness: try c.optional(.harness),
                  startedAt: try c.required(.startedAt), updatedAt: try c.required(.updatedAt), state: try c.required(.state),
                  waitReason: try c.optional(.waitReason), stale: try c.required(.stale), progress: try c.required(.progress),
                  mustHaves: try c.required(.mustHaves), etaSeconds: try c.optional(.etaSeconds), tokens: try c.required(.tokens),
                  scopeChanges: try c.required(.scopeChanges), warning: try c.optional(.warning), hasDeclaredTasks: try c.optional(.hasDeclaredTasks),
                  nodes: try c.required(.nodes), finishedEarlier: try c.optional(.finishedEarlier), hidden: try c.optional(.hidden) ?? false,
                  abandoned: try c.optional(.abandoned) ?? false, question: try c.optional(.question), time: try c.optional(.time) ?? .zero,
                  etaLowSeconds: try c.optional(.etaLowSeconds), etaHighSeconds: try c.optional(.etaHighSeconds),
                  tokensByModel: try c.optional(.tokensByModel) ?? [:], recentTokensPerHour: try c.optional(.recentTokensPerHour),
                  tokensToFinish: try c.optional(.tokensToFinish), limitOutlook: try c.optional(.limitOutlook),
                  mirrored: try c.optional(.mirrored) ?? false, host: try c.optional(.host), cwd: try c.optional(.cwd),
                  sessionTitle: try c.optional(.sessionTitle), repo: try c.optional(.repo), branch: try c.optional(.branch),
                  left: try c.optional(.left) ?? false, turnEndedAt: try c.optional(.turnEndedAt), turnSeconds: try c.optional(.turnSeconds),
                  jobs: try c.optional(.jobs))
    }
}

extension TaskRun {
    /// The nodes of the job the run is on: all of them, less the earlier jobs grouped under
    /// `TaskFold.sessionID` (which follow it in display order).
    public var jobNodes: [TaskNode] {
        guard jobs != nil else { return nodes }
        var past: Set<String> = []
        return nodes.filter { n in
            if n.id == TaskFold.sessionID || n.parent.map(past.contains) == true { past.insert(n.id); return false }
            return true
        }
    }

    /// The earlier jobs, as the top-level nodes under `TaskFold.sessionID`.
    public var earlierJobs: [TaskNode] {
        guard jobs != nil else { return [] }
        return nodes.filter { $0.parent == TaskFold.sessionID }
    }

    /// Every critical task of the job is done.
    public var mustHavesDone: Bool { mustHaves.total > 0 && mustHaves.done == mustHaves.total }
}

extension Array where Element == TaskRun {
    /// Most pressing first, then most recently updated.
    public func sortedForDisplay() -> [TaskRun] {
        sorted { ($0.attention, $1.updatedAt, $0.id) < ($1.attention, $0.updatedAt, $1.id) }
    }
}
