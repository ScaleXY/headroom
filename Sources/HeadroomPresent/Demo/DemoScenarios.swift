import Foundation
import HeadroomKit

/// Fixture-driven states for every surface, so the visual pass can reach each one without
/// waiting for real usage (`HeadroomApp --demo <name>` or `--render <name>`).
@MainActor
public enum Demo {
    /// Tuesday 2026-10-20 10:00 local — the mockup's moment.
    public static var now: Date {
        var c = DateComponents()
        c.year = 2026; c.month = 10; c.day = 20; c.hour = 10; c.minute = 0
        return Display.calendar.date(from: c)!
    }

    public static func at(_ base: Date, hours: Double) -> Date { base.addingTimeInterval(hours * 3600) }

    /// Port of the mockup's `series()`: cumulative used fraction sampled hourly, with daytime
    /// activity and a deterministic jitter.
    public static func series(total: Double, nowH: Int, startHour: Int, seed: Int, shape: ((Int) -> Double)? = nil) -> [Double] {
        var s = seed
        func rnd() -> Double { s = (s * 16807) % 2147483647; return Double(s) / 2147483647 }
        var w: [Double] = []
        for h in 0..<nowH {
            let lh = (startHour + h) % 24
            var v = lh >= 10 && lh <= 19 ? 1 : lh >= 20 && lh <= 23 ? 0.35 : 0.03
            v *= shape?(h) ?? 1
            w.append(v * (0.55 + rnd() * 0.9))
        }
        let sum = w.reduce(0, +)
        var c = [0.0]
        for v in w { c.append(c[c.count - 1] + v / sum * total) }
        return c
    }

    public static func samples(_ cum: [Double], start: Date) -> [UsageSample] {
        cum.enumerated().map { UsageSample(time: at(start, hours: Double($0.offset)), used: $0.element) }
    }

    // MARK: Pace inputs

    public struct PaceScenario {
        public var name: String
        public var inputs: [PaceInput]
        public var note: String

        public init(name: String, inputs: [PaceInput], note: String) {
            self.name = name
            self.inputs = inputs
            self.note = note
        }
    }

    public static func claudeMockup(now: Date) -> PaceInput {
        let start = at(now, hours: -148)
        let cum = series(total: 0.18, nowH: 148, startHour: 6, seed: 11)
        let weekly = LimitWindow(id: "weekly", kind: .weekly, used: 0.18, resetsAt: at(start, hours: 168), duration: 168 * 3600)
        let session = LimitWindow(id: "session", kind: .session, used: 0.84, resetsAt: at(now, hours: 0.8), duration: 5 * 3600)
        let reading = LimitReading(provider: .claude, fetchedAt: at(now, hours: -2.0 / 60), source: .api,
                                   plan: PlanCatalog.claude(subscriptionType: "max", rateLimitTier: "default_claude_max_20x"),
                                   windows: [session, weekly])
        // Flatten the last day so the projection lands at "80% renews unused".
        var s = samples(cum, start: start)
        for i in s.indices where s[i].time > at(now, hours: -24) { s[i].used = min(s[i].used, 0.18 - 0.001 * now.timeIntervalSince(s[i].time) / 3600) }
        // A heavy last half hour: the session runs out a little before its reset.
        let sStart = at(now, hours: -4.2)
        let sess = [0.0, 0.12, 0.30, 0.46, 0.58, 0.66, 0.70].enumerated().map { UsageSample(time: at(sStart, hours: Double($0.offset) * 0.6), used: $0.element) }
            + [UsageSample(time: now, used: 0.84)]
        return PaceInput(provider: .claude, reading: reading, samples: ["weekly": s, "session": sess],
                         pastSessions: sessionsAcrossTheWeek(now: now, fromHoursAgo: 148, untilHoursAgo: 24, peaks: [0.34, 0.21, 0.52, 0.18, 0.41, 0.27, 0.78])
                            + pastSessions([(-20.5, 0.62, 2.6), (-12.5, 1, 1.4)], now: now), weekCostMicros: 412_000_000)
    }

