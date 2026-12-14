import Foundation

/// Everything the Pace card needs for one provider, gathered from live state or a fixture.
public struct PaceInput {
    public var provider: Provider
    public var reading: LimitReading?
    /// Glide history per window id.
    public var samples: [String: [UsageSample]] = [:]
    /// Finished 5-hour sessions from about the last day, oldest first: the session graph's trail.
    public var pastSessions: [SessionRecord] = []
    public var fault: Fault? = nil
    /// Tracker-smoothed state, when available (live app). Fixtures use the raw analysis.
    public var smoothedState: PacingState? = nil
    /// Tracker-smoothed states by window id, for every long limit.
    public var smoothedStates: [String: PacingState] = [:]
    public var weekCostMicros: Int64? = nil
    public var planMonthlyOverride: Double? = nil
    /// Start of the current window when it reset early (an early reset happened this week).
    public var earlyResetAt: Date? = nil
    /// Live agent runs spending this provider and their shares of its current spend (live app only).
    public var runSpend: [RunSpend] = []

    /// The reading's limits in their places. Nil without a reading, or without a long window to lead.
    public func stack(now: Date, policy: PacingPolicy = .standard) -> LimitStack? {
        guard let reading else { return nil }
        var states = smoothedStates
        if let id = reading.headline?.id, let smoothedState, states[id] == nil { states[id] = smoothedState }
        return LimitStack(reading: reading, samples: samples, states: states, now: now, policy: policy)
    }

    /// The reading's 5-hour session, when the account has one.
    public func session(now: Date, policy: PacingPolicy = .standard) -> SessionForecast? {
        SessionForecast(window: reading?.session, samples: samples[LimitWindow.sessionID()] ?? [], now: now, policy: policy)
    }

    /// What the account's history adds: every window's samples, an early reset this week, and the finished sessions
    /// from the week (the Limits lane) and at least the last day (the session graph's trail).
    public mutating func add(_ history: AccountHistory, now: Date) {
        let start = reading?.headline?.windowStart
        samples = history.windows.mapValues(\.samples)
        if let session = history.session { samples[LimitWindow.sessionID()] = session.samples }
        pastSessions = history.finishedSessions(since: min(now - (Presenter.sessionTrailHours + 5) * 3600, start ?? .distantFuture), now: now)
        if let early = history.earlyResetAt, let start, early >= start { earlyResetAt = early }
    }
}

extension PaceInput {
    /// The rest is filled in by whoever has it; inside the kit, fixtures use the memberwise initialiser.
    public init(provider: Provider, reading: LimitReading? = nil) {
        self.init(provider: provider, reading: reading, samples: [:])
    }
}

extension Date {
    /// Where the charts put a moment: hours since their left edge.
    func hours(since start: Date) -> Double { timeIntervalSince(start) / 3600 }
}

/// Turns Kit analyses into card models: the single place UI copy is assembled.
public struct Presenter: LocalTime {
    public var now: Date
    public var calendar: Calendar
    public var locale: Locale
    public var policy: PacingPolicy
    public var options: PresentationOptions

    public init(now: Date, calendar: Calendar = Display.calendar, locale: Locale = Display.locale, policy: PacingPolicy = .standard,
                options: PresentationOptions = PresentationOptions()) {
        (self.now, self.calendar, self.locale, self.policy, self.options) = (now, calendar, locale, policy, options)
    }

