import Foundation

/// Reading a run once its events are in: its tasks as a tree, settled bottom-up, then the run as a whole. Used up by it: the
/// tasks' nodes turn from what was declared into what is shown.
extension RunBuilder {
    // MARK: Placing

    /// The parent of a task: its anchor, its path parent, or for an implicit task the task its
    /// spawning attempt works on (root when unknown, or when that would make a cycle).
    func parent(of t: Task) -> Task? {
        let target = claimedParent(of: t)
        guard t.ownerAttempt != nil else { return target }
        // Refuse a placement that would put the task beneath itself.
        var seen: Set = [ObjectIdentifier(t)], above = target
        while let a = above {
            guard seen.insert(ObjectIdentifier(a)).inserted else { return nil }
            above = claimedParent(of: a)
        }
        return target
    }

    func claimedParent(of t: Task) -> Task? {
        if let anchor = t.anchor { return tasks[anchor] }
        guard let owner = t.ownerAttempt else { return TaskPath.parent(t.node.id).flatMap { tasks[$0] } }
        return attempts[owner]?.now.parentKey.flatMap { attempts[$0] }.flatMap { tasks[$0.task] }
    }

    /// Every task under `root` in display order: depth first, children in the order they appeared.
    func tree(under root: Task) -> [Task] {
        var tops: [Task] = []
        /// Puts the top-level tasks that belong in `group` there, and it first.
        func gather(into group: Task, _ belongs: (Task) -> Bool) {
            group.children = tops.filter(belongs)
            if !group.children.isEmpty { tops = [group] + tops.filter { !belongs($0) } }
        }
        for t in order {
            if let p = parent(of: t) { p.children.append(t) } else { tops.append(t) }
        }
        // Work from before the first declaration: top-level tasks nobody declared, with nothing
        // declared beneath them.
        if let firstDeclaredAt {
            let declared = Set(order.lazy.filter(\.node.declared).map { TaskPath.components($0.node.id)[0] })
            let earlier = Task(TaskFold.earlierID, title: TaskFold.earlierTitle, at: firstDeclaredAt)
            earlier.inEarlier = true
            gather(into: earlier) { !declared.contains($0.node.id) && $0.createdAt < firstDeclaredAt }
        }
        // Jobs the session finished before the one it's on: grouped, and out of the run's figures.
        if let jobStart {
            let session = Task(TaskFold.sessionID, title: TaskFold.sessionTitle, at: run.startedAt)
            session.past = true
            gather(into: session) { $0.createdAt < jobStart }
        }
        root.children = tops
        var all: [Task] = []
        func place(_ t: Task, under p: Task) {
            t.node.parent = p === root ? nil : p.node.id
            t.node.depth = p.node.depth + 1
            t.past = t.past || p.past
            // Helpers never count once there is a plan, except among the earlier work.
            t.helper = hasPlan && !p.inEarlier && t.ownerAttempt != nil
            t.inEarlier = t.inEarlier || p.inEarlier
            t.node.steps = t.total.map { TaskSteps(done: t.step ?? 0, total: $0) }
            // What took over from a failed task, while it hasn't failed (or been cancelled) itself.
            let next = t.node.replacedBy.flatMap { tasks[$0] }?.node.state
            if next == nil || next == .failed || next == .cancelled { t.node.replacedBy = nil }
            all.append(t)
            for c in t.children { place(c, under: t) }
            t.parts = t.children.filter { !$0.helper }
        }
        for t in tops { place(t, under: root) }
        root.parts = tops.filter { !$0.helper && !$0.past }
        if root.parts.isEmpty { root.parts = tops }
        return all
    }

    // MARK: Settling

    /// A task with no children that count, as its declared state and the agents on it leave it.
    func settled(_ t: Task, gone: Bool) -> TaskNode {
        var node = t.node
        let newest = t.attempts.map(\.now).filter(\.isActive).map(\.startedAt).max(), lastEnd = t.attempts.compactMap(\.now.endedAt).max()
        // Whether what was declared is newer than what the agents have done since.
        let holds = switch node.state {
        case .waiting: t.setAt >= newest ?? lastEnd ?? .distantPast
        case .running: newest == nil && t.setAt > lastEnd ?? .distantPast
        default: t.attempts.isEmpty
        }
        if node.state.isTerminal {
            node.endedAt = t.setAt
        } else if holds {
            if node.state == .running, gone { node.state = .parked }
        } else {
            node.waitReason = nil
            node.state = .running
            guard newest == nil else { return node }
            node.confirmed = false
            switch t.attempts.max(by: { $0.now.startedAt < $1.now.startedAt })?.now.outcome {
            case .error: node.state = .failed
            case .interrupted: node.state = .parked
            default: node.state = .done
            }
            if node.state != .parked { node.endedAt = lastEnd }
        }
        return node
    }