    public static func codexMockup(now: Date) -> PaceInput {
        let start = at(now, hours: -69)
        let cum = series(total: 0.41, nowH: 69, startHour: 13, seed: 5) { $0 > 45 ? 2.4 : 1 }
        let weekly = LimitWindow(id: "weekly", kind: .weekly, used: 0.41, resetsAt: at(start, hours: 168), duration: 168 * 3600)
        let session = LimitWindow(id: "session", kind: .session, used: 0.10, resetsAt: at(now, hours: 4.2), duration: 5 * 3600)
        let credits = [
            ResetCredit(expiresAt: at(now, hours: 72), title: "Weekly limit reset"),
            ResetCredit(expiresAt: at(now, hours: 24 * 20), title: "Weekly limit reset"),
            ResetCredit(expiresAt: nil, title: nil),
        ]
        let reading = LimitReading(provider: .codex, fetchedAt: at(now, hours: -2.0 / 60), source: .appServer,
                                   plan: PlanCatalog.codex(planType: "pro"), windows: [session, weekly],
                                   resetCredits: credits, resetCreditsAvailable: 3)
        return PaceInput(provider: .codex, reading: reading, samples: ["weekly": samples(cum, start: start), "session": sessionSamples(used: 0.10, elapsedH: 0.8, now: now)],
                         pastSessions: sessionsAcrossTheWeek(now: now, fromHoursAgo: 69, untilHoursAgo: 24, peaks: [0.44, 0.63, 0.29, 0.85])
                            + pastSessions([(-17, 0.38, 3.1), (-9.5, 0.71, 0.9)], now: now), weekCostMicros: 186_000_000)
    }

    /// Google AI Pro through Antigravity: a quiet week, a session a third used, and the Claude and GPT
    /// pool lightly touched. No cost: Antigravity keeps no token logs Headroom can price.
    public static func geminiMockup(now: Date) -> PaceInput {
        let start = at(now, hours: -95)
        let cum = series(total: 0.29, nowH: 95, startHour: 9, seed: 7)
        let weekly = LimitWindow(id: "weekly", kind: .weekly, used: 0.29, resetsAt: at(start, hours: 168), duration: 168 * 3600)
        let session = LimitWindow(id: "session", kind: .session, used: 0.34, resetsAt: at(now, hours: 3.1), duration: 5 * 3600)
        let pool = LimitWindow(id: LimitWindow.modelID("Claude and GPT"), kind: .modelWeekly, label: "Claude and GPT", used: 0.22,
                               resetsAt: at(now, hours: 104), duration: 168 * 3600)
        let reading = LimitReading(provider: .gemini, fetchedAt: at(now, hours: -2.0 / 60), source: .cliUsage,
                                   plan: PlanCatalog.gemini(.pro), windows: [session, weekly, pool])
        return PaceInput(provider: .gemini, reading: reading, samples: ["weekly": samples(cum, start: start), "session": sessionSamples(used: 0.34, elapsedH: 1.9, now: now)],
                         pastSessions: sessionsAcrossTheWeek(now: now, fromHoursAgo: 95, untilHoursAgo: 24, peaks: [0.31, 0.58, 0.22, 0.47])
                            + pastSessions([(-15, 0.44, 2.2)], now: now))
    }

    /// Ten-minute samples for a session `elapsedH` in, with a quiet patch and a busier stretch, ending at `used`.
    public static func sessionSamples(used: Double, elapsedH: Double, now: Date) -> [UsageSample] {
        guard used > 0 else { return [] }
        let start = at(now, hours: -elapsedH)
        let steps = max(1, Int(elapsedH * 6))
        let weights = (0..<steps).map { i -> Double in
            let x = Double(i) / Double(steps)
            return x > 0.35 && x < 0.5 ? 0.25 : 0.8 + 0.4 * sin(Double(i) * 1.7)
        }
        let total = weights.reduce(0, +)
        var cum = 0.0
        var out = [UsageSample(time: start, used: 0)]
        for (i, w) in weights.enumerated() {
            cum += w / total * used
            out.append(UsageSample(time: at(start, hours: Double(i + 1) / 6), used: min(cum, used)))
        }
        return out
    }

    /// Finished sessions with their samples: each starts `hoursAgo` before now, idles along, then a spike
    /// `spikeAfterH` in takes it to `peak` (a peak of 1 hits the limit and waits out the reset).
    public static func pastSessions(_ specs: [(hoursAgo: Double, peak: Double, spikeAfterH: Double)], now: Date) -> [SessionRecord] {
        specs.map { spec in
            let start = at(now, hours: spec.hoursAgo)
            var out: [UsageSample] = []
            var hit: Date? = nil
            for i in 1...30 {
                let h = Double(i) / 6
                let base = spec.peak * 0.18 * min(h, spec.spikeAfterH) / spec.spikeAfterH
                let used = h <= spec.spikeAfterH ? base : min(spec.peak, base + spec.peak * 0.82 * min(1, (h - spec.spikeAfterH) / 0.7))
                if used >= 1, hit == nil { hit = at(start, hours: h) }
                out.append(UsageSample(time: at(start, hours: h), used: used))
            }
            return SessionRecord(start: start, resetsAt: at(start, hours: 5), peakUsed: spec.peak, hitLimitAt: hit, samples: out)
        }
    }

