import Foundation

/// One line of a task event file (`tasks/journal/<run>.jsonl`, `tasks/observed/<run>.jsonl`).
///
/// Wire format, version 1: one flat JSON object per line, snake_case keys, dates as ISO 8601 UTC
/// with milliseconds (`2026-11-12T10:04:05.120Z`; whole seconds also read). Every line carries
/// `v` (format version), `ts`, `run`, `src` (`agent`, `harness`, `hook`, `user`) and `op`:
///
/// | `op` | fields |
/// | :- | :- |
/// | `run.meta` | `title`, `project`, `harness`, `host`, `cwd`, `session_title`, `repo`, `branch` (each optional; `host`, `cwd`, `repo` and `branch` stay on this Mac) |
/// | `task.add` | `task`, `title`, `effort` (number), `importance`, `steps` (total); re-adding updates the fields given |
/// | `task.start` | `task` |
/// | `task.progress` | `task`, `step` (done), `steps` (total), `fraction` (0…1), `note` |
/// | `task.wait` | `task` or `attempt` (key), or neither for the run itself; `for` (`input`, `limit`, `dependency`), `note`, `options` (answers offered) |
/// | `task.done` | `task`, `evidence` |
/// | `task.fail` | `task`, `reason`, `instead` (the task that replaces it, when the agent worked around the failure) |
/// | `task.skip`, `task.cancel` | `task`, `reason` |
/// | `attempt.upsert` | `attempt` (key), `kind` (`agent`, `delegate`, `workflow`, `session`), `agent_type`, `model`, `provider`, `tag` (task path, `RUN:PATH` or `[hr:RUN:PATH]`), `parent` (spawning attempt's key), `title` |
/// | `attempt.activity` | `attempt`, `at` (defaults to `ts`), `tokens` (running total) |
/// | `attempt.end` | `attempt`, `outcome` (`ok`, `error`); ignored for an attempt never seen |
/// | `run.stop` | `blocked` (true when an enforcing Stop hook sent the agent back, which leaves the run running) |
/// | `run.resume`, `run.end` | none |
/// | `plan.mirror` | `items` (`[{id, title, status}]`, the whole list each time), `tool` (which plan tool: `todo`, `tasks`, `codex-plan`, `desktop-plan`) |
/// | `run.hide` | `hidden` (default true; false shows it again) |
/// | `run.abandon` | `reason` |
///
/// ```
/// {"op":"task.add","run":"7f3a","src":"agent","task":"api/tests","title":"API tests","effort":8,"importance":"critical","ts":"2026-11-12T10:00:00.000Z","v":1}
/// {"attempt":"agent:a49c1","op":"attempt.upsert","kind":"agent","agent_type":"general-purpose","tag":"api/tests","run":"7f3a","src":"hook","ts":"2026-11-12T10:00:02.310Z","v":1}
/// ```
///
/// Readers ignore keys they don't know. A line with an unknown `op` fails to decode on its own and
/// `TaskJournal.decode` skips it, so a newer writer never costs an older reader the rest of the file.
public struct TaskEvent: Sendable, Hashable {
    public static let version = 1

    public var at: Date
    public var run: String
    public var source: TaskSource
    public var op: Op

    public init(at: Date, run: String, source: TaskSource, op: Op) { self.at = at; self.run = run; self.source = source; self.op = op }

    public enum Op: Sendable, Hashable {
        /// `host` is the app the session runs in (a bundle id such as `com.googlecode.iterm2`, or
        /// `$TERM_PROGRAM`); `cwd` its working folder. Both stay on this Mac.
        /// `sessionTitle` is supplied by the harness, separate from the agent's declared `title`.
        case meta(title: String?, project: String?, harness: String?, host: String? = nil, cwd: String? = nil,
                  sessionTitle: String? = nil, repo: String? = nil, branch: String? = nil)
        case add(TaskSpec)
        case start(task: String)
        case progress(task: String, step: Int?, total: Int?, fraction: Double?, note: String?)
        /// Neither `task` nor `attempt`: the run itself waits (the orchestrator is asking a person).
        case wait(task: String?, attempt: String?, reason: TaskWaitReason, note: String?, options: [String]? = nil)
        case done(task: String, evidence: String?)
        /// `instead`: the task taking over from this one (another approach to the same end).
        case fail(task: String, reason: String?, instead: String? = nil)
        case skip(task: String, reason: String?)
        case cancel(task: String, reason: String?)
        case attempt(AttemptSpec)
        case activity(attempt: String, at: Date?, tokens: Int64?)
        case attemptEnd(attempt: String, outcome: TaskAttemptOutcome?)
        case stop(blocked: Bool)
        case resume
        case end
        /// The harness's own plan list for the session, mirrored by the observer (source `harness`).
        /// Gives a run a plan when the agent declared none; ignored once anything is declared.
        case planMirror(items: [TaskPlanItem], tool: String?)
        /// A person hid the run (or showed it again) from the app.
        case hide(Bool)
        /// A person gave up on the run from the app: open tasks are cancelled and it ends.
        case abandon(reason: String?)

