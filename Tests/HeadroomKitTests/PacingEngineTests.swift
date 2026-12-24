import Foundation
import Testing
@testable import HeadroomKit

@Suite("PacingEngine")
struct PacingEngineTests {
    // Mockup scenario: Tue 10:02, Claude renews Wed 6:00 AM with 82% left.
    let now = PT.date(2026, 10, 20, 10, 2)
    let hour: TimeInterval = 3600

    func ago(_ hours: Double) -> Date { now.addingTimeInterval(-hours * hour) }

    func analyze(used: Double, resetsAt: Date, _ samples: [UsageSample] = []) -> PacingAnalysis {
        PacingEngine.analyze(window: PT.weekly(used: used, resetsAt: resetsAt), samples: samples, now: now)
    }

    func analyze(used: Double, resetsIn hours: Double, _ samples: [UsageSample] = []) -> PacingAnalysis { analyze(used: used, resetsAt: ago(-hours), samples) }

    @Test func claudeMockupIsPlentyWithHourglass() throws {
        let reset = PT.date(2026, 10, 21, 6)
        let a = analyze(used: 0.18, resetsAt: reset, PT.linear(from: reset.addingTimeInterval(-PT.week), fromUsed: 0, to: now, toUsed: 0.18))
        #expect(abs(a.multiple - 6.9) < 0.05)
        #expect(a.rawState == .plenty && a.state == .plenty && a.rule == .sustainable)
        #expect(a.cells == 4 && a.hourglass)
        #expect(abs(a.evenPaceMarker - 0.119) < 0.002)
        #expect(abs(try #require(a.projectedUnusedAtReset) - 0.80) < 0.01)
    }

    // Codex mockup: renews Sat 1 PM with 59% left; today's burn runs out Fri 4 PM.
    @Test func codexMockupEscalatesByProjection() throws {
        let runOut = PT.date(2026, 10, 23, 16), burn = 0.59 / (runOut.timeIntervalSince(now) / hour)
        let a = analyze(used: 0.41, resetsAt: PT.date(2026, 10, 24, 13), PT.linear(from: ago(30), fromUsed: 0.41 - burn * 30, to: now, toUsed: 0.41))
        #expect(abs(a.multiple - 1.0) < 0.02)
        #expect(a.rawState == .onPace && a.state == .tight && a.rule == .projection)
        #expect(a.cells == 3 && !a.hourglass)
        #expect(abs(try #require(a.projectedRunOut).timeIntervalSince(runOut)) < 120)
    }

    var burst: [UsageSample] {
        PT.linear(from: ago(23), fromUsed: 0, to: ago(3), toUsed: 0.05) + PT.linear(from: ago(3), fromUsed: 0.05, to: now, toUsed: 0.45)
    }

    // A quiet start, then 40% in the last 3 hours: the 24-hour average says tomorrow, the
    // recent burn says this evening.
    @Test func recentBurstRunsOutBeforeTheAverage() throws {
        let a = analyze(used: 0.45, resetsIn: 7 * 24 - 23, burst)
        #expect(try #require(a.projectedRunOut).timeIntervalSince(now) > 24 * hour)
        #expect(abs(try #require(a.recentRunOut).timeIntervalSince(now) - 0.55 / (0.40 / 3) * hour) < 120)
    }

    @Test func recentRunOutNilWhenIdle() {
        let a = analyze(used: 0.45, resetsIn: 7 * 24 - 23, PT.linear(from: ago(23), fromUsed: 0, to: ago(3), toUsed: 0.45) + [UsageSample(time: now, used: 0.45)])
        #expect(a.recentRunOut == nil)
    }

    // The same burst with an hour to renewal, and plenty left with two and a half days to it.
    @Test func nothingIsSaidOfWhatComesAfterRenewal() {
        #expect(analyze(used: 0.45, resetsIn: 1, burst).recentRunOut == nil)
        let early = analyze(used: 0.05, resetsIn: 60)
        #expect(early.state == .plenty && !early.hourglass)
    }