    /// Settles a task whose children are: its state, what it adds up to, and whether it counts.
    func settle(_ t: Task, now: Date, gone: Bool, staleAfter: TimeInterval) {
        let attempts = t.attempts.map(\.now), active = attempts.count(where: \.isActive), critical = t.node.importance == .critical
        let seen = attempts.reduce(t.node.lastActivityAt!) { max($0, $1.lastActivityAt, $1.endedAt ?? .distantPast) }
        t.node.attempts = TaskAttemptsSummary(count: attempts.count, active: active, retries: t.node.attempts.retries,
                                             last: attempts.max { $0.startedAt < $1.startedAt })
        t.node.lastActivityAt = t.children.reduce(seen) { max($0, $1.node.lastActivityAt!) }
        t.liveAt = t.children.reduce(seen) { max($0, $1.liveAt) }
        t.node.tokens += attempts.sum(\.tokens)
        t.worked = RangeSet(t.stretches)
        let ownTokens = t.node.tokens, ownSeconds = t.worked.seconds
        t.node.tokens += t.children.sum(\.node.tokens)
        for c in t.children { t.worked.formUnion(c.worked) }
        t.node.workingSeconds = t.worked.seconds
        t.node.leaf = t.parts.isEmpty
        if t.node.leaf {
            t.node = settled(t, gone: gone)
            if t.node.state != .failed { t.node.replacedBy = nil }
            // Skipped and cancelled work was set aside on purpose (the plan changed): it leaves the
            // percent, as a failure an agent worked around does.
            t.node.counted = switch t.node.state {
            case .skipped: false
            case .cancelled: critical
            case .failed: t.node.importance != .optional && t.node.replacedBy == nil
            default: true
            }
            let done = t.node.state == .done
            if critical, t.node.state != .skipped, t.node.replacedBy == nil { t.mustHaves = TaskMustHaves(done: done ? 1 : 0, total: 1) }
            if done, t.node.counted { t.doneLeaves = 1 }
            // A task the orchestrator does itself is as alive as the orchestrator.
            if t.node.state == .running, active == 0 { t.liveAt = max(t.liveAt, lastSessionActivity ?? t.liveAt) }
        } else {
            t.node.replacedBy = nil
            if t.ownerAttempt != nil, !t.helper, !attempts.isEmpty {
                // An undeclared agent that spawned agents is one unit of work beside them.
                var own = settled(t, gone: gone)
                own.effort = TaskEffort.defaultWeight
                own.counted = own.state != .skipped
                own.tokens = ownTokens
                own.workingSeconds = ownSeconds
                t.own = own
            }
            let members = t.members, weighed = members.filter(\.counted), effort = weighed.sum(\.effort)
            (t.node.state, t.node.waitReason) = Self.state(of: members)
            if active > 0, t.node.state != .running, t.node.state != .waiting { t.node.state = .running }
            t.node.startedAt = ([t.node] + t.parts.map(\.node)).compactMap(\.startedAt).min()
            t.node.endedAt = t.node.state.isTerminal ? members.compactMap(\.endedAt).max() : nil
            if !t.effortSet, effort > 0 { t.node.effort = effort }
            t.node.counted = !weighed.isEmpty && !(t.node.importance == .optional && [.failed, .cancelled, .partial].contains(t.node.state))
            t.doneLeaves = t.parts.sum(\.doneLeaves) + (t.own?.state == .done ? 1 : 0)
            t.mustHaves = TaskMustHaves(done: t.parts.sum(\.mustHaves.done), total: t.parts.sum(\.mustHaves.total))
        }
        if t.helper { t.node.counted = false }
        t.node.stale = t.node.state == .running && now.timeIntervalSince(t.liveAt) > staleAfter
    }