        public var name: String {
            switch self {
            case .meta: "run.meta"
            case .add: "task.add"
            case .start: "task.start"
            case .progress: "task.progress"
            case .wait: "task.wait"
            case .done: "task.done"
            case .fail: "task.fail"
            case .skip: "task.skip"
            case .cancel: "task.cancel"
            case .attempt: "attempt.upsert"
            case .activity: "attempt.activity"
            case .attemptEnd: "attempt.end"
            case .stop: "run.stop"
            case .resume: "run.resume"
            case .end: "run.end"
            case .planMirror: "plan.mirror"
            case .hide: "run.hide"
            case .abandon: "run.abandon"
            }
        }

        /// The task path the op names directly, if any.
        public var task: String? {
            switch self {
            case .add(let s): s.id
            case .start(let t), .progress(let t, _, _, _, _), .done(let t, _), .fail(let t, _, _), .skip(let t, _), .cancel(let t, _): t
            case .wait(let t, _, _, _, _): t
            default: nil
            }
        }
    }

    /// A declared task. Nil fields leave the current value alone when re-adding.
    public struct TaskSpec: Sendable, Hashable {
        public var id: String
        public var title: String?
        public var effort: Double?
        public var importance: TaskImportance?
        public var steps: Int?
        public init(id: String, title: String? = nil, effort: Double? = nil, importance: TaskImportance? = nil, steps: Int? = nil) {
            self.id = id; self.title = title; self.effort = effort; self.importance = importance; self.steps = steps
        }
    }

    /// An executor seen working. `tag` binds it to a task; without one it gets an implicit task
    /// under whatever its spawning attempt (`parentKey`) works on.
    public struct AttemptSpec: Sendable, Hashable {
        public var key: String
        public var kind: TaskAttemptKind
        public var agentType: String?
        public var model: String?
        public var provider: String?
        public var tag: String?
        public var parentKey: String?
        public var title: String?
        public init(key: String, kind: TaskAttemptKind = .agent, agentType: String? = nil, model: String? = nil, provider: String? = nil,
                    tag: String? = nil, parentKey: String? = nil, title: String? = nil) {
            self.key = key; self.kind = kind; self.agentType = agentType; self.model = model; self.provider = provider
            self.tag = tag; self.parentKey = parentKey; self.title = title
        }

        /// The task path the tag names: a bare path, `RUN:PATH`, or a `[hr:RUN:PATH]` anywhere in it.
        public var taggedPath: String? {
            guard let tag, !tag.isEmpty else { return nil }
            if let ref = TaskRef.firstTag(in: tag) ?? TaskRef(tag) { return ref.path }
            return TaskPath.isValid(tag) ? tag : nil
        }
    }
}

extension KeyedDecodingContainer {
    /// `decode` and `decodeIfPresent`, the type taken from where the value goes.
    func required<T: Decodable>(_ key: Key) throws -> T { try decode(T.self, forKey: key) }
    func optional<T: Decodable>(_ key: Key) throws -> T? { try decodeIfPresent(T.self, forKey: key) }
}

extension TaskEvent: Codable {
    enum Key: String, CodingKey {
        case v, ts, run, src, op, task, title, project, harness, host, cwd, effort, importance, steps, step, fraction, note, options
        case waitFor = "for", evidence, reason, attempt, kind, model, provider, tag, parent, at, tokens, outcome, blocked, items, tool, hidden, instead
        case agentType = "agent_type", sessionTitle = "session_title", repo, branch
    }