    // Policies are saved inside `state.plist` (the pacing tracker); one written by an older build
    // must still decode, or the whole history is dropped on launch.
    @Test func policySavedByOlderBuildDecodes() throws {
        var dict = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(PacingPolicy.standard)) as? [String: Any])
        dict["recentLookback"] = nil
        dict["recentMinHistory"] = nil
        let data = try JSONSerialization.data(withJSONObject: dict)
        #expect(try JSONDecoder().decode(PacingPolicy.self, from: data) == .standard)
    }

    @Test(arguments: [(2.0, 0.2, PacingState.plenty), (2.0, 0.19, .onPace), (1.99, 0.9, .onPace), (1.0, 0.5, .onPace), (0.99, 0.5, .tight), (0.75, 0.5, .tight),
                      (0.74, 0.5, .veryTight)])
    func thresholds(multiple: Double, remaining: Double, state: PacingState) {
        #expect(PacingPolicy.standard.classify(multiple: multiple, remaining: remaining) == state)
    }

    // 3% left with 2 h to go is on pace.
    @Test func noAbsoluteFloor() { #expect(analyze(used: 0.97, resetsIn: 2).state == .onPace) }

    // 30% used in the first 3 hours: S ≈ 0.71.
    @Test func firstHoursCanBeVeryTight() {
        let a = analyze(used: 0.30, resetsIn: 7 * 24 - 3)
        #expect(abs(a.multiple - 0.71) < 0.01)
        #expect(a.state == .veryTight)
    }

    @Test func edgeAtStartOfWindow() {
        let a = analyze(used: 0, resetsIn: 7 * 24)
        #expect(a.elapsed == 0 && a.timeFraction == 1 && a.multiple == 1)
        #expect(a.cells == 5)
        #expect(a.burnPerHour == nil)
    }

    @Test func lastHourIsInfiniteOrZero() {
        let left = analyze(used: 0.6, resetsIn: 0.5), none = analyze(used: 1, resetsIn: 0.5), past = analyze(used: 0.6, resetsIn: -1 / 60)
        #expect(left.multiple == .infinity && left.state == .plenty)
        #expect(none.multiple == 0 && none.rule == .exhausted && none.cells == 0)
        #expect(past.timeLeft == 0 && past.multiple == .infinity)
    }

    @Test func cellsRoundAndKeepOneWhileAnythingRemains() {
        PT.each([0.82: 4, 0.59: 3, 0.03: 1, 0: 0, 1: 5, 0.9: 5], PacingEngine.cells)
    }

    /// Percent an hour, for a window that began `hours` ago.
    func burn(_ used: Double, windowBegan hours: Double, _ samples: [(hoursAgo: Double, used: Double)] = []) -> Double? {
        PacingEngine.burnRate(samples: samples.map { UsageSample(time: ago($0.hoursAgo), used: $0.used) }, currentUsed: used, windowStart: ago(hours), now: now)
    }

    @Test func burnRates() throws {
        // Window began 10 h ago with 0%; now 20% used → 2%/h even with no samples.
        #expect(abs(try #require(burn(0.2, windowBegan: 10)) - 0.02) < 1e-9)
        // It needs an hour of history.
        #expect(burn(0.45, windowBegan: 72, [(0.5, 0.4)]) == nil)
        #expect(abs(try #require(burn(0.45, windowBegan: 72, [(2, 0.4)])) - 0.025) < 1e-9)
        // Between samples at −24 h: 0.2 + 0.3 × (24/36) = 0.4. Now 0.64 → 0.24 / 24 h.
        #expect(abs(try #require(burn(0.64, windowBegan: 120, [(48, 0.2), (12, 0.5)])) - 0.01) < 1e-9)
        // Samples from the previous window are ignored.
        #expect(burn(0.3, windowBegan: 72, [(73, 0.9)]) == nil)
    }

    // 2 days left: the margin is max(6 h, 10% · 48 h = 4.8 h). Running out 5 h early is inside it; 8 h early escalates.
    @Test func projectionMarginRespectsMinimum() {
        func runsOut(in hours: Double) -> PacingAnalysis {
            analyze(used: 0.7, resetsIn: 48, PT.linear(from: ago(24), fromUsed: 0.7 - 0.3 / hours * 24, to: now, toUsed: 0.7))
        }
        let inside = runsOut(in: 43), early = runsOut(in: 40)
        #expect(inside.rawState == .onPace && inside.state == .onPace)
        #expect(early.state == .tight && early.rule == .projection)
    }

    @Test func veryTightKeepsSustainableRuleEvenWhenProjectionFires() {
        let a = analyze(used: 0.6, resetsIn: 6 * 24)
        #expect(a.state == .veryTight && a.rule == .sustainable)
    }

    @Test func missingResetFallsBackToFullWindow() {
        let a = PacingEngine.analyze(window: LimitWindow(id: "weekly", kind: .weekly, used: 0.1, resetsAt: nil), samples: [], now: now)
        #expect(a.timeFraction == 1 && a.resetsAt == now.addingTimeInterval(PT.week))
    }

    // MARK: Properties

    @Test func multipleIsMonotonicInRemainingAndTime() {
        var rng = PT.Rng(seed: 1)
        for _ in 0..<500 {
            let tau = Double.random(in: 0.02...1, using: &rng), less = Double.random(in: 0...1, using: &rng), more = Double.random(in: less...1, using: &rng)
            let multiple = analyze(used: 1 - less, resetsIn: tau * 168).multiple
            #expect(analyze(used: 1 - more, resetsIn: tau * 168).multiple >= multiple)
            // More time left (larger τ) never raises S for the same amount left.
            #expect(analyze(used: 1 - less, resetsIn: Double.random(in: tau...1, using: &rng) * 168).multiple <= multiple + 1e-12)
        }
    }

    @Test func projectionNeverLowersTheState() {
        var rng = PT.Rng(seed: 2)
        for _ in 0..<500 {
            let tau = Double.random(in: 0.05...1, using: &rng), used = Double.random(in: 0...0.99, using: &rng), burn = Double.random(in: 0...0.05, using: &rng)
            let a = analyze(used: used, resetsIn: tau * 168, PT.linear(from: ago(24), fromUsed: max(0, used - burn * 24), to: now, toUsed: used))
            #expect(a.state >= a.rawState)
            #expect(a.state == a.rawState || a.state == .tight)
        }
    }
}