    public func paceCard(_ input: PaceInput) -> PaceCardModel {
        let p = input.provider, fault = input.fault
        guard let reading = input.reading else {
            let message = fault?.message(for: p, lastGood: nil)
            return PaceCardModel(
                provider: p, freshness: Freshness(text: fault == nil ? "…" : "—", status: fault == nil ? .stale : .error, tooltip: message),
                fault: FaultBannerModel(message: message ?? "Waiting for the first \(p.displayName) reading…", detail: fault.flatMap { retryDetail($0) }))
        }

        let age = now.timeIntervalSince(reading.fetchedAt), read = clock(reading.fetchedAt), message = fault?.message(for: p, lastGood: read)
        var model = PaceCardModel(provider: p, plan: reading.plan?.pill, freshness: Freshness(
            text: TimeFormat.freshness(since: reading.fetchedAt, now: now), status: fault != nil ? .error : age <= 300 ? .fresh : .stale,
            tooltip: message ?? "Updated \(read) · \(reading.source.title)"))
        model.fault = message.map { FaultBannerModel(message: $0, detail: retryDetail(fault, age: age)) }
        model.showsMeter = options.parts.contains(.weekMeter)
        model.showsGlide = options.parts.contains(.weekGraph)
        model.spending = spendSplit(input.runSpend)

        let session = input.session(now: now, policy: policy)
        model.sessionModule = session.map {
            sessionModule($0, weekLeft: reading.headline?.remaining, samples: input.samples[LimitWindow.sessionID()] ?? [], past: input.pastSessions)
        }
        if let stack = input.stack(now: now, policy: policy) {
            limits(stack, input, into: &model)
        } else if let s = session, s.level < .amber {
            // The 5-hour session is one of the tiles, unless there's no long limit to put it by.
            model.rows.append(DetailRowModel(icon: .ring(used: s.used, level: s.level), label: "5-hour session", value: "\(s.remaining.percent) left",
                                             suffix: s.resetsAt.map(clock)))
        }
        if let row = creditsRow(reading) { model.rows.append(row) }
        if let micros = input.weekCostMicros {
            let multiple = PlanComparison.multiple(weeklyCostMicros: micros, plan: reading.plan, monthlyOverrideUSD: input.planMonthlyOverride,
                                                   window: reading.headline?.effectiveDuration ?? 7 * 86400)
            model.rows.append(DetailRowModel(icon: .coin(p), label: "This \(reading.headline?.period ?? "week") at API rates",
                                             value: NumberFormat.dollars(micros: micros, style: .compact),
                                             suffix: multiple.map { NumberFormat.multiple($0, suffix: "plan") }))
        }
        return model
    }

    /// Everything on the card that comes from the long limits: the reservoir, the chart, the verdict and the tiles.
    private func limits(_ stack: LimitStack, _ input: PaceInput, into model: inout PaceCardModel) {
        let lead = stack.lead, left = lead.remaining.wholePercent, captions = heroCaptions(stack), renews = renewalCaption(lead.resetsAt)
        model.hero = HeroModel(
            percentLeft: left, captions: captions, scope: lead.isScoped ? lead.shortLabel : nil, renewCaption: renews,
            renewIn: TimeFormat.renewIn(lead.timeLeft), renewAt: shortDayTime(lead.resetsAt),
            tooltip: "\(left)% of this \(lead.period)'s \(lead.isScoped ? (lead.label ?? "model") + " " : "")allowance left · \(renews)")
        let paused = stack.isSessionBlocked && !stack.broadIsOut
        model.meter = MeterModel(state: lead.isOut ? .veryTight : lead.state, cells: lead.cells, caret: lead.isOut ? nil : lead.timeFraction,
                                 opacity: input.fault != nil ? 0.5 : paused ? 0.45 : 1)

        let start = lead.windowStart
        var g = glide(lead, samples: input.samples[lead.id] ?? [], paused: paused)
        g.neutral = true
        g.ghosts = stack.ghosts.map {
            GlideModel.Ghost(points: points($0, input.samples[$0.id] ?? [], since: start), label: "\(shortName($0)) \($0.remaining.percent)")
        }
        g.ticks = stack.renewalTicks.map {
            GlideModel.Tick(t: $0.resetsAt.hours(since: start), label: "\(shortName($0)) renews \(shortClock($0.resetsAt))".uppercased())
        }
        model.glide = g
        // One chart for the lead and what's under it: the lane and its keys.
        if options.parts.contains(.sessionGraph) {
            model.lane = stack.session.map { sessionLane(g, session: $0, input: input) } ?? dailyLane(g, period: lead.period)
        }
        model.keys = keys(stack, lane: model.lane)

        model.verdict = verdict(for: stack)
        model.callout = callout(stack, earlyResetAt: lead.id == input.reading?.headline?.id ? input.earlyResetAt : nil)
        model.siblings = siblings(stack)
        if stack.broad == nil { model.gapNote = "No weekly limit on other models." }
    }

    // MARK: The 5-hour session

