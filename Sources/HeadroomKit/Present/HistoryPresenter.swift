import Foundation

/// Past weeks and recent 5-hour sessions, as the Activity tab shows them.
extension Presenter {
    /// Finished weeks (up to the last seven) beside this week so far. With a 5-hour limit, one of the two chips says
    /// how many of the last seven days' sessions hit it, beside one other (ran out, early resets, or unused on average).
    public func pastWeeks(_ input: PaceInput, _ history: AccountHistory?) -> PastWeeksModel {
        var model = PastWeeksModel(provider: input.provider)
        let records = (history?.weeks ?? []).suffix(7), count = records.count
        guard count >= 1, let history, let reading = input.reading, let headline = reading.headline, headline.resetsAt != nil else { return model }
        let a = PacingEngine.analyze(window: headline, samples: input.samples[headline.id] ?? [], now: now), used = 1 - a.remaining
        model.weeks = records.map { r in
            WeekColumn(used: r.finalUsed, ranOutHoursEarly: r.hoursEarly, sessionHits: r.sessionHits, earlyResets: r.earlyReset ? 1 : 0,
                       caption: "Week to \(monthDay(r.scheduledEnd)) · \(r.finalUsed.wholePercent)% used")
        }
        let projected = a.projectedRunOut.map { $0 < a.resetsAt } == true ? 1 : 1 - (a.projectedUnusedAtReset ?? a.remaining)
        model.weeks.append(WeekColumn(used: used, projected: max(projected, used), sessionHits: history.sessionHitsThisWindow,
                                      earlyResets: history.earlyResetAt != nil ? 1 : 0, isCurrent: true, caption: "This week · \(used.wholePercent)% used so far"))
        let plans = (records.map(\.plan) + [reading.plan?.pill]).map { $0.map(PlanCatalog.currentPill) }
        for (i, (old, new)) in zip(plans, plans.dropFirst()).enumerated() {
            if let old, let new, old != new { model.planChange = (i, new) }
        }

        let ranOut = records.filter(\.ranOut).count, early = records.filter(\.earlyReset).count
        let unused = records.map { max(0, 1 - $0.finalUsed) }.reduce(0, +) / Double(count)
        model.chips = [(.rose, "ran out \(ranOut) of \(count)"),
                       early > 0 ? (.spark, "\(early) early reset\(early == 1 ? "" : "s")") : (.azure, "\(unused.wholePercent)% unused avg")]
        // Two chips fit beside the name: with the sessions count, the one other that matters most.
        if reading.session != nil, let hit = sessionsHit(history.recentSessions(now: now)) { model.chips = [model.chips[ranOut > 0 ? 0 : 1], hit.chip] }
        return model
    }

    /// Finished 5-hour sessions of the last seven days and how many hit the limit; nil when there
    /// were none.
    public func sessionsHit(_ sessions: [SessionRecord]) -> PastWeeksModel.SessionsHit? {
        let week = sessions.filter { !$0.inProgress && $0.start > now - 7 * 86400 && $0.start <= now }
        return week.isEmpty ? nil : PastWeeksModel.SessionsHit(hit: week.filter(\.hitLimit).count, total: week.count)
    }

    /// One finished week on its own (PLAN §7): its glide path in the brand color and what came of it.
    public func pastWeek(_ r: WeekRecord, _ provider: Provider) -> (title: String, glide: GlideModel, rows: [DetailRowModel]) {
        let hours = max(r.scheduledEnd.hours(since: r.start), 1), end = min(r.end.hours(since: r.start), hours)
        var points = r.samples.map { GlideModel.Point(t: $0.time.hours(since: r.start), used: $0.used) }
        if points.first.map({ $0.t > 0.5 }) ?? true { points.insert(.init(t: 0, used: 0), at: 0) }
        return ("Week to \(monthDay(r.scheduledEnd)) · \(r.finalUsed.wholePercent)% used",
                GlideModel(hours: hours, windowStart: r.start, nowT: end, points: points,
                           projectionEnd: .init(t: end, remaining: max(0, 1 - r.finalUsed)), state: .onPace, brandLine: provider),
                [DetailRowModel(icon: .ring(used: min(r.finalUsed, 1), level: r.ranOut ? .rose : .normal), label: "Outcome", value: r.outcome,
                                suffix: r.earlyReset ? "reset early" : nil),
                 DetailRowModel(icon: .hourglass, label: "5-hour limit hits", value: "\(r.sessionHits)", suffix: r.plan)])
    }
}

extension WeekRecord {
    /// "Ran out 1 hour early", "Ran out", or "34% renewed unused".
    var outcome: String {
        ranOut ? "Ran out" + (hoursEarly.map { " \($0) hour\($0 == 1 ? "" : "s") early" } ?? "") : "\((1 - finalUsed).wholePercent)% renewed unused"
    }
}
