import Foundation
import HeadroomKit

/// Synced records built from the Mac's own mockup scenarios: demo mode, App Review, previews and
/// the parity tests. Times are relative to `now`, so countdowns tick as they would live.
@MainActor
public enum DemoRecords {
    public enum Scenario: String, CaseIterable, Sendable {
        /// Claude on two Macs, Codex on one.
        case twoMacs
        /// Two Claude accounts (personal and work) and Codex.
        case twoClaudeAccounts
        /// Two Claude accounts and Codex, plus a Codex work account paused at its 5-hour limit:
        /// every state at once, for the App Store's Apple Watch screenshots.
        case showcase
    }

    public static let laptopID = "demo-macbook-pro"
    public static let desktopID = "demo-mac-studio"

    /// The scenario the App Store screenshots ask for with `-HeadroomDemoScenario <name>`; two Macs otherwise.
    public static var launchScenario: Scenario {
        UserDefaults.standard.string(forKey: "HeadroomDemoScenario").flatMap(Scenario.init(rawValue:)) ?? .twoMacs
    }

    public static func make(_ scenario: Scenario = .twoMacs, now: Date = Date()) -> SyncRecords {
        var out = SyncRecords()
        let claude = Demo.claudeMockup(now: now), codex = Demo.codexMockup(now: now), earlier = now.addingTimeInterval(-6 * 60)
        let aggregates = Demo.activityAggregates(now: now, pricing: .standard())
        func used(_ provider: Provider, _ key: String, on device: String, scale: Double = 1) {
            out.activity += activity(aggregates.filter { $0.provider == provider }, key: key, device: device, now: device == desktopID ? earlier : now, scale: scale)
        }
        let personal = "claude-demo-personal", work = "claude-demo-work", codexKey = "codex-demo", codexWork = "codex-demo-work"
        var desktop = [Provider.claude.rawValue: scenario == .twoMacs ? personal : work]
        if scenario == .showcase { desktop[Provider.codex.rawValue] = codexWork }
        out.devices = [
            device(laptopID, name: "MacBook Pro", model: "Mac15,7", now: now,
                   current: [Provider.claude.rawValue: personal, Provider.codex.rawValue: codexKey], runs: runs(now: now, names: true, set: .laptop)),
            device(desktopID, name: "Mac Studio", model: "Mac14,13", now: earlier, current: desktop,
                   runs: runs(now: now, names: true, set: .desktop)),
        ]

        add(&out, claude, key: personal, device: laptopID, now: now)
        add(&out, codex, key: codexKey, device: laptopID, now: now)
        switch scenario {
        case .twoMacs:
            // The desktop saw the same account a few minutes earlier, with its own, sparser samples.
            var older = claude
            older.reading?.fetchedAt = earlier
            older.samples = older.samples.mapValues { s in s.enumerated().filter { $0.offset % 3 == 0 }.map(\.element) }
            add(&out, older, key: personal, device: desktopID, now: earlier)
            used(.claude, personal, on: desktopID, scale: 0.35)
        case .twoClaudeAccounts, .showcase:
            if scenario == .showcase {
                let paused = Demo.state(.codex, used: 0.86, elapsedH: 118, session: 1.0, now: now)
                add(&out, paused, key: codexWork, email: "you@work.example", device: desktopID, now: earlier)
            }
            var team = Demo.state(.claude, used: 0.41, elapsedH: 70, session: 0.18, now: now)
            team.reading?.plan = PlanInfo(raw: "team", pill: "TEAM", monthlyPriceUSD: 30)
            add(&out, team, key: work, email: "you@work.example", device: desktopID, now: earlier)
            used(.claude, work, on: desktopID, scale: 0.5)
        }
        used(.claude, personal, on: laptopID)
        used(.codex, codexKey, on: laptopID)
        return out
    }

    /// One Mac syncing each of `inputs` as its own account (no activity): the Mac's Limits
    /// fixtures as the phone reads them, for the preview renderer.
    public static func records(_ inputs: [PaceInput], now: Date = Date()) -> SyncRecords {
        var out = SyncRecords()
        let keys = inputs.enumerated().map { "\($0.element.provider.rawValue)-fixture-\($0.offset)" }
        let current = Dictionary(zip(inputs.map(\.provider.rawValue), keys), uniquingKeysWith: { first, _ in first })
        out.devices = [device(laptopID, name: "MacBook Pro", model: "Mac15,7", now: now, current: current)]
        let aggregates = Demo.activityAggregates(now: now, pricing: .standard())
        for (input, key) in zip(inputs, keys) {
            add(&out, input, key: key, device: laptopID, now: now)
            out.activity += activity(aggregates.filter { $0.provider == input.provider }, key: key, device: laptopID, now: now, scale: 1)
        }
        return out
    }

