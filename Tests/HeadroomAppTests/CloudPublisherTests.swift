import AppKit
import CloudKit
import Foundation
import HeadroomCore
import HeadroomKit
import HeadroomSync
import SwiftData
import Testing
@testable import HeadroomApp

/// The publisher against a store on disk with no iCloud behind it: the tests say what was exported.
/// One at a time: building several SwiftData containers at once races inside Core Data.
@MainActor @Suite(.serialized) struct CloudPublisherTests {
    /// A Mac with two accounts signed in and nothing else, and the store it syncs to.
    @MainActor final class Mac {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("headroom-publisher-\(UUID().uuidString)")
        let model: AppModel
        /// What iCloud answers when asked whether it's there.
        var unavailable: SyncCapability.Unavailable?
        var checks = 0
        var opened = 0
        /// The store was opened while the one before was still there.
        var overlapped = false
        private weak var last: ModelContainer?

        init() throws {
            // Its own settings, in its folder: test runs side by side (two checkouts) must not switch each other's sync.
            let defaults = try #require(UserDefaults(suiteName: folder.appendingPathComponent("settings").path))
            model = AppModel(settings: AppSettings(defaults: defaults))
            model.settings.syncEnabled = true
            model.history = HistoryStore()
            model.faults = [:]
            read(.claude, used: 0.1)
            read(.codex, used: 0.1)
        }

        deinit { try? FileManager.default.removeItem(at: folder) }

        func read(_ p: Provider, account: String = "me", used: Double, at: Date = Date()) {
            let reading = LimitReading(provider: p, fetchedAt: at, source: .api,
                                       windows: [LimitWindow(id: "weekly", kind: .weekly, used: used, resetsAt: at.addingTimeInterval(3 * 86400))],
                                       accountKey: account)
            model.faults[p] = FaultMachine(lastGood: reading)
            model.history.record(reading, now: at)
        }

        func publisher(settle: Duration = .zero, liveInterval: TimeInterval = 60, checking: Duration = .zero) -> CloudPublisher {
            CloudPublisher(environment: .init(check: { @MainActor [self] in
                checks += 1
                let answer = unavailable
                try? await Task.sleep(for: checking)
                return answer
            }, open: { [self] in
                try MainActor.assumeIsolated {
                    opened += 1
                    if last != nil { overlapped = true }
                    let container = try container()
                    last = container
                    return container
                }
            }, settle: settle, soon: 0.2, liveInterval: liveInterval, tidyAfter: .milliseconds(200), importPatience: 1))
        }

        private func container() throws -> ModelContainer {
            try SyncContainer.make(.file(folder.appendingPathComponent("Headroom.store")), cloudKit: false)
        }

        /// The store as another process would see it.
        func store() throws -> SyncStore { SyncStore(container: try container()) }
        func records() async throws -> SyncRecords { try await store().records() }
        func used(_ p: Provider) async throws -> Double? { try await records().live.first { $0.provider == p }?.payload.reading?.weekly?.used }

        /// Turns sync on and waits for everything to be written.
        func start(_ publisher: CloudPublisher) async throws {
            model.settings.syncEnabled = true
            publisher.follow(model)
            #expect(try await eventually { try await self.records().live.count == 2 })
        }

        func stop(_ publisher: CloudPublisher) async throws {
            model.settings.syncEnabled = false
            publisher.follow(model)
            #expect(publisher.status == .off)
            #expect(try await eventually { self.last == nil })
        }
    }

    @Test func aChangeGoesOutSoonWhileSomethingElseIsHeldBack() async throws {
        let mac = try Mac(), publisher = mac.publisher()
        try await mac.start(publisher)
        // This flush leaves one behind for what's held to its interval (activity: five minutes).
        publisher.update()
        try await Task.sleep(for: .milliseconds(500))
        mac.model.settings.sessionWarnAt = 0.5
        publisher.update()
        #expect(try await eventually { try await mac.records().devices.first?.payload.sessionWarnAt == 0.5 })
        try await mac.stop(publisher)
    }

    @Test func aRelaunchRewritesNothingThatIsAlreadyInICloud() async throws {
        let mac = try Mac(), first = mac.publisher()
        try await mac.start(first)
        try await mac.stop(first)
        let before = try await mac.records()
        #expect(before.live.count == 2 && before.devices.count == 1)
        let second = mac.publisher(settle: .seconds(1))
        try await mac.start(second)
        // The first reading after launch arrives while the first import is still given its moment.
        second.update()
        try await Task.sleep(for: .seconds(1.5))
        try await mac.stop(second)
        let after = try await mac.records()
        #expect(Set(after.live.map(\.updatedAt)) == Set(before.live.map(\.updatedAt)))
        #expect(after.devices.map(\.updatedAt) == before.devices.map(\.updatedAt))
        #expect(after.devices[0].lastSeenAt > before.devices[0].lastSeenAt)
    }

