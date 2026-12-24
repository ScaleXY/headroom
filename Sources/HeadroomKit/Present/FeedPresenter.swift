import Foundation

/// Tokens and API-equivalent cost in one hourly bin.
public struct HourTotal: Sendable {
    public var tokens: Int64
    public var dollars: Double
    public init(tokens: Int64, dollars: Double) { (self.tokens, self.dollars) = (tokens, dollars) }
}

extension Double {
    /// To two decimals, as the feeds write money and multiples.
    public var hundredths: Double { (self * 100).rounded() / 100 }
}

// `widgets.json` and `snapshot.json`, built from the same models the Pace card draws, so a widget, the CLI
// and the popover never disagree.

extension Presenter {
    /// Edges of the last 24 hours, oldest first: 25 dates bounding 24 hourly bins.
    public var hourEdges: [Date] { (0...24).map { now + Double($0 - 24) * 3600 } }

    /// The widgets' entry for one input. `hours` are its 24 bins over `hourEdges`.
    public func widget(_ input: PaceInput, hours: [HourTotal] = [], outage: String? = nil) -> WidgetProvider {
        var out = WidgetProvider(id: input.provider)
        out.hourlyTokens = hours.map(\.tokens)
        out.tokens24h = out.hourlyTokens.reduce(0, +)
        out.cost24hUSD = hours.reduce(0) { $0 + $1.dollars }.hundredths
        out.fault = input.fault?.message(for: input.provider, lastGood: nil)
        guard let r = input.reading else { return out }
        out.plan = r.plan?.pill
        out.readingAt = r.fetchedAt
        out.weekCostUSD = input.weekCostMicros.map { (Double($0) / 10_000).rounded() / 100 }
        out.blockedUntil = menuBar(input, majorOutage: outage).flatMap { blockedUntil($0.urgency) } ?? nil
        // Widgets always get the full picture, whatever the Pace card hides.
        var full = self
        full.options.parts = Set(CardPart.allCases)
        let card = full.paceCard(input)

        if let stack = input.stack(now: now, policy: policy) {
            let lead = stack.lead, left = lead.remaining, hoursLeft = lead.timeLeft / 3600
            out.week = WidgetWeek(
                caption: card.hero?.label ?? "", left: left, state: lead.isOut ? .veryTight : lead.state,
                multiple: lead.multiple.isFinite ? lead.multiple.hundredths : nil, cells: lead.cells, caret: card.meter?.caret,
                resetsAt: lead.resetsAt, hourglass: lead.hourglass, verdictTitle: card.verdict?.title ?? "", verdict: card.verdict?.primary ?? "",
                burn: WidgetBurn(perHour: lead.recentBurnPerHour ?? lead.burnPerHour, averagePerHour: lead.burnPerHour,
                                 lastingPerHour: hoursLeft > 0 ? left / hoursLeft : 0),
                chart: card.glide.map { WidgetChart($0, limit: 160) },
                scope: lead.isScoped ? lead.shortLabel : nil, monthly: lead.isMonthly ? true : nil)
            out.limits = zip(card.siblings.filter { $0.kind != .session }, stack.siblings).map { tile, a in
                WidgetLimit(name: tile.name, short: tile.shortName, left: a.remaining, resetsAt: a.window.resetsAt,
                            warning: tile.moot ? nil : tile.warning, inUse: a.isScoped ? a.isActive : nil)
            }
        }
        if let s = input.session(now: now, policy: policy) {
            let hoursIn = s.startedAt.map { now.hours(since: $0) } ?? 0, hoursLeft = s.timeLeft / 3600
            out.session = WidgetSession(
                used: s.isActive ? s.used : 0, resetsAt: s.isActive ? s.resetsAt : nil, startedAt: s.startedAt, level: s.level,
                outlook: s.outlook, runsOutAt: s.runsOutAt, leftAtReset: s.leftAtReset,
                burn: WidgetBurn(perHour: s.isActive ? s.burnPerHour : 0, averagePerHour: hoursIn > 0.05 ? s.used / hoursIn : nil,
                                 lastingPerHour: !s.isActive ? 1 : hoursLeft > 0 ? s.left / hoursLeft : 0),
                chart: card.sessionModule?.glide.map { WidgetChart($0, limit: 220) })
        }
        return out
    }

    public func snapshot(appVersion: String, _ providers: [ProviderSnapshot]) -> Snapshot {
        Snapshot(generatedAt: now, appVersion: appVersion, appPID: getpid(), providers: providers)
    }