    public func sessionModule(_ session: SessionForecast, weekLeft: Double?, samples: [UsageSample] = [], past: [SessionRecord] = []) -> SessionModuleModel {
        let s = session.isActive ? session : SessionForecast(now: now)
        var m = SessionModuleModel(session: s, subtitle: "\(s.remaining.percent) left", countdown: Self.hoursMinutes(s.timeLeft), caption: "to reset",
                                   forecast: "", startLabel: s.startedAt.map(clock), endLabel: s.resetsAt.map(clock))
        if let reset = m.endLabel { m.subtitle = s.outlook == .blocked ? "back at \(reset)" : m.subtitle + " · resets \(reset)" }
        switch s.outlook {
        case .idle:
            (m.subtitle, m.countdown, m.caption) = ("Full · nothing used yet", "5h", "available")
            m.forecast = "The 5-hour clock starts with your next message."
        case .blocked:
            m.forecast = "Paused until the reset." + (weekLeft.map { " \($0.percent) of the week is still left after it." } ?? "")
        case .comfortable:
            m.forecast = s.leftAtReset.map {
                $0 >= 0.995 ? "Barely touched. Nearly all of it renews unused." : "At this rate about \($0.percent) is left when it resets."
            } ?? "Just started. A forecast follows after ten minutes."
        case .lasts:
            let left = s.leftAtReset ?? 0
            m.forecast = "At this rate it lasts " + (left >= 0.01 ? "to the reset, with \(left.percent) to spare." : "right up to the reset.")
        case .runsOut:
            if let out = s.runsOutAt, let reset = s.resetsAt {
                m.forecast = "At this rate it runs out around \(shortClock(out)), \(Self.hoursMinutes(reset.timeIntervalSince(out))) before the reset."
            }
        }
        // Past the warning the session wears the warning's color; before it, its own pace.
        let state: PacingState = s.level == .normal ? s.pacingState : s.level == .amber ? .tight : .veryTight
        // A fresh session reads as a full meter; the graph still shows the day's earlier sessions.
        if options.parts.contains(.sessionMeter) {
            m.meter = MeterModel(state: state, cells: PacingEngine.cells(remaining: s.remaining),
                                 caret: s.isActive && s.outlook != .blocked ? 1 - s.elapsed : nil)
        }
        if options.parts.contains(.sessionGraph) { m.glide = s.isActive ? sessionGlide(s, samples, state) : trailGlide(past) }
        return m
    }

    /// Hours of 5-hour headroom the session graph shows between sessions, ending now.
    public static let sessionTrailHours: Double = 24

    /// The 5-hour session graph while a session runs. It spans that session, start to reset, so now sits where it
    /// is in the window and the forecast runs on to the reset.
    private func sessionGlide(_ s: SessionForecast, _ samples: [UsageSample], _ state: PacingState) -> GlideModel? {
        guard let start = s.startedAt, let reset = s.resetsAt else { return nil }
        let hours = reset.hours(since: start), nowT = now.hours(since: start)
        let climb = samples.filter { $0.time > start && $0.time <= now }.map { GlideModel.Point(t: $0.time.hours(since: start), used: $0.used) }
        // No even-pace diagonal: the meter above marks even pace.
        var g = GlideModel(hours: hours, windowStart: start, nowT: nowT, points: clipped([.init(t: 0, used: 0)] + climb + [.init(t: nowT, used: s.used)]),
                           projectionEnd: .init(t: nowT, remaining: s.remaining), state: state, evenPaceFrom: nil)
        if s.outlook == .runsOut, let out = s.runsOutAt {
            g.projectionEnd = .init(t: out.hours(since: start), remaining: 0)
            g.runsOut = true
        } else if s.outlook != .blocked, let left = s.leftAtReset {
            g.projectionEnd = .init(t: hours, remaining: left)
            if left >= 0.005 { g.endLabel = "\(left.percent) left at reset" }
        }
        return g
    }

