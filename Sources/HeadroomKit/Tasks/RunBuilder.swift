import Foundation

/// A run as its events leave it, one `apply` at a time in time order. `RunTree.swift` then reads it once as a `TaskRun`.
struct RunBuilder {
    /// A question, or anything else, being waited on.
    struct Wait {
        var reason: TaskWaitReason
        /// Activity clears it only after this.
        var clearAfter: Date
        var question: TaskQuestion
    }

    final class Attempt {
        var now: TaskAttempt
        /// "" for the orchestrator's own session.
        var task = ""
        init(_ now: TaskAttempt) { self.now = now }
    }

    /// A task: the node it will be shown as, and what only the fold needs to know. While events apply, the node's `state` and
    /// `waitReason` are what was last declared (or set by activity), its `tokens` what the orchestrator spent doing it itself, and
    /// its `replacedBy` whatever was named. A class: the fold touches one for nearly every event.
    final class Task {
        var node: TaskNode
        let createdAt: Date
        /// An effort was declared for it (a group's own weight then wins over its children's).
        var effortSet = false
        /// Set for the implicit task of an untagged attempt: placed by that attempt's parent.
        var ownerAttempt: String?
        /// Where a helper sits regardless of its spawner: a task id, or "" for the top.
        var anchor: String?
        /// An item of the harness's plan list.
        var mirrored = false
        /// Steps done and steps in all, each shown only once there's a total.
        var step: Int?
        var total: Int?
        var stepsAt: Date?
        var fractionAt: Date?
        var wait: Wait?
        /// When its state was last set.
        var setAt: Date
        var attempts: [Attempt] = []
        /// How many tasks have it as the parent in their path.
        var pathChildren = 0
        /// A `start` reopened it and counted the retry: the agent that picks it up is that retry.
        var restarted = false
        var stretches: [Range<Date>] = []

        // Read off the finished tree.
        var children: [Task] = []
        /// Children that make this task's state and progress.
        var parts: [Task] = []
        /// An undeclared spawner's own unit of work, beside the agents it spawned.
        var own: TaskNode?
        /// Shown, but never counts.
        var helper = false
        var inEarlier = false
        /// Part of a job the session finished before the one it is on.
        var past = false
        var worked = RangeSet<Date>()
        /// The latest sign of life beneath it, the orchestrator's included for tasks it does itself.
        var liveAt: Date
        var doneLeaves = 0
        var mustHaves = TaskMustHaves(done: 0, total: 0)

        init(_ id: String, title: String, declared: Bool = false, at: Date) {
            node = TaskNode(id: id, title: title, state: .planned, declared: declared, lastActivityAt: at)
            createdAt = at; setAt = at; liveAt = at
        }

        var isBusy: Bool { attempts.contains(where: \.now.isActive) }

        /// Started, waiting after a start, or with an agent on it.
        var inWork: Bool {
            switch node.state {
            case .running: true
            case .waiting: node.startedAt != nil || !attempts.isEmpty
            default: isBusy
            }
        }
    }

    /// Spans the run spent waiting for one reason.
    struct Waited {
        let reason: TaskWaitReason
        var closed: [Range<Date>] = []
        var since: Date?
    }

    let abandonAfter: TimeInterval
    /// What the run's metadata and tasks say so far; `result` fills in the rest.
    var run: TaskRun
    var tasks: [String: Task] = [:]
    var order: [Task] = []
    var attempts: [String: Attempt] = [:]
    var stoppedAt: Date?
    /// The session ended (`run.end`), until it works again.
    var endedAt: Date?
    var runWait: Wait?
    /// Work began, so tasks added now change the scope.
    var begun = false
    var lastActivity: Date
    var lastSessionActivity: Date?
    /// A failure whose reason says the agent is going another way: the next task it adds, soon
    /// after, is taken as the one replacing it.
    var lastPivot: (task: String, at: Date)?
    /// When an agent or a person first declared a task.
    var firstDeclaredAt: Date?
    /// The harness's plan list is the plan: nothing else was declared.
    var mirrorActive = false
    /// When the current (or last) turn began: the first sign of the orchestrator after a stop.
    var turnStart: Date
    /// When the current job began, once the session has started a second.
    var jobStart: Date?
    /// When an agent or a person last declared the run's title.
    var titleAt: Date?
    var stretches: [Range<Date>] = []
    var waited = [Waited(reason: .input), Waited(reason: .limit)]
    /// Token growth as it was seen, for the recent rate.
    var tokenSamples: [(at: Date, tokens: Int64)] = []
    /// Session tokens not yet given to the tasks the orchestrator is doing.
    var pendingSessionTokens: Int64 = 0
    /// Why tasks wait, and the running ones the orchestrator does itself (leaves with no agent on them): read off every task
    /// once after an event that could change them.
    var survey: (waits: Set<TaskWaitReason>, orchestrators: [Task])?