    /// The snapshot's entry for one input. `day` is its last 24 hours of activity.
    public func snapshot(_ input: PaceInput, day: (tokens: TokenCounts, dollars: Double)?, outage: String?) -> ProviderSnapshot {
        var out = ProviderSnapshot(id: input.provider)
        out.activity24h = day.map { ActivitySnapshot(tokens: $0.tokens.total, newTokens: $0.tokens.fresh, costUSD: $0.dollars) }
        out.fault = input.fault.map { FaultSnapshot(code: $0.code, message: $0.message(for: input.provider, lastGood: nil)) }
        guard let r = input.reading else { return out }
        let stack = input.stack(now: now, policy: policy)
        out.plan = r.plan?.pill
        out.readingAt = r.fetchedAt
        out.source = r.source.rawValue
        out.session = input.session(now: now, policy: policy).map { s in
            SessionSnapshot(used: s.used, left: s.left, resetsAt: s.resetsAt, level: SessionSnapshot.levelCodes[s.level.rawValue],
                            outlook: s.outlook == .runsOut ? "runs_out" : s.outlook.rawValue, runsOutAt: s.runsOutAt,
                            leftAtReset: s.leftAtReset.map { ($0 * 1000).rounded() / 1000 })
        }
        // On a plan without an all-models week, the leading model's limit is `weekly` itself.
        let shown = r.weekly == nil ? stack?.lead.id ?? r.headline?.id : nil
        out.caps = r.modelCaps.filter { $0.id != shown }.map { CapSnapshot(label: $0.label ?? "Model", used: $0.used, resetsAt: $0.resetsAt, active: $0.isActive) }
        if r.totalResetCredits > 0 {
            let next = r.nextCreditExpiry(now), horizon = now + PacingPolicy.standard.creditExpiryHighlight
            out.credits = CreditsSnapshot(available: r.totalResetCredits, nextExpiry: next, nextExpiryCount: r.credits { $0 != nil && $0 == next },
                                          expiringSoon: r.credits { $0.map { $0 > now && $0 <= horizon } ?? false })
        }
        if let stack {
            func window(_ a: PacingAnalysis, _ v: Verdict) -> WeeklySnapshot {
                WeeklySnapshot(
                    label: a.isScoped ? a.label : nil, used: 1 - a.remaining, left: a.remaining, resetsAt: a.resetsAt, windowHours: a.duration / 3600,
                    state: WeeklySnapshot.stateCodes[a.state.rawValue], multiple: a.multiple.isFinite ? a.multiple.hundredths : nil,
                    cells: a.cells, hourglass: a.hourglass, runsOutAt: a.projectedRunOut.flatMap { $0 < a.resetsAt ? $0 : nil },
                    unusedAtReset: a.projectedUnusedAtReset, verdict: VerdictSnapshot(title: v.title, primary: v.primary, secondary: v.secondary))
            }
            // `weekly` stays the all-models week when there is one; a model's limit that leads comes beside it.
            let week = stack.broad ?? stack.lead
            out.weekly = window(week, verdict(for: week))
            if stack.broad != nil, stack.lead.isScoped {
                var alone = stack
                alone.session = nil
                out.lead = window(stack.lead, verdict(for: alone))
            }
            if let bar = menuBar(input, majorOutage: outage), case .blocked(let reason, let until) = UrgencyResolver.headline(bar.urgency) {
                out.blocked = switch reason {
                case .session: BlockedSnapshot(by: "session", until: until)
                case .weekly: BlockedSnapshot(by: "weekly", until: until)
                case .modelCap(let name): BlockedSnapshot(by: "model_cap", detail: name, until: until)
                case .outage(let what): BlockedSnapshot(by: "outage", detail: what, until: until)
                }
            }
        }
        if let micros = input.weekCostMicros {
            out.weekCostUSD = (Double(micros) / 10_000).rounded() / 100
            out.planMultiple = PlanComparison.multiple(weeklyCostMicros: micros, plan: r.plan, monthlyOverrideUSD: input.planMonthlyOverride,
                                                       window: r.headline?.effectiveDuration ?? 7 * 86400)
                .map { ($0 * 10).rounded() / 10 }
        }
        return out
    }
}

extension WidgetProvider {
    /// What only the phone's widgets draw: its last days and busiest models, recent sessions and finished weeks.
    public mutating func add(_ history: AccountHistory, days: [(start: Date, total: HourTotal)], models: [(name: String, total: HourTotal)], now: Date) {
        topModels = models.map { WidgetModelShare(name: $0.name, tokens: $0.total.tokens, costUSD: $0.total.dollars) }
        daily30 = days.map { WidgetDay(start: $0.start, tokens: $0.total.tokens, costUSD: $0.total.dollars.hundredths) }
        recentSessions = history.recentSessions(now: now).suffix(8).map { WidgetSessionSummary(resetsAt: $0.resetsAt, peak: $0.peakUsed, hitLimit: $0.hitLimit) }
        pastWeeks = history.weeks.suffix(6).map { WidgetWeekSummary(end: $0.scheduledEnd, finalUsed: $0.finalUsed, ranOut: $0.ranOut) }
    }
}

extension WidgetChart {
    public init(_ g: GlideModel, limit: Int) {
        let points = g.points.map { WidgetPoint(t: $0.t, u: $0.used, refill: $0.refill) }
        self.init(start: g.windowStart, hours: g.hours, nowT: g.nowT, points: BurnGauge.thin(points, limit: limit),
                  endT: g.projectionEnd.t, endRemaining: g.projectionEnd.remaining, runsOut: g.runsOut, evenFrom: g.evenPaceFrom)
    }

    public var readings: [GlideModel.Point] { points.map(\.reading) }
}

extension WidgetPoint {
    /// The point as a glide has it, at the feed's precision.
    public var reading: GlideModel.Point { .init(t: t, used: u, refill: refill == true) }
}
