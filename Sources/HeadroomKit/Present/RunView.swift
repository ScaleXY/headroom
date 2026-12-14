import Foundation

/// One run being presented: this Mac's own as it folded it, or one another Mac synced (`d`),
/// rebuilt as a run from the rows it sent. A synced run knows less, so where this Mac's words name
/// a task its words count them, and they say which Mac to go to.
struct RunView {
    let p: RunsPresenter
    let r: TaskRun
    let d: RunDigest?
    /// This Mac's counts come from its tasks, a synced run's from what its Mac counted.
    let counts: RunCounts
    /// What a page lists: declared leaf tasks (and the replaced ones) or a mirrored plan's steps;
    /// with no plan, every agent, since one that spawned others is still at work itself. Helper
    /// agents under a declared task stay out.
    let leaves: [TaskNode]
    let open: [TaskNode]

    init(_ p: RunsPresenter, _ r: TaskRun, _ d: RunDigest? = nil) {
        self.p = p; self.r = r; self.d = d
        counts = d?.counts ?? .of(r)
        leaves = r.hasDeclaredTasks ? r.jobNodes.filter { $0.leaf && ($0.declared || $0.counted || $0.replacedBy != nil) } : r.nodes
        open = leaves.filter { !$0.state.isTerminal }
    }

    /// The run as its Mac had it, as far as the digest goes: its synced rows as nodes under the
    /// rows above them, and the limit's outlook and forecast for the lanes.
    init(_ p: RunsPresenter, _ d: RunDigest) {
        let rows = d.rows ?? []
        var nodes: [TaskNode] = [], parents: [TaskNode] = []
        for (i, row) in rows.enumerated() {
            parents.removeAll { $0.depth >= row.depth }
            let done = row.state == .done
            let node = TaskNode(id: "\(i)", title: row.title, parent: parents.last?.id, depth: row.depth, state: row.state,
                                waitReason: row.waitReason,
                                stale: row.stale, progress: TaskProgress(done: done ? 1 : 0, inFlight: 0, estimate: row.estimate ?? (done ? 1 : 0)),
                                importance: row.importance, declared: d.planned, leaf: i + 1 >= rows.count || rows[i + 1].depth <= row.depth,
                                counted: !row.quiet, steps: row.steps, startedAt: row.startedAt, endedAt: row.endedAt,
                                lastActivityAt: row.lastActivityAt)
            nodes.append(node); parents.append(node)
        }
        let finish = d.finishAt ?? d.etaSeconds.map { d.updatedAt.addingTimeInterval($0) }
        self.init(p, TaskRun(id: d.id, title: d.title ?? d.id, harness: d.harness, startedAt: d.startedAt, updatedAt: d.updatedAt, state: d.state,
                             waitReason: d.waitReason, stale: d.stale, progress: d.progress, mustHaves: d.mustHaves,
                             etaSeconds: finish?.timeIntervalSince(p.now), tokens: d.tokens, scopeChanges: d.receipt?.scopeChanges ?? 0,
                             warning: d.warning,
                             hasDeclaredTasks: d.planned, nodes: nodes, finishedEarlier: (d.finishedEarlier ?? 0) + (d.finishedRows ?? 0),
                             abandoned: d.abandoned, time: d.workingSeconds.map { TaskTimeSplit(working: $0) } ?? d.receipt?.time ?? .zero,
                             etaHighSeconds: d.finishHigh?.timeIntervalSince(p.now), limitOutlook: d.limit, mirrored: d.mirrored, left: d.left,
                             turnSeconds: d.turnSeconds), d)
    }

    // MARK: Where it stands

    var planned: Bool { r.hasDeclaredTasks }
    /// Its Mac stopped syncing mid-run: nobody knows how it's going since.
    var away: Bool { d?.lastSeen != nil && !r.isSettled }
    /// At work now, as far as anyone knows.
    var moving: Bool { r.state == .running && !r.stale && !away }
    /// Who moves next. A synced run whose Mac went quiet stays with the agent.
    var phase: RunPhase { r.isSettled ? .settled : away ? .working : r.needsInput ? .asks : r.yourTurn ? .yourTurn : .working }
    var openCount: Int { d == nil ? open.count : counts.total - counts.finished }
    var running: Int { (d == nil ? r.isSettled : away || r.state.isTerminal) ? 0 : counts.running }
    /// A session too small to list on its own.
    var short: Bool { d == nil && r.isSettled && !RunsPresenter.worthWatching(r) }

