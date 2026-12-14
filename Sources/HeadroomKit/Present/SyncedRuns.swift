import Foundation

/// What a phone notification about a run says.
public struct RunAlertCopy: Sendable, Hashable {
    public var title: String
    public var body: String
}

extension RunsPresenter {
    /// `r` as this Mac syncs it: structure and state, its titles and rows only with `names`, and a
    /// pending question's wording only with `question` as well.
    public func digest(_ r: TaskRun, id: String, names: Bool, question: Bool) -> RunDigest {
        func label(_ s: String) -> String { String(s.prefix(Self.maxTitle)) }
        let working = r.time.working
        var d = RunDigest(id: id, harness: r.harness.map { String($0.prefix(40)) }, state: r.state, waitReason: r.waitReason, stale: r.stale,
                          progress: r.progress, mustHaves: r.mustHaves, etaSeconds: r.etaSeconds, tokens: r.tokens, warning: r.warning,
                          hasDeclaredTasks: r.hasDeclaredTasks, startedAt: r.startedAt, updatedAt: r.updatedAt, counts: .of(r),
                          finishedEarlier: r.finishedEarlier, segments: segments(r), workingSeconds: working > 0 ? working.rounded() : nil,
                          mirrored: r.mirrored, abandoned: r.abandoned, left: r.left)
        if let t = r.turnSeconds, r.yourTurn, t > 0 { d.turnSeconds = t.rounded() }
        if r.isSettled {
            let models = r.tokensByModel.filter { $0.value > 0 }.sorted { ($0.value, $1.key) > ($1.value, $0.key) }.prefix(Self.maxModels)
            d.receipt = .init(seconds: max(0, r.updatedAt.timeIntervalSince(r.startedAt)).rounded(),
                              // Two names can be cut to the same 60 characters: they add up.
                              tokensByModel: Dictionary(models.map { (String($0.key.prefix(60)), $0.value) }, uniquingKeysWith: +),
                              time: r.time.total > 0 ? r.time : .zero,
                              optionalFailed: r.nodes.count { $0.leaf && $0.importance == .optional && [.failed, .partial].contains($0.state) },
                              scopeChanges: max(0, r.scopeChanges), retries: max(0, r.nodes.reduce(0) { $0 + $1.attempts.retries }))
        } else {
            // Clock times from now, not seconds from the last event, so the finish never reads
            // early; to the minute, so one that moves by seconds doesn't count as a change.
            func minute(_ d: Date) -> Date { Date(timeIntervalSince1970: (d.timeIntervalSince1970 / 60).rounded() * 60) }
            func ahead(_ seconds: Double?) -> Date? { seconds.map { minute(now.addingTimeInterval($0)) } }
            d.finishAt = ahead(r.etaSeconds)
            if let lo = r.etaLowSeconds, let hi = r.etaHighSeconds, hi >= lo { (d.finishLow, d.finishHigh) = (ahead(lo), ahead(hi)) }
            if var l = r.limitOutlook, l.pauseAt != nil || l.finishAt != nil || l.share != nil {
                (l.pauseAt, l.resumeAt, l.finishAt) = (l.pauseAt.map(minute), l.resumeAt.map(minute), l.finishAt.map(minute))
                l.share = l.share.map { Self.share($0, places: 100) }
                (l.tokensNeeded, l.roomTokens) = (l.tokensNeeded.map { $0 / 10_000 * 10_000 }, l.roomTokens.map { $0 / 10_000 * 10_000 })
                d.limit = l
            }
        }
        guard names else { return d }
        let picked = digestRows(r, cap: Self.syncedRows)
        (d.title, d.rows, d.moreRows, d.finishedRows) = (r.bestTitle.map(label), picked.rows, picked.more, picked.finished)
        if question, r.state == .waiting, r.waitReason == .input, let q = r.question,
           let text = q.text.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty {
            d.question = .init(text: String(text.prefix(TaskQuestion.maxLength)), options: q.options.prefix(4).map { String($0.prefix(60)) },
                               asker: q.task.flatMap { id in r.nodes.first { $0.id == id }?.title }.map(label))
        }
        return d
    }

    /// A share held to 0…1 and rounded, so it doesn't take more bytes than it's worth.
    private static func share(_ x: Double, places: Double) -> Double { (min(max(x, 0), 1) * places).rounded() / places }

    /// The task map: counted leaves in plan order, each as wide as its share (its effort when the
    /// fold gave no shares), neighbours merged when there are more than fit.
    private func segments(_ r: TaskRun) -> [RunDigest.Segment] {
        let leaves = r.hasDeclaredTasks ? r.nodes.filter { $0.leaf && $0.counted } : []
        var weights = leaves.map { max(0, $0.share) }
        if weights.reduce(0, +) <= 0 { weights = leaves.map { $0.effort > 0 ? $0.effort : 1 } }
        let sum = weights.reduce(0, +), size = max(1, Int((Double(leaves.count) / Double(RunDigest.maxSegments)).rounded(.up)))
        func fill(_ n: TaskNode) -> Double {
            switch n.state {
            case .done, .failed, .partial, .skipped, .cancelled: 1
            case .planned: 0
            default: n.fraction ?? n.steps.map { $0.total > 0 ? Double($0.done) / Double($0.total) : 0 } ?? max(n.progress.done, n.progress.estimate)
            }
        }
        return stride(from: 0, to: leaves.count, by: size).map { start in
            let part = zip(leaves, weights).dropFirst(start).prefix(size), w = part.reduce(0) { $0 + $1.1 / sum }
            // The most pressing member speaks for a merged block.
            let lead = part.map(\.0).min { $0.attention < $1.attention }!, critical = part.contains { $0.0.importance == .critical }
            return .init(weight: Self.share(w, places: 1000), fill: Self.share(w > 0 ? part.reduce(0) { $0 + $1.1 / sum * fill($1.0) } / w : 0, places: 100),
                         state: lead.state, waitReason: lead.state == .waiting ? lead.waitReason : nil, stale: lead.stale,
                         importance: critical ? .critical : lead.importance)
        }
    }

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
            return RunDigest.Row(title: String(n.title.prefix(Self.maxTitle)), state: n.replacedBy != nil ? .skipped : n.state, waitReason: n.waitReason, stale: n.stale, depth: depth,
                                 steps: steps, importance: n.importance, quiet: !n.counted || n.state == .skipped || n.state == .cancelled,
                                 startedAt: n.startedAt, endedAt: n.endedAt, lastActivityAt: n.lastActivityAt,
                                 estimate: n.state.isTerminal ? nil : Self.share(n.progress.estimate, places: 100))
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
