import Foundation
@testable import HeadroomKit
import HeadroomWidgetUI
import Testing

/// Gemini has no token logs, so the Activity widget must never pick it.
@Suite struct GeminiActivityWidgetTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    func week(_ state: PacingState) -> WidgetWeek {
        WidgetWeek(caption: "left this week", left: 0.5, state: state, multiple: 1, cells: 3, caret: 0.5, resetsAt: now, hourglass: false,
                   verdictTitle: "", verdict: "", burn: WidgetBurn(perHour: 1, averagePerHour: nil, lastingPerHour: 1), chart: nil)
    }

    @Test func activitySkipsGeminiEvenWhenItNeedsWatchingMost() {
        let feed = WidgetFeed(generatedAt: now, providers: [WidgetProvider(id: .claude, week: week(.plenty)),
                                                            WidgetProvider(id: .gemini, week: week(.veryTight))])
        #expect(feed.focus(for: .pace)?.id == .gemini)
        #expect(feed.focus(for: .activity)?.id == .claude)
        // A widget configured for the Gemini account falls back too; others keep the choice.
        #expect(feed.focus(for: .activity, account: "gemini")?.id == .claude)
        #expect(feed.focus(for: .pace, account: "gemini")?.id == .gemini)
        #expect(feed.focus(for: .activity, account: "claude")?.id == .claude)
    }

    @Test func activityWithOnlyGeminiShowsNothing() {
        let feed = WidgetFeed(generatedAt: now, providers: [WidgetProvider(id: .gemini, week: week(.onPace))])
        #expect(feed.focus(for: .activity) == nil)
        #expect(feed.focus(for: .session)?.id == .gemini)
    }
}