    init(id: String, at: Date, abandonAfter: TimeInterval) {
        self.abandonAfter = abandonAfter
        run = TaskRun(id: id, title: id, startedAt: at, updatedAt: at, state: .running)
        lastActivity = at; turnStart = at
    }

    /// Something besides the agents makes the plan: helpers then never count.
    var hasPlan: Bool { firstDeclaredAt != nil || mirrorActive }

    /// Seen, and not ended.
    func isOpen(_ attempt: String) -> Bool { attempts[attempt]?.now.isActive == true }

    // MARK: Applying events

    mutating func apply(_ e: TaskEvent) {
        // Activity of an attempt already seen and still open is the one kind of event that changes
        // nothing but times and token totals, so session tokens can pile up across it.
        if case .activity(let key, _, _) = e.op, isOpen(key) {} else { flushSessionTokens(); survey = nil }
        defer { noteWaits(at: e.at) }
        if case .hide = e.op {} else { run.updatedAt = max(run.updatedAt, e.at) }
        let byAgent = e.source == .agent, byPerson = e.source == .user, declares = byAgent || byPerson
        if e.op.task != nil {
            // A person acting on a task is back at the run; an agent reporting is working.
            if byPerson { stoppedAt = nil; endedAt = nil; runWait = nil } else if byAgent { clearRunWait(at: e.at) }
        }
        switch e.op {
        case .meta(let title, let project, let harness, let host, let cwd, let sessionTitle, let repo, let branch):
            if let title = TaskText.title(title) { run.title = title; titleAt = e.at }
            run.project = TaskText.title(project) ?? run.project
            run.harness = TaskText.title(harness) ?? run.harness
            run.host = TaskText.clean(host, limit: 400) ?? run.host
            run.cwd = TaskText.clean(cwd, limit: 2048) ?? run.cwd
            run.sessionTitle = TaskText.title(sessionTitle) ?? run.sessionTitle
            run.repo = TaskText.clean(repo, limit: 400) ?? run.repo
            run.branch = TaskText.clean(branch, limit: 400) ?? run.branch
        case .add(let spec):
            add(spec, at: e.at, declares: declares, byAgent: byAgent)
        case .start(let id):
            guard let t = ensure(id, at: e.at, declared: true) else { return }
            if t.node.state.isTerminal { t.node.attempts.retries += 1; t.restarted = true }
            // Back on it: nothing replaces it any more.
            t.node.replacedBy = nil
            begin(t, at: e.at)
            touch(t, at: e.at)
        case .progress(let id, let step, let total, let fraction, let note):
            guard let t = ensure(id, at: e.at, declared: true) else { return }
            if let total, total > 0 { t.total = total }
            if let step, step >= 0 {
                t.step = step
                t.stepsAt = e.at
                // Past the total: the task grew.
                t.total = t.total.map { max($0, step) }
            }
            if let fraction, fraction.isFinite { t.node.fraction = min(1, max(0, fraction)); t.fractionAt = e.at }
            t.node.note = TaskText.note(note) ?? t.node.note
            begin(t, at: e.at, mark: !t.node.state.isTerminal && t.node.state != .running)
            touch(t, at: e.at)
        case .wait(let id, let key, let reason, let note, let options):
            let grace = declares ? TaskFold.waitGrace : 0, task = id ?? key.flatMap { attempts[$0]?.task }.flatMap { $0.isEmpty ? nil : $0 }
            let wait = Wait(reason: reason, clearAfter: e.at.addingTimeInterval(grace),
                            question: TaskQuestion(text: TaskText.note(note) ?? "", options: TaskText.options(options), task: task, askedAt: e.at))
            // An unknown agent asking for input still means the run needs a person.
            guard let task else { runWait = wait; return }
            // Only agents and people declare; a hook or the observer waiting on a task doesn't.
            guard let t = ensure(task, at: e.at, declared: declares) else { return }
            let working = t.inWork && !t.node.state.isTerminal
            if !t.node.state.isTerminal {
                set(t, .waiting, reason, at: e.at)
                t.wait = wait
                t.node.waitNote = TaskText.note(note)
            }
            touch(t, at: e.at, work: working)
        case .done(let id, let evidence):
            begun = true
            guard let t = close(id, as: .done, \.evidence, evidence, at: e.at) else { return }
            // Done after all: an earlier failure and its replacement no longer describe it.
            t.node.failure = nil
            t.node.replacedBy = nil
        case .fail(let id, let reason, let instead):
            begun = true
            let t = close(id, as: .failed, \.failure, reason, at: e.at)
            if let t, let instead, instead != id, TaskPath.isValid(instead) {
                t.node.replacedBy = instead
                if t.node.importance == .critical, let next = tasks[instead], next.node.importance == .normal { next.node.importance = .critical }
            } else if byAgent, TaskFold.pivots(reason) {
                lastPivot = (id, e.at)
            }
        case .skip(let id, let reason): close(id, as: .skipped, \.note, reason, at: e.at)
        case .cancel(let id, let reason): close(id, as: .cancelled, \.note, reason, at: e.at)
        case .attempt(let spec): upsert(spec, at: e.at)
        case .activity(let key, let at, let tokens):
            if attempts[key] == nil { upsert(TaskEvent.AttemptSpec(key: key), at: e.at) }
            let a = attempts[key]!, when = at ?? e.at, gained = max(a.now.tokens, tokens ?? 0) - a.now.tokens
            a.now.lastActivityAt = max(a.now.lastActivityAt, when)
            a.now.tokens += gained
            if gained > 0 { tokenSamples.append((when, gained)) }
            guard a.task.isEmpty else { return activity(on: a, at: when) }
            // The orchestrator: its time and tokens go to what it is doing itself.
            pendingSessionTokens += gained
            orchestratorActive(at: when)
            for t in surveyed().orchestrators { t.stretches.mark(when) }
        case .attemptEnd(let key, let outcome):
            // An end for an agent never seen starting is one of the harness's own (prompt
            // suggestions, side questions): nothing to show.
            guard let a = attempts[key] else { return }
            a.now.endedAt = e.at
            a.now.outcome = outcome
            a.now.lastActivityAt = max(a.now.lastActivityAt, e.at)
            touch(tasks[a.task], at: e.at)
        case .stop(let blocked):
            // A Stop hook that sent the agent back to work didn't stop anything.
            if !blocked { stoppedAt = e.at }
        case .resume:
            if stoppedAt != nil { turnStart = e.at }
            stoppedAt = nil
            endedAt = nil
            runWait = nil
            run.abandoned = false
        case .end:
            stoppedAt = e.at
            endedAt = e.at
            // Nothing outlives the session: what is still open was cut short.
            cutShort(at: e.at)
        case .planMirror(let items, _):
            if firstDeclaredAt == nil { mirror(items, at: e.at) }
        case .hide(let hidden):
            run.hidden = hidden
        case .abandon(let reason):
            // A person gave up: every open task is cancelled and every open agent cut short.
            run.abandoned = true
            for t in order where !settled(t, gone: false).state.isTerminal {
                set(t, .cancelled, at: e.at)
                t.node.note = TaskText.note(reason) ?? "Abandoned"
            }
            cutShort(at: e.at)
        }
    }

