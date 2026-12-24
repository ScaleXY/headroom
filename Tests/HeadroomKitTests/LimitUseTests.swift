import Foundation
import Testing
@testable import HeadroomKit

/// Whether a model's limit counts as in use: remembered for half an hour, and checked against the logs.
@Suite struct LimitUseTests {
    let now = Date(timeIntervalSince1970: 1_790_000_000)

    /// What each reading of the limit on Fable says, after the ones before it.
    func inUse(_ readings: [(minutes: Double, active: Bool, logs: Set<String>)]) -> [Bool?] {
        var memory: [String: LimitUse.Memory] = [:]
        return readings.map { r in
            let windows = [LimitWindow.weeklyID(): nil, LimitWindow.modelID("Fable"): "Fable"].map { id, label in
                LimitWindow(id: id, kind: label == nil ? .weekly : .modelWeekly, label: label, used: 0.5, resetsAt: now.addingTimeInterval(86400),
                            duration: 7 * 86400, isActive: r.active)
            }
            return LimitUse.settle(LimitReading(provider: .claude, fetchedAt: now, source: .api, plan: nil, windows: windows), recentModels: r.logs,
                                   memory: &memory, now: now.addingTimeInterval(r.minutes * 60)).modelCaps.first?.isActive
        }
    }

    @Test func labelsMatchLogModels() {
        let pairs = [("Fable", "claude-fable-5-2"), ("Sonnet 5.5", "claude-sonnet-5-5"), ("Fable", "claude-opus-5-5"), ("", "claude-opus-5-5"),
                     ("Sonnet 5.5", "claude-sonnet-4-5")]
        #expect(pairs.map { LimitUse.matches(label: $0, model: $1) } == [true, true, false, false, false])
    }

    @Test func aFlickerIsRememberedForHalfAnHour() { #expect(inUse([(0, true, []), (20, false, []), (31, false, [])]) == [true, true, false]) }

    @Test func theLogsCountAsUse() { #expect(inUse([(0, false, ["claude-opus-5-5"]), (0, false, ["claude-fable-5-2"])]) == [false, true]) }
}
