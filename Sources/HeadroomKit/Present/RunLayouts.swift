import Foundation

/// How a run's own page draws it.
public enum RunPageStyle: Int, CaseIterable, Sendable {
    /// The status, the percent and its facts, the task meter, the limit, then the open tasks.
    case briefing
    /// A time chart: a lane per open task, with now, the limit's pause and the forecast finish.
    case lanes

    public var title: String { self == .briefing ? "Briefing" : "Lanes" }

    public var detail: String {
        self == .briefing ? "What it's doing, how far along, and the open tasks." : "Each task on a timeline, with the limit's pause."
    }
}

/// A run's own page, the same parts for this Mac's runs and synced ones. Rows sync only with task
/// names included and only the open ones, so a synced page counts the finished tasks without
/// listing them; its lanes need the rows' times, which older Macs leave out.
extension RunView {
    /// Open rows on a run page before "and N more".
    static let rowCap = 12
    /// Lanes drawn before the rest are counted.
    static let laneCap = 6

    func page(showDone: Bool = false, opened: Set<String> = []) -> RunPageModel {
        let (groups, open, done, more) = groups(showDone: showDone, opened: opened), unsent = d?.moreRows ?? 0
        let title = r.left || phase == .yourTurn ? "What's left" : r.isSettled ? "Didn't finish" : !planned ? "Agents" : r.mirrored ? "Open steps" : "Open tasks"
        let charted = !r.isSettled && (d == nil || (!away && r.nodes.contains { $0.startedAt != nil }))
        return RunPageModel(status: status, line: pageLine, facts: facts, limit: limit, groups: groups, groupsTitle: title, openCount: open + unsent,
                            doneCount: done, showDone: showDone && done > 0, moreOpen: more + unsent, lanes: charted ? lanes : nil, listsDone: d == nil)
    }

    // MARK: Status

    var status: RunStatusModel {
        func left(_ n: Int) -> String { "\(n) \(noun(n)) left" }
        func named(_ key: String, _ nodes: [TaskNode]) -> RunStatusModel {
            RunStatusModel(key: key, detail: nodes.isEmpty ? nil : nodes.map(\.title).joined(separator: ", "))
        }
        if away { return RunStatusModel(key: stateText) }
        if r.abandoned { return RunStatusModel(key: RunWords.closed, detail: open.isEmpty ? nil : left(open.count) + " open") }
        let doing = open.filter { $0.state == .running }, waiting = open.filter { $0.state == .waiting }
        switch r.state {
        case .running where r.stale:
            let last = doing.max { ($0.lastActivityAt ?? .distantPast) < ($1.lastActivityAt ?? .distantPast) }
            return RunStatusModel(key: "Quiet \(p.since(r.updatedAt))", detail: last.map { "on \($0.title)" })
        case .running:
            // Without names nothing is listed: how many are running comes from the counts.
            let n = d != nil && d?.rows == nil ? counts.running : doing.count
            return named(n == 0 ? RunWords.running : planned ? "\(n) running" : "\(n) \(noun(n)) running", doing)
        case .waiting:
            switch r.waitReason ?? .dependency {
            case .input:
                let asker = d?.question?.asker ?? r.question?.task.flatMap { id in r.nodes.first { $0.id == id }?.title } ?? waiting.first(where: \.asks)?.title
                return RunStatusModel(key: "Waiting on you", detail: asker.map { "\($0) asks" })
            case .limit:
                return RunStatusModel(key: "Paused at the limit", detail: r.limitOutlook?.resumeAt.map { "resumes \(p.clock($0))" })
            case .dependency, .you:
                return RunStatusModel(key: "Waiting", detail: waiting.first.map { $0.waitNote ?? "\($0.title) waits on another task" })
            }
        case .stopped:
            // Must-haves done is said under a left run's status (the verdict), not twice.
            let detail = [open.isEmpty ? nil : left(open.count), r.mustHavesDone && !r.left ? RunWords.mustHavesDone : nil, r.left ? "session ended" : nil]
                .compactMap { $0 }.joined(separator: " · ")
            return RunStatusModel(key: r.left ? RunWords.left(at: percent) : RunWords.yourTurn, detail: detail.isEmpty ? nil : detail)
        case .done, .partial, .failed:
            let lost = leaves.filter { ($0.state == .failed || $0.state == .partial) && $0.replacedBy == nil }
            let ended = r.state == .done || d?.receipt != nil ? tally.tasks + " " + tally.note
                : lost.first.map { $0.title + (lost.count > 1 ? " and \(lost.count - 1) more failed" : " failed") }
            return RunStatusModel(key: RunWords.state(r.state, waitReason: nil), detail: ended)
        }
    }

