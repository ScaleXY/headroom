import Foundation
import Testing
@testable import HeadroomKit

@Suite("PacingTracker")
struct PacingTrackerTests {
    static let t0 = PT.date(2026, 10, 20, 9)
    static let reset = PT.date(2026, 10, 24, 9)

    /// A tracker, updated so many seconds after `t0`.
    struct Tracked {
        var tracker = PacingTracker()

        /// S held at `multiple` against a fixed reset (so what's left is S·τ).
        mutating func at(_ seconds: Double, multiple: Double, change: (inout PacingAnalysis) -> Void = { _ in }) -> PacingState {
            at(seconds, left: min(1, multiple * reset.timeIntervalSince(t0.addingTimeInterval(seconds)) / PT.week), change: change)
        }

        mutating func at(_ seconds: Double, left: Double, resetsAt: Date = reset, change: (inout PacingAnalysis) -> Void = { _ in }) -> PacingState {
            let now = t0.addingTimeInterval(seconds)
            var a = PacingEngine.analyze(window: PT.weekly(used: 1 - left, resetsAt: resetsAt), samples: [], now: now)
            change(&a)
            return tracker.update(a, now: now)
        }
    }

    /// Readings a little to either side of a boundary never change the state shown.
    func expectSteady(_ boundary: String, steps: Int, seed: UInt64, _ update: (inout Tracked, _ step: Double, _ noise: Double) -> PacingState) {
        var rng = PT.Rng(seed: seed), t = Tracked()
        let shown = (0..<steps).map { update(&t, Double($0), Double.random(in: -0.04...0.04, using: &rng)) }
        let changes = zip(shown, shown.dropFirst()).count(where: !=)
        #expect(changes == 0, "\(boundary) changed \(changes) times")
    }

    @Test func noFlickerUnderNoiseAroundEveryBoundary() {
        for (seed, boundary) in [(42, 0.75), (43, 1.0), (7, 2.0)] as [(UInt64, Double)] {
            expectSteady("S \(boundary)", steps: 400, seed: seed) { t, step, noise in t.at(step * 300, multiple: boundary + noise) }
        }
        // What's left hovering at the 20% floor with a large S.
        expectSteady("20% left", steps: 200, seed: 8) { t, step, noise in t.at(step * 60, left: 0.20 + noise, resetsAt: Self.t0.addingTimeInterval(20 * 3600)) }
    }

    @Test func changesAfterClearCrossingAndDwell() {
        var t = Tracked()
        #expect(t.at(0, multiple: 1.2) == .onPace)
        #expect(t.at(120, multiple: 0.9) == .onPace, "a clear drop two minutes later is held by the dwell")
        #expect(t.at(660, multiple: 0.9) == .tight, "after 10 minutes it moves")
        #expect(t.at(1860, multiple: 1.03) == .tight, "a small recovery inside the hysteresis band holds")
        #expect(t.at(1920, multiple: 1.06) == .onPace, "1.06 clears the band")
    }

    @Test func exhaustionAppliesImmediately() {
        var t = Tracked()
        #expect(t.at(0, multiple: 1.5) == .onPace)
        #expect(t.at(30, left: 0) == .veryTight)
    }

    @Test func projectionEscalatesImmediatelyAndReleasesAfterDwell() {
        var t = Tracked()
        #expect(t.at(0, multiple: 1.5) == .onPace)
        #expect(t.at(60, multiple: 1.5) { $0.burnPerHour = 0.5 } == .tight, "gone within two hours")
        #expect(t.at(180, multiple: 1.5) == .tight)
        #expect(t.at(760, multiple: 1.5) == .onPace)
    }

    @Test func newWindowStartsFresh() {
        var t = Tracked()
        #expect(t.at(0, multiple: 0.5) == .veryTight)
        #expect(t.at(60, left: 1, resetsAt: Self.t0.addingTimeInterval(60 + PT.week)) == .onPace)
    }

    @Test func codableRoundTrip() throws {
        var t = Tracked()
        _ = t.at(0, multiple: 1.2)
        #expect(try JSONDecoder().decode(PacingTracker.self, from: JSONEncoder().encode(t.tracker)) == t.tracker)
    }
}