    mutating func add(_ spec: TaskEvent.TaskSpec, at: Date, declares: Bool, byAgent: Bool) {
        let existed = tasks[spec.id] != nil
        if declares, TaskPath.isValid(spec.id), tasks[TaskPath.components(spec.id)[0]] == nil, planFinished {
            // Everything declared has an outcome and a task arrives under a new top-level id
            // ("logo", or "ship/tag" where nothing is under "ship" yet): a new job.
            jobStart = at
            run.jobs = (run.jobs ?? 1) + 1
            run.scopeChanges = 0
            begun = false
        }
        guard let t = ensure(spec.id, at: at, declared: true) else { return }
        let effort = spec.effort.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        if begun, !existed || (effort != nil && effort != t.node.effort) { run.scopeChanges += 1 }
        if !existed, byAgent, let p = lastPivot, at.timeIntervalSince(p.at) <= TaskFold.pivotWindow, !TaskPath.contains(p.task, spec.id),
           let failed = tasks[p.task], failed.node.replacedBy == nil {
            failed.node.replacedBy = spec.id
            lastPivot = nil
        }
        if let importance = spec.importance {
            t.node.importance = importance
        } else if order.contains(where: { $0.node.replacedBy == spec.id && $0.node.importance == .critical }) {
            // Taking over from a must-have makes it one.
            t.node.importance = .critical
        }
        t.node.title = TaskText.title(spec.title) ?? t.node.title
        if let effort { t.node.effort = effort; t.effortSet = true }
        if let n = spec.steps, n > 0 { t.total = n; t.step = t.step.map { min($0, n) } }
        touch(t, at: at, work: false)
    }