    /// The Two-line list's second line: the question, the pause, when it's done and what's running.
    private var pageLine: String? {
        if r.isSettled { return receipt.map { $0.tasks + " " + $0.tasksNote + " · " + $0.duration } ?? status.detail }
        if let q = question, !q.asker.isEmpty { return "“\(q.text)”" }
        if let limit { return "Pauses \(limit.pause) at the limit" + (limit.finish.map { " · done \($0)" } ?? "") }
        return [hero.hourglass ? hero.sideCaption : nil, status.detail].compactMap { $0 }.joined(separator: " · ").nonEmpty
    }

    /// The figures beside the percent: when it's done, the must-haves, the tokens; or how long it's
    /// worked; or, settled, how long it took and what it cost.
    private var facts: [RunFactModel] {
        func fact(_ label: String, _ value: String?) -> RunFactModel? { value.map { RunFactModel(label: label, value: $0, mustHave: label == "Must-haves") } }
        if r.isSettled {
            return [fact("Worked", receipt?.duration), fact("Tokens", receipt?.tokens),
                    fact("Cost", receipt?.cost?.replacingOccurrences(of: "about ", with: "~"))].compactMap { $0 }
        }
        let time = hero.hourglass ? fact("Done", hero.sideCaption.map { String($0.dropFirst("done ".count)) })
            : r.time.working >= 60 ? fact("Working", RunsPresenter.duration(r.time.working)) : nil
        return [time, fact("Must-haves", r.mustHaves.total > 0 ? "\(r.mustHaves.done) of \(r.mustHaves.total)" : nil),
                fact("Tokens", r.tokens > 0 ? NumberFormat.tokens(r.tokens) : nil)].compactMap { $0 }
    }

    /// The window empties before the run is done: paused until it resets, then at work until the finish.
    private var pausing: (pause: Date, resume: Date, finish: Date)? {
        guard let o = r.limitOutlook, let pause = o.pauseAt, let resume = o.resumeAt, let finish = o.finishAt,
              p.now < pause, pause < resume, resume < finish else { return nil }
        return (pause, resume, finish)
    }

    /// Only when the run is forecast to hit the limit before it finishes. A synced one shows any
    /// pause still ahead, its finish the run's own forecast when the window has none.
    var limit: RunLimitModel? {
        guard !r.isSettled, !away, let o = r.limitOutlook else { return nil }
        var notes: [String] = []
        if let share = o.share, share > 0 {
            let percent = d == nil ? NumberFormat.percent(min(share, 1)) : "\(Int((share * 100).rounded()))%"
            notes.append("Using \(percent) of what \(o.provider.displayName) is spending now")
        }
        if let need = o.tokensNeeded, d == nil ? need > 0 : o.roomTokens != nil {
            let s = "needs about \(NumberFormat.tokens(need)) more tokens"
                + (o.roomTokens.map { ", the window has room for \(NumberFormat.tokens(max($0, 0)))" } ?? "")
            notes.append(d == nil && notes.isEmpty ? s.capitalizedFirst : s)
        }
        let note = notes.isEmpty ? nil : notes.joined(separator: " · ")
        if let d {
            guard let pause = o.pauseAt, let resume = o.resumeAt, pause > p.now, resume > p.now else { return nil }
            return RunLimitModel(pause: p.shortClock(pause), resume: p.shortClock(max(resume, pause)),
                                 finish: (o.finishAt ?? d.finishAt).map { "~" + p.shortClock($0) }, note: note)
        }
        return pausing.map { RunLimitModel(pause: p.clock($0.pause), resume: p.clock($0.resume), finish: "~" + p.clock($0.finish), note: note) }
    }

    // MARK: Groups

    /// Most pressing first, plan order within each; `yoursFirst` puts what only the person can do
    /// ahead of it all.
    private func pressing(_ nodes: [TaskNode], yoursFirst: Bool) -> [TaskNode] {
        func rank(_ n: TaskNode) -> (Int, TaskAttention) { (yoursFirst && n.yours ? 0 : 1, n.attention) }
        return nodes.enumerated().sorted { (rank($0.element).0, rank($0.element).1, $0.offset) < (rank($1.element).0, rank($1.element).1, $1.offset) }.map(\.element)
    }

