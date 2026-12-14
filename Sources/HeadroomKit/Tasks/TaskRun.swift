import Foundation

/// A value that starts out empty: false, 0, no entries.
public protocol StartsEmpty { init() }
extension Bool: StartsEmpty {}
extension Double: StartsEmpty {}
extension Dictionary: StartsEmpty {}
extension TaskTimeSplit: StartsEmpty {
    public init() { self = .zero }
}

/// A field files written before it existed lack: missing, it reads as empty.
@propertyWrapper
public struct AddedLater<Value: StartsEmpty & Codable & Hashable & Sendable>: Codable, Hashable, Sendable {
    public var wrappedValue: Value

    public init(wrappedValue: Value) { self.wrappedValue = wrappedValue }
    public init(from decoder: Decoder) throws { wrappedValue = try Value(from: decoder) }
    public func encode(to encoder: Encoder) throws { try wrappedValue.encode(to: encoder) }
}

extension KeyedDecodingContainer {
    func decode<T>(_: AddedLater<T>.Type, forKey key: Key) throws -> AddedLater<T> {
        AddedLater(wrappedValue: try decodeIfPresent(T.self, forKey: key) ?? T())
    }
}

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
    @AddedLater public var share = 0.0
    /// Seconds of work on this task (its own and its children's activity, gaps excluded).
    @AddedLater public var workingSeconds = 0.0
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
    public var stale = false
    public var progress = TaskProgress.zero
    public var mustHaves = TaskMustHaves(done: 0, total: 0)
    /// Seconds of work to finish at the recent rate (over working time, not waiting or idle); nil
    /// unless running, until two leaves are done, or while nothing moves.
    public var etaSeconds: Double?
    public var tokens: Int64 = 0
    /// Tasks added, and efforts changed, after the first task started.
    public var scopeChanges: Int = 0
    /// Free-form, for the app to explain something odd about the run.
    public var warning: String?
    /// There is a plan: something was declared, or the harness's plan list is mirrored. Without
    /// one, the agents seen running are the plan: state and progress read as finished agents over
    /// spawned agents.
    public var hasDeclaredTasks = false
    public var nodes: [TaskNode] = []
    /// Finished leaves `TaskCompaction` dropped from `nodes`; their work is still in the progress,
    /// state and tokens. Nil when nothing was dropped.
    public var finishedEarlier: Int?

    // Added with the second pass on task tracking. Every one is optional on the wire.

    /// A person hid the run from the app (`run.hide`). Surfaces leave hidden runs out.
    @AddedLater public var hidden = false
    /// A person gave up on the run (`run.abandon`); its open tasks were cancelled.
    @AddedLater public var abandoned = false
    /// What the run is waiting on a person to answer, while it is.
    public var question: TaskQuestion?
    /// Where the run's time went.
    @AddedLater public var time = TaskTimeSplit()
    /// The forecast as a range (seconds to finish), while there is one. `etaSeconds` sits inside it.
    public var etaLowSeconds: Double?
    public var etaHighSeconds: Double?
    /// Tokens by model name, for pricing the run.
    @AddedLater public var tokensByModel: [String: Int64] = [:]
    /// Tokens per hour over the recent past, while the run is live.
    public var recentTokensPerHour: Double?
    /// Tokens the run is forecast to still need, when there is a basis for it.
    public var tokensToFinish: Int64?
    /// How the run sits against its provider's limit (`TaskLimits.adjust`).
    public var limitOutlook: TaskLimitOutlook?
    /// The plan comes from the harness's own plan list (`plan.mirror`), not from the agent.
    @AddedLater public var mirrored = false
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
    @AddedLater public var left = false
    /// When the orchestrator last ended its turn, while the run is stopped.
    public var turnEndedAt: Date?
    /// Seconds of work in the turn that ended at `turnEndedAt`.
    public var turnSeconds: Double?
    /// Jobs this session did, when more than one: the plan was finished and a new one began. The
    /// title, percent and scope describe the last; the others sit under `TaskFold.sessionID`.
    public var jobs: Int?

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
}

extension KeyedDecodingContainer<TaskRun.CodingKeys> {
    /// Feeds written before `has_declared_tasks` existed still decode: it's read off the nodes.
    func decode(_: Bool.Type, forKey key: Key) throws -> Bool {
        if let value = try decodeIfPresent(Bool.self, forKey: key) { return value }
        guard key == .hasDeclaredTasks else { throw DecodingError.keyNotFound(key, .init(codingPath: codingPath, debugDescription: "")) }
        return try decode([TaskNode].self, forKey: .nodes).contains(where: \.declared)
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