    /// The session graph between sessions: the last day, where each session dips as it's used and refills at its
    /// reset. Nil when there's nothing to show.
    private func trailGlide(_ past: [SessionRecord]) -> GlideModel? {
        let origin = now - Self.sessionTrailHours * 3600, hours = now.hours(since: origin)
        var points: [GlideModel.Point] = [], lastReset = Date.distantPast
        func add(_ date: Date, _ used: Double, refill: Bool = false) { points.append(.init(t: date.hours(since: origin), used: used, refill: refill)) }
        for r in past.sorted(by: { $0.start < $1.start }) where r.resetsAt > origin && r.resetsAt <= now {
            // A session starts empty with its first message, fills up, and refills at its reset. A start
            // is the reset less five hours, and resets drift by a moment between readings: one that falls
            // just before the last reset would be drawn inside the session before it.
            let start = max(r.start, lastReset)
            add(start, 0)
            // Saved before samples were kept: only the peak is known, so the climb is drawn as a gap.
            if r.samples.isEmpty { add(r.hitLimitAt ?? r.resetsAt, r.peakUsed) }
            for s in r.samples where s.time > start && s.time <= r.resetsAt { add(s.time, s.used) }
            let last = points[points.count - 1]
            if last.t < r.resetsAt.hours(since: origin) { add(r.resetsAt, last.used) }
            add(r.resetsAt, 0, refill: true)
            lastReset = r.resetsAt
        }
        guard points.contains(where: { $0.used > 0 && $0.t > 0 }) else { return nil }
        add(now, 0)
        points = clipped(points)
        if points[0].t > 0.1, points[0].used == 0 { points.insert(.init(t: 0, used: 0), at: 0) }
        return GlideModel(hours: hours, windowStart: origin, nowT: hours, points: points, projectionEnd: .init(t: hours, remaining: 1),
                          state: .plenty, evenPaceFrom: nil)
    }

    /// The points from the chart's left edge on: the last one before it stands in at the edge.
    private func clipped(_ points: [GlideModel.Point]) -> [GlideModel.Point] {
        guard let before = points.lastIndex(where: { $0.t < 0 }) else { return points }
        return [.init(t: 0, used: points[before].used, refill: points[before].refill)] + points[(before + 1)...]
    }

    /// "<1m", "48m", "2h", "2h 12m".
    public static func hoursMinutes(_ seconds: TimeInterval) -> String {
        let minutes = Int((max(0, seconds) / 60).rounded())
        if minutes < 60 { return minutes < 1 ? "<1m" : "\(minutes)m" }
        return "\(minutes / 60)h" + (minutes % 60 == 0 ? "" : " \(minutes % 60)m")
    }

    // MARK: What's spending it

    /// Live runs shown by name in "What's spending it"; the rest count as other sessions.
    static let spendRunsShown = 3

    /// The 5-hour window's current spend split by live run, then everything else. Nil when no
    /// live run is spending the provider.
    func spendSplit(_ runs: [RunSpend]) -> SpendSplitModel? {
        let live = runs.filter { $0.share >= 0.005 }.sorted { ($0.share, $1.title) > ($1.share, $0.title) }.prefix(Self.spendRunsShown)
        guard !live.isEmpty else { return nil }
        // Rates come from slightly different windows: never more than the whole.
        let scale = 1 / max(1, live.reduce(0) { $0 + $1.share })
        var slices = live.map { SpendSplitModel.Slice(label: $0.title, share: $0.share * scale) }
        let other = max(0, 1 - slices.reduce(0) { $0 + $1.share })
        if other >= 0.005 { slices.append(.init(label: "other sessions", share: other, isOther: true)) }
        for (i, percent) in Self.wholePercents(slices.map(\.share)).enumerated() { slices[i].percent = "\(percent)%" }
        return SpendSplitModel(slices: slices)
    }

    /// Whole percents that add up to 100 (largest remainder).
    static func wholePercents(_ shares: [Double]) -> [Int] {
        let sum = shares.reduce(0, +)
        guard sum > 0 else { return shares.map { _ in 0 } }
        let exact = shares.map { $0 / sum * 100 }
        var out = exact.map { Int($0.rounded(.down)) }
        let order = exact.indices.sorted { exact[$0] - Double(out[$0]) > exact[$1] - Double(out[$1]) }
        for i in order.prefix(max(0, 100 - out.reduce(0, +))) { out[i] += 1 }
        return out
    }

    // MARK: The glide

    /// A limit's history as chart points, in hours since `start`, up to now.
    private func points(_ a: PacingAnalysis, _ samples: [UsageSample], since start: Date) -> [GlideModel.Point] {
        let begin = a.windowStart, beginT = begin.hours(since: start)
        var points = samples.filter { $0.time >= begin && $0.time <= now }.map { GlideModel.Point(t: $0.time.hours(since: start), used: $0.used) }
        if points.first.map({ $0.t - beginT > 0.5 }) ?? true { points.insert(.init(t: beginT, used: 0), at: 0) }
        return points + [.init(t: now.hours(since: start), used: 1 - a.remaining)]
    }