    /// Open leaves under their parents' names, most pressing first; settled runs list what didn't
    /// finish instead. `showDone` adds the finished leaves as a last group.
    private func groups(showDone: Bool, opened: Set<String>) -> (groups: [RunGroupModel], open: Int, done: Int, more: Int) {
        let byID = Dictionary(r.nodes.map { ($0.id, $0) }, uniquingKeysWith: { $1 })
        func parent(_ n: TaskNode?) -> TaskNode? { n?.parent.flatMap { byID[$0] } }
        func isDone(_ n: TaskNode) -> Bool { n.state == .done || (r.isSettled && n.state == .skipped && n.replacedBy == nil) }
        func rows(_ nodes: some Sequence<TaskNode>) -> [RunRowModel] { nodes.map { row($0, opened: opened.contains(RunsPresenter.rowKey(run: r.id, row: $0.id))) } }
        let done = leaves.filter(isDone)
        // Live: what's still open, and apart from it what failed. Settled: whatever didn't finish.
        let listed = r.isSettled && !r.left ? leaves.filter { !isDone($0) } : open
        let failed = r.isSettled ? [] : leaves.filter { $0.state == .failed || $0.state == .partial }
        // Yours first on a run that waits on its person: that's what they can do now.
        let shown = pressing(listed, yoursFirst: r.state == .stopped).prefix(Self.rowCap)
        var groups: [RunGroupModel] = []
        for n in shown {
            // "Port the checkout endpoints › Rewrite the routes": the last two ancestors.
            let path = [parent(parent(n)), parent(n)].compactMap { $0?.title }.joined(separator: " › ").nonEmpty
            if let i = groups.firstIndex(where: { $0.title == path }) { groups[i].rows += rows([n]) }
            else { groups.append(RunGroupModel(id: path ?? "~top", title: path, rows: rows([n]))) }
        }
        // Top-level tasks read as "Other" only beside named groups.
        if groups.count > 1, let i = groups.firstIndex(where: { $0.title == nil }) {
            groups.append(RunGroupModel(id: "~top", title: "Other", rows: groups.remove(at: i).rows))
        }
        if !failed.isEmpty {
            // The first few; the count says how many in all.
            groups.append(RunGroupModel(id: "~failed", title: failed.count > 3 ? "Didn't finish · \(failed.count)" : "Didn't finish", rows: rows(failed.prefix(3))))
        }
        if showDone, !done.isEmpty { groups.append(RunGroupModel(id: "~done", title: "Done", rows: rows(done))) }
        // The jobs this session finished before this one: one row each, folded under "This session".
        let earlier = r.earlierJobs
        if !earlier.isEmpty {
            var jobs = rows(earlier)
            for (i, job) in earlier.enumerated() {
                let tasks = r.nodes.filter { n in
                    n.leaf && n.depth > job.depth && sequence(first: n, next: parent).dropFirst().prefix(32).contains { $0.id == job.id }
                }
                if !tasks.isEmpty { jobs[i].steps = "\(tasks.count { $0.state == .done }) of \(tasks.count)" }
            }
            groups.append(RunGroupModel(id: TaskFold.sessionID, title: "\(TaskFold.sessionTitle) · \(earlier.count + 1) jobs", rows: jobs))
        }
        return (groups, listed.count, done.count + (r.finishedEarlier ?? 0), listed.count - shown.count)
    }

    // MARK: Rows

    private func row(_ n: TaskNode, opened: Bool = false) -> RunRowModel {
        let (glyph, tone) = Self.look(n), (note, noteTone) = note(n), quiet = !n.counted || n.state == .skipped || n.state == .cancelled
        // Observed agents never report an outcome, so only a declared plan expects one.
        let unconfirmed = planned && !n.confirmed && n.state.isTerminal
        let detail = [note, n.attempts.retries > 0 ? "retried \(n.attempts.retries)×" : nil, n.attempts.active > 1 ? "\(n.attempts.active) agents" : nil,
                      unconfirmed ? "unconfirmed" : nil].compactMap { $0 }
        let lines = details(n, unconfirmed: unconfirmed)
        return RunRowModel(id: n.id, glyph: glyph, tone: quiet && tone != .alert ? .quiet : tone, title: n.title, marker: marker(n),
                           steps: n.leaf ? n.steps.map { "\($0.done)/\($0.total)" } : nil, tokens: n.tokens > 0 ? NumberFormat.tokens(n.tokens) : nil,
                           detail: detail.isEmpty ? nil : detail.joined(separator: " · "), detailTone: noteTone, quiet: quiet,
                           details: opened && !lines.isEmpty ? lines : nil, opens: !lines.isEmpty)
    }

