import Foundation
import Testing
@testable import HeadroomKit

/// The limit outlook and the room line, on fixed snapshots (8:00 AM UTC).
@Suite struct TaskLimitsTests {
    let now = TL.t(0), locale = Locale(identifier: "en_US")
    let calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = .gmt
        return c
    }()

    func h(_ hours: Double) -> Date { now.addingTimeInterval(hours * 3600) }

    /// A Claude Code run burning `rate` tokens an hour with `need` still to go; `agent`: the provider of an agent at work in it.
    func run(_ state: TaskRunState = .running, waiting: TaskWaitReason? = nil, rate: Double? = 400_000, need: Int64? = 1_100_000, eta: Double? = nil,
             agent: String? = nil) -> TaskRun {
        let last = TaskAttempt(key: "agent:a", provider: agent, startedAt: now, lastActivityAt: now)
        return TaskRun(id: "r", title: "Move checkout", harness: "claude-code", startedAt: now, updatedAt: now, state: state, waitReason: waiting, etaSeconds: eta,
                       nodes: [TaskNode(id: "a", title: "a", state: .running, attempts: TaskAttemptsSummary(count: 1, active: 1, last: last))],
                       recentTokensPerHour: rate, tokensToFinish: need)
    }

    /// The 5-hour window (no `used`: unknown), and how long something blocks the provider.
    func limits(_ id: Provider = .claude, used: Double? = nil, resetsIn: Double = 1.5, runsOutIn: Double? = nil, blocked hours: Double? = nil,
                by: String = "session") -> ProviderSnapshot {
        ProviderSnapshot(id: id, session: used.map { SessionSnapshot(used: $0, left: 1 - $0, resetsAt: h(resetsIn), level: "normal", runsOutAt: runsOutIn.map(h)) },
                         blocked: hours.map { BlockedSnapshot(by: by, detail: nil, until: h($0)) })
    }

    func adjust(_ r: TaskRun, _ s: ProviderSnapshot, spend: Double? = nil, inWindow: Int64? = nil) -> TaskRun {
        TaskLimits.adjust(r, providers: [s], spend: spend.map { [.claude: ProviderSpend(tokensPerHour: $0, windowTokens: inWindow)] } ?? [:], now: now,
                          calendar: calendar, locale: locale)
    }

    /// 1.1M tokens at 400K an hour: 2h 45m of work. The window gives out in 30 minutes and resets in 1h 30m, when the 2h 15m left
    /// start again. 2.48M tokens were 62% of it: 4M in all, 1.52M left.
    @Test func aRunThatOutlastsTheWindowPausesAndFinishesAfterTheReset() {
        adjust(run(), limits(used: 0.62, runsOutIn: 0.5), spend: 640_000, inWindow: 2_480_000).check("""
        run running warning="Claude 5-hour limit will likely run out first: around 8:30 AM, finish around 10:45 AM."
            limit_outlook.provider=claude limit_outlook.pause_at=0.5h limit_outlook.resume_at=1.5h limit_outlook.finish_at=1.5h+2.25h
            limit_outlook.tokens_needed=1100000 limit_outlook.room_tokens=1520000 limit_outlook.share=0.625
        """)
    }

    /// No task has closed (no ETA), but the burn rate says enough.
    @Test func fromTheFirstMinuteWithoutAForecast() {
        adjust(run(), limits(used: 0.2, runsOutIn: 1), spend: 400_000).check("run limit_outlook.pause_at=1h limit_outlook.share=1")
    }

    /// No runs-out time from the samples: 0.6M of room at 1.2M an hour is 30 minutes.
    @Test func withNoPercentRunOutTheWindowIsWorkedOutInTokens() {
        adjust(run(), limits(used: 0.85), spend: 1_200_000, inWindow: 3_400_000).check("run limit_outlook.room_tokens=600000 limit_outlook.pause_at=0.5h")
        // Too little used to size the window: nothing in tokens, and no pause.
        adjust(run(), limits(used: 0.02), spend: 1_200_000, inWindow: 10_000)
            .check("run limit_outlook.room_tokens=nil limit_outlook.pause_at=nil limit_outlook.finish_at=2.75h")
    }

    @Test func finishingBeforeTheWindowGivesOutHasNoPause() {
        adjust(run(need: 200_000), limits(used: 0.4, runsOutIn: 1)).check("run limit_outlook.pause_at=nil limit_outlook.finish_at=0.5h warning=nil")
        // A rate over what this Mac is known to spend is all of it, not more.
        adjust(run(), limits(used: 0.4), spend: 200_000).check("run limit_outlook.share=1")
        // A window that lasts to its reset doesn't pause anything.
        adjust(run(), limits(used: 0.4, runsOutIn: 2)).check("run limit_outlook.finish_at=2.75h limit_outlook.pause_at=nil")
    }

    @Test func aBlockedProviderPausesNow() {
        adjust(run(), limits(used: 1, blocked: 1)).check("""
        run waiting wait_reason=limit limit_outlook.pause_at=0 limit_outlook.resume_at=1h limit_outlook.finish_at=3.75h
        """)
        adjust(run(rate: nil, need: nil, agent: "claude"), limits(blocked: 1.5))
            .check(#"run waiting wait_reason=limit warning="Claude 5-hour limit reached, back today 9:30 AM.""#)
        // A provider the run doesn't use, or a block already over, changes nothing.
        adjust(run(agent: "claude"), limits(.codex, blocked: 1.5, by: "weekly")).check("run running warning=nil")
        adjust(run(agent: "claude"), limits(blocked: -1.0 / 3600)).check("run running warning=nil")
    }

    /// It still says why nothing can go on.
    @Test func aStoppedRunIsNotWaitingOnTheLimit() {
        adjust(run(.stopped), limits(used: 1, blocked: 1))
            .check(#"run stopped wait_reason=nil limit_outlook=nil warning="Claude 5-hour limit reached, back today 9 AM.""#)
        adjust(run(.stopped), limits(used: 0.4, runsOutIn: 0.5)).check("run limit_outlook=nil")
    }

    @Test func waitingOnAPersonStaysThatWay() {
        adjust(run(.waiting, waiting: .input), limits(used: 1, blocked: 1)).check("run wait_reason=input limit_outlook.pause_at=0")
    }

    @Test func ofTwoProvidersTheFirstToRunOutIsShown() {
        let snapshots = [limits(used: 0.4, runsOutIn: 1), limits(.codex, used: 0.4, runsOutIn: 0.5)]
        TaskLimits.adjust(run(agent: "codex"), providers: snapshots, now: now, calendar: calendar, locale: locale)
            .check("run limit_outlook.provider=codex limit_outlook.pause_at=0.5h")
    }

    @Test func harnessesNameTheirProvider() {
        let names = ["claude", "claude-code", "Anthropic", "codex", "openai", "cursor", nil]
        #expect(names.map(TaskLimits.provider) == [.claude, .claude, .claude, .codex, .codex, nil, nil])
    }

    @Test func nothingKnownMeansNoOutlook() { adjust(run(rate: nil, need: nil), limits(used: 0.4)).check("run limit_outlook=nil") }

    /// With a forecast of its own and no token rate. Finishing first, or no forecast: no warning; a finished run spends nothing.
    @Test(arguments: [
        (3600, .running, "\"Codex 5-hour limit will likely run out first: around 8:30 AM, finish around 9 AM.\""),
        (600, .running, "nil"), (nil, .running, "nil"), (3600, .done, "nil"),
    ] as [(Double?, TaskRunState, String)])
    func aSessionThatRunsOutBeforeTheFinishWarns(eta: Double?, state: TaskRunState, warning: String) {
        adjust(run(state, rate: nil, need: nil, eta: eta, agent: "codex"), limits(.codex, used: 0.8, resetsIn: 4, runsOutIn: 0.5))
            .check("run \(state) warning=\(warning)")
    }

    @Test func theRoomLine() {
        let line = { TaskLimits.roomLine($0, providers: [$1], now: self.now, calendar: self.calendar, locale: self.locale) }
        #expect(line(.claude, limits(used: 0.62, resetsIn: 7)) == "5-hour window 38% left, resets 3 PM")
        #expect(line(.claude, limits(used: 0.8, resetsIn: 2, runsOutIn: 0.5)) == "5-hour window 20% left, resets 10 AM; at this rate it runs out around 8:30 AM")
        #expect(line(.claude, limits(used: 1, blocked: 1)) == "5-hour window used up, back today 9 AM")
        #expect(line(.claude, limits(used: 0.5, blocked: 1, by: "weekly")) == "Weekly limit used up, back today 9 AM")
        #expect(line(.claude, limits(used: 0.5, resetsIn: -1)) == "5-hour window 50% left")
        #expect(line(.codex, limits(used: 0.5)) == nil && line(.claude, limits()) == nil)
    }
}
