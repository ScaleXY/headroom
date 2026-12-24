import Foundation
import Testing
@testable import HeadroomKit

@Suite("Verdict")
struct PacingVerdictTests {
    let now = PT.date(2026, 10, 20, 10, 2) // Tue
    let hour: TimeInterval = 3600

    /// Checks what the verdict on a weekly window says (`held`: in the state the tracker shows), and returns the analysis behind it.
    @discardableResult
    func expect(used: Double, resetsAt: Date, duration: TimeInterval = PT.week, samples: [UsageSample] = [], at time: Date? = nil, held: PacingState? = nil,
                title: String? = nil, multiple: String? = nil, _ primary: String? = nil, _ secondary: String? = nil,
                sourceLocation: SourceLocation = #_sourceLocation) -> PacingAnalysis {
        let now = time ?? now, window = PT.weekly(used: used, resetsAt: resetsAt, duration: duration)
        let a = PacingEngine.analyze(window: window, samples: samples, now: now)
        let v = held.map { VerdictWriter.verdict(for: a, window: window, now: now, calendar: PT.calendar, locale: PT.locale, state: $0) }
            ?? VerdictWriter.verdict(for: a, window: window, now: now, calendar: PT.calendar, locale: PT.locale)
        #expect(v.state == held ?? a.state, sourceLocation: sourceLocation)
        for (said, expected) in [(v.title, title), (v.multipleText, multiple), (v.primary, primary), (v.secondary, secondary)] {
            if let expected { #expect(said == expected, sourceLocation: sourceLocation) }
        }
        return a
    }

    @Test func plenty() {
        let reset = PT.date(2026, 10, 21, 6)
        expect(used: 0.18, resetsAt: reset, samples: PT.linear(from: reset.addingTimeInterval(-PT.week), fromUsed: 0, to: now, toUsed: 0.18),
               title: "Plenty available", multiple: "6.9× what's needed", "Spend it before it renews tomorrow at 6 AM.", "At today's rate, 80% renews unused.")
        expect(used: 0.18, resetsAt: reset, nil, "82% left with 20 hours to go.") // no history yet
    }

    @Test func onPace() {
        expect(used: 0.4, resetsAt: now.addingTimeInterval(PT.week / 2),
               title: "On track", multiple: "20% spare", "Roughly on track for the week.", "At this rate it lasts to renewal.")
    }

    @Test func tightByProjection() {
        let burn = 0.59 / (PT.date(2026, 10, 23, 16).timeIntervalSince(now) / hour)
        expect(used: 0.41, resetsAt: PT.date(2026, 10, 24, 13), samples: PT.linear(from: now.addingTimeInterval(-30 * hour), fromUsed: 0.41 - burn * 30, to: now, toUsed: 0.41),
               title: "Getting tight", multiple: "no room to spare", "Runs out Friday 4 PM at today's rate.", "21 hours early · ease off ~20% to reach Saturday.")
    }

    // Quiet for a day, then 40% in the last 3 hours (13%/h): 55% lasts about 4 hours.
    @Test func recentBurstLeads() {
        let start = now.addingTimeInterval(-23 * hour), burst = now.addingTimeInterval(-3 * hour)
        expect(used: 0.45, resetsAt: start.addingTimeInterval(PT.week),
               samples: PT.linear(from: start, fromUsed: 0, to: burst, toUsed: 0.05) + PT.linear(from: burst, fromUsed: 0.05, to: now, toUsed: 0.45),
               title: "Very tight", "At this rate you run out today 2:09 PM, 6 days early.", "At today's rate it lasts to tomorrow 2:08 PM.")
    }

    // S = 0.9 with renewal Saturday 1 PM.
    @Test func tightBySustainableMultiple() {
        let reset = PT.date(2026, 10, 24, 13), left = reset.timeIntervalSince(now)
        expect(used: 1 - 0.9 * left / PT.week, resetsAt: reset, title: "Getting tight", multiple: "10% short",
               "An even rate runs out Sat 3:06 AM, 10 hours early.", "Ease off about 10% to reach Saturday.")
    }

    // Used so far that an even pace runs out at `out`, hours before the renewal.
    @Test func veryTight() {
        let wednesday6PM = PT.date(2026, 10, 21, 18)
        func check(at time: Date, resetsAt: Date, _ primary: String, _ secondary: String) -> PacingAnalysis {
            expect(used: 1 - wednesday6PM.timeIntervalSince(time) / PT.week, resetsAt: resetsAt, at: time, title: "Very tight", primary, secondary)
        }
        let thursday9AM = PT.date(2026, 10, 22, 9)
        _ = check(at: now, resetsAt: thursday9AM, "At an even rate you run out tomorrow 6 PM, 15 hours early.", "Slow to about two-thirds of your usual rate.")
        // From Monday, the weekday.
        let monday = check(at: PT.date(2026, 10, 19, 10), resetsAt: PT.date(2026, 10, 22, 14),
                           "At an even rate you run out Wed 6 PM, 20 hours early.", "Slow to about 75% of your usual rate.")
        #expect(monday.state == .veryTight)
        let half = check(at: PT.date(2026, 10, 21, 3), resetsAt: thursday9AM, "At an even rate you run out today 6 PM, 15 hours early.", "Slow to about half your usual rate.")
        #expect(abs(half.multiple - 0.5) < 0.01)
    }

    @Test func fractionWords() {
        PT.each([0.5: "half", 0.34: "a third of", 0.66: "two-thirds of", 0.6: "60% of", 0.02: "5% of"], VerdictWriter.fractionPhrase)
    }

    @Test func multipleWords() {
        PT.each([.infinity: "—", 12.4: "12.4× what's needed", 0.6: "40% short"], VerdictWriter.multipleText)
    }

    @Test func exhausted() {
        expect(used: 1, resetsAt: PT.date(2026, 10, 21, 6), title: "Limit reached", "Weekly limit reached.", "Back Wed 6:00 AM.")
    }

    @Test func monthlyWindowSaysMonth() {
        let month: TimeInterval = 30 * 86400, reset = now.addingTimeInterval(month / 2)
        expect(used: 0.4, resetsAt: reset, duration: month, "Roughly on track for the month.")
        expect(used: 1, resetsAt: reset, duration: month, "Monthly limit reached.", "Back Nov 4.")
    }

    // MARK: A state the tracker holds

    @Test func trackerStateOverridesAnalysis() {
        expect(used: 0.4, resetsAt: now.addingTimeInterval(PT.week / 2), held: .tight, title: "Getting tight")
    }

    // The tracker holds "tight" through the hysteresis band while today's burn lasts well past renewal.
    @Test func heldTightDoesNotQuoteARunOutPastRenewal() throws {
        let reset = PT.date(2026, 10, 24, 13), used = 1 - 1.02 * reset.timeIntervalSince(now) / PT.week
        let a = expect(used: used, resetsAt: reset, samples: PT.linear(from: now.addingTimeInterval(-30 * hour), fromUsed: used - 0.03, to: now, toUsed: used), held: .tight,
                       "Just off track for the week.", "Ease off a little to reach Saturday.")
        #expect(a.state == .onPace)
        #expect(try #require(a.projectedRunOut) > reset)
    }

    // A reading that has gone stale keeps the state last shown, though S has since recovered past 1.
    @Test func heldVeryTightDoesNotQuoteARunOutPastRenewal() {
        let a = expect(used: 0.7, resetsAt: now.addingTimeInterval(36 * hour), held: .veryTight,
                       title: "Very tight", "Just off track for the week.", "Ease off a little to reach tomorrow.")
        #expect(abs(a.multiple - 1.4) < 0.01)
    }

    // In the last hour, and once a stale reading's renewal has passed, S is ∞: the state the
    // tracker last showed must still read, not trap on the conversion to a percent.
    @Test func heldStateWithInfiniteMultipleStillReads() {
        var tracker = PacingTracker()
        let reset = now.addingTimeInterval(86400)
        #expect(tracker.update(PacingEngine.analyze(window: PT.weekly(used: 0.9, resetsAt: reset), samples: [], now: now), now: now) == .veryTight)
        // No reading since; the card redraws half an hour before renewal, and again after it.
        for later in [-1800, hour] {
            let a = expect(used: 0.9, resetsAt: reset, at: reset.addingTimeInterval(later), held: tracker.shown, title: "Very tight", "Just off track for the week.")
            #expect(a.multiple == .infinity)
        }
        // Getting tight with a sliver left: even pace still runs out early, but 1 − ∞ is no percent.
        expect(used: 0.995, resetsAt: now.addingTimeInterval(59 * 60), held: .tight, nil, "Ease off a little to reach renewal.")
    }
}