    private func glide(_ a: PacingAnalysis, samples: [UsageSample], paused: Bool) -> GlideModel {
        let hours = a.duration / 3600, nowT = a.elapsed * hours
        var g = GlideModel(hours: hours, windowStart: a.windowStart, nowT: nowT, points: points(a, samples, since: a.windowStart),
                           projectionEnd: .init(t: nowT, remaining: a.isOut ? 0 : a.remaining), state: a.state)
        // Nothing is being spent once it's out, or until a paused session resets: no line ahead of now.
        guard !a.isOut, !paused else { return g }
        if let out = a.runsOutAt {
            g.projectionEnd = .init(t: out.hours(since: a.windowStart), remaining: 0)
            g.runsOut = true
            g.endLabel = "runs out " + shortDayTime(out)
        } else {
            // With no burn history yet, project at even pace.
            g.projectionEnd = .init(t: hours, remaining: a.projectedUnusedAtReset ?? max(0, a.remaining - a.timeFraction))
            if let unused = a.projectedUnusedAtReset, unused >= 0.005 { g.endLabel = "\(unused.percent) renews unused" }
        }
        return g
    }

    // MARK: Limits chart: the lane and its keys

    /// The 5-hour lane: every stored session that overlaps the window, clipped to it, plus the one running now.
    private func sessionLane(_ g: GlideModel, session f: SessionForecast, input: PaceInput) -> LimitsLaneModel {
        func t(_ d: Date) -> Double { d.hours(since: g.windowStart) }
        /// "Tue 9 AM – 2 PM".
        func span(_ start: Date, _ reset: Date) -> String { "\(weekdayShort(start)) \(shortClock(start)) – \(shortClock(reset))" }
        func paused(_ hit: Date, _ reset: Date) -> String { " · hit the limit, paused \(shortClock(hit)) until \(shortClock(reset))" }

        var lane = LimitsLaneModel(kind: .sessions, hours: g.hours, warnAt: policy.sessionAmber)
        for r in input.pastSessions.sorted(by: { $0.start < $1.start }) where r.start < now {
            let start = max(0, t(r.start)), end = min(g.hours, t(r.resetsAt)), peak = min(max(r.peakUsed, 0), 1)
            // The running session comes from the reading; a stored copy of it (its reset drifts) would draw it twice.
            guard end > start, f.startedAt.map({ r.resetsAt <= $0 + 600 }) ?? true else { continue }
            let what = !r.hitLimit ? " · peaked at \(peak.percent)" : r.hitLimitAt.map { paused($0, r.resetsAt) } ?? " · hit the limit"
            lane.sessions.append(LaneSession(start: start, end: end, peak: peak, hitLimit: r.hitLimit, tooltip: span(r.start, r.resetsAt) + what))
        }
        if let start = f.startedAt, let reset = f.resetsAt, t(reset) > 0, t(start) < g.hours {
            let blocked = f.outlook == .blocked
            let what: String
            if blocked {
                let hit = (input.samples[LimitWindow.sessionID()] ?? []).first { $0.used >= 1 && $0.time >= start }?.time
                what = hit.map { paused($0, reset) } ?? " · hit the limit, paused until \(shortClock(reset))"
            } else {
                what = " · \(f.used.percent) used so far"
                    + (f.runsOutAt.map { " · runs out around \(clock($0))" } ?? f.projectedUsed.map { " · about \($0.percent) used by the reset" } ?? "")
            }
            lane.current = LaneCurrentSession(start: max(0, t(start)), end: min(g.hours, t(reset)), used: f.used, projectedUsed: f.projectedUsed,
                                              runsOutAt: blocked ? nil : f.runsOutAt.map(t).flatMap { $0 <= g.hours ? $0 : nil },
                                              level: f.level, tooltip: span(start, reset) + what)
        }
        return lane
    }

    /// Used share at hour `t` along the glide's history (held flat before the first point and after the last).
    private static func usedAt(_ t: Double, in points: [GlideModel.Point]) -> Double {
        let pts = points.sorted { $0.t < $1.t }
        guard let first = pts.first, first.t < t, let i = pts.lastIndex(where: { $0.t <= t }) else { return pts.first?.used ?? 0 }
        guard i + 1 < pts.count else { return pts[i].used }
        let a = pts[i], b = pts[i + 1]
        return a.used + (b.used - a.used) * (t - a.t) / (b.t - a.t)
    }

