import Foundation
@testable import HeadroomKit
@testable import HeadroomSync
import Testing

struct MirrorHealthTests {
    let t = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func anExportCarriesOnlyWhatWasSavedBeforeItStarted() {
        var h = MirrorHealth()
        #expect(h.isSent)
        h.willSave(at: t)
        #expect(!h.isSent && h.lastExport == nil)
        h.willSave(at: t + 5)
        h.exportEnded(started: t + 1, at: t + 8)
        #expect(!h.isSent && h.lastExport == t + 8)
        h.exportEnded(started: t + 5, at: t + 9)
        #expect(h.isSent)
    }

    @Test func aSaveNothingCarriesTurnsLateAndHasTheStoreOpenedAgainLessAndLessOften() {
        var h = MirrorHealth()
        h.willSave(at: t)
        // Later saves don't push the wait back: a Mac that saves every minute still notices.
        h.willSave(at: t + 60)
        #expect(!h.isLate(now: t + 60) && h.isLate(now: t + 90))
        #expect(h.reopenDue(now: t + 60) == 30)
        var now = t + 90, waits: [TimeInterval] = []
        for _ in 0..<8 {
            h.reopened(at: now)
            let wait = h.reopenDue(now: now) ?? 0
            waits.append(wait)
            now += wait
        }
        #expect(waits == [180, 360, 720, 1440, 2880, 3600, 3600, 3600])
        #expect(h.isLate(now: now))
        h.exportEnded(started: now, at: now + 1)
        #expect(!h.isLate(now: now + 1000) && h.reopenDue(now: now + 1000) == nil)
        h.willSave(at: now + 2000)
        #expect(h.reopenDue(now: now + 2000) == 90)
    }

    @Test func timeAsleepIsNotTimeWaited() {
        var h = MirrorHealth()
        h.willSave(at: t)
        h.woke(at: t + 8 * 3600)
        #expect(!h.isLate(now: t + 8 * 3600 + 10))
        #expect(h.reopenDue(now: t + 8 * 3600) == 90)
    }

    @Test func startingOverForgetsHowLongEarlierTriesTook() {
        var h = MirrorHealth()
        h.willSave(at: t)
        for i in 1...6 { h.reopened(at: t + Double(i) * 1000) }
        #expect(h.reopenDue(now: t + 6000) == 3600)
        h.startOver(at: t + 7000)
        #expect(h.reopenDue(now: t + 7000) == 90 && !h.isLate(now: t + 7000))
    }

    @Test func aClockSetBackHoldsNoRunsBack() {
        let run = RunDigest(id: "a", state: .running, hasDeclaredTasks: true, startedAt: t, updatedAt: t)
        var gate = RunPublishGate()
        gate.seed(nil, at: t + 86400)
        #expect(gate.pass([run], now: t).runs == [run])
    }

    @Test func aClockSetBackDoesNotLeaveASaveWaitingForever() {
        var h = MirrorHealth()
        h.willSave(at: t + 86400)
        h.willSave(at: t)
        h.exportEnded(started: t + 1, at: t + 2)
        #expect(h.isSent)
    }

    @Test func aFailureLastsUntilAnExportSucceeds() {
        var h = MirrorHealth()
        h.willSave(at: t)
        h.exportFailed(.storageFull)
        #expect(h.problem == .storageFull && !h.isSent)
        h.exportEnded(started: t + 100, at: t + 101)
        #expect(h.problem == nil && h.isSent)
    }
}