    /// Something was declared, every declared task without children has an outcome, no agent is
    /// at work, and a new turn has begun since the last outcome: the plan is finished and this is
    /// new work. Kept strict, so that anything unclear (a pivot within a turn, a journal with no
    /// turns at all) stays one job.
    var planFinished: Bool {
        let plan = order.filter { $0.node.declared && $0.pathChildren == 0 }
        guard let lastClose = plan.map(\.setAt).max(), turnStart > lastClose else { return false }
        return plan.allSatisfy(\.node.state.isTerminal) && !attempts.values.contains { !$0.task.isEmpty && $0.now.isActive }
    }

    /// The orchestrator did something: a stop or end before it is over, and a run-level wait
    /// before it (past its grace) is answered.
    mutating func orchestratorActive(at: Date) {
        lastSessionActivity = max(lastSessionActivity ?? at, at)
        if let s = stoppedAt, at > s { stoppedAt = nil; turnStart = at }
        if let e = endedAt, at > e { endedAt = nil }
        clearRunWait(at: at)
        touch(nil, at: at)
    }

    mutating func clearRunWait(at: Date) {
        if let w = runWait, at > w.clearAfter { runWait = nil }
    }

    /// The task at `path`, created with any missing ancestors (as implicit groups). Nil for an invalid path.
    mutating func ensure(_ path: String, at: Date, declared: Bool, title: String? = nil) -> Task? {
        guard TaskPath.isValid(path) else { return nil }
        if declared, firstDeclaredAt == nil {
            // The first declaration replaces a mirrored plan.
            firstDeclaredAt = at
            mirrorActive = false
            for t in order where t.mirrored { remove(t) }
        }
        for ancestor in TaskPath.ancestors(path) where tasks[ancestor] == nil { insert(Task(ancestor, title: TaskPath.last(ancestor), at: at)) }
        let t = tasks[path] ?? insert(Task(path, title: title ?? TaskPath.last(path), at: at))
        if declared { t.node.declared = true }
        return t
    }

    @discardableResult
    mutating func insert(_ t: Task) -> Task {
        tasks[t.node.id] = t
        order.append(t)
        TaskPath.parent(t.node.id).flatMap { tasks[$0] }?.pathChildren += 1
        return t
    }

    mutating func remove(_ t: Task) {
        TaskPath.parent(t.node.id).flatMap { tasks[$0] }?.pathChildren -= 1
        tasks[t.node.id] = nil
        order.removeAll { $0 === t }
    }

    mutating func set(_ t: Task, _ state: TaskState, _ reason: TaskWaitReason? = nil, at: Date) {
        t.node.state = state
        t.node.waitReason = reason
        t.setAt = at
        survey = nil
    }

    /// Work on it began, unless it already had.
    mutating func begin(_ t: Task, at: Date, mark: Bool = true) {
        if mark { set(t, .running, at: at) }
        t.node.startedAt = t.node.startedAt ?? at
        begun = true
    }

    /// Something happened on `t` (nil: on the run); `work` when it was work on it (not declaring or
    /// closing a task nobody had started), which counts toward its working time.
    mutating func touch(_ t: Task?, at: Date, work: Bool = true) {
        if let t {
            t.node.lastActivityAt = max(t.node.lastActivityAt ?? at, at)
            if work { t.stretches.mark(at) }
        }
        lastActivity = max(lastActivity, at)
        stretches.mark(at)
    }

    /// Activity clears a wait on the attempt's task (past its grace).
    mutating func activity(on a: Attempt, at: Date) {
        let t = tasks[a.task]
        if let t, t.node.state == .waiting, let w = t.wait, at > w.clearAfter { set(t, .running, at: at) }
        touch(t, at: at)
    }