    /// A single-window state for the state gallery: used `u` with `elapsedH` of 168 gone,
    /// and a burn over the last day.
    public static func state(_ p: Provider, used u: Double, elapsedH: Double, lastDayBurn: Double? = nil, session: Double = 0.3,
                      fault: Fault? = nil, caps: [LimitWindow] = [], credits: [ResetCredit] = [], now: Date) -> PaceInput {
        let start = at(now, hours: -elapsedH)
        let weekly = LimitWindow(id: "weekly", kind: .weekly, used: u, resetsAt: at(start, hours: 168), duration: 168 * 3600)
        let sess = LimitWindow(id: "session", kind: .session, used: session, resetsAt: at(now, hours: 2.2), duration: 5 * 3600)
        var s: [UsageSample] = []
        let n = Int(elapsedH)
        let dayBurn = lastDayBurn ?? (u / max(elapsedH, 1) * 24)
        let usedAtDayStart = max(0, u - dayBurn)
        for h in 0...max(n, 1) {
            let t = Double(h)
            let used: Double = t <= elapsedH - 24 ? usedAtDayStart * t / max(elapsedH - 24, 1) : usedAtDayStart + (u - usedAtDayStart) * (t - (elapsedH - 24)) / 24
            s.append(UsageSample(time: at(start, hours: t), used: min(used, u)))
        }
        let (plan, source, cost): (PlanInfo?, ReadingSource, Int64?) = switch p {
        case .claude: (PlanCatalog.claude(subscriptionType: "max", rateLimitTier: "default_claude_max_5x"), .api, 96_400_000)
        case .codex: (PlanCatalog.codex(planType: "plus"), .appServer, 31_200_000)
        case .gemini: (PlanCatalog.gemini(.pro), .cliUsage, nil)
        }
        let reading = LimitReading(provider: p, fetchedAt: at(now, hours: fault == nil ? -1.0 / 60 : -1.6), source: source,
                                   plan: plan, windows: [sess, weekly] + caps, resetCredits: credits)
        return PaceInput(provider: p, reading: reading, samples: ["weekly": s, "session": sessionSamples(used: session, elapsedH: 2.8, now: now)],
                         pastSessions: pastSessions([(-19, 0.55, 2.4), (-10.5, 1, 1.6)], now: now), fault: fault, weekCostMicros: cost)
    }

