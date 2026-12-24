import Foundation
import HeadroomCore
import HeadroomKit
import HeadroomSync
import SwiftData
import Testing
@testable import HeadroomApp

/// The publisher against a store in memory standing in for iCloud. One test at a time: building
/// several SwiftData containers at once races inside Core Data.
@MainActor @Suite(.serialized) struct CloudPublisherTests {
    /// A Mac with two accounts signed in and nothing else, and the store it syncs to.
    @MainActor final class Mac {
        let suite = "com.scalexy.headroom.tests.publisher"
        let model: AppModel
        let container: ModelContainer
        let store: SyncStore

        init() throws {
            let defaults = try #require(UserDefaults(suiteName: suite))
            defaults.removePersistentDomain(forName: suite)
            let settings = AppSettings(defaults: defaults)
            settings.syncEnabled = true
            model = AppModel(settings: settings)
            model.history = HistoryStore()
            model.faults = [:]
            container = try SyncContainer.make(.memory, cloudKit: false)
            store = SyncStore(container: container)
            read(.claude, used: 0.1)
            read(.codex, used: 0.1)
        }

        deinit { UserDefaults().removePersistentDomain(forName: suite) }

        func read(_ p: Provider, account: String = "me", used: Double, at: Date = Date()) {
            let reading = LimitReading(provider: p, fetchedAt: at, source: .api,
                                       windows: [LimitWindow(id: "weekly", kind: .weekly, used: used, resetsAt: at.addingTimeInterval(3 * 86400))],
                                       accountKey: account)
            model.faults[p] = FaultMachine(provider: p, lastGood: reading)
            model.history.record(reading, now: at)
        }

        func publisher(settle: Duration = .zero, liveInterval: TimeInterval = 60) -> CloudPublisher {
            CloudPublisher(environment: .init(check: { nil }, open: { [container] in container }, settle: settle, liveInterval: liveInterval))
        }

        func device() async throws -> DeviceEnvelope? { try await store.records().devices.first }
        func used(_ p: Provider) async throws -> Double? { try await store.records().live.first { $0.provider == p }?.payload.reading?.weekly?.used }
    }

    /// Waits up to `seconds` for `condition`.
    func eventually(_ seconds: Double = 5, _ condition: () async throws -> Bool) async throws -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            if try await condition() { return true }
            try await Task.sleep(for: .milliseconds(50))
        }
        return try await condition()
    }

    @Test func aChangeGoesOutSoonWhileSomethingElseIsHeldBack() async throws {
        let mac = try Mac(), publisher = mac.publisher()
        await publisher.start(model: mac.model)
        // The flush leaves one behind for what's held to its interval (activity: five minutes).
        publisher.update()
        #expect(try await eventually { try await mac.device() != nil })
        try await Task.sleep(for: .seconds(2.5))
        mac.model.settings.sessionWarnAt = 0.5
        publisher.update()
        #expect(try await eventually { try await mac.device()?.payload.sessionWarnAt == 0.5 })
        publisher.stop()
    }

    @Test func aRelaunchRewritesNothingThatIsAlreadyInICloud() async throws {
        let mac = try Mac(), first = mac.publisher()
        await first.start(model: mac.model)
        first.stop()
        let before = try await mac.store.records()
        #expect(before.live.count == 2 && before.devices.count == 1)
        let second = mac.publisher(settle: .seconds(3))
        let start = Task { await second.start(model: mac.model) }
        // The first reading after launch arrives while the first import is still given its moment.
        try await Task.sleep(for: .milliseconds(200))
        second.update()
        await start.value
        second.stop()
        let after = try await mac.store.records()
        #expect(Set(after.live.map(\.updatedAt)) == Set(before.live.map(\.updatedAt)))
        #expect(after.devices.map(\.updatedAt) == before.devices.map(\.updatedAt))
    }

    @Test func everyAccountGetsItsTurnWhenAllOfThemChange() async throws {
        let mac = try Mac(), publisher = mac.publisher(liveInterval: 2)
        await publisher.start(model: mac.model)
        try await Task.sleep(for: .seconds(1))
        mac.read(.claude, used: 0.11)
        mac.read(.codex, used: 0.11)
        publisher.update()
        #expect(try await eventually {
            let claude = try await mac.used(.claude), codex = try await mac.used(.codex)
            return claude == 0.11 && codex == 0.11
        })
        publisher.stop()
    }
}