    /// The history a Mac would hold for this input: its windows, session and past sessions.
    public static func history(for input: PaceInput, weeks: [WeekRecord] = []) -> AccountHistory {
        var h = AccountHistory()
        guard let reading = input.reading else { return h }
        func window(_ w: LimitWindow, id: String) -> WindowHistory? {
            guard let resetsAt = w.resetsAt else { return nil }
            var kept = WindowHistory(id: id, resetsAt: resetsAt, duration: w.effectiveDuration)
            kept.samples = input.samples[id] ?? []
            return kept
        }
        for w in reading.windows where w.kind != .session { h.windows[w.id] = window(w, id: w.id) }
        h.session = reading.session.flatMap { window($0, id: LimitWindow.sessionID()) }.flatMap { $0.resetsAt > reading.fetchedAt ? $0 : nil }
        (h.sessions, h.headlineID, h.earlyResetAt, h.weeks) = (input.pastSessions, reading.headline?.id, input.earlyResetAt, weeks)
        return h
    }

    /// Six plausible finished weeks before the current one.
    static func weeks(before start: Date, plan: String?) -> [WeekRecord] {
        let finals: [Double] = [0.82, 1.0, 0.64, 0.91, 0.55, 1.0]
        return finals.enumerated().map { i, used in
            let end = start.addingTimeInterval(-Double(finals.count - 1 - i) * 7 * 86400)
            let begin = end.addingTimeInterval(-7 * 86400)
            let samples = (0...14).map(Double.init).map { k in
                UsageSample(time: begin.addingTimeInterval(k * 12 * 3600), used: min(used, used * k / 14))
            }
            let ranOut = used >= 1 ? end.addingTimeInterval(-Double(10 + i) * 3600) : nil
            return WeekRecord(start: begin, end: end, scheduledEnd: end, finalUsed: used, ranOutAt: ranOut, sessionHits: i % 3,
                              earlyReset: false, plan: plan, samples: samples)
        }
    }

    public static func device(_ id: String, name: String, model: String, now: Date, current: [String: String],
                       runs: [RunSummaryPayload]? = nil) -> DeviceEnvelope {
        DeviceEnvelope(deviceID: id, updatedAt: now, lastSeenAt: now,
                       payload: DevicePayload(name: name, model: model, appVersion: "0.4.0", enabledProviders: [.claude, .codex],
                                              currentAccounts: current, sessionWarnAt: 0.75, planPriceOverrides: [:], outages: [:],
                                              state: .awake, syncSince: now.addingTimeInterval(-30 * 86400), runs: runs))
    }

    /// Which Mac's runs: the laptop's (a run waiting on an answer, a plan under way, one finished
    /// this morning) or the desktop's (agents a session spawned, a release that failed last night).
    public enum RunSet: Sendable { case laptop, desktop }

    /// A Mac's run fixtures as it would sync them, with task names included or not. Both sample
    /// Macs include them, so every run reads by what it's doing.
    public static func runs(now: Date, names: Bool, set: RunSet? = nil) -> [RunSummaryPayload]? {
        let laptop = set.map { $0 == .laptop } ?? names
        let runs = laptop ? [Demo.inputRun(now: now), Demo.declaredRun(now: now), Demo.finishedRun(now: now)]
                          : [Demo.observedRun(now: now), Demo.failedRun(now: now)]
        return RunSummaryBuilder.summaries(runs.map { detailed($0, now: now) }, includeNames: names, includeQuestion: names, now: now)
    }

    static func add(_ out: inout SyncRecords, _ input: PaceInput, key: String, email: String = "you@example.com", device: String, now: Date) {
        guard var reading = input.reading else { return }
        reading.accountKey = key
        let weeks = reading.headline?.windowStart.map { Self.weeks(before: $0, plan: reading.plan?.pill) } ?? []
        let history = history(for: input, weeks: weeks)
        func record<P>(_ payload: P) -> Envelope<P> {
            Envelope(deviceID: device, provider: input.provider, accountKey: key, updatedAt: now, payload: payload)
        }
        out.live.append(record(PayloadBuilder.live(reading: reading, history: history, fault: input.fault, faultAt: now, isCurrent: true,
                                                   email: email)))
        out.archives.append(record(PayloadBuilder.archive(history)))
    }

    static func activity(_ aggregates: [HourAggregate], key: String, device: String, now: Date, scale: Double) -> [Envelope<ActivityDayPayload>] {
        let slots = aggregates.map { a -> (provider: Provider, accountKey: String, slot: ActivitySlot) in
            func s(_ v: Int64) -> Int64 { Int64((Double(v) * scale).rounded()) }
            let t = a.tokens
            let scaled = TokenCounts(newInput: s(t.newInput), cacheWrite5m: s(t.cacheWrite5m), cacheWrite1h: s(t.cacheWrite1h),
                                     cacheRead: s(t.cacheRead), output: s(t.output))
            let c = a.classMicros, classes = [c.input, c.cacheWrite, c.cacheRead, c.output].map(s)
            return (a.provider, key, ActivitySlot(slot: ActivitySlot.slot(for: a.hour), model: a.model, tokens: scaled, micros: s(a.micros),
                                                  unpricedTokens: a.priced ? 0 : s(t.total), classMicros: classes))
        }
        return PayloadBuilder.activityDays(slots).map { k, payload in
            Envelope(deviceID: device, provider: k.provider, accountKey: k.accountKey, day: k.day, updatedAt: now, payload: payload)
        }
    }
}
