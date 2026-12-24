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
private let hour: TimeInterval = 3600

/// A Claude account 72% into its session (an hour to go) and 95% into its week (six hours to go).
@MainActor
private func busyFeed(heard: Date = now, sessionUsed: Double = 0.72, account: String = "claude:a") -> WidgetFeed {
    let burn = WidgetBurn(perHour: 0.2, averagePerHour: 0.2, lastingPerHour: 0.1)
    let chart = WidgetChart(start: now - 4 * hour, hours: 5, nowT: 4, points: [WidgetPoint(t: 0, u: 0), WidgetPoint(t: 4, u: sessionUsed)], endT: 4.8,
                            endRemaining: 0, runsOut: true, evenFrom: nil)
    var p = WidgetProvider(id: .claude, readingAt: heard, blockedUntil: now + hour)
    p.account = account; p.isActive = true; p.heardAt = heard
    p.session = WidgetSession(used: sessionUsed, resetsAt: now + hour, startedAt: now - 4 * hour, level: .amber, outlook: .runsOut, runsOutAt: now + 0.8 * hour,
                              leftAtReset: nil, burn: burn, chart: chart)
    p.week = WidgetWeek(caption: "left this week", left: 0.05, state: .veryTight, multiple: 0.3, cells: 1, caret: 0.5, resetsAt: now + 6 * hour, hourglass: false,
                        verdictTitle: "Very tight", verdict: "Slow down.", burn: burn, chart: chart)
    p.weekCostUSD = 120
    return WidgetFeed(generatedAt: heard, providers: [p])
}

@MainActor @Suite struct FeedClockTests {
    @Test func aSessionPastItsResetIsReadyAgain() throws {
        let feed = busyFeed()
        #expect(feed.asOf(now + 0.9 * hour) == feed)
        let after = feed.asOf(now + hour), p = try #require(after.providers.first), s = try #require(p.session)
        #expect(s.isIdle && s.left == 1 && s.resetsAt == nil && s.level == .normal && s.runsOutAt == nil)
        #expect(s.chart?.runsOut == false && p.blockedUntil == nil)
        // The week goes on.
        #expect(p.week == feed.providers[0].week)
        // As the app itself would say it, rebuilt from the same reading.
        let window = LimitWindow(id: "session", kind: .session, used: 0.72, resetsAt: now + hour)
        #expect(SessionForecast(window: window, samples: [], now: now + hour).outlook == s.outlook)
    }

    @Test func aRenewedWeekIsWholeUntilTheNextRenewal() throws {
        let p = try #require(busyFeed().asOf(now + 6 * hour + 15 * 86400).providers.first), w = try #require(p.week)
        #expect(w.left == 1 && w.state == .plenty && w.cells == 5 && p.weekCostUSD == nil)
        #expect(w.resetsAt == now + 6 * hour + 21 * 86400)
        var monthly = busyFeed()
        monthly.providers[0].week?.monthly = true
        #expect(monthly.asOf(now + 7 * hour).providers[0].week?.resetsAt == now + 6 * hour + 30 * 86400)
    }

    @Test func aTimelineTurnsAtEveryResetEvenPastItsEnd() {
        let moments = busyFeed().moments(from: now)
        for turn in [now + hour, now + 0.8 * hour, now + 6 * hour, now + WidgetFeed.staleAfter] { #expect(moments.contains(turn)) }
        #expect(moments.first == now && moments == moments.sorted() && moments.count < 60)
        #expect(!moments.contains { $0 < now })
    }
}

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