    /// The best guess of how far along it is, or the agents finished of those seen: without a plan
    /// nobody knows how many more will come, so there's no percent.
    var fraction: Double {
        planned ? max(r.progress.done, r.progress.estimate) : counts.total > 0 ? Double(counts.finished) / Double(counts.total) : 0
    }
    /// Whole percent, rounded down, and never 100 until the run is done; the nudge keeps 0.57 at 57.
    var percent: Int? {
        guard planned else { return nil }
        return min(Int((min(max(fraction, 0), 1) * 100 + 1e-9).rounded(.down)), r.state == .done ? 100 : 99)
    }
    var figure: String { percent.map { "\($0)%" } ?? "\(counts.finished)/\(counts.total)" }

    /// Seconds worked: never the days a reopened session sat open. A run with no split (older
    /// records, runs from older Macs) falls back to the time it was open.
    var worked: Double {
        if let w = d?.workingSeconds { return w }
        return r.time.total > 0 ? r.time.working : d?.receipt?.seconds ?? max(0, r.updatedAt.timeIntervalSince(r.startedAt))
    }
    var workedText: String? { Self.atLeastAMinute(worked) }
    static func atLeastAMinute(_ seconds: Double) -> String? { seconds >= 60 ? RunsPresenter.duration(seconds) : nil }
    /// Dollars at API rates, when priced.
    var cost: Double? { d == nil ? p.pricing.flatMap { RunsPresenter.cost(r.tokensByModel, pricing: $0)?.dollars } : d?.cost }

    func noun(_ n: Int) -> String { (!planned ? "agent" : r.mirrored ? "step" : "task") + (n == 1 ? "" : "s") }

    // MARK: Names

    /// What the run is: the agent's declared title, else the title Claude Code or Codex gave the
    /// session, else what ran it. Where it runs goes in the subtitle, and never the session id.
    var title: String { (d == nil ? r.bestTitle : d?.title) ?? Self.untitled(r.harness) }

    /// A run nobody named ("run", not "session": that's the 5-hour window here).
    static func untitled(_ harness: String?) -> String { harnessName(harness).map { "\($0) run" } ?? "Agent run" }

    /// "Claude Code", "Codex", or the harness as written.
    static func harnessName(_ h: String?) -> String? {
        guard let h, !h.isEmpty else { return nil }
        return switch TaskLimits.provider(named: h) {
        case .claude: "Claude Code"
        case .codex: "Codex"
        case .gemini, nil: h
        }
    }

    /// Where a run works: the GitHub org and repo (else the project folder), and the branch
    /// unless it's the default one.
    static func place(repo: String?, project: String?, branch: String?) -> [String] {
        func named(_ s: String?) -> String? { s?.trimmingCharacters(in: .whitespaces).nonEmpty }
        let defaults = ["main", "master", "trunk", "develop", "HEAD"]
        return [named(repo) ?? named(project), named(branch).flatMap { defaults.contains($0) ? nil : $0 }].compactMap { $0 }
    }

    /// Where it runs (the place, or the Mac it synced from), what ran it unless the title already
    /// says, and how long ago it moved.
    var subtitle: String {
        var parts = d.map { [$0.mac] } ?? Self.place(repo: r.repo, project: r.project, branch: r.branch).filter { $0 != title }
        if let h = Self.harnessName(r.harness), title != Self.untitled(r.harness) { parts.append(h) }
        let age = TimeFormat.freshness(since: r.updatedAt, now: p.now)
        parts.append((r.left ? "settled " : r.isSettled ? "finished " : "updated ") + (age == "now" ? "just now" : "\(age) ago"))
        return parts.joined(separator: " · ")
    }

    /// The run's state in plain words (`RunWords`). A left run says how far it got, and that its
    /// must-haves are done when they are.
    var stateText: String {
        if away, let seen = d?.lastSeen {
            let age = TimeFormat.freshness(since: seen, now: p.now)
            return RunWords.macLastSeen(age == "now" ? "1m" : age)
        }
        if !r.abandoned, r.state == .running, r.stale { return RunWords.quiet(p.since(r.updatedAt)) }
        let words = RunWords.state(r.state, waitReason: r.waitReason, abandoned: r.abandoned, limitWarning: r.warning, left: r.left, percent: percent)
        return dotted(words, r.left && r.mustHavesDone ? RunWords.mustHavesDone : nil) ?? words
    }

