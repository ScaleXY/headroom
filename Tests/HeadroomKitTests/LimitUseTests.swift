import Foundation
import Testing
@testable import HeadroomKit

/// Whether a model's limit counts as in use: remembered for half an hour, and checked against the logs.
@Suite struct LimitUseTests {
    let now = Date(timeIntervalSince1970: 1_790_000_000)

    func reading(active: Bool) -> LimitReading {
        LimitReading(provider: .claude, fetchedAt: now, source: .api, plan: nil, windows: [
            LimitWindow(id: LimitWindow.weeklyID(), kind: .weekly, used: 0.4, resetsAt: now.addingTimeInterval(86400), duration: 7 * 86400),
            LimitWindow(id: LimitWindow.modelID("Fable"), kind: .modelWeekly, label: "Fable", used: 0.5, resetsAt: now.addingTimeInterval(86400),
                        duration: 7 * 86400, isActive: active),
        ])
    }
    func inUse(_ r: LimitReading) -> Bool? { r.modelCaps.first?.isActive }

    @Test func labelsMatchLogModels() {
        #expect(LimitUse.matches(label: "Fable", model: "claude-fable-5-2"))
        #expect(LimitUse.matches(label: "Sonnet 5.5", model: "claude-sonnet-5-5"))
        #expect(!LimitUse.matches(label: "Fable", model: "claude-opus-5-5"))
        #expect(!LimitUse.matches(label: "", model: "claude-opus-5-5"))
    }

    @Test func aFlickerIsRememberedForHalfAnHour() {
        var memory: [String: LimitUse.Memory] = [:]
        #expect(inUse(LimitUse.settle(reading(active: true), recentModels: [], memory: &memory, now: now)) == true)
        #expect(inUse(LimitUse.settle(reading(active: false), recentModels: [], memory: &memory, now: now.addingTimeInterval(20 * 60))) == true)
        #expect(inUse(LimitUse.settle(reading(active: false), recentModels: [], memory: &memory, now: now.addingTimeInterval(31 * 60))) == false)
    }

    @Test func theLogsCountAsUse() {
        var memory: [String: LimitUse.Memory] = [:]
        #expect(inUse(LimitUse.settle(reading(active: false), recentModels: ["claude-opus-5-5"], memory: &memory, now: now)) == false)
        #expect(inUse(LimitUse.settle(reading(active: false), recentModels: ["claude-fable-5-2"], memory: &memory, now: now)) == true)
    }
}