    public static func paceScenarios(now: Date) -> [PaceScenario] {
        var out: [PaceScenario] = [
            PaceScenario(name: "mockup", inputs: [claudeMockup(now: now), codexMockup(now: now)], note: "Pace mockup: amber session, Plenty; Codex tight by projection"),
            PaceScenario(name: "plenty", inputs: [state(.claude, used: 0.18, elapsedH: 150, now: now)], note: "Plenty available + hourglass"),
            PaceScenario(name: "onpace", inputs: [state(.codex, used: 0.40, elapsedH: 84, now: now)], note: "On pace"),
            PaceScenario(name: "tight", inputs: [state(.claude, used: 0.62, elapsedH: 88, now: now)], note: "Getting tight (S rule)"),
            PaceScenario(name: "tight-projection", inputs: [codexMockup(now: now)], note: "Getting tight (projection)"),
            PaceScenario(name: "verytight", inputs: [state(.codex, used: 0.82, elapsedH: 72, now: now)], note: "Very tight"),
            PaceScenario(name: "exhausted", inputs: [state(.claude, used: 1, elapsedH: 140, now: now)], note: "Weekly limit reached"),
        ]
        for (level, used) in [("session-row", 0.42), ("session-runsout", 0.6), ("session-amber", 0.84), ("session-rose", 0.94), ("session-blocked", 1.0)] {
            out.append(PaceScenario(name: level, inputs: [state(.claude, used: 0.46, elapsedH: 90, session: used, now: now)], note: "5-hour session \(level)"))
        }
        let faults: [(String, Fault)] = [
            ("fault-offline", .offline), ("fault-signedout", .signedOut), ("fault-cli", .cliMissing),
            ("fault-enterprise", .enterprise), ("fault-outage", .outage(description: "Claude Code partial outage (status.claude.com).")),
            ("fault-schema", .schemaDrift),
        ]
        for (name, f) in faults {
            out.append(PaceScenario(name: name, inputs: [state(.claude, used: 0.46, elapsedH: 90, fault: f, now: now)], note: name))
        }
        out.append(PaceScenario(name: "fault-codex-signedout", inputs: [PaceInput(provider: .codex, reading: nil, fault: .signedOut)], note: "No reading yet"))
        out.append(PaceScenario(name: "gemini", inputs: [geminiMockup(now: now)], note: "Google AI Pro through Antigravity, with the Claude and GPT pool"))
        var pool = geminiMockup(now: now)
        if let i = pool.reading?.windows.firstIndex(where: { $0.kind == .modelWeekly }) { pool.reading?.windows[i].used = 0.81 }
        out.append(PaceScenario(name: "gemini-pool-tight", inputs: [pool], note: "The Claude and GPT pool is the one to watch"))
        var noPlan = geminiMockup(now: now)
        noPlan.reading?.plan = nil
        out.append(PaceScenario(name: "gemini-noplan", inputs: [noPlan], note: "Gemini before a plan is chosen"))
        out.append(PaceScenario(name: "gemini-verify", inputs: [PaceInput(provider: .gemini, reading: nil,
                                fault: .failed(reason: "Google needs to verify your account. Run `agy` and follow its link."))], note: "Account needs verifying"))
        out.append(PaceScenario(name: "trio", inputs: [claudeMockup(now: now), codexMockup(now: now), geminiMockup(now: now)], note: "All three tools"))
        let fable = LimitWindow(id: LimitWindow.modelID("Fable"), kind: .modelWeekly, label: "Fable", used: 1, resetsAt: at(now, hours: 72), duration: 168 * 3600)
        out.append(PaceScenario(name: "cap-empty", inputs: [state(.claude, used: 0.40, elapsedH: 96, caps: [fable], now: now)], note: "Model cap reached"))
        var fableTight = fable; fableTight.used = 0.62
        out.append(PaceScenario(name: "cap-tight", inputs: [state(.claude, used: 0.30, elapsedH: 80, caps: [fableTight], now: now)], note: "Model cap tighter than weekly"))
        var early = state(.codex, used: 0.12, elapsedH: 30, now: now)
        early.earlyResetAt = at(now, hours: -30)
        out.append(PaceScenario(name: "early-reset", inputs: [early], note: "Early reset"))
        let credits = [ResetCredit(expiresAt: at(now, hours: 50), title: "Weekly limit reset", count: 1), ResetCredit(expiresAt: at(now, hours: 400), title: "Weekly limit reset", count: 1)]
        out.append(PaceScenario(name: "credits", inputs: [state(.codex, used: 0.35, elapsedH: 70, credits: credits, now: now)], note: "Reset credits expiring"))
        // Free plan: one 30-day window (PLAN §14.2).
        let mStart = at(now, hours: -9 * 24)
        let monthly = LimitWindow(id: "weekly", kind: .weekly, used: 0.22, resetsAt: at(mStart, hours: 30 * 24), duration: 30 * 86400)
        let mSamples = (0...(9 * 24)).map { UsageSample(time: at(mStart, hours: Double($0)), used: 0.22 * Double($0) / (9 * 24)) }
        out.append(PaceScenario(name: "monthly", inputs: [PaceInput(provider: .codex, reading: LimitReading(provider: .codex, fetchedAt: now, source: .appServer, plan: PlanCatalog.codex(planType: "free"), windows: [monthly]), samples: ["weekly": mSamples])], note: "Free plan, 30-day window"))
        // Team seat without an all-models weekly limit: the Fable cap is the headline.
        let fableHead = LimitWindow(id: LimitWindow.modelID("Fable"), kind: .modelWeekly, label: "Fable", used: 0.35, resetsAt: at(now, hours: 60), duration: 168 * 3600, isActive: true)
        let teamSession = LimitWindow(id: "session", kind: .session, used: 0.5, resetsAt: at(now, hours: 2))
        out.append(PaceScenario(name: "team-scoped", inputs: [PaceInput(provider: .claude, reading: LimitReading(provider: .claude, fetchedAt: now, source: .api, plan: PlanCatalog.claude(subscriptionType: "team", rateLimitTier: "default_claude_max_5x"), windows: [teamSession, fableHead]))], note: "No weekly_all: scoped cap headline"))
        out += limitsScenarios(now: now)
        return out
    }
}

