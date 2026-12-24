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
        #expect(SessionForecast(window: window, samples: [], now: now + hour)?.outlook == s.outlook)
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

@MainActor @Suite struct FeedWriterTests {
    /// A writer over a scratch App Group, and what it asked WidgetKit to reload.
    @MainActor private final class Scratch {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("feed-\(UUID().uuidString)/feed.json")
        let defaults = MemoryDefaults()
        var reloads: [String] = []
        func writer() -> FeedWriter { FeedWriter(url: url, defaults: defaults) { [unowned self] in reloads.append($0) } }
        deinit { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    }

    @Test func aFreshLaunchWithNothingNewReloadsNothing() {
        let s = Scratch()
        s.writer().write(busyFeed(), foreground: false, now: now)
        #expect(Set(s.reloads).count == 9 && s.reloads.count == 9)
        s.reloads = []
        // iOS started the app again for the next push; the widgets show this already.
        s.writer().write(busyFeed(heard: now + 60), foreground: false, now: now + 60)
        #expect(s.reloads.isEmpty)
        #expect(FeedFile.read(from: s.url)?.generatedAt == now + 60)
    }

    @Test func widgetsAreToldBeforeTheyCallAnAwakeMacQuiet() {
        let s = Scratch(), writer = s.writer()
        writer.write(busyFeed(), foreground: false, now: now)
        s.reloads = []
        // Sixteen minutes on, the same numbers from a Mac heard from just now.
        writer.write(busyFeed(heard: now + 950), foreground: false, now: now + 960)
        #expect(s.reloads.count == 9)
        s.reloads = []
        // A Mac that really is quiet: nothing better to show.
        writer.write(busyFeed(heard: now + 950, account: "claude:a"), foreground: false, now: now + 3600)
        #expect(s.reloads.isEmpty)
    }

    @Test func aSmallChangeWaitsItsTurnAndIsntForgottenByAnotherLaunch() {
        let s = Scratch()
        s.writer().write(busyFeed(), foreground: false, now: now)
        s.reloads = []
        s.writer().write(busyFeed(sessionUsed: 0.74), foreground: false, now: now + 60)
        #expect(s.reloads.isEmpty)
        // That launch ended before the wait did. The next one, with the same numbers, catches up.
        s.writer().write(busyFeed(heard: now + 1, sessionUsed: 0.74), foreground: false, now: now + 400)
        #expect(s.reloads.count == 8) // all but Activity, whose tokens didn't move
        s.reloads = []
        s.writer().write(busyFeed(sessionUsed: 0.8), foreground: true, now: now + 410)
        #expect(s.reloads.count == 8)
    }
}

@MainActor @Suite struct WatchRelayTests {
    private func model(_ records: SyncRecords) async -> WatchModel {
        let m = WatchModel(live: FixtureSyncStore(records), writer: FeedWriter(url: nil, defaults: nil) { _ in })
        m.reader.clock = { now }
        await m.reader.reload()
        return m
    }

    private func data(_ feed: WidgetFeed) throws -> Data { try SnapshotFile.encoder().encode(feed) }

    private var synced: SyncRecords {
        var r = SyncRecords()
        r.devices = [DemoRecords.device("mac", name: "Mac", model: "Mac15,7", now: now - 300, current: ["claude": "a"])]
        r.live = [Envelope(deviceID: "mac", provider: .claude, accountKey: "a", updatedAt: now - 300, payload: PayloadBuilder.live(
            reading: LimitReading(provider: .claude, fetchedAt: now - 300, source: .api,
                                  windows: [LimitWindow(id: "weekly", kind: .weekly, used: 0.4, resetsAt: now + 86400)], accountKey: "a"),
            history: nil, fault: nil, faultAt: nil, isCurrent: true, email: nil))]
        return r
    }

    @Test func aPhoneWithNothingYetDoesntBlankTheWatch() async throws {
        let m = await model(synced)
        try m.receive(data(WidgetFeed(generatedAt: now, providers: [])))
        #expect(m.accounts.count == 1)
        // And what the phone says once it has imported is taken, though stamped earlier than that.
        try m.receive(data(busyFeed(heard: now - 60)))
        #expect(m.feed.providers.first?.week?.left == 0.05)
    }