    private func marker(_ n: TaskNode) -> String? { n.yours ? RunWords.yours.lowercased() : n.importance == .normal ? nil : n.importance.rawValue }

    /// What an opened row shows, in full: the question or wait, evidence, why it failed or was
    /// dropped, its note, how long it took and with how many agents, its tokens. Empty when
    /// there's nothing beyond the row itself (tokens alone are already on the row).
    private func details(_ n: TaskNode, unconfirmed: Bool) -> [RunDetailLine] {
        func line(_ label: String, _ value: String?) -> RunDetailLine? {
            value?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty.map { RunDetailLine(label: label, value: $0) }
        }
        let a = n.attempts, dropped = n.state == .cancelled || n.state == .skipped
        let took = [n.workingSeconds >= 60 ? RunsPresenter.duration(n.workingSeconds) : nil, a.count > 0 ? (a.count == 1 ? "1 agent" : "\(a.count) agents") : nil,
                    a.count > 0 ? (a.retries == 0 ? "no retries" : a.retries == 1 ? "1 retry" : "\(a.retries) retries") : nil].compactMap { $0 }
        let lines = [line(n.asks ? "Asking" : n.yours ? "Yours" : "Waiting", n.state == .waiting ? n.waitNote : nil), line("Evidence", n.evidence),
                     line("Replaced by", n.replacedBy.map(title(of:))),
                     line(dropped ? "Reason" : "Failed because", dropped || n.state == .failed || n.state == .partial ? n.failure : nil),
                     line("Note", n.note != n.evidence ? n.note : nil),
                     line("Outcome", unconfirmed ? "Inferred from its agents ending, not reported" : nil),
                     line(n.state.isTerminal ? "Took" : "So far", took.joined(separator: " · "))].compactMap { $0 }
        return lines.isEmpty || n.tokens <= 0 ? lines : lines + [RunDetailLine(label: "Tokens", value: NumberFormat.tokens(n.tokens))]
    }

    /// The note that matters for the node's state, and its tone.
    private func note(_ n: TaskNode) -> (String?, RunTone) {
        // An approach that failed and was worked around: what took over, quietly.
        if let next = n.replacedBy { return (RunWords.replaced(by: title(of: next)), .quiet) }
        switch n.state {
        case .waiting:
            switch n.waitReason ?? .dependency {
            case .input: return (n.waitNote ?? RunWords.needsInput, .alert)
            // The run's warning names the limit.
            case .limit: return (n.waitNote ?? RunWords.waitingOnLimit(r.warning), .warn)
            case .dependency: return (n.waitNote ?? RunWords.waitingOnTask, .neutral)
            case .you: return (n.waitNote ?? RunWords.yoursNote, .quiet)
            }
        case .failed: return (n.failure ?? RunWords.failed, n.importance == .optional ? .quiet : .alert)
        case .partial: return (n.failure ?? RunWords.partial, .alert)
        case .running where n.stale:
            return ([RunWords.quiet(p.since(n.lastActivityAt ?? p.now)), n.note].compactMap { $0 }.joined(separator: " · "), .warn)
        case .running, .planned: return (n.note, .quiet)
        case .parked: return (n.note ?? RunWords.paused, .quiet)
        case .done: return (n.evidence ?? n.note, .quiet)
        case .cancelled: return (n.failure ?? RunWords.cancelled, .quiet)
        case .skipped: return (n.note ?? RunWords.skipped, .quiet)
        }
    }

    // MARK: Lanes