    /// The daily-use lane, for plans without a 5-hour window: one bar per local day, the share of the
    /// window that day used (the drop in what's left across it), against an even day's share.
    func dailyLane(_ g: GlideModel, period: String = "week") -> LimitsLaneModel {
        let hours = max(g.hours, 1)
        var bounds: [Double] = [0], day = calendar.startOfDay(for: g.windowStart)
        while let next = calendar.date(byAdding: .day, value: 1, to: day), next.hours(since: g.windowStart) < hours - 0.01 {
            day = next
            if day.hours(since: g.windowStart) > 0.01 { bounds.append(day.hours(since: g.windowStart)) }
        }
        let days = zip(bounds, bounds.dropFirst() + [hours]).map { start, end -> LaneDay in
            var lane = LaneDay(start: start, end: end, even: (end - start) / hours)
            guard start < g.nowT else { return lane }
            let used = max(0, Self.usedAt(min(end, g.nowT), in: g.points) - Self.usedAt(start, in: g.points))
            lane.used = used
            lane.isToday = g.nowT < end
            let name = weekdayLong(g.windowStart + (start + end) / 2 * 3600) + (lane.isToday ? " so far" : "")
            lane.tooltip = "\(name) · \(used.percent) of the \(period) (an even day is \(lane.even.percent))"
            return lane
        }
        return LimitsLaneModel(kind: .daily, hours: hours, days: days, warnAt: policy.sessionAmber)
    }

    /// The keys row: the lead's line, the other limits' thin ones, then what the lane shows.
    private func keys(_ stack: LimitStack, lane: LimitsLaneModel?) -> [LimitsKey] {
        var keys = [LimitsKey(mark: .line, text: longName(stack.lead))] + stack.ghosts.map { LimitsKey(mark: .ghost, text: longName($0)) }
        guard let lane else { return keys }
        keys.append(LimitsKey(mark: .bar, text: lane.kind == .sessions ? "5-hour sessions" : "Each day's share"))
        let hits = lane.limitHits
        if hits > 0 { keys.append(LimitsKey(mark: .cross, text: hits == 1 ? "1 limit hit" : "\(hits) limits hit")) }
        return keys
    }

    // MARK: The lead's caption and the other limits

    /// "This week", "This month", "Fable", "Claude + GPT".
    private func longName(_ a: PacingAnalysis) -> String { a.isScoped ? a.shortLabel : "This \(a.period)" }

    /// "Week", "Month", "Fable", "Claude + GPT".
    private func shortName(_ a: PacingAnalysis) -> String { a.isScoped ? a.shortLabel : a.period.capitalized }

    /// What the all-models week covers, said only beside limits that cover less.
    private func coverage(_ stack: LimitStack) -> String { stack.broadCoversAll ? "all models" : "Gemini models" }

    /// The line under the big number and its shorter forms, best first.
    private func heroCaptions(_ stack: LimitStack) -> [[String]] {
        let lead = stack.lead, period = "this \(lead.period)", full = lead.label ?? "Model", short = lead.shortLabel
        guard lead.isScoped else {
            return (stack.scoped.isEmpty ? [] : [["left \(period) · \(coverage(stack))"]]) + [["left \(period)"], ["left", period]]
        }
        return (short == full ? [short] : [full, short]).flatMap { [["\($0) left \(period)"], ["\($0) left", period]] } + [["\(short) left"], [short]]
    }