// MARK: - Limits chart fixtures (the lane under the week)

extension Demo {
    /// The Limits card's one chart in each state the lane can be in (`--render limits`).
    public static func limitsScenarios(now: Date) -> [PaceScenario] {
        [
            PaceScenario(name: "limits-session", inputs: [limitsSession(0.42, now: now)], note: "Session lane, a quiet session running"),
            PaceScenario(name: "limits-amber", inputs: [limitsSession(0.84, now: now)], note: "Session lane, the running session past 75%"),
            PaceScenario(name: "limits-runsout", inputs: [limitsRunsOut(now: now)], note: "Session lane, runs out before its reset"),
            PaceScenario(name: "limits-blocked", inputs: [limitsSession(1, now: now)], note: "Session lane, limit hit and paused"),
            PaceScenario(name: "limits-idle", inputs: [limitsIdle(now: now)], note: "Session lane, no session running"),
            PaceScenario(name: "limits-daily", inputs: [limitsDaily(now: now)], note: "No 5-hour window: each day's use"),
        ] + reservoirScenarios(now: now)
    }

    /// The reservoir at each level and state: full, Plenty, On track, Getting tight, Very tight, and nearly empty.
    public static func reservoirScenarios(now: Date) -> [PaceScenario] {
        [
            PaceScenario(name: "limits-full", inputs: [state(.claude, used: 0, elapsedH: 2, now: now)], note: "Just renewed: 100% left, on track"),
            PaceScenario(name: "limits-plenty", inputs: [state(.claude, used: 0.18, elapsedH: 148, now: now)], note: "Plenty, renews in 20 hours"),
            PaceScenario(name: "limits-ontrack", inputs: [state(.codex, used: 0.46, elapsedH: 92, now: now)], note: "On track, renews Fri"),
            PaceScenario(name: "limits-tight", inputs: [state(.claude, used: 0.69, elapsedH: 108, now: now)], note: "Getting tight"),
            PaceScenario(name: "limits-verytight", inputs: [state(.codex, used: 0.91, elapsedH: 58, now: now)], note: "Very tight"),
            PaceScenario(name: "limits-empty", inputs: [state(.claude, used: 0.98, elapsedH: 138, now: now)], note: "Nearly empty: 2% left"),
        ]
    }

    /// Finished sessions without samples (only their peaks are kept after a day), two a day at 9 AM and
    /// 2:30 PM local, from `fromHoursAgo` to `untilHoursAgo`. Peaks cycle through `peaks`; a peak of 1 hits the limit.
    public static func sessionsAcrossTheWeek(now: Date, fromHoursAgo: Double, untilHoursAgo: Double, peaks: [Double]) -> [SessionRecord] {
        let cal = Display.calendar
        var out: [SessionRecord] = []
        var day = cal.startOfDay(for: at(now, hours: -fromHoursAgo - 24))
        while day < now {
            for hour in [9.0, 14.5] {
                let start = day.addingTimeInterval(hour * 3600), reset = start.addingTimeInterval(5 * 3600)
                // One overlapping the window's start is kept: the lane clips it.
                guard reset > at(now, hours: -fromHoursAgo), reset <= at(now, hours: -untilHoursAgo) else { continue }
                let peak = peaks[out.count % peaks.count]
                out.append(SessionRecord(start: start, resetsAt: reset, peakUsed: peak, hitLimitAt: peak >= 1 ? start.addingTimeInterval(3.6 * 3600) : nil))
            }
            guard let next = cal.date(byAdding: .day, value: 1, to: day) else { break }
            day = next
        }
        return out
    }

    /// A Max week 90 hours in with a session `used` into its five hours and the week's sessions behind it.
    public static func limitsSession(_ used: Double, now: Date) -> PaceInput {
        var input = state(.claude, used: 0.46, elapsedH: 90, session: used, now: now)
        input.pastSessions = sessionsAcrossTheWeek(now: now, fromHoursAgo: 90, untilHoursAgo: 20, peaks: [0.48, 0.81, 0.36, 1, 0.62, 0.28, 0.71])
            + input.pastSessions
        return input
    }

    /// A session 2.8 hours in at 60%, 22 points of it in the last half hour: at that rate it runs out about an hour before its reset.
    public static func limitsRunsOut(now: Date) -> PaceInput {
        var input = limitsSession(0.6, now: now)
        let start = at(now, hours: -2.8)
        input.samples["session"] = [UsageSample(time: start, used: 0)]
            + (1...14).map { UsageSample(time: at(start, hours: Double($0) * 2.3 / 14), used: 0.38 * Double($0) / 14) }
            + [UsageSample(time: at(now, hours: -0.25), used: 0.49), UsageSample(time: now, used: 0.6)]
        return input
    }