    /// Rose (`.alert` with `.needsInput`) is for a run that needs you; a failure is `.alert` with
    /// `.failed`, which surfaces draw in their failure colour, never amber: amber is time and limits.
    var look: (RunGlyph, RunTone) {
        if away { return (.stopped, .quiet) }
        if r.abandoned { return (.skipped, .quiet) }
        return switch r.state {
        case .running: r.stale ? (.stale, .warn) : (.running, .progress)
        case .waiting: r.waitReason == .input ? (.needsInput, .alert) : (.waiting, r.waitReason == .limit ? .warn : .neutral)
        case .stopped: (r.left ? .left : .yourTurn, .neutral)
        case .done: (.done, .neutral)
        case .partial: (.partial, .alert)
        case .failed: (.failed, .alert)
        }
    }

    static func look(_ n: TaskNode) -> (RunGlyph, RunTone) {
        if n.replacedBy != nil { return (.skipped, .quiet) }
        return switch n.state {
        case .planned: (.planned, .quiet)
        case .running: n.stale ? (.stale, .warn) : (.running, .progress)
        case .waiting:
            switch n.waitReason {
            case .input: (.needsInput, .alert)
            case .limit: (.waiting, .warn)
            // Yours: nothing is stuck, it's simply the person's to do.
            case .you: (.planned, .neutral)
            default: (.waiting, .neutral)
            }
        case .parked: (.parked, .quiet)
        case .done: (.done, .neutral)
        case .partial: (.partial, .alert)
        case .failed: (.failed, n.importance == .optional ? .quiet : .alert)
        case .skipped, .cancelled: (.skipped, .quiet)
        }
    }

    // MARK: The card

    func card(showDone: Bool = false, sayStart: Bool = false, opened: Set<String> = []) -> RunCardModel {
        let page = page(showDone: showDone, opened: opened), (glyph, tone) = look
        let started = sayStart ? " · " + TimeFormat.shortDayTime(r.startedAt, now: p.now, calendar: p.calendar, locale: p.locale) : ""
        return RunCardModel(id: r.id, title: title + started, subtitle: subtitle, stateText: stateText, glyph: glyph, tone: tone, live: !r.isSettled,
                            declared: planned, needsInput: phase == .asks, provider: TaskLimits.provider(named: r.harness),
                            bar: planned ? r.progress : nil,
                            headline: planned ? figure : counts.total == 0 ? "No agents yet"
                                : "\(counts.finished) of \(counts.total) \(noun(counts.total)) finished",
                            // The limit's forecast says what the warning does, with times.
                            warning: page.limit != nil || away ? nil : r.warning, rows: countsRow.map { [$0] } ?? [], segments: segments,
                            counts: countsText,
                            question: question, receipt: receipt, actions: d == nil ? RunsPresenter.actions(r) : .none, hero: hero, verdict: verdict,
                            rowsTitle: !planned ? "Agents" : r.mirrored ? "Steps" : "Tasks", page: page, mac: d?.mac, phase: phase, line: line,
                            worked: worked,
                            cost: cost, percent: percent, updatedAt: r.updatedAt, lead: lead)
    }

    /// "5 of 11 tasks · 3 running": closed counted leaves over all of them.
    var countsText: String? {
        guard planned, counts.total > 0 else { return nil }
        let done = d == nil ? r.nodes.count { $0.leaf && $0.counted && $0.state == .done } : counts.done
        return dotted("\(done) of \(counts.total) \(noun(counts.total))", runningText)
    }
    private var runningText: String? { running > 0 ? "\(running) running" : nil }

    /// The work of a run synced without names, in one line.
    private var countsRow: RunRowModel? {
        guard let d, d.rows == nil, counts.total > 0 else { return nil }
        let (glyph, tone): (RunGlyph, RunTone) = counts.needsInput > 0 && d.lastSeen == nil ? (.needsInput, .alert)
            : counts.failed > 0 ? (.failed, .alert)
            : counts.running > 0 && d.lastSeen == nil ? (.running, .progress) : (.done, .quiet)
        return RunRowModel(id: "~counts", kind: .counts, glyph: glyph, tone: tone, title: counts.line)
    }

