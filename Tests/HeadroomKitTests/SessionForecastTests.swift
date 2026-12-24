import Foundation
import Testing
@testable import HeadroomKit

@Suite struct SessionForecastTests {
    let now = PT.date(2026, 10, 20, 10)

    /// A 5-hour session's forecast, with readings so many minutes ago.
    func forecast(used: Double, resetsIn hours: Double, _ samples: KeyValuePairs<Double, Double> = [:]) -> SessionForecast {
        let window = LimitWindow(id: "session", kind: .session, used: used, resetsAt: now.addingTimeInterval(hours * 3600), duration: 5 * 3600)
        return SessionForecast(window: window, samples: samples.map { UsageSample(time: now.addingTimeInterval(-$0 * 60), used: $1) }, now: now)
    }

    @Test func idleWithoutUseOrAfterTheReset() {
        #expect(SessionForecast(window: nil, samples: [], now: now).outlook == .idle)
        #expect(forecast(used: 0, resetsIn: 3).outlook == .idle)
        #expect(forecast(used: 0.6, resetsIn: -0.1).outlook == .idle)
    }

    @Test func averageBurnProjectsARunOutBeforeTheReset() {
        // 2 h in, 60% used: 30%/h runs out in 80 min, well before the 3 h reset.
        let f = forecast(used: 0.6, resetsIn: 3)
        #expect(f.outlook == .runsOut && f.leftAtReset == 0 && f.pacingState == .tight)
        #expect(abs(f.burnPerHour! - 0.3) < 1e-9)
        #expect(abs(f.runsOutAt!.timeIntervalSince(now) - 80 * 60) < 1)
    }

    @Test func comfortableWhenAQuarterIsLeftAtTheReset() {
        // 4 h in, 40% used: 10%/h leaves 50% at the reset in 1 h.
        let f = forecast(used: 0.4, resetsIn: 1)
        #expect(f.outlook == .comfortable && f.pacingState == .plenty)
        #expect(abs(f.leftAtReset! - 0.5) < 1e-9)
    }

    @Test func recentBurnOutweighsAQuietStart() {
        // 3 h in at 45%, but 25% of it in the last half hour: 50%/h runs out in 66 min (2 h left).
        let f = forecast(used: 0.45, resetsIn: 2, [170: 0.05, 30: 0.20, 0: 0.45])
        #expect(f.outlook == .runsOut)
        #expect(abs(f.burnPerHour! - 0.5) < 1e-9)
    }

    @Test func aPauseStillCountsHalfTheAverage() {
        let f = forecast(used: 0.8, resetsIn: 1, [210: 0.7, 60: 0.8])
        #expect(abs(f.burnPerHour! - 0.1) < 1e-9) // half of 0.8 / 4 h
        #expect(f.outlook == .lasts)
    }

    @Test func blockedAtTheLimit() {
        let f = forecast(used: 1, resetsIn: 0.5)
        #expect(f.outlook == .blocked && f.pacingState == .veryTight)
    }

    @Test func tooEarlyToTell() {
        let f = forecast(used: 0.05, resetsIn: 4.95)
        #expect(f.burnPerHour == nil && f.outlook == .comfortable)
    }

    @Test func warningThresholdMovesTheLevels() {
        #expect(SessionLevel(used: 0.62) == .normal)
        PT.each([0.62: .amber, 0.91: .rose]) { SessionLevel(used: $0, policy: .sessionWarning(at: 0.6)) }
        PT.each([0.91: .amber, 0.96: .rose]) { SessionLevel(used: $0, policy: .sessionWarning(at: 0.9)) }
    }
}
