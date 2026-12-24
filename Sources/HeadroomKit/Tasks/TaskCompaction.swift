import Foundation

/// Keeps long observed runs small. A session that runs for days collects a node per agent it ever
/// spawned (one real session reached 1,004); the finished ones from yesterday tell nobody anything
/// a count can't. Declared runs are left alone: their tree is the plan someone wrote.
public enum TaskCompaction {
    /// Finished work stays listed this long after it ended.
    public static let keepFinished: TimeInterval = 86400

    /// Drops done and skipped nodes that ended before `now - keep` and have nothing left under
    /// them, deepest first (so a finished spawner goes once its agents have). Failed and cancelled
    /// nodes stay: they are what someone comes back to look for. The run's progress, state, tokens
    /// and the remaining nodes are untouched; `finishedEarlier` counts what went.
    public static func compact(_ run: TaskRun, now: Date, keep: TimeInterval = keepFinished) -> TaskRun {
        guard !run.hasDeclaredTasks, !run.nodes.isEmpty else { return run }
        var keptParents: Set<String> = []
        // Display order is depth first, so walking it backwards meets children before their parent.
        let kept = run.nodes.reversed().filter { n in
            let ended = n.endedAt ?? n.lastActivityAt ?? n.startedAt ?? now
            if n.state == .done || n.state == .skipped, ended < now.addingTimeInterval(-keep), !keptParents.contains(n.id) { return false }
            if let p = n.parent { keptParents.insert(p) }
            return true
        }
        guard kept.count < run.nodes.count else { return run }
        var r = run
        r.nodes = kept.reversed()
        r.finishedEarlier = (run.finishedEarlier ?? 0) + run.nodes.count - kept.count
        return r
    }
}

extension TaskCompaction {
    /// Lines of a run's observed file (by index) whose activity can go without changing its fold.
    ///
    /// The fold reads an `attempt.activity` of an open attempt only for times and running totals:
    /// last activity and token totals (maxima), working stretches (activity within
    /// `TaskFold.workingGap` joins up), session tokens (handed out when anything else happens) and
    /// waits cleared by the first activity after them. So within a stretch of one attempt's
    /// activity with nothing between but other attempts' activity, a line can go when its
    /// neighbours are within the gap of each other and the next one's total covers its own (a line
    /// may carry none): the first and last stay, every other kind of
    /// event, the end of a wait's grace and an attempt's first activity break the stretch, and
    /// nothing goes from the last `TaskFold.recentLookback` plus an hour, which the recent token
    /// rate reads sample by sample.
    static func droppableActivity(journal: [TaskEvent], observed: [TaskEvent?]) -> Set<Int> {
        // Fold order: by time, ties in file order with the journal first.
        let items = (journal.map { ($0, nil) } + observed.enumerated().compactMap { line, e in e.map { ($0, line) } } as [(event: TaskEvent, line: Int?)])
            .ordered(by: \.event.at)
        guard let first = items.first, let last = items.last else { return [] }
        let cutoff = last.event.at.addingTimeInterval(-(TaskFold.recentLookback + 3600))

        var drop: Set<Int> = []
        var stretches: [String: [(at: Date, tokens: Int64, line: Int?)]] = [:]
        var deadlines: [Date] = []
        // The fold itself, to know which attempts are open. An end closes the session's own too, which the fold leaves
        // open, until that starts again.
        var closed: [String: Date] = [:]
        var run = RunBuilder(id: "", at: first.event.at, abandonAfter: TaskFold.defaultAbandonAfter)
        func settle() {
            for seq in stretches.values where seq.count > 2 {
                var kept = seq[0].at
                for (a, next) in zip(seq.dropFirst(), seq.dropFirst(2)) {
                    if let line = a.line, next.at < cutoff, next.tokens >= a.tokens, next.at.timeIntervalSince(kept) <= TaskFold.workingGap {
                        drop.insert(line)
                    } else {
                        kept = a.at
                    }
                }
            }
            stretches = [:]
        }
        for (e, line) in items {
            if case .activity(let key, nil, let tokens) = e.op, run.isOpen(key), closed[key] == nil, !deadlines.contains(where: { e.at >= $0 }) {
                stretches[key, default: []].append((e.at, tokens ?? 0, line))
            } else {
                settle()
                deadlines.removeAll { e.at >= $0 }
                switch e.op {
                case .wait where e.source == .agent || e.source == .user: deadlines.append(e.at.addingTimeInterval(TaskFold.waitGrace))
                case .attempt(let spec): if let end = closed[spec.key], e.at > end { closed[spec.key] = nil }
                case .end, .abandon: closed.merge(run.attempts.keys.filter(run.isOpen).map { ($0, e.at) }) { first, _ in first }
                default: break
                }
            }
            run.apply(e)
        }
        settle()
        return drop
    }
}

extension TaskRun {
    /// The title the agent gave the run; nil while it's only the run's id (a session UUID) or blank.
    public var agentTitle: String? { namedTitle(title) }

    /// The best available name, with the agent's declaration taking precedence.
    public var bestTitle: String? { agentTitle ?? sessionTitle.flatMap(namedTitle) }

    private func namedTitle(_ title: String) -> String? {
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, t != id, UUID(uuidString: t) == nil else { return nil }
        return t
    }
}