    /// The tiles under the reservoir: the 5-hour session, then the stack's siblings in their order.
    private func siblings(_ stack: LimitStack) -> [SiblingModel] {
        var out: [SiblingModel] = []
        let lead = stack.lead, waits = stack.broadIsOut
        if let s = stack.session {
            var m = SiblingModel(id: LimitWindow.sessionID(), kind: .session, name: "5-hour", shortName: "5h", percentLeft: s.remaining.wholePercent, moot: waits)
            let left = Self.hoursMinutes(s.timeLeft), reset = s.resetsAt.map(clock)
            if s.level >= .amber {
                m.warning = s.level == .amber ? .tight : .veryTight
                m.lines = [s.level == .blocked ? reset.map { "back \($0)" } ?? "paused" : reset == nil ? "" : "resets in \(left)"]
            } else if s.isActive, let reset {
                (m.lines, m.note) = (["resets \(reset)"], "\(left) to reset")
            } else {
                m.lines = ["starts with your next message", "not started"]
            }
            out.append(m)
        }
        for a in stack.siblings {
            let uses = a.isScoped && a.isActive, quiet = stack.isQuiet(a)
            var m = SiblingModel(id: a.id, kind: a.isScoped ? .scoped : .broad, name: longName(a), shortName: shortName(a),
                                 percentLeft: a.remaining.wholePercent, inUse: uses && !a.isOut, quiet: quiet, moot: waits)
            if !quiet, a.isOut || a.state >= .tight { m.warning = a.isOut ? .veryTight : a.state }
            // The renewal is only worth saying when it isn't the date already on the reservoir's tag.
            let at = a.hasRenewal && abs(a.resetsAt.timeIntervalSince(lead.resetsAt)) > 300 ? shortDayTime(a.resetsAt) : nil
            if waits {
                m.lines = ["waits for the \(lead.period)", "waits"]
            } else if a.isScoped, a.isOut {
                let what = uses ? "Out" : "Out · not in use"
                m.lines = (at.map { ["\(what) · back \($0)", uses ? "back \($0)" : "Out · back \($0)"] } ?? []) + [what, "Out"]
            } else {
                let what = uses ? "in use" : a.isScoped ? "not in use" : a.isOut ? "Out" : coverage(stack)
                m.lines = (at.map { (uses ? [] : ["\(what) · renews \($0)"]) + ["renews \($0)"] } ?? []) + [what]
            }
            if stack.scopesDrawFromWeek, !waits {
                if a.isScoped, !lead.isScoped, !a.isOut { m.note = "draws from your week too" }
                if !a.isScoped, lead.isScoped { m.note = "\(lead.shortLabel) draws from this too" }
            }
            out.append(m)
        }
        // The extra fact is for a tile with the row to itself.
        if out.count > 1 { for i in out.indices { out[i].note = nil } }
        return out
    }

    /// At most one, and only for a consequence: the model in use has run out, or the week renewed early.
    private func callout(_ stack: LimitStack, earlyResetAt: Date?) -> CalloutModel? {
        let lead = stack.lead
        if lead.isScoped, lead.isOut, lead.isActive, !stack.isSessionBlocked {
            guard let broad = stack.broad, !broad.isOut else { return CalloutModel(kind: .limitOut, text: "Other models still work") }
            let left = broad.remaining.percent
            return CalloutModel(kind: .limitOut, text: stack.broadCoversAll ? "Other models still work · \(left) of your \(broad.period) left"
                : "Gemini models still work · \(left) of the week left")
        }
        guard let earlyResetAt, !lead.isOut else { return nil }
        return CalloutModel(kind: .earlyReset, text: "Reset early on \(weekdayShort(earlyResetAt)) · new week to \(dayAndClock(lead.resetsAt))")
    }

    private func creditsRow(_ r: LimitReading) -> DetailRowModel? {
        let total = r.totalResetCredits
        guard total > 0 else { return nil }
        let tooltip = r.resetCredits.sorted { ($0.expiresAt ?? .distantFuture) < ($1.expiresAt ?? .distantFuture) }.map { c in
            "\(c.title ?? "Reset credit")\(c.count > 1 ? " ×\(c.count)" : "") · " + (c.expiresAt.map { "expires " + dayAndClock($0) } ?? "no expiry")
        }.joined(separator: "\n")
        var row = DetailRowModel(icon: .hourglass, label: "Reset credits", value: "\(total) available", tooltip: tooltip.nonEmpty)
        // Only the credits lapsing at the soonest moment; later ones are in the tooltip.
        if let next = r.nextCreditExpiry(now), next.timeIntervalSince(now) <= policy.creditExpiryHighlight {
            let n = r.credits { $0 == next }
            row.value = "\(n) \(n == 1 ? "lapses" : "lapse") in \(TimeFormat.compact(next.timeIntervalSince(now)))"
            row.suffix = "\(total) total"
            row.highlight = true
        }
        return row
    }

    private func retryDetail(_ f: Fault?, age: TimeInterval? = nil) -> String? {
        switch f {
        case .enterprise, .apiKeyLogin, nil: nil
        default: "Retrying automatically" + (age.map { " · reading is \(TimeFormat.compact($0)) old" } ?? "")
        }
    }
}

extension ReadingSource {
    fileprivate var title: String {
        switch self {
        case .api: "usage API"
        case .appServer: "Codex app-server"
        case .passiveLog: "Codex session log"
        case .cliText: "claude /usage"
        case .cliUsage: "agy usage"
        }
    }
}
