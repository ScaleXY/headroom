import Foundation
import Testing
@testable import HeadroomPresent
import HeadroomKit

@MainActor @Suite struct PlanRenameTests {
    let now = Date(timeIntervalSince1970: 1_796_000_000)

    func weeks(_ pills: [String]) -> [WeekRecord] {
        pills.enumerated().map { i, pill in
            let end = now.addingTimeInterval(-Double(pills.count - i) * 7 * 86400 + 3 * 86400)
            return WeekRecord(start: end.addingTimeInterval(-7 * 86400), end: end, scheduledEnd: end, finalUsed: 0.6, ranOutAt: nil,
                              sessionHits: 0, earlyReset: false, plan: pill, samples: [])
        }
    }

    func input(_ plan: PlanInfo?) -> PaceInput {
        let weekly = LimitWindow(id: LimitWindow.weeklyID(), kind: .weekly, used: 0.3, resetsAt: now.addingTimeInterval(3 * 86400))
        return PaceInput(provider: .claude, reading: LimitReading(provider: .claude, fetchedAt: now, source: .api, plan: plan, windows: [weekly]))
    }

    @Test func weeksSavedAsMax20xAreTheSamePlanAsUltra() {
        let ultra = PlanCatalog.claude(subscriptionType: "max", rateLimitTier: "default_claude_max_20x")
        let m = HistoryPresenter.pastWeeks(input(ultra), records: weeks(["MAX 20×", "MAX 20×"]), sessionHitsThisWindow: 0, earlyResetAt: nil, now: now)
        #expect(m.planChange == nil)
    }

    @Test func aRealChangeStillShows() {
        let ultra = PlanCatalog.claude(subscriptionType: "max", rateLimitTier: "default_claude_max_20x")
        let m = HistoryPresenter.pastWeeks(input(ultra), records: weeks(["MAX 5×", "MAX 5×"]), sessionHitsThisWindow: 0, earlyResetAt: nil, now: now)
        #expect(m.planChange?.after == 1)
        #expect(m.planChange?.pill == "ULTRA")
    }
}