    /// Any running child: running. Any waiting: waiting, for the most urgent reason. All finished:
    /// failed when a critical child failed, partial when a normal one did or a critical one was
    /// cancelled (or a child ended partial), skipped when all were skipped, else done. Optional
    /// children never block, and other cancelled work was set aside on purpose, like a skip.
    /// Otherwise planned if nothing started, parked if some finished or were cut short.
    static func state(of all: [TaskNode]) -> (TaskState, TaskWaitReason?) {
        // A failure something else took over from reads as set aside, like a skip.
        func state(_ n: TaskNode) -> TaskState { n.replacedBy == nil ? n.state : .skipped }
        let states = Set(all.map(state))
        if states.contains(.running) { return (.running, nil) }
        if states.contains(.waiting) { return (.waiting, all.filter { $0.state == .waiting }.compactMap(\.waitReason).min()) }
        guard states.allSatisfy(\.isTerminal) else { return (states.isSubset(of: [.planned, .skipped]) ? .planned : .parked, nil) }
        if all.contains(where: { state($0) == .failed && $0.importance == .critical }) { return (.failed, nil) }
        let short = all.contains { n in
            switch state(n) {
            case .cancelled: n.importance == .critical
            case .failed, .partial: n.importance != .optional
            default: false
            }
        }
        return (short ? .partial : states == [.skipped] ? .skipped : .done, nil)
    }

    // MARK: Progress

    /// How far a settled task is, its children's progress known. `perEffort`: tokens, and working seconds, per unit of effort.
    func progress(of t: Task, perEffort rates: (tokens: Double?, seconds: Double?)) -> TaskProgress {
        if t.node.leaf { return progress(of: t.node, reported: t.reported, perEffort: rates) }
        if let own = t.own { t.own!.progress = progress(of: own, reported: t.reported, perEffort: rates) }
        let weighed = t.members.filter(\.counted), total = weighed.sum(\.effort)
        func mean(_ part: KeyPath<TaskProgress, Double>) -> Double { min(1, max(0, weighed.sum { $0.progress[keyPath: part] * $0.effort } / total)) }
        return total > 0 ? TaskProgress(done: mean(\.done), inFlight: mean(\.inFlight), estimate: mean(\.estimate)) : .zero
    }

    func progress(of n: TaskNode, reported: Double?, perEffort rates: (tokens: Double?, seconds: Double?)) -> TaskProgress {
        // Inferred from an agent ending: the best guess, not closed work.
        if n.state == .done { return n.confirmed ? .complete : TaskProgress(done: 0, inFlight: 1, estimate: 1) }
        // Yours: nothing the agents do moves it, so it reads as not begun until it closes.
        guard [.running, .waiting, .parked].contains(n.state), n.waitReason != .you else { return .zero }
        var estimate = reported ?? 0
        if reported == nil, n.effort > 0 {
            if let rate = rates.tokens, rate > 0, n.tokens > 0 {
                estimate = min(TaskFold.maxGuess, Double(n.tokens) / (rate * n.effort))
            } else if let rate = rates.seconds, n.workingSeconds > 0 {
                estimate = min(TaskFold.maxGuess, n.workingSeconds / (rate * n.effort))
            }
        }
        return TaskProgress(done: reported ?? 0, inFlight: n.state == .parked ? 0 : 1 - (reported ?? 0), estimate: estimate)
    }
}

extension RunBuilder.Task {
    /// What makes a parent's state, weight and progress.
    var members: [TaskNode] { parts.map(\.node) + (own.map { [$0] } ?? []) }

    /// The steps or fraction last reported, whichever came later (steps on a tie); a step with no
    /// total known says nothing about how far along.
    var reported: Double? {
        let steps = stepsAt == nil ? nil : node.steps
        guard let steps, fractionAt.map({ $0 <= stepsAt! }) ?? true else { return node.fraction }
        return steps.fraction
    }
}

// MARK: - The run