    /// The run from its start to its forecast finish (or now): a lane per open task, most pressing
    /// first, and one for everything finished. A task that stopped moving shows when: its bar runs
    /// in blue while it worked, then turns rose from the question, or amber from when it went
    /// quiet or hit the limit. A pause at the limit, coming or under way, is a band that work
    /// forecast past it skips.
    var lanes: RunLanesModel {
        typealias Bar = RunLanesModel.Bar
        let start = min(r.startedAt, leaves.compactMap(\.startedAt).min() ?? r.startedAt)
        let nowAt = max(p.now, start.addingTimeInterval(60))

        // The pause: coming, or under way (blocked now, until it resets).
        var pause: (from: Date, to: Date)?, finish: Date?
        if let ahead = pausing {
            pause = (ahead.pause, ahead.resume); finish = ahead.finish
        } else if r.state == .waiting, r.waitReason == .limit, let o = r.limitOutlook, let began = o.pauseAt, let back = o.resumeAt,
                  began <= p.now, back > p.now, case let from = max(start, min(began, r.updatedAt)), from < back {
            // It paused when it last moved: the outlook only knows it's paused as of now.
            pause = (from, back); finish = o.finishAt.flatMap { $0 > back ? $0 : nil }
        } else if moving {
            finish = (r.etaHighSeconds ?? r.etaSeconds).map { p.now.addingTimeInterval($0) }
        }
        // Room past the last thing drawn, so now (or the resume) never sits on the edge.
        let last = max(nowAt, finish ?? nowAt, pause?.to ?? nowAt)
        let end = last.addingTimeInterval(max(last.timeIntervalSince(start) * (finish == nil ? 0.14 : 0.04), 60)), span = end.timeIntervalSince(start)
        func at(_ d: Date) -> Double { min(max(d.timeIntervalSince(start) / span, 0), 1) }
        func clock(_ d: Date) -> String { p.clock(d).replacingOccurrences(of: " AM", with: "").replacingOccurrences(of: " PM", with: "") }
        let nowF = at(nowAt), forecastEnd = finish.map(at) ?? nowF, band = pause.map { at($0.from)...at($0.to) }

        /// Where `share` of the working time left ends, skipping the pause.
        func workingEnd(_ share: Double) -> Double {
            let idle = band.map { max(0, min($0.upperBound, forecastEnd) - max($0.lowerBound, nowF)) } ?? 0
            let need = max(0, forecastEnd - nowF - idle) * share
            guard let b = band, nowF + need > b.lowerBound, b.upperBound > nowF else { return nowF + need }
            return min(b.upperBound + (need - max(0, b.lowerBound - nowF)), forecastEnd)
        }
        /// Forecast from `from` to `to`, broken by the pause.
        func ahead(_ kind: RunLanesModel.BarKind, from: Double, to: Double) -> [Bar] {
            guard to > from + 0.002 else { return [] }
            let pieces = band.map { $0.lowerBound < to && $0.upperBound > from ? [(from, $0.lowerBound), ($0.upperBound, to)] : [(from, to)] } ?? [(from, to)]
            return pieces.filter { $0.0 < $0.1 }.map { Bar(kind: kind, start: $0.0, end: $0.1) }
        }
        /// Worked from when it began until `turned`, then `kind` until now.
        func worked(_ n: TaskNode, until turned: Date? = nil, then kind: RunLanesModel.BarKind) -> [Bar] {
            guard let began = n.startedAt.map(at) else { return [] }
            let stop = max(nowF, began + 0.01)
            guard let turned = turned.map(at), turned > began + 0.004, turned < stop - 0.004 else { return [Bar(kind: kind, start: began, end: stop)] }
            return [Bar(kind: .running, start: began, end: turned), Bar(kind: kind, start: turned, end: stop)]
        }

        func lane(_ n: TaskNode) -> RunLanesModel.Lane {
            let (glyph, tone) = Self.look(n), left = workingEnd(1 - min(max(n.progress.estimate, 0), 0.95))
            let meta = [n.steps.map { "\($0.done)/\($0.total)" }, n.attempts.active > 1 ? "\(n.attempts.active) agents" : nil,
                        n.importance == .optional ? "optional" : nil].compactMap { $0 }
            let (status, statusTone, bars): (String, RunTone, [Bar])
            switch n.state {
            case .running where !n.stale && forecastEnd > nowF:
                // What's left of it: as far as it has to go, by its own progress, within the run's forecast.
                (status, statusTone) = ("~" + clock(start.addingTimeInterval(left * span)), .neutral)
                bars = worked(n, then: .running) + ahead(.forecast, from: nowF, to: left)
            case .running where !n.stale:
                (status, statusTone, bars) = ("Running", tone, worked(n, then: .running))
            case .waiting where n.waitReason == .input:
                // Rose from the question (for this task, or the run's own), else from when it last moved.
                let asked = r.question.flatMap { $0.task == n.id || $0.task == nil ? $0.askedAt : nil } ?? n.lastActivityAt
                (status, statusTone, bars) = ("Asks you" + (asked.map { " · " + p.since($0) } ?? ""), tone, worked(n, until: asked, then: .asking))
            case .waiting where n.waitReason == .limit:
                (status, statusTone) = (pause.map { "Back " + clock($0.to) } ?? "At the limit", tone)
                bars = worked(n, until: pause?.from ?? n.lastActivityAt, then: .held)
                    + (band.map { forecastEnd > $0.upperBound } ?? false ? ahead(.forecast, from: nowF, to: left) : [])
            case .running, .waiting:
                // Quiet, or waiting on something else: amber from when it last moved.
                (status, statusTone) = n.stale ? ("Quiet" + (n.lastActivityAt.map { " " + p.since($0) } ?? ""), tone) : ("Waiting", .quiet)
                bars = worked(n, until: n.lastActivityAt, then: .held)
            case .parked:
                (status, statusTone) = ("Parked", .quiet)
                bars = n.startedAt.map(at).map { [Bar(kind: .held, start: $0, end: max(n.lastActivityAt.map(at) ?? $0, $0 + 0.01))] } ?? []
            default:
                // Not started: the stretch it's forecast to need, at the end of the forecast.
                (status, statusTone) = ("Not started", .quiet)
                bars = ahead(.planned, from: max(nowF, forecastEnd - max((forecastEnd - nowF) * 0.18, 0.04)), to: forecastEnd)
            }
            return .init(id: n.id, title: n.title, meta: meta.isEmpty ? nil : meta.joined(separator: " · "), status: status, statusTone: statusTone, tone: tone,
                         glyph: glyph, mustHave: n.importance == .critical, bars: bars)
        }
        var lanes = pressing(open, yoursFirst: false).prefix(Self.laneCap).map(lane)
        let closed = leaves.filter(\.state.isTerminal)
        if !closed.isEmpty {
            func broke(_ n: TaskNode) -> Bool { n.state == .failed && n.replacedBy == nil }
            let failed = closed.count(where: broke)
            let bars = closed.compactMap { n in
                n.startedAt.map { Bar(kind: broke(n) ? .failed : .done, start: at($0), end: max(at(n.endedAt ?? n.lastActivityAt ?? $0), at($0) + 0.008)) }
            }
            lanes.append(.init(id: "~done", title: "\(closed.count + (r.finishedEarlier ?? 0)) finished", status: failed > 0 ? "\(failed) failed" : nil,
                               statusTone: .alert, tone: .quiet, glyph: failed > 0 ? .failed : .done, bars: bars))
        }

        // Ticks: the start, now, the pause, the finish, and the hours between that leave them room.
        var ticks: [RunLanesModel.Tick] = [.init(label: "NOW", at: nowF, kind: .now), .init(label: clock(start), at: 0, kind: .start)]
        if let pause { ticks += [pause.from, pause.to].map { .init(label: clock($0), at: at($0), kind: .limit) } }
        if let finish, forecastEnd > nowF { ticks.append(.init(label: "~" + clock(finish), at: forecastEnd, kind: .finish)) }
        // At most about five: whole hours, or whole days (named) for a run that spans days.
        let hours = [1, 2, 3, 6, 12, 24, 48, 168].first { span / Double($0 * 3600) <= 5 } ?? 168, unit: Calendar.Component = hours >= 24 ? .day : .hour
        var plain: [RunLanesModel.Tick] = []
        var next = p.calendar.dateInterval(of: unit, for: start)?.end
        while let h = next, h < end {
            plain.append(.init(label: unit == .day ? TimeFormat.weekdayShort(h, calendar: p.calendar, locale: p.locale) : clock(h), at: at(h)))
            // Days step by the calendar: 24 hours on from midnight isn't midnight when the clocks change.
            next = p.calendar.date(byAdding: unit, value: unit == .day ? hours / 24 : hours, to: h) ?? h.addingTimeInterval(Double(hours) * 3600)
        }
        // A label needs about 9% of the width; keep the important ones.
        for t in plain where !ticks.contains(where: { abs($0.at - t.at) < 0.1 }) { ticks.append(t) }
        return RunLanesModel(lanes: lanes, now: nowF, pause: band, finish: finish != nil && forecastEnd > nowF ? forecastEnd : nil, ticks: ticks.sorted { $0.at < $1.at },
                             moreLanes: max(0, open.count - Self.laneCap))
    }
}