    /// A terminal op closes the task and every open task beneath it, agents placed there included.
    @discardableResult
    mutating func close(_ path: String, as state: TaskState, _ field: WritableKeyPath<TaskNode, String?>, _ text: String?, at: Date) -> Task? {
        guard let closing = ensure(path, at: at, declared: true) else { return nil }
        closing.node[keyPath: field] = TaskText.note(text) ?? closing.node[keyPath: field]
        for t in order where t === closing || !t.node.state.isTerminal && sequence(first: t, next: parent(of:)).contains(where: { $0 === closing }) {
            let working = t.inWork
            set(t, state, at: at)
            touch(t, at: at, work: working)
        }
        return closing
    }

    mutating func upsert(_ spec: TaskEvent.AttemptSpec, at: Date) {
        let known = attempts[spec.key], a = known ?? Attempt(TaskAttempt(key: spec.key, startedAt: at, lastActivityAt: at))
        let title = TaskText.title(spec.title)
        attempts[spec.key] = a
        a.now.kind = spec.kind
        a.now.agentType = spec.agentType ?? a.now.agentType
        a.now.model = spec.model ?? a.now.model
        a.now.provider = spec.provider ?? a.now.provider
        a.now.title = title ?? a.now.title
        a.now.parentKey = spec.parentKey ?? a.now.parentKey
        a.now.lastActivityAt = max(a.now.lastActivityAt, at)
        let resumed = a.now.endedAt.map { at > $0 } ?? false
        if resumed { a.now.endedAt = nil; a.now.outcome = nil }
        // The orchestrator: tracked for activity and tokens, never a task of its own.
        if known == nil ? spec.kind == .session : a.task.isEmpty {
            return a.now.kind == .session ? orchestratorActive(at: at) : touch(nil, at: at)
        }
        let old = tasks[a.task], tag = spec.taggedPath.flatMap { $0 == a.task ? nil : $0 }
        if let tag, let bound = bindTarget(tag, at: at, title: title) {
            // The tag may arrive after the attempt was first seen (a hook fires before the observer
            // reads the prompt): move it, and drop the implicit task it leaves empty.
            if let old {
                old.attempts.removeAll { $0 === a }
                if old.ownerAttempt == spec.key, old.attempts.isEmpty, !order.contains(where: { parent(of: $0) === old }) { remove(old) }
            }
            return attach(a, to: bound, at: at)
        }
        if known != nil {
            if let old, old.ownerAttempt == spec.key {
                if let tag { old.anchor = anchor(forMistyped: tag) }
                // A label arriving later (the observer after a hook) names the agent's own task.
                old.node.title = title ?? old.node.title
            }
            if resumed, let old, reopen(old, at: at) { old.node.attempts.retries += 1 }
            return activity(on: a, at: at)
        }
        let id = TaskPath.implicit(forAttempt: spec.key)
        if let t = tasks[id] { return attach(a, to: t, at: at) }
        let t = Task(id, title: title ?? TaskText.title(spec.agentType) ?? spec.key, at: at)
        t.ownerAttempt = spec.key
        if let tag {
            t.anchor = anchor(forMistyped: tag)
        } else if spec.parentKey.map({ attempts[$0]?.now.kind == .session }) ?? true {
            // Spawned while the orchestrator works on one plan item: helping with it.
            t.anchor = mirroredInProgress
        }
        attach(a, to: insert(t), at: at)
    }

    /// The task a tag binds an agent to: one that exists, or (with no plan yet) one it creates.
    /// Nil once there is a plan and the tag names a task it doesn't have.
    mutating func bindTarget(_ tag: String, at: Date, title: String?) -> Task? {
        tasks[tag] ?? (hasPlan ? nil : ensure(tag, at: at, declared: false, title: title))
    }

    /// Where a helper with a mistyped tag sits: the deepest task of that path the run has.
    func anchor(forMistyped path: String) -> String {
        TaskPath.ancestors(path).last { tasks[$0] != nil } ?? mirroredInProgress ?? ""
    }

    /// The one item of a mirrored plan in progress.
    var mirroredInProgress: String? {
        let items = mirrorActive ? order.filter { $0.mirrored && $0.node.state == .running } : []
        return items.count == 1 ? items[0].node.id : nil
    }

