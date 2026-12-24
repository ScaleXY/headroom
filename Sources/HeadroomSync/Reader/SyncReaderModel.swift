import CoreData
import Foundation
import HeadroomKit
import Observation

/// What the iPhone, iPad and Watch apps show: the merged accounts and the widget feed built from
/// them, kept current as records arrive and as time passes (resets roll over by the clock).
@MainActor
@Observable
public final class SyncReaderModel {
    public private(set) var snapshot = SyncSnapshot()
    public private(set) var feed = WidgetFeed(generatedAt: .distantPast, providers: [])
    /// True once the first read finished (the empty state waits for it).
    public private(set) var loaded = false
    /// Why the last read failed. It's tried again every minute.
    public private(set) var lastError: String?
    /// The first import since launch is still under way, so an empty mirror means "not yet", not
    /// "no Mac". Given up on after a while: offline, an import may never end.
    public private(set) var awaitingImport = false
    /// The moment everything is drawn as of; advances every minute.
    public private(set) var now = Date()
    public private(set) var isDemo: Bool

    /// Called after every rebuild, with the new feed (widgets, Live Activity, notifications, watch).
    @ObservationIgnored public var onRebuild: ((SyncReaderModel) -> Void)?
    /// What "now" is (the PNG renderer pins it to the fixtures' moment).
    @ObservationIgnored public var clock: () -> Date = { Date() }

    @ObservationIgnored private var source: any SyncReading
    @ObservationIgnored private var records = SyncRecords()
    @ObservationIgnored private var ticker: Timer?
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private var pendingReload: Task<Void, Never>?
    /// When the first of the store changes still waiting for a reload came in.
    @ObservationIgnored private var changedSince: ContinuousClock.Instant?
    /// This source has been read, so what's built says something about it.
    @ObservationIgnored private var hasRead = false
    /// CloudKit imports that ended since launch, whether or not they brought anything.
    @ObservationIgnored private var importsEnded = 0
    @ObservationIgnored private var patience: Task<Void, Never>?
    /// Counts source swaps, so a read begun on the old source is dropped when it lands.
    @ObservationIgnored private var generation = 0

    public init(source: any SyncReading, isDemo: Bool = false) {
        self.source = source
        self.isDemo = isDemo
    }

    /// Starts reading: now, on every store change (debounced), and once a minute for the clock.
    public func start() {
        let center = NotificationCenter.default
        observers = [
            center.addObserver(forName: .NSPersistentStoreRemoteChange, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.scheduleReload() }
            },
            // SwiftData mirrors through Core Data's CloudKit container, which says when an import ends.
            center.addObserver(forName: NSPersistentCloudKitContainer.eventChangedNotification, object: nil, queue: .main) { [weak self] note in
                let event = note.userInfo?[NSPersistentCloudKitContainer.eventNotificationUserInfoKey] as? NSPersistentCloudKitContainer.Event
                guard let event, event.type == .import, event.endDate != nil else { return }
                let succeeded = event.succeeded
                MainActor.assumeIsolated { self?.importEnded(succeeded: succeeded) }
            },
        ]
        let timer = Timer(timeInterval: 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        ticker = timer
        if !isDemo { awaitImport() }
        Task { await reload() }
    }

    private func awaitImport(for patience: Duration = .seconds(45)) {
        awaitingImport = true
        self.patience?.cancel()
        self.patience = Task { [weak self] in
            try? await Task.sleep(for: patience)
            if !Task.isCancelled { self?.awaitingImport = false }
        }
    }

    func importEnded(succeeded: Bool) {
        importsEnded += 1
        guard succeeded, awaitingImport else { return }
        // Read what it brought first, so the screen doesn't pass through "no Mac".
        Task {
            await reload()
            awaitingImport = false
        }
    }

    /// Reads again once the import a push set off has ended, or after `limit` without one: a
    /// background wake has 30 seconds, and a slow connection needs most of them.
    public func reloadAfterImport(within limit: Duration) async {
        let before = importsEnded, deadline = ContinuousClock.now + limit
        while importsEnded == before, ContinuousClock.now < deadline, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(200)) }
        await reload()
    }

    /// Swaps the live store for demo data, or back.
    public func use(_ source: any SyncReading, isDemo: Bool) async {
        self.source = source
        self.isDemo = isDemo
        generation += 1
        hasRead = false
        if isDemo { awaitingImport = false } else if ticker != nil { awaitImport() }
        await reload()
    }

    /// Re-reads every record and rebuilds.
    public func reload() async {
        (pendingReload, changedSince) = (nil, nil)
        let generation = generation
        do {
            let fresh = try await source.records()
            // Swapped meanwhile (sample data on or off): the new source's own read is the one that shows.
            guard generation == self.generation else { return }
            records = fresh
            hasRead = true
            lastError = nil
        } catch {
            guard generation == self.generation else { return }
            lastError = String(describing: error)
            // Nothing known is not the same as nothing there: the widgets, reminders and Live
            // Activities keep what an earlier launch left them.
            guard hasRead else {
                (snapshot, feed, loaded) = (SyncSnapshot(), WidgetFeed(generatedAt: .distantPast, providers: []), true)
                return
            }
        }
        rebuild(at: clock())
        loaded = true
    }

    /// Store changes arrive in bursts during an import; wait for it to settle, though no longer than
    /// a few seconds: a first import can go on for a minute.
    public func scheduleReload() {
        pendingReload?.cancel()
        let now = ContinuousClock.now, since = changedSince ?? now
        changedSince = since
        pendingReload = Task { [weak self] in
            try? await Task.sleep(until: min(now + .seconds(1), since + .seconds(5)))
            guard !Task.isCancelled else { return }
            await self?.reload()
        }
    }

    /// The clock moved: countdowns, staleness and rollover change without new records.
    public func tick() {
        if lastError != nil { Task { await reload() } } else if hasRead { rebuild(at: clock()) }
    }

    private func rebuild(at date: Date) {
        now = date
        snapshot = AccountReader(now: date).read(records)
        feed = ReaderFeed.build(snapshot, now: date)
        onRebuild?(self)
    }

    // MARK: What the screens ask

    public var accounts: [MergedAccount] { snapshot.accounts }
    public var activeAccounts: [MergedAccount] { snapshot.accounts.filter(\.isActive) }
    public var hasMac: Bool { !snapshot.devices.isEmpty }
    /// Agent runs from every Mac, most pressing first. Empty unless a Mac syncs runs.
    public var runs: [RunDigest] { snapshot.runs }

    /// Every Mac has gone quiet for half an hour (asleep, off, or sync turned off).
    public var macsQuiet: Bool {
        snapshot.lastHeard.map { now.timeIntervalSince($0) > AccountReader.recentWindow } ?? false
    }
}