    @Test func everyAccountGetsItsTurnWhenAllOfThemChange() async throws {
        let mac = try Mac(), publisher = mac.publisher(liveInterval: 1)
        try await mac.start(publisher)
        try await Task.sleep(for: .milliseconds(500))
        mac.read(.claude, used: 0.11)
        mac.read(.codex, used: 0.11)
        publisher.update()
        #expect(try await eventually {
            let claude = try await mac.used(.claude), codex = try await mac.used(.codex)
            return claude == 0.11 && codex == 0.11
        })
        try await mac.stop(publisher)
    }

    @Test func anAccountNotHeardOfForMonthsStaysRemoved() async throws {
        let mac = try Mac(), publisher = mac.publisher()
        mac.read(.claude, account: "old", used: 0.4, at: Date() - 100 * 86400)
        mac.read(.claude, account: "recent", used: 0.4, at: Date() - 20 * 86400)
        mac.read(.claude, used: 0.1)
        mac.model.settings.syncEnabled = true
        publisher.follow(mac.model)
        #expect(try await eventually { try await mac.records().live.count >= 3 })
        #expect(try await Set(mac.records().live.map(\.accountKey)) == ["me", "recent"])
        try await mac.stop(publisher)
    }

    @Test func theOldestDayOfActivityIsTheSameAllDay() {
        let midnight = Date(timeIntervalSince1970: 20_811 * 86400)
        for hours in [0, 0.5, 12, 23.9] {
            let now = midnight + hours * 3600
            #expect(CloudPublisher.firstActivitySlot(now: now) == (20_811 - 35) * 96)
            #expect(CloudPublisher.firstActivityDay(now: now) == 20_811 - 35)
        }
    }

    // MARK: Whether it got there

    @Test func syncedMeansICloudHasIt() async throws {
        let mac = try Mac(), publisher = mac.publisher()
        try await mac.start(publisher)
        // Saved on this Mac, and nothing more.
        #expect(try await eventually { publisher.mirror.health.isSent == false })
        #expect(publisher.status == .starting)
        let sent = Date()
        publisher.mirror.update { $0.exportEnded(started: sent, at: sent) }
        publisher.refreshStatus()
        #expect(publisher.status == .synced(sent))
        // What came later never left.
        publisher.mirror.update { $0.willSave(at: sent + 1); $0.exportFailed(.storageFull) }
        publisher.refreshStatus()
        #expect(publisher.status == .failed("Your iCloud storage is full, so nothing new syncs."))
        publisher.mirror.update { $0.exportFailed(.unreachable) }
        publisher.refreshStatus()
        #expect(publisher.status == .waiting(sent))
        try await mac.stop(publisher)
    }

    @Test func theStoreIsOpenedAgainWhenExportsStopComing() async throws {
        let mac = try Mac(), publisher = mac.publisher()
        try await mac.start(publisher)
        #expect(mac.opened == 1)
        let sent = stall(publisher)
        #expect(try await eventually { mac.opened == 2 && publisher.status == .waiting(sent) })
        #expect(!mac.overlapped)
        // It goes on publishing through the new one, and doesn't open a third so soon.
        mac.model.settings.sessionWarnAt = 0.5
        publisher.update()
        #expect(try await eventually { try await mac.records().devices.first?.payload.sessionWarnAt == 0.5 })
        #expect(mac.opened == 2)
        try await mac.stop(publisher)
    }

    /// Makes the next flush open the store again.
    @discardableResult private func stall(_ publisher: CloudPublisher) -> Date {
        let sent = Date() - 400
        publisher.mirror.update {
            $0.startOver(at: sent)
            $0.exportEnded(started: Date() + 1, at: sent)
            $0.willSave(at: sent + 100)
        }
        publisher.update()
        return sent
    }

    @Test func aStoreOpenedAgainWithoutANetworkStaysOpen() async throws {
        let mac = try Mac(), publisher = mac.publisher()
        try await mac.start(publisher)
        mac.unavailable = .couldNotDetermine
        stall(publisher)
        #expect(try await eventually { mac.opened == 2 })
        #expect(publisher.isRunning)
        try await mac.stop(publisher)
    }

    @Test func aStoreOpenedAgainWhileTheMacSleepsDoesNotSayItsAwake() async throws {
        let mac = try Mac(), publisher = mac.publisher()
        try await mac.start(publisher)
        stall(publisher)
        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.willSleepNotification, object: NSWorkspace.shared)
        #expect(try await eventually { mac.opened == 2 })
        // Time for the new store to be read and written to.
        try await Task.sleep(for: .milliseconds(500))
        #expect(try await mac.records().devices.first?.payload.state == .sleeping)
        try await mac.stop(publisher)
    }

    @Test func turnedOnAgainItDoesNotCountTheTimeItWasOff() async throws {
        let mac = try Mac(), publisher = mac.publisher()
        try await mac.start(publisher)
        try await mac.stop(publisher)
        // What was saved last never got out.
        publisher.mirror.update {
            $0.exportEnded(started: Date() + 1, at: Date() - 400)
            $0.willSave(at: Date() - 300)
        }
        try await mac.start(publisher)
        try await Task.sleep(for: .milliseconds(500))
        #expect(mac.opened == 2 && !publisher.mirror.health.isLate(now: Date()))
        try await mac.stop(publisher)
    }

    @Test func theNetworkComingBackTriesAtOnce() async throws {
        let mac = try Mac(), publisher = mac.publisher()
        mac.unavailable = .couldNotDetermine
        publisher.follow(mac.model)
        #expect(try await eventually { publisher.status == .unavailable(.couldNotDetermine) })
        mac.unavailable = nil
        publisher.networkReturned()
        #expect(try await eventually { try await mac.records().live.count == 2 })
        #expect(mac.opened == 1)
        try await mac.stop(publisher)
        publisher.networkReturned()
        try await Task.sleep(for: .milliseconds(200))
        #expect(mac.opened == 1 && publisher.status == .off)
    }

    @Test func errorsSayWhatTheUserCanDo() {
        func ck(_ code: CKError.Code, _ info: [String: Any] = [:]) -> NSError { NSError(domain: CKErrorDomain, code: code.rawValue, userInfo: info) }
        func cocoa(_ code: Int, _ info: [String: Any] = [:]) -> NSError { NSError(domain: NSCocoaErrorDomain, code: code, userInfo: info) }
        #expect(MirrorMonitor.problem(ck(.quotaExceeded)) == .storageFull)
        #expect(MirrorMonitor.problem(ck(.notAuthenticated)) == .signedOut)
        #expect(MirrorMonitor.problem(ck(.requestRateLimited)) == .unreachable)
        let partial = ck(.partialFailure, [CKPartialErrorsByItemIDKey: ["a": ck(.batchRequestFailed), "b": ck(.quotaExceeded)] as [AnyHashable: any Error]])
        #expect(MirrorMonitor.problem(partial) == .storageFull)
        #expect(MirrorMonitor.problem(cocoa(134400)) == .signedOut)
        #expect(MirrorMonitor.problem(cocoa(134419)) == nil)
        #expect(MirrorMonitor.problem(cocoa(134421, [NSUnderlyingErrorKey: ck(.networkFailure)])) == .unreachable)
        #expect(MirrorMonitor.problem(cocoa(4)) == .other)
    }

    // MARK: iCloud there and not there

    @Test func signingInLaterStartsSyncWithoutARelaunch() async throws {
        let mac = try Mac(), publisher = mac.publisher()
        mac.unavailable = .noAccount
        publisher.follow(mac.model)
        #expect(try await eventually { publisher.status == .unavailable(.noAccount) })
        #expect(!publisher.isRunning && mac.opened == 0)
        // Turning it off and on asks again.
        try await mac.stop(publisher)
        mac.model.settings.syncEnabled = true
        publisher.follow(mac.model)
        #expect(try await eventually { mac.checks == 2 && publisher.status == .unavailable(.noAccount) })
        mac.unavailable = nil
        NotificationCenter.default.post(name: .CKAccountChanged, object: nil)
        #expect(try await eventually { try await mac.records().live.count == 2 })
        // And out again.
        mac.unavailable = .noAccount
        NotificationCenter.default.post(name: .CKAccountChanged, object: nil)
        #expect(try await eventually { publisher.status == .unavailable(.noAccount) })
        try await mac.stop(publisher)
    }

    @Test func turnedOffBeforeICloudAnswersNothingStarts() async throws {
        let mac = try Mac(), publisher = mac.publisher(checking: .milliseconds(300))
        publisher.follow(mac.model)
        try await Task.sleep(for: .milliseconds(100))
        try await mac.stop(publisher)
        try await Task.sleep(for: .milliseconds(600))
        #expect(mac.checks == 1 && mac.opened == 0 && publisher.status == .off)
    }

    @Test func recordsGoneFromICloudAreWrittenAgain() async throws {
        let mac = try Mac(), publisher = mac.publisher()
        try await mac.start(publisher)
        // Deleted in iCloud's settings, or with the account they were in: the import takes them from the store.
        try await mac.store().removeAll(deviceID: publisher.deviceID)
        #expect(try await mac.records().isEmpty)
        NotificationCenter.default.post(name: .NSPersistentStoreRemoteChange, object: nil)
        #expect(try await eventually { let r = try await mac.records(); return r.live.count == 2 && r.devices.count == 1 })
        try await mac.stop(publisher)
    }

    // MARK: Remove from iCloud

    @Test func removingLastsUntilICloudHasTheDeletions() async throws {
        let mac = try Mac(), publisher = mac.publisher(), settings = mac.model.settings
        try await mac.start(publisher)
        settings.onChange = { publisher.follow(mac.model) }
        publisher.removeFromICloud()
        #expect(publisher.status == .removing && !settings.syncEnabled && settings.syncSince == nil)
        #expect(try await eventually { try await mac.records().isEmpty })
        // A reading that lands meanwhile doesn't bring it back, and sync isn't off before the deletions are sent.
        mac.read(.claude, used: 0.9)
        publisher.update()
        try await Task.sleep(for: .milliseconds(600))
        #expect(try await mac.records().isEmpty)
        #expect(publisher.status == .removing && settings.syncRemoving)

        // Quit before that: the next launch carries on.
        publisher.mirror.update { $0.exportFailed(.unreachable) }
        let next = mac.publisher()
        settings.onChange = { next.follow(mac.model) }
        next.follow(mac.model)
        #expect(next.status == .removing)
        #expect(try await eventually { !next.mirror.health.isSent })
        // The new store's first import brings a record this Mac wrote and never saw again.
        try await Task.sleep(for: .milliseconds(200))
        try await mac.store().upsertArchive(deviceID: next.deviceID, provider: .claude, accountKey: "old", payload: PayloadBuilder.archive(AccountHistory()))
        next.mirror.update { $0.exportEnded(started: Date(), at: Date()); $0.importEnded(at: Date()) }
        #expect(try await eventually { try await mac.records().archives.isEmpty })
        #expect(next.status == .removing)
        #expect(try await eventually { !next.mirror.health.isSent })
        try await Task.sleep(for: .milliseconds(200))
        next.mirror.update { $0.exportEnded(started: Date(), at: Date()) }
        #expect(try await eventually { next.status == .off && !settings.syncRemoving })
    }

    // MARK: Sleep and quit

    @Test func theLastWordIsOutBeforeTheMacSleeps() async throws {
        let mac = try Mac(), publisher = mac.publisher()
        try await mac.start(publisher)
        mac.read(.claude, used: 0.11)
        let sent = Task.detached { [mirror = publisher.mirror] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(300))
                mirror.update { $0.exportEnded(started: Date(), at: Date()) }
            }
        }
        try await Task.sleep(for: .milliseconds(500))
        // The Mac sleeps as soon as this returns.
        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.willSleepNotification, object: NSWorkspace.shared)
        #expect(publisher.mirror.health.isSent)
        #expect(try await mac.records().devices.first?.payload.state == .sleeping)
        #expect(try await mac.used(.claude) == 0.11)
        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.didWakeNotification, object: NSWorkspace.shared)
        #expect(try await eventually { try await mac.records().devices.first?.payload.state == .awake })
        await publisher.quit()
        sent.cancel()
        #expect(try await mac.records().devices.first?.payload.state == .quitting)
        try await mac.stop(publisher)
    }
}

/// Waits up to `seconds` for `condition`, and for a hundred turns on the main actor: the suites that draw
/// share it, and on CI can hold it for most of that time.
@MainActor private func eventually(_ seconds: Double = 30, _ condition: @MainActor () async throws -> Bool) async throws -> Bool {
    let end = Date().addingTimeInterval(seconds)
    var turns = 0
    while Date() < end || turns < 100 {
        if try await condition() { return true }
        try await Task.sleep(for: .milliseconds(50))
        turns += 1
    }
    return try await condition()
}