    /// Between sessions: the last one reset half an hour ago and nothing has been used since.
    public static func limitsIdle(now: Date) -> PaceInput {
        var input = limitsSession(0.3, now: now)
        let idle = LimitWindow(id: "session", kind: .session, used: 0, resetsAt: at(now, hours: -0.5), duration: 5 * 3600)
        let others = input.reading?.windows.filter { $0.kind != .session } ?? []
        input.reading?.windows = [idle] + others
        input.samples["session"] = []
        // The session that just reset, from the morning.
        input.pastSessions.append(SessionRecord(start: at(now, hours: -5.5), resetsAt: at(now, hours: -0.5), peakUsed: 0.57, hitLimitAt: nil))
        return input
    }

    /// An Ultra week with no 5-hour window, 118 hours in: the lane shows each day's share of the week.
    public static func limitsDaily(now: Date) -> PaceInput {
        let elapsed = 118
        let start = at(now, hours: -Double(elapsed))
        let startHour = Display.calendar.component(.hour, from: start)
        // A heavy Monday, a light weekend, and an early start this morning.
        let cum = series(total: 0.53, nowH: elapsed, startHour: startHour, seed: 11) { h in
            let t = at(start, hours: Double(h))
            let day = Display.calendar.component(.weekday, from: t), hour = Display.calendar.component(.hour, from: t)
            if day == 3 { return hour >= 7 ? 3 : 0.5 }
            return day == 2 ? 1.6 : day == 1 || day == 7 ? 0.35 : 1
        }
        let weekly = LimitWindow(id: "weekly", kind: .weekly, used: 0.53, resetsAt: at(start, hours: 168), duration: 168 * 3600)
        let reading = LimitReading(provider: .claude, fetchedAt: at(now, hours: -1.0 / 60), source: .api,
                                   plan: PlanCatalog.claude(subscriptionType: "max", rateLimitTier: "default_claude_max_20x"), windows: [weekly])
        return PaceInput(provider: .claude, reading: reading, samples: ["weekly": samples(cum, start: start)], weekCostMicros: 268_000_000)
    }
}

extension Demo {
    /// About a week of 5-hour sessions, newest last; the last one still running.
    public static func sessionHistory(_ p: Provider, now: Date) -> [SessionRecord] {
        let claude: [(dayAgo: Int, hour: Double, peak: Double, hitAfterH: Double?)] = [
            (6, 9, 0.62, nil), (6, 14.5, 0.88, nil), (5, 9.5, 1, 3.6), (5, 15, 0.71, nil), (4, 10, 0.45, nil), (4, 15.5, 0.93, nil),
            (3, 9, 1, 4.1), (3, 14.5, 0.58, nil), (2, 10, 0.34, nil), (2, 16, 0.79, nil), (1, 9, 0.66, nil), (1, 14.5, 1, 3.2),
            (1, 20, 0.28, nil), (0, 5.8, 0.84, nil),
        ]
        let codex: [(dayAgo: Int, hour: Double, peak: Double, hitAfterH: Double?)] = [
            (6, 13, 0.22, nil), (5, 11, 0.41, nil), (5, 17, 0.18, nil), (4, 10, 0.36, nil), (3, 12, 0.52, nil), (3, 18, 0.30, nil),
            (2, 9.5, 0.47, nil), (2, 15, 0.81, nil), (1, 11, 0.26, nil), (1, 17, 0.39, nil), (0, 5.8, 0.10, nil),
        ]
        let cal = Display.calendar
        let today = cal.startOfDay(for: now)
        let sessions: [(dayAgo: Int, hour: Double, peak: Double, hitAfterH: Double?)] = switch p {
        case .claude: claude
        case .codex: codex
        case .gemini: []
        }
        return sessions.enumerated().map { i, s in
            let start = cal.date(byAdding: .day, value: -s.dayAgo, to: today)!.addingTimeInterval(s.hour * 3600)
            let last = i == sessions.count - 1
            return SessionRecord(start: start, resetsAt: start.addingTimeInterval(5 * 3600), peakUsed: s.peak,
                                 hitLimitAt: s.hitAfterH.map { start.addingTimeInterval($0 * 3600) }, inProgress: last)
        }
    }
}