extension RunBuilder {
    mutating func result(now: Date, staleAfter: TimeInterval, tokensPerEffort: Double?) -> TaskRun {
        flushSessionTokens()
        // What still waits goes on waiting: closed here, and cut to the run's end with the rest.
        clock = max(clock, now)
        for t in order { noteWait(on: t) }
        noteWait(runWait)
        let gone = endedAt != nil, idle = now.timeIntervalSince(lastActivity), silent = idle > abandonAfter
        // An agent silent for longer than `abandonAfter` was cut short.
        for a in attempts.values where a.now.isActive && now.timeIntervalSince(a.now.lastActivityAt) > abandonAfter {
            a.now.endedAt = a.now.lastActivityAt
            a.now.outcome = .interrupted
        }
        let root = Task("", title: "", at: run.startedAt)
        root.node.depth = -1
        let all = tree(under: root)
        for t in all.reversed() + [root] { settle(t, now: now, gone: gone || silent, staleAfter: staleAfter) }
        let rates = (tokens: tokensPerEffort, seconds: TaskFold.rate(all.map(\.node), \.workingSeconds))
        for t in all.reversed() + [root] { t.node.progress = progress(of: t, perEffort: rates) }
        // Each counted task's part of the whole run's weight.
        root.node.share = 1
        for t in [root] + all {
            let total = t.members.filter(\.counted).sum(\.effort)
            for p in t.parts where p.node.counted && total > 0 { p.node.share = t.node.share * p.node.effort / total }
        }
        // Earlier jobs keep their own states and progress, but count toward nothing now.
        for t in all where t.past { t.node.counted = false }
        run.nodes = all.map(\.node)
        run.mustHaves = root.mustHaves
        run.hasDeclaredTasks = hasPlan
        run.mirrored = mirrorActive
        run.tokens = attempts.values.sum(\.now.tokens)
        for a in attempts.values where a.now.tokens > 0 { run.tokensByModel[a.now.model ?? "unknown", default: 0] += a.now.tokens }

        let agents = attempts.values.filter { !$0.task.isEmpty }.map(\.now)
        // The orchestrator isn't working: its turn ended (or the session did) with no agent left, or
        // nothing has happened for `abandonAfter`.
        let quiet = stoppedAt != nil && !agents.contains(where: \.isActive) || silent
        let finish: TaskRunState? = switch root.node.state {
        case .done, .skipped: .done
        case .partial, .cancelled: .partial
        case .failed: .failed
        default: nil
        }
        run.state = quiet ? .stopped : .running
        if let finish {
            // With no plan the agents are the plan, and the orchestrator may spawn more: finished
            // only once its turn ended after the last of them, or the session is over.
            let turnOver = stoppedAt.map { $0 >= agents.compactMap(\.endedAt).max() ?? .distantPast } ?? false
            run.state = hasPlan || gone || silent || turnOver ? finish : .running
        } else if let reason = root.node.waitReason, reason != .you {
            // Only work that's yours waits: the agent's turn goes on, and once it ends, it's your move.
            run.state = gone || silent && reason == .dependency ? .stopped : .waiting
            run.waitReason = run.state == .waiting ? reason : nil
        }
        // The orchestrator itself waiting on a person, while work remains.
        if let reason = runWait?.reason, reason != .you, !run.state.isTerminal, !gone, !(silent && reason == .dependency),
           run.state != .waiting || reason < run.waitReason! {
            run.state = .waiting
            run.waitReason = reason
        }
        // Given up on: never "done", whatever its tasks say.
        if run.abandoned { run.state = finish == .failed ? .failed : .partial; run.waitReason = nil }
        if run.state == .stopped {
            // Stopped with work open: the person's move while the session is there, else left. A run
            // held at a usage limit waits on the limit, not on anyone, so time alone never settles it;
            // its session ending does, like any other.
            let atLimit = root.node.waitReason == .limit || runWait?.reason == .limit
            run.left = gone || !atLimit && (stoppedAt != nil ? idle > TaskFold.leftAfterTurn : silent)
            run.turnEndedAt = stoppedAt
        }
        run.stale = run.state == .running && idle > staleAfter
        run.progress = root.node.progress
        if run.state == .done {
            run.progress = .complete
        } else if !run.state.isTerminal {
            run.progress.done = min(run.progress.done, TaskFold.openCap)
            run.progress.estimate = min(run.progress.estimate, TaskFold.openCap)
        }
        if run.needsInput {
            run.question = runWait?.reason == .input ? runWait?.question
                : all.first { $0.node.leaf && $0.node.state == .waiting && $0.node.waitReason == .input }?.wait?.question
        }
        // A new job with no title of its own is named by the first task declared in it.
        if let jobStart, titleAt.map({ $0 < jobStart.addingTimeInterval(-TaskFold.jobTitleGrace) }) ?? true,
           let first = order.first(where: { $0.node.declared && $0.createdAt >= jobStart }) {
            run.title = first.node.title
        }
        spendTime(now: now, doneLeaves: root.doneLeaves, tokensPerEffort: tokensPerEffort)
        return run
    }