    public struct UnknownOp: Error { public var op: String }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Key.self)
        at = try c.required(.ts)
        run = try c.required(.run)
        source = try c.optional(.src) ?? .agent
        let name: String = try c.required(.op)
        op = switch name {
        case "run.meta":
            .meta(title: try c.optional(.title), project: try c.optional(.project), harness: try c.optional(.harness), host: try c.optional(.host),
                  cwd: try c.optional(.cwd), sessionTitle: try c.optional(.sessionTitle), repo: try c.optional(.repo), branch: try c.optional(.branch))
        case "task.add":
            .add(TaskSpec(id: try c.required(.task), title: try c.optional(.title), effort: try c.optional(.effort),
                          importance: try c.optional(.importance), steps: try c.optional(.steps)))
        case "task.start": .start(task: try c.required(.task))
        case "task.progress":
            .progress(task: try c.required(.task), step: try c.optional(.step), total: try c.optional(.steps), fraction: try c.optional(.fraction),
                      note: try c.optional(.note))
        case "task.wait":
            .wait(task: try c.optional(.task), attempt: try c.optional(.attempt), reason: try c.optional(.waitFor) ?? .dependency,
                  note: try c.optional(.note), options: try c.optional(.options))
        case "task.done": .done(task: try c.required(.task), evidence: try c.optional(.evidence))
        case "task.fail": .fail(task: try c.required(.task), reason: try c.optional(.reason), instead: try c.optional(.instead))
        case "task.skip": .skip(task: try c.required(.task), reason: try c.optional(.reason))
        case "task.cancel": .cancel(task: try c.required(.task), reason: try c.optional(.reason))
        case "attempt.upsert":
            .attempt(AttemptSpec(key: try c.required(.attempt), kind: try c.optional(.kind) ?? .agent, agentType: try c.optional(.agentType),
                                 model: try c.optional(.model), provider: try c.optional(.provider), tag: try c.optional(.tag),
                                 parentKey: try c.optional(.parent), title: try c.optional(.title)))
        case "attempt.activity": .activity(attempt: try c.required(.attempt), at: try c.optional(.at), tokens: try c.optional(.tokens))
        case "attempt.end": .attemptEnd(attempt: try c.required(.attempt), outcome: try c.optional(.outcome))
        case "run.stop": .stop(blocked: try c.optional(.blocked) ?? false)
        case "run.resume": .resume
        case "run.end": .end
        case "plan.mirror": .planMirror(items: try c.optional(.items) ?? [], tool: try c.optional(.tool))
        case "run.hide": .hide(try c.optional(.hidden) ?? true)
        case "run.abandon": .abandon(reason: try c.optional(.reason))
        default: throw UnknownOp(op: name)
        }
    }

    /// What the op writes after the keys every line has. A nil is left out.
    var fields: [(Key, (any Encodable)?)] {
        switch op {
        case .meta(let title, let project, let harness, let host, let cwd, let sessionTitle, let repo, let branch):
            [(.title, title), (.project, project), (.harness, harness), (.host, host), (.cwd, cwd), (.sessionTitle, sessionTitle), (.repo, repo),
             (.branch, branch)]
        case .add(let spec): [(.task, spec.id), (.title, spec.title), (.effort, spec.effort), (.importance, spec.importance), (.steps, spec.steps)]
        case .start(let t): [(.task, t)]
        case .progress(let t, let step, let total, let fraction, let note):
            [(.task, t), (.step, step), (.steps, total), (.fraction, fraction), (.note, note)]
        case .wait(let t, let a, let reason, let note, let options):
            [(.task, t), (.attempt, a), (.waitFor, reason), (.note, note), (.options, options?.isEmpty == false ? options : nil)]
        case .done(let t, let evidence): [(.task, t), (.evidence, evidence)]
        case .fail(let t, let reason, let instead): [(.task, t), (.reason, reason), (.instead, instead)]
        case .skip(let t, let reason), .cancel(let t, let reason): [(.task, t), (.reason, reason)]
        case .attempt(let a):
            [(.attempt, a.key), (.kind, a.kind), (.agentType, a.agentType), (.model, a.model), (.provider, a.provider), (.tag, a.tag),
             (.parent, a.parentKey), (.title, a.title)]
        case .activity(let a, let at, let tokens): [(.attempt, a), (.at, at), (.tokens, tokens)]
        case .attemptEnd(let a, let outcome): [(.attempt, a), (.outcome, outcome)]
        case .stop(let blocked): [(.blocked, blocked ? true : nil)]
        case .resume, .end: []
        case .planMirror(let items, let tool): [(.items, items), (.tool, tool)]
        case .hide(let hidden): [(.hidden, hidden)]
        case .abandon(let reason): [(.reason, reason)]
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Key.self)
        for case (let key, let value?) in [(.v, Self.version), (.ts, at), (.run, run), (.src, source), (.op, op.name)] + fields {
            try c.encode(value, forKey: key)
        }
    }
}
