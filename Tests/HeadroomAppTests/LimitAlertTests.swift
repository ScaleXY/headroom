import Foundation
import Testing
@testable import HeadroomApp
import HeadroomKit
import HeadroomPresent

/// Which limits are worth a notification.
@MainActor @Suite struct LimitAlertTests {
    func alerts(_ name: String) throws -> [(id: String, title: String, body: String)] {
        let input = try #require(Demo.everyLimitScenarios(now: Demo.now).first { $0.name.hasSuffix(name) }?.inputs.first)
        let stack = try #require(input.stack(now: Demo.now, policy: .standard))
        return Notifier.tightAlerts(stack, now: Demo.now, calendar: Display.calendar, locale: Locale(identifier: "en_US"))
    }

    @Test func aModelInUseWarnsByName() throws {
        let a = try alerts("fable-leads")
        #expect(a.map(\.title) == ["Claude: Fable is very tight"])
    }

    @Test func theWeekKeepsItsOwnAlert() throws {
        #expect(try alerts("week-tight").map(\.title) == ["Claude: very tight this week"])
    }

    @Test func quietAndUsedUpLimitsSayNothing() throws {
        for name in ["calm", "fable-out", "fable-out-quiet", "week-out", "team-quiet", "three-models"] {
            #expect(try alerts(name).isEmpty, "\(name)")
        }
    }
}