    var hero: RunHeroModel {
        var h = RunHeroModel(number: "\(counts.finished)", unit: "/\(counts.total)", label: "no agents yet", fraction: fraction)
        if let percent {
            h = RunHeroModel(number: "\(percent)", unit: "%", label: countsText ?? "done", fraction: Double(percent) / 100)
        } else if counts.total > 0 {
            h.label = dotted(noun(counts.total) + " finished", runningText) ?? ""
        }
        if r.isSettled || phase == .yourTurn {
            h.side = workedText
            h.sideCaption = h.side.map { _ in r.isSettled ? "working" : "working so far" }
        } else if let f = forecast {
            (h.side, h.sideCaption, h.hourglass) = ("~" + TimeFormat.compact(f.left), "done " + f.done, true)
        } else if let time = Self.atLeastAMinute(r.time.working), !away {
            (h.side, h.sideCaption) = (time, "working")
        }
        return h
    }

    /// The seconds left and when it's done ("~11:45 AM", "10:15–10:35 AM"), while a plan is under way.
    var forecast: (left: Double, done: String)? {
        guard planned, moving else { return nil }
        func clocks(_ at: Date, _ low: Date? = nil, _ high: Date? = nil) -> String {
            guard let low, let high, case let (a, b) = (p.clock(low), p.clock(high)), a != b else { return "~" + p.clock(at) }
            // One meridiem when both share it.
            let shared = [" AM", " PM"].first { a.hasSuffix($0) && b.hasSuffix($0) }
            return String(a.dropLast(shared?.count ?? 0)) + "–" + b
        }
        // The window will pause it: the time left counts the pause.
        if let o = r.limitOutlook, let finish = o.finishAt, d != nil || (o.pauseAt != nil && finish > p.now) {
            return finish > p.now ? (finish.timeIntervalSince(p.now), clocks(finish)) : nil
        }
        if let d { return d.finishAt.flatMap { $0 > p.now ? ($0.timeIntervalSince(p.now), clocks($0, d.finishLow, d.finishHigh)) : nil } }
        func inFives(_ s: Double, _ rule: FloatingPointRoundingRule) -> Date { p.now.addingTimeInterval(s < 600 ? s : (s / 300).rounded(rule) * 300) }
        if let lo = r.etaLowSeconds, let hi = r.etaHighSeconds, hi >= lo {
            return ((lo + hi) / 2, clocks(inFives(lo, .down), inFives(lo, .down), inFives(hi, .up)))
        }
        return r.etaSeconds.map { ($0, clocks(p.now.addingTimeInterval($0))) }
    }

    /// What's happening, in a sentence; then the figures that matter for it.
    var verdict: RunVerdictModel {
        // Failures worked around another way: said plainly, not as failures.
        let replaced = r.nodes.filter { $0.leaf && $0.replacedBy != nil }
        let gaveWay = replaced.count > 1 ? "\(replaced.count) approaches gave way to others"
            : replaced.first.map { "\($0.title) gave way to \(name(of: $0.replacedBy!))" }
        let more = r.state.isTerminal ? dotted(gaveWay, d == nil ? receipt?.footnote : nil)
            : dotted(gaveWay, r.mirrored ? RunWords.fromSessionPlan : nil,
                     d == nil && r.mustHavesDone ? RunWords.mustHavesDone : mustHavesText.map { "must-haves " + $0 })
        return RunVerdictModel(primary: sentence, secondary: more?.capitalizedFirst)
    }

    /// "2 of 3".
    var mustHavesText: String? { r.mustHaves.total > 0 ? "\(r.mustHaves.done) of \(r.mustHaves.total)" : nil }