    mutating func attach(_ a: Attempt, to t: Task, at: Date) {
        // Agents working side by side aren't retries: only one that starts after the others ended is.
        let afterEnd = !t.attempts.isEmpty && t.attempts.allSatisfy { a in
            a.now.endedAt.map { $0 <= at } ?? (at.timeIntervalSince(a.now.lastActivityAt) > abandonAfter)
        }
        a.task = t.node.id
        t.attempts.append(a)
        let reopened = reopen(t, at: at)
        if (afterEnd && !t.restarted) || reopened { t.node.attempts.retries += 1 }
        t.restarted = false
        begin(t, at: at, mark: false)
        activity(on: a, at: at)
    }

    /// A new attempt after a terminal state reopens the task.
    mutating func reopen(_ t: Task, at: Date) -> Bool {
        guard t.node.state.isTerminal, at > t.setAt else { return false }
        set(t, .running, at: at)
        return true
    }

    /// Ends every open agent, and what the run waited for.
    mutating func cutShort(at: Date) {
        for a in attempts.values where a.now.isActive && !a.task.isEmpty { a.now.endedAt = at; a.now.outcome = .interrupted }
        runWait = nil
    }

    /// Mirrors the harness's plan list: one task per item, items no longer listed dropped.
    mutating func mirror(_ items: [TaskPlanItem], at: Date) {
        var listed: Set<String> = []
        for (i, item) in items.enumerated() {
            let clean = TaskRunID.clean(item.id, limit: 120), base = clean.isEmpty ? "item-\(i + 1)" : clean
            var id = TaskFold.planPrefix + base, n = 2
            while !listed.insert(id).inserted { id = "\(TaskFold.planPrefix)\(base)-\(n)"; n += 1 }
            if tasks[id] == nil { insert(Task(id, title: base, at: at)).mirrored = true }
            let t = tasks[id]!
            t.node.title = TaskText.title(item.title) ?? base
            let state: TaskState = switch item.status {
            case .pending: .planned
            case .inProgress: .running
            case .completed: .done
            case .cancelled: .cancelled
            }
            guard t.node.state != state else { continue }
            let working = state == .running || t.node.state == .running
            set(t, state, at: at)
            if state == .running { t.node.startedAt = t.node.startedAt ?? at }
            touch(t, at: at, work: working)
        }
        for t in order where t.mirrored && !listed.contains(t.node.id) { remove(t) }
        mirrorActive = order.contains(where: \.mirrored)
        touch(nil, at: at)
    }

    // MARK: Bookkeeping

    mutating func surveyed() -> (waits: Set<TaskWaitReason>, orchestrators: [Task]) {
        if let survey { return survey }
        let waits = Set(order.lazy.filter { $0.node.state == .waiting }.compactMap(\.node.waitReason))
        let own = order.filter { $0.node.state == .running && $0.ownerAttempt == nil && $0.pathChildren == 0 && !$0.isBusy }
        survey = (waits, own)
        return (waits, own)
    }

    /// Opens or closes the spans waiting for input and for a limit.
    mutating func noteWaits(at: Date) {
        let waits = surveyed().waits
        for i in waited.indices {
            let waiting = waits.contains(waited[i].reason) || runWait?.reason == waited[i].reason
            if waiting, waited[i].since == nil {
                waited[i].since = at
            } else if !waiting, let since = waited[i].since {
                waited[i].closed.append(since..<at)
                waited[i].since = nil
            }
        }
    }

    /// Gives the session tokens seen since the last change to the tasks the orchestrator is doing,
    /// split by effort. Done in whole tokens, the remainder to the first task, so splitting a
    /// stretch of activity differently never changes the result.
    mutating func flushSessionTokens() {
        guard pendingSessionTokens > 0 else { return }
        let pool = pendingSessionTokens, tasks = surveyed().orchestrators.sorted { $0.node.id < $1.node.id }, total = tasks.sum(\.node.effort)
        pendingSessionTokens = 0
        var rest = pool
        for t in tasks {
            // Efforts are any positive number: a share that isn't a count (the weights overflowed) is none.
            let share = Int64(exactly: (Double(pool) * t.node.effort / total).rounded(.down)).map { max(0, min($0, pool)) } ?? 0
            t.node.tokens += share
            rest -= share
        }
        tasks.first?.node.tokens += rest
    }
}
