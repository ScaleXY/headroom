import Foundation
import Testing
@testable import HeadroomKit
@testable import HeadroomMobileUI
@testable import HeadroomSync
@testable import HeadroomWatchUI
@testable import HeadroomWidgetUI

// From the merged records to what the widgets, complications, Watch, Live Activity and
// notifications make of them, hours after the last sync too.

private let now = Date(timeIntervalSince1970: 1_800_000_000)

/// A store that fails to open until it's told otherwise.
private actor LockedStore: SyncReading {
    struct Locked: Error {}
    var records: SyncRecords?
    func unlock(_ r: SyncRecords) { records = r }
    func records() async throws -> SyncRecords {
        guard let records else { throw Locked() }
        return records
    }
}

@MainActor @Suite struct ReaderModelTests {
    private var oneMac: SyncRecords {
        var r = SyncRecords()
        r.devices = [DemoRecords.device("mac", name: "Mac", model: "Mac15,7", now: now, current: [:])]
        return r
    }

    @Test func aStoreThatCantBeReadYetLeavesEverySurfaceAlone() async {
        let store = LockedStore(), model = SyncReaderModel(source: store)
        var rebuilds = 0
        model.onRebuild = { _ in rebuilds += 1 }
        await model.reload()
        model.tick()
        await model.reload()
        #expect(rebuilds == 0 && model.lastError != nil && model.loaded && !model.isDemo)
        await store.unlock(oneMac)
        await model.reload()
        #expect(rebuilds == 1 && model.lastError == nil && model.hasMac)
    }

    @Test func theMirrorOpensAgainAfterAFailure() async throws {
        let locked = LockFlag()
        let mirror = AppGroupMirror {
            if locked.tryOpen() { return FixtureSyncStore(SyncRecords()) }
            throw LockedStore.Locked()
        }
        await #expect(throws: LockedStore.Locked.self) { try await mirror.records() }
        _ = try await mirror.records()
        _ = try await mirror.records()
        #expect(locked.tries == 2)
    }

    @Test func theFirstImportIsLookedForBeforeSayingTheresNoMac() async {
        let store = LockedStore()
        await store.unlock(SyncRecords())
        let prefs = MobilePreferences(defaults: MemoryDefaults())
        let model = MobileModel(live: store, prefs: prefs)
        model.reader.start()
        await model.reader.reload()
        #expect(model.reader.awaitingImport)
        #expect(EmptyState.current(model) == .loading)
        // One that failed (offline) says nothing; one that ended says there's no Mac.
        model.reader.importEnded(succeeded: false)
        #expect(model.reader.awaitingImport)
        model.reader.importEnded(succeeded: true)
        for _ in 0..<200 where model.reader.awaitingImport { try? await Task.sleep(for: .milliseconds(10)) }
        #expect(EmptyState.current(model) == .waitingForMac)
    }

    @Test func aWakeWaitsForItsImport() async {
        let store = LockedStore(), model = SyncReaderModel(source: store)
        let wake = Task { await model.reloadAfterImport(within: .seconds(20)) }
        try? await Task.sleep(for: .milliseconds(50))
        await store.unlock(oneMac)
        #expect(!model.hasMac)
        let start = ContinuousClock.now
        model.importEnded(succeeded: true)
        await wake.value
        #expect(model.hasMac && ContinuousClock.now - start < .seconds(10))
    }
}

/// Defaults that never reach the disk.
private final class MemoryDefaults: UserDefaults {
    private var values: [String: Any] = [:]
    override func object(forKey key: String) -> Any? { values[key] }
    override func set(_ value: Any?, forKey key: String) { values[key] = value }
    override func data(forKey key: String) -> Data? { values[key] as? Data }
    override func bool(forKey key: String) -> Bool { values[key] as? Bool ?? false }
    override func string(forKey key: String) -> String? { values[key] as? String }
    override func stringArray(forKey key: String) -> [String]? { values[key] as? [String] }
}

/// Fails the first opening.
private final class LockFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var tries: Int { lock.withLock { count } }
    func tryOpen() -> Bool { lock.withLock { count += 1; return count > 1 } }
}