    @Test func dataRemovedFromICloudGoesFromTheWatchToo() async throws {
        let m = await model(SyncRecords())
        try m.receive(data(busyFeed()))
        #expect(m.accounts.count == 1)
        try m.receive(data(WidgetFeed(generatedAt: now + 60, providers: [])))
        #expect(m.accounts.isEmpty)
    }

    @Test func realReadingsReplaceThePhonesSampleData() async throws {
        let m = await model(SyncRecords())
        try m.receive(data(busyFeed(heard: now, account: "claude:sample")), sample: true)
        #expect(m.accounts.map(\.key) == ["claude:sample"])
        // The Mac has been asleep for an hour: its feed is older than the sample's.
        try m.receive(data(busyFeed(heard: now - 3600)))
        #expect(m.accounts.map(\.key) == ["claude:a"])
        // Sample data never stands in for the Watch's own.
        let own = await model(synced)
        try own.receive(data(busyFeed(heard: now, account: "claude:sample")), sample: true)
        #expect(own.accounts.map(\.key) == ["claude:a"])
    }

    @Test func aRelayedFeedMovesWithTheClock() async throws {
        let m = await model(SyncRecords())
        try m.receive(data(busyFeed()))
        #expect(m.feed.providers[0].session?.isIdle == false)
        m.reader.clock = { now + 2 * hour }
        m.reader.tick()
        #expect(m.feed.providers[0].session?.isIdle == true)
    }

    @Test func thePhoneSendsWhatTheWatchWouldTake() {
        var l = RelayLedger()
        func context(_ at: Date, sample: Bool = false, empty: Bool = false) -> RelayLedger.Context { .init(generatedAt: at, sample: sample, empty: empty) }
        #expect(l.isNews(context(now)))
        l.context = context(now)
        #expect(!l.isNews(context(now)) && l.isNews(context(now + 1)))
        #expect(l.isNews(context(now - 60, empty: true)))
        l.context = context(now, empty: true)
        #expect(!l.isNews(context(now + 60, empty: true)) && l.isNews(context(now - 60)))
        l.context = context(now, sample: true)
        #expect(l.isNews(context(now - 3600)))
    }

    @Test func complicationTransfersKeepSomeForColorChanges() {
        var l = RelayLedger()
        (l.colors, l.transferredAt) = ([1], now)
        #expect(!l.wantsTransfer([1], remaining: 50, now: now + 600) && l.wantsTransfer([1], remaining: 50, now: now + 1900))
        #expect(!l.wantsTransfer([1], remaining: 8, now: now + 1900) && l.wantsTransfer([2], remaining: 8, now: now + 60))
        #expect(!l.wantsTransfer([2], remaining: 0, now: now + 60))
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
        let wake = Task { await model.reloadAfterImport(within: .seconds(120)) }
        try? await Task.sleep(for: .milliseconds(50))
        await store.unlock(oneMac)
        #expect(!model.hasMac)
        let start = ContinuousClock.now
        model.importEnded(succeeded: true)
        await wake.value
        #expect(model.hasMac && ContinuousClock.now - start < .seconds(60))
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

@MainActor @Suite struct ReminderTests {
    @Test func remindersFireAtTheResetWhereverThePhoneIs() throws {
        let all = ResetNotifier.reminders(busyFeed(), sessionBack: true, weekRenews: true, now: now)
        // The week has too little left to remind anyone of.
        #expect(all.count == 1)
        let (id, reminder) = try #require(all.first)
        #expect(id == "headroom.session.claude:a.\(Int(now.timeIntervalSince1970 + hour))")
        // A length of time: a time of day would move with the time zone.
        #expect(reminder.trigger(now).timeInterval == hour)
        #expect(ResetNotifier.reminders(busyFeed(), sessionBack: true, weekRenews: true, now: now + 2 * hour).isEmpty)
    }

    @Test func aSessionThatResetEarlyEndsAsBackNow() throws {
        let state = try #require(SessionActivityState.from(busyFeed().providers[0], generatedAt: now))
        let early = state.over(at: now + 600), late = state.over(at: now + 3 * hour)
        #expect(early.resetsAt == now + 600 && late.resetsAt == now + hour)
        #expect(early.left == 1 && early.level == .normal && early.runsOutAt == nil)
        #expect(early.forecast(Copy(now: now + 600)) == "Session's back · 100% available")
    }
}