    /// Where the time went (waiting on a person first, then on a limit, then working, then idle), and what it says of the rest.
    mutating func spendTime(now: Date, doneLeaves: Int, tokensPerEffort: Double?) {
        let live = !run.state.isTerminal && run.state != .stopped, end = live ? max(now, run.updatedAt) : run.updatedAt
        func clipped(_ spans: [Range<Date>]) -> RangeSet<Date> { RangeSet(spans).clipped(from: run.startedAt, to: end) }
        let input = clipped(waited[.input] ?? []), limit = clipped(waited[.limit] ?? [])
        let working = clipped(stretches).subtracting(input.union(limit))
        run.time = TaskTimeSplit(working: working.seconds, waitingInput: input.seconds, waitingLimit: limit.subtracting(input).seconds)
        run.time.idle = max(0, end.timeIntervalSince(run.startedAt) - run.time.working - run.time.waitingInput - run.time.waitingLimit)
        if run.state == .stopped, !run.left, let stoppedAt, stoppedAt >= turnStart {
            run.turnSeconds = working.clipped(from: turnStart, to: stoppedAt).seconds
        }
        if run.state == .running { forecast(working: working, doneLeaves: doneLeaves) }
        if live {
            // Tokens per hour over the last 30 minutes of working time (looking back at most three hours).
            let recent = working.clipped(from: end.addingTimeInterval(-TaskFold.recentLookback), to: end).last(TaskFold.recentWindow)
            let tokens = tokenSamples.sum { $0.at > recent.from && $0.at <= end ? $0.tokens : 0 }
            if recent.seconds >= 60 { run.recentTokensPerHour = Double(tokens) / (recent.seconds / 3600) }
        }
        guard !run.state.isTerminal else { return }
        // No figure when a declared effort puts it past what a count holds.
        if let rate = tokensPerEffort, rate > 0 {
            let open = run.nodes.filter { $0.leaf && $0.counted && !$0.state.isTerminal }
            run.tokensToFinish = Int64(exactly: open.sum { rate * $0.effort * (1 - $0.progress.estimate) }.rounded())
        } else if run.progress.estimate >= 0.1, run.tokens > 0 {
            run.tokensToFinish = Int64(exactly: (Double(run.tokens) * (1 - run.progress.estimate) / run.progress.estimate).rounded())
        }
    }

    /// Seconds to finish: what's left of the estimate over the share of the run closed per working
    /// second across the last 45 minutes of working time, falling back to the whole run's rate.
    /// Nothing until two leaves are done or with under a minute of work. The range is wide (half to
    /// double) until five leaves have closed, then narrows, and always spans the other rate's figure.
    mutating func forecast(working: RangeSet<Date>, doneLeaves: Int) {
        let total = run.time.working, window = TaskFold.forecastWindow
        guard doneLeaves >= 2, total >= 60 else { return }
        let closed = run.nodes.filter { $0.leaf && $0.counted && $0.state == .done }.sorted { $0.endedAt! < $1.endedAt! }
        let overall = closed.sum(\.share) / total, recentFrom = working.last(window).from
        let recent = total > window ? closed.sum { $0.endedAt! > recentFrom ? $0.share : 0 } / window : overall
        let rate = recent > 0 ? recent : overall
        guard rate > 0, rate.isFinite else { return }
        let left = max(0, 1 - run.progress.estimate), eta = left / rate, other = rate == recent && overall > 0 ? left / overall : eta
        let spread = doneLeaves < 5 ? 2.0 : max(1.15, 1 + 2.5 / Double(doneLeaves))
        run.etaSeconds = eta
        run.etaLowSeconds = min(eta / spread, other)
        run.etaHighSeconds = max(eta * spread, other)
    }
}
