import Foundation
import HeadroomKit

// Every way a plan's limits can stand to each other (`--render every`): which one leads, what the
// others say, and the sentences that go with it.
extension Demo {
    /// One long limit for `everyLimit`: what's left, hours to its renewal, and whether its model is in use.
    public struct DemoLimit {
        public var name: String?
        public var left: Double
        public var renewsInHours: Double
        public var inUse: Bool
        public var days: Double

        public init(_ name: String? = nil, left: Double, renews: Double = 88, inUse: Bool = true, days: Double = 7) {
            self.name = name; self.left = left; self.renewsInHours = renews; self.inUse = inUse; self.days = days
        }
    }

    public static func everyLimit(_ p: Provider, plan: PlanInfo?, session: (used: Double, resetsInHours: Double)? = nil, limits: [DemoLimit],
                                  cost: Int64? = 96_400_000, now: Date) -> PaceInput {
        var windows: [LimitWindow] = []
        var samples: [String: [UsageSample]] = [:]
        if let s = session {
            windows.append(LimitWindow(id: LimitWindow.sessionID(), kind: .session, used: s.used, resetsAt: at(now, hours: s.resetsInHours), duration: 5 * 3600))
            samples[LimitWindow.sessionID()] = sessionSamples(used: s.used, elapsedH: 5 - s.resetsInHours, now: now)
        }
        for (i, l) in limits.enumerated() {
            let id = l.name.map(LimitWindow.modelID) ?? LimitWindow.weeklyID()
            let hours = l.days * 24, elapsed = hours - l.renewsInHours
            let start = at(now, hours: -elapsed)
            windows.append(LimitWindow(id: id, kind: l.name == nil ? .weekly : .modelWeekly, label: l.name, used: 1 - l.left,
                                       resetsAt: at(start, hours: hours), duration: hours * 3600, isActive: l.inUse))
            let hour = Display.calendar.component(.hour, from: start)
            samples[id] = self.samples(series(total: 1 - l.left, nowH: Int(elapsed), startHour: hour, seed: 11 + i * 6), start: start)
        }
        let source: ReadingSource = switch p {
        case .claude: .api
        case .codex: .appServer
        case .gemini: .cliUsage
        }
        let reading = LimitReading(provider: p, fetchedAt: at(now, hours: -1.0 / 60), source: source, plan: plan, windows: windows)
        let elapsed = limits.first.map { $0.days * 24 - $0.renewsInHours } ?? 80
        let past = session == nil ? [] : sessionsAcrossTheWeek(now: now, fromHoursAgo: elapsed, untilHoursAgo: 6, peaks: [0.48, 0.81, 0.36, 0.62, 0.28, 0.55])
        return PaceInput(provider: p, reading: reading, samples: samples, pastSessions: past, weekCostMicros: cost)
    }

    public static func everyLimitScenarios(now: Date) -> [PaceScenario] {
        let max = PlanCatalog.claude(subscriptionType: "max", rateLimitTier: "default_claude_max_5x")
        let ultra = PlanCatalog.claude(subscriptionType: "max", rateLimitTier: "default_claude_max_20x")
        let team = PlanCatalog.claude(subscriptionType: "team", rateLimitTier: "default_claude_max_5x")
        let quiet = (used: 0.42, resetsInHours: 2.53)
        func claude(_ name: String, _ note: String, session: (used: Double, resetsInHours: Double)? = quiet, plan: PlanInfo? = max, _ limits: [DemoLimit],
                    cost: Int64 = 96_400_000) -> PaceScenario {
            PaceScenario(name: name, inputs: [everyLimit(.claude, plan: plan, session: session, limits: limits, cost: cost, now: now)], note: note)
        }
        return [
            claude("every-01-calm", "All three limits, Fable not in use", [.init(left: 0.61), .init("Fable", left: 0.70, inUse: false)]),
            claude("every-02-fable-leads", "Fable 12% left and in use: it takes the lead", [.init(left: 0.61), .init("Fable", left: 0.12)]),
            claude("every-03-fable-out", "Fable out and in use; other models still work", [.init(left: 0.61), .init("Fable", left: 0)]),
            claude("every-04-fable-out-quiet", "Fable out, not in use: the week keeps the lead", [.init(left: 0.61), .init("Fable", left: 0, inUse: false)]),
            claude("every-05-session-rose", "The session nearly used; the week still leads", session: (0.92, 0.8), [.init(left: 0.61), .init("Fable", left: 0.70, inUse: false)]),
            claude("every-06-session-hit", "Paused until the session resets", session: (1, 2.53), [.init(left: 0.61), .init("Fable", left: 0.70, inUse: false)]),
            claude("every-07-week-out", "Everything else waits for the week", session: (0.20, 2.53), [.init(left: 0), .init("Fable", left: 0.40)]),
            claude("every-08-week-tight", "No session; the week very tight, Fable roomy", session: nil, plan: ultra,
                   [.init(left: 0.17, renews: 46.7), .init("Fable", left: 0.62, renews: 46.68, inUse: false)], cost: 1_505_440_000),
            claude("every-09-ultra-fable", "No session; Fable 9% left, in use", session: nil, plan: ultra,
                   [.init(left: 0.55, renews: 46.7), .init("Fable", left: 0.09, renews: 46.68)], cost: 1_180_200_000),
            claude("every-10-team-session", "No weekly; Fable leads, the session warns", session: (0.84, 2.53), plan: team, [.init("Fable", left: 0.38, renews: 55)], cost: 61_100_000),
            claude("every-11-team-quiet", "No weekly; Fable leads even when not in use", session: (0.50, 2.53), plan: team,
                   [.init("Fable", left: 0.65, renews: 54, inUse: false)], cost: 22_400_000),
            claude("every-12-renewals-differ", "Fable 5% left but renews tonight: a tick, no line", [.init(left: 0.61), .init("Fable", left: 0.05, renews: 7)]),
            PaceScenario(name: "every-13-codex-plus", inputs: [everyLimit(.codex, plan: PlanCatalog.codex(planType: "plus"), session: (0.30, 3.4),
                         limits: [.init(left: 0.48, renews: 80)], cost: 38_200_000, now: now)], note: "A session and a week, nothing scoped"),
            PaceScenario(name: "every-14-codex-free", inputs: [everyLimit(.codex, plan: PlanCatalog.codex(planType: "free"),
                         limits: [.init(left: 0.73, renews: 19 * 24, days: 30)], cost: nil, now: now)], note: "One 30-day window, no tiles"),
            PaceScenario(name: "every-15-codex-model", inputs: [everyLimit(.codex, plan: PlanCatalog.codex(planType: "pro"), session: (0.30, 3.4),
                         limits: [.init(left: 0.48, renews: 80), .init("GPT-6 Astra", left: 0.22, renews: 80)], cost: 212_700_000, now: now)], note: "A Codex model limit leads"),
            PaceScenario(name: "every-16-gemini-pool", inputs: [everyLimit(.gemini, plan: PlanCatalog.gemini(.pro), session: (0.20, 4),
                         limits: [.init(left: 0.80), .init("Claude and GPT", left: 0.35)], cost: nil, now: now)], note: "The Claude and GPT pool leads"),
            claude("every-17-three-models", "Three model limits: the tiles become rows",
                   [.init(left: 0.61), .init("Fable", left: 0.70, inUse: false), .init("Sonnet 5.5", left: 0.88, inUse: false), .init("Claude Design", left: 0.54, inUse: false)]),
        ]
    }
}