    private var sentence: String? {
        let mac = d?.mac, tasks = leaves.filter(\.leaf)
        let open = d == nil ? self.open.filter(\.leaf).count : openCount
        if r.abandoned { return open > 0 ? "Closed with \(RunWords.tasks(open)) open." : "Closed." }
        if away, let mac, let seen = d?.lastSeen {
            return "\(mac) stopped syncing \(TimeFormat.freshness(since: seen, now: p.now)) ago, so this may be out of date."
        }
        switch r.state {
        case .running where r.stale:
            return "No activity for \(p.since(r.updatedAt))." + (mac == nil ? " It may be waiting on something outside Headroom's view." : "")
        case .running:
            let doing = (d == nil ? tasks : r.nodes).filter { $0.state == .running }
            if let first = doing.first { return "Working on \(first.title)" + (doing.count > 1 ? " and \(doing.count - 1) more." : ".") }
            return d != nil && counts.running > 0 ? RunWords.tasks(counts.running) + " running." : nil
        case .waiting:
            switch r.waitReason ?? .dependency {
            case .input: return nil
            // The forecast says it, or will: a pause a synced run is in has nothing to add.
            case .limit where limit != nil: return nil
            case .limit where d != nil && r.limitOutlook?.pauseAt != nil && (r.limitOutlook?.resumeAt ?? .distantPast) > p.now: return nil
            case .limit: return r.warning ?? (d == nil ? RunWords.waitingOnLimit(nil) + "." : nil)
            case .dependency, .you: return RunWords.waitingOnTask + "."
            }
        case .stopped where r.left:
            return "\(RunWords.tasks(open)) left open when the session ended. "
                + (mac.map { "Resume it on \($0)." } ?? "Resume it to pick them up, or close the run.")
        case .stopped:
            if d == nil, open > 0, tasks.allSatisfy({ $0.state.isTerminal || $0.yours }) { return "What's left is yours to do." }
            return "The agent ended its turn with \(RunWords.tasks(open)) open. Reply \(mac.map { "on \($0)" } ?? "in the session") to go on."
        case .done:
            if d == nil, let first = r.nodes.first(where: \.lostOptional) {
                return "Everything that counts is done; \(first.title), which was optional, failed."
            }
            if let n = d?.receipt?.optionalFailed, n > 0 { return "Everything that counts is done; \(RunWords.count(n, "optional task")) failed." }
            return !planned ? "Every agent finished." : counts.total == 1 ? "Done." : "All \(counts.total) \(noun(2)) done."
        case .partial, .failed:
            let failed = d == nil ? tasks.filter { $0.lost && ($0.counted || !planned) } : []
            return failed.first.map { "\($0.title) failed" + (failed.count > 1 ? ", and \(failed.count - 1) more." : ".") }
                ?? (d != nil && counts.failed > 0 ? RunWords.tasks(counts.failed) + " failed." : RunWords.partial + ".")
        }
    }

    /// The counted leaves as blocks: closed first, then under way, then untouched, plan order
    /// within each. Empty when the fold gave no shares or there are too many to draw. A synced
    /// run's come as its Mac made them, toned as a row in the same state.
    private var segments: [RunSegment] {
        if let d {
            return d.segments.map { s in
                let node = TaskNode(id: "", title: "", state: s.state, waitReason: s.waitReason, stale: s.stale, importance: s.importance)
                return RunSegment(weight: s.weight, fill: min(max(s.fill, 0), 1),
                                  tone: d.lastSeen != nil && !s.state.isTerminal ? .quiet : Self.look(node).1, critical: s.importance == .critical)
            }
        }
        let drawn = r.nodes.filter { $0.leaf && $0.counted && $0.share > 0 }, total = drawn.reduce(0) { $0 + $1.share }
        guard planned, !r.isSettled || r.left, drawn.count <= RunsPresenter.maxSegments else { return [] }
        func block(_ n: TaskNode) -> RunSegment {
            let fill: Double = n.state == .done || n.state == .failed ? 1 : n.state == .planned ? 0 : min(max(n.progress.estimate, 0), 1)
            return RunSegment(weight: n.share / total, fill: fill, tone: n.state == .done ? .progress : Self.look(n).1,
                              critical: n.importance == .critical, title: n.title, failed: n.state == .failed)
        }
        let moving: Set<TaskState> = [.running, .waiting]
        return (drawn.filter(\.state.isTerminal) + drawn.filter { moving.contains($0.state) }
                + drawn.filter { $0.state == .planned || $0.state == .parked }).map(block)
    }

    /// What it's asking, while it needs you: the harness's question, else the waiting task's note;
    /// from another Mac its wording when that Mac shares it, else (nobody named as asking) where
    /// to answer.
    var question: RunQuestionModel? {
        guard phase == .asks else { return nil }
        if let d, d.question?.text.nonEmpty == nil { return RunQuestionModel(asker: "", text: "Answer it on \(d.mac)") }
        if let (text, options) = d?.question.map({ ($0.text, $0.options) }) ?? r.question.map({ ($0.text, $0.options) }) {
            // A run can wait on you without saying why: the block still says something.
            return RunQuestionModel(asker: RunWords.asking(asker), text: text.nonEmpty ?? RunWords.waitingForAnswer, options: options)
        }
        guard let n = r.nodes.first(where: \.asks), let note = n.waitNote, !note.isEmpty else { return nil }
        return RunQuestionModel(asker: RunWords.asking(n.title), text: note)
    }

    /// The title of the task the question names.
    var asker: String? { d?.question?.asker ?? r.question?.task.flatMap(title(of:)) }

    // MARK: Receipt