/// The Runs tab's list: a run's two-line row, and what the lead card adds.
extension RunView {
    var line: RunLineModel {
        var line = RunLineModel(key: status.key, keyTone: workTone, detail: status.detail, figure: hero.number + hero.unit, time: hero.side)
        // "3 open · 1 for you · must-haves done".
        func open(_ yours: Int = 0, done: Bool) -> String? {
            [openCount > 0 ? "\(openCount) open" : nil, yours > 0 ? RunWords.forYou(yours) : nil, done && r.mustHavesDone ? RunWords.mustHavesDone : nil]
                .compactMap { $0 }.joined(separator: " · ").nonEmpty
        }
        switch phase {
        case .working: break
        case .asks:
            (line.key, line.keyTone, line.time) = ("Asks you", .alert, r.question.map { p.since($0.askedAt) })
            line.detail = question.map { $0.asker.isEmpty ? $0.text : "“\($0.text)”" }
        case .yourTurn:
            (line.key, line.keyTone, line.time) = (RunWords.yourTurn(since: turnEnded), .neutral, workedText)
            line.detail = open(d == nil ? self.open.count(where: \.yours) : 0, done: true)
        case .settled:
            // This Mac's key stays short: "must-haves done" is in the detail.
            line.key = r.left && d == nil ? RunWords.left(at: percent) : stateText
            line.keyTone = [.failed, .partial].contains(look.0) ? .alert : .neutral
            let n = counts.total + (planned && d == nil ? r.finishedEarlier ?? 0 : 0)
            let what = r.left || (r.abandoned && (d != nil || openCount > 0)) ? open(done: d == nil) : n > 0 ? "\(n) \(noun(d == nil ? n : 2))" : nil
            line.detail = [what, workedText.map(RunWords.working)].compactMap { $0 }.joined(separator: " · ").nonEmpty
            (line.figure, line.time) = (cost.map { NumberFormat.dollars($0, style: .precise) }, p.clock(r.updatedAt))
        }
        return line
    }