    /// How long, how much, how it went and where the time went, once a run is settled.
    var receipt: RunReceiptModel? {
        guard r.isSettled, d == nil || d?.receipt != nil else { return nil }
        let (tasks, note) = tally, changes = r.scopeChanges
        let retries = d?.receipt?.retries ?? r.nodes.reduce(0) { $0 + $1.attempts.retries }
        let foot = dotted(r.jobs.map { "\($0) jobs this session" },
                          changes > 0 ? "Plan changed \(changes == 1 && d == nil ? "once" : RunWords.count(changes, "time")) after it started" : nil,
                          retries > 0 ? RunWords.retries(retries) : nil)
        return RunReceiptModel(duration: RunsPresenter.duration(worked),
                               open: RunsPresenter.duration(d?.receipt?.seconds ?? r.updatedAt.timeIntervalSince(r.startedAt)),
                               tokens: NumberFormat.tokens(r.tokens),
                               cost: cost.map { "about " + NumberFormat.dollars($0, style: d == nil ? .precise : .compact) },
                               tasks: tasks, tasksNote: note, time: d?.receipt?.time ?? r.time, footnote: foot)
    }

    /// "4 of 5" and "tasks · 1 optional failed": the plan's leaves (or the agents seen) and how
    /// the ones that didn't finish ended.
    var tally: (tasks: String, note: String) {
        func words(_ done: Int, of total: Int, _ ends: [(Int, String)]) -> (String, String) {
            ("\(done) of \(total)", ([noun(total)] + ends.filter { $0.0 > 0 }.map { "\($0.0) \($0.1)" }).joined(separator: " · "))
        }
        if let receipt = d?.receipt {
            // Counts leave out what doesn't count toward the run; the receipt names failed optional work too.
            let optional = planned ? receipt.optionalFailed : 0
            return words(planned ? counts.done : counts.finished, of: counts.total + optional,
                         [(counts.failed, "failed"), (optional, "optional failed")])
        }
        let all = r.jobNodes.filter { $0.leaf && ($0.declared || !planned || (r.mirrored && $0.counted)) }
        // Worked around: neither done nor failed, and out of the total.
        let leaves = all.filter { $0.replacedBy == nil }, earlier = planned ? 0 : r.finishedEarlier ?? 0
        func ended(_ state: TaskState) -> Int { leaves.count { $0.state == state } }
        let optional = leaves.count(where: \.lostOptional)
        return words(ended(.done) + earlier, of: leaves.count + earlier,
                     [(all.count - leaves.count, "replaced"), (leaves.count(where: \.lost) - optional, "failed"), (optional, "optional failed"),
                      (ended(.cancelled), "cancelled"), (ended(.skipped), "skipped"), (leaves.count { !$0.state.isTerminal }, "left open")])
    }

    func title(of id: String) -> String? { r.nodes.first { $0.id == id }?.title }
    /// A task's title from its id; the id itself when it isn't there.
    func name(of id: String) -> String { title(of: id) ?? id }
}

extension TaskNode {
    /// Waiting on a person's answer.
    var asks: Bool { state == .waiting && waitReason == .input }
    /// Only a person can do it.
    var yours: Bool { state == .waiting && waitReason == .you }
    /// Failed, all or in part.
    var lost: Bool { state == .failed || state == .partial }
    var lostOptional: Bool { leaf && lost && importance == .optional }
    /// Skipped or cancelled.
    var dropped: Bool { state == .skipped || state == .cancelled }
    /// Doesn't count toward the run.
    var quiet: Bool { !counted || dropped }
}

/// The parts that are there, as every run surface strings them together; nil when none are.
func dotted(_ parts: String?...) -> String? {
    let said = parts.compactMap { $0 }
    return said.isEmpty ? nil : said.joined(separator: " · ")
}

extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
    var nonEmpty: String? { isEmpty ? nil : self }
}

extension RunCardModel {
    /// The compact view's word in place of the time when the run isn't simply running: what needs
    /// you or holds it up ("asks", "your turn", "quiet", "limit", "waiting", "offline"); nil otherwise.
    public var compactFlag: String? {
        switch glyph {
        case .needsInput: "asks"
        case .yourTurn: "your turn"
        case .stale: "quiet"
        case .waiting: tone == .warn ? "limit" : "waiting"
        // A Mac that stopped syncing reads "Mac last seen…": its run isn't stopped, its Mac is away.
        case .stopped: live ? "offline" : nil
        default: nil
        }
    }
}