    /// How long since the turn ended.
    private var turnEnded: String { p.since(r.turnEndedAt ?? r.updatedAt) }
    private var workTone: RunTone { away ? .quiet : r.stale || r.waitReason == .limit ? .warn : r.state == .running ? .progress : .neutral }

    /// The badge, and what's left or under way, for a run that isn't settled.
    var lead: RunLeadModel? {
        switch phase {
        case .settled: return nil
        case .asks: return RunLeadModel(badge: "Asks you", tone: .alert, since: r.question.map { p.since($0.askedAt) + " ago" })
        case .yourTurn:
            let turn = r.turnSeconds.flatMap { $0 >= 60 ? " · worked \(RunsPresenter.duration($0)) this turn" : nil } ?? ""
            return RunLeadModel(badge: RunWords.yourTurn, tone: .neutral, since: turnEnded + " ago" + turn, rows: leadRows,
                                rowsTitle: openCount > 0 ? "What's left · \(openCount)" : nil)
        case .working:
            var lead = RunLeadModel(badge: status.key, tone: d != nil && workTone == .neutral ? .progress : workTone, note: verdict.primary)
            if d == nil, let limit {
                (lead.note, lead.noteTone) = ("Pauses at the limit around \(limit.pause), back \(limit.resume)", .warn)
            } else if d == nil, r.state == .waiting, r.waitReason == .limit {
                let back = r.limitOutlook?.resumeAt.map { " around \(p.clock($0)), when the window resets" }
                (lead.note, lead.noteTone) = ("Picks up again" + (back ?? " when the window resets"), .warn)
            }
            return lead
        }
    }

    /// Lines to read, not to open (the run's page has the details), yours first: those are what
    /// the person can do now. A synced run's come in its Mac's order, parents among them.
    private var leadRows: [RunRowModel] {
        guard d != nil else { return pressing(open, yoursFirst: true).prefix(3).map { n in var line = row(n); line.opens = false; return line } }
        return r.nodes.filter { !$0.state.isTerminal }.prefix(3).map { n in
            var n = n
            n.stale = false
            let (glyph, tone) = Self.look(n)
            return RunRowModel(id: n.id, glyph: glyph, tone: tone, title: n.title, marker: marker(n))
        }
    }
}
