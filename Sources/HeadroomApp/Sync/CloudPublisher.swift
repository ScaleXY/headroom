import AppKit
import CoreData
import Foundation
import HeadroomCore
import HeadroomKit
import HeadroomSync
import os
import SwiftData

private let syncLog = Logger(subsystem: "com.scalexy.headroom", category: "sync")

/// Posts this Mac's readings, history and activity to the user's private iCloud database, where
/// Headroom on iPhone, iPad and Apple Watch reads them. It only ever writes records stamped with
/// this Mac's ID, so Macs never conflict; the readers do the merging.
///
/// Cadence: a reading goes out at once when a color changes (pacing state, 5-hour level, fault) and
/// at most once a minute otherwise; activity at most every 5 minutes; a heartbeat every 10. Agent
/// runs ride in the device record: a run's state change at most once a minute, progress alone at
/// most every 5 minutes (`RunPublishGate`).
///
/// The same store imports what the user's other Macs posted for Runs and Activity.
@MainActor
final class CloudPublisher {
    enum Status: Equatable {
        case off
        case unavailable(SyncCapability.Unavailable)
        case starting
        case synced(Date)
        case failed(String)
    }

    private(set) var status: Status = .off { didSet { if status != oldValue { onStatus?() } } }
    /// Called when `status` changes (Settings shows it).
    var onStatus: (() -> Void)?

    static let activityInterval: TimeInterval = 300
    static let heartbeatInterval: TimeInterval = 600
    /// Activity kept in iCloud; the Activity tab's month view needs 30 days.
    static let activityDays = 35
    /// Accounts this Mac hasn't reported for this long are removed.
    static let staleAfter: TimeInterval = 90 * 86400

    /// What it reaches outside itself for, so tests can stand in for iCloud.
    struct Environment {
        var check: () async -> SyncCapability.Unavailable? = SyncCapability.check
        var open: () throws -> ModelContainer = {
            let url = PlistStore<Int>.standardDirectory().appendingPathComponent("Sync/Headroom.store")
            return try SyncContainer.make(.file(url), cloudKit: true)
        }
        /// How long the first import gets before anything is written, so a reinstalled Mac updates its old records instead of copying them.
        var settle = Duration.seconds(20)
        /// How often readings go out while no color changes.
        var liveInterval: TimeInterval = 60
    }

    let deviceID = DeviceIdentity.deviceID
    private let environment: Environment
    private var store: SyncStore?
    /// It knows what this Mac already has in iCloud. Until then nothing is written: every record would look new and go out again.
    private var isSeeded = false
    private weak var model: AppModel?
    /// Record key → the payload bytes last written.
    private var published: [String: Data] = [:]
    /// Account key → what a reader would color it, to send color changes at once.
    private var looks: [String: [Int]] = [:]
    private var lastLiveWrite = Date.distantPast
    private var lastActivityWrite = Date.distantPast
    private var lastHeartbeat = Date.distantPast
    private var lastCollect = Date.distantPast
    private var power: DevicePowerState = .awake
    private var runGate = RunPublishGate()
    /// The `activeAt` last sent (see `activeAt(runs:now:)`).
    private var lastActiveAt: Date?
    /// The next flush, and when it's due.
    private var pending: (task: Task<Void, Never>, due: Date)?
    private var isFlushing = false
    private var dedupeTask: Task<Void, Never>?
    private var heartbeat: Timer?
    private var observers: [NSObjectProtocol] = []
    /// The user's other Macs, empty while sync isn't running.
    let remote = RemoteRuns()

    var isRunning: Bool { store != nil }

    init(environment: Environment = Environment()) { self.environment = environment }

    // MARK: Lifecycle

    func start(model: AppModel) async {
        guard !isRunning else { return }
        self.model = model
        status = .starting
        if let reason = await environment.check() {
            status = .unavailable(reason)
            return
        }
        let opened: SyncStore
        do {
            opened = SyncStore(container: try environment.open())
        } catch {
            syncLog.error("sync store failed to open: \(String(describing: error), privacy: .public)")
            status = .failed("Couldn't open the sync store.")
            return
        }
        store = opened
        observe()
        // The other Macs can show from what's already imported, before the seed.
        remote.start(store: opened)
        if model.settings.syncSince == nil { model.settings.syncSince = Date() }
        try? await Task.sleep(for: environment.settle)
        guard let store else { return }
        try? await store.dedupe(deviceID: deviceID)
        await seed(from: store)
        isSeeded = true
        await flush(force: true)
    }

    func stop() {
        store = nil
        isSeeded = false
        pending?.task.cancel(); pending = nil
        dedupeTask?.cancel(); dedupeTask = nil
        heartbeat?.invalidate(); heartbeat = nil
        for o in observers { NotificationCenter.default.removeObserver(o); NSWorkspace.shared.notificationCenter.removeObserver(o) }
        observers.removeAll()
        remote.stop()
        published.removeAll()
        looks.removeAll()
        runGate = RunPublishGate()
        lastActiveAt = nil
        status = .off
    }

    /// Something changed on the Mac: publish soon (coalesced).
    func update() {
        if isSeeded { flush(within: 2) }
    }

    /// Publishes in `seconds`, or when the flush already due comes sooner: a change never waits out
    /// the minutes left for something held back, and a stream of changes never puts a flush off.
    private func flush(within seconds: TimeInterval) {
        let due = Date().addingTimeInterval(seconds)
        if let pending {
            guard due < pending.due else { return }
            pending.task.cancel()
        }
        let task = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            if !Task.isCancelled { await self?.flush(force: false) }
        }
        pending = (task, due)
    }

    /// Writes "quitting" so readers stop expecting this Mac. Best effort: the export may not finish.
    func quit() async {
        guard isRunning else { return }
        power = .quitting
        await writeDevice(force: true)
    }

    /// Deletes every record this Mac wrote, then stops.
    func removeFromICloud() async {
        guard let store else { stop(); return }
        pending?.task.cancel()
        do {
            try await store.removeAll(deviceID: deviceID)
            // Mirroring exports in the background; give it a moment before the container goes away.
            try? await Task.sleep(for: .seconds(5))
        } catch {
            syncLog.error("remove failed: \(String(describing: error), privacy: .public)")
        }
        model?.settings.syncSince = nil
        stop()
    }

    private func observe() {
        let workspace = NSWorkspace.shared.notificationCenter
        observers = [
            workspace.observe(NSWorkspace.willSleepNotification) { [weak self] in
                self?.power = .sleeping
                Task { _ = await self?.writeDevice(force: true) }
            },
            workspace.observe(NSWorkspace.didWakeNotification) { [weak self] in
                self?.power = .awake
                self?.update()
            },
            // After each import, clean up any copies of this Mac's own records and read the other Macs.
            NotificationCenter.default.observe(.NSPersistentStoreRemoteChange) { [weak self] in
                self?.scheduleDedupe()
                self?.remote.storeChanged()
            },
        ]
        heartbeat = .onMain(every: Self.heartbeatInterval, tolerance: 60) { [weak self] in self?.update() }
    }

    private func scheduleDedupe() {
        guard dedupeTask == nil, let store else { return }
        let id = deviceID
        dedupeTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(10))
            try? await store.dedupe(deviceID: id)
            self?.dedupeTask = nil
        }
    }

    /// Learns what this Mac already has in iCloud, so unchanged records aren't rewritten.
    private func seed(from store: SyncStore) async {
        guard let records = try? await store.records() else { return }
        if let mine = records.devices.filter({ $0.deviceID == deviceID }).max(by: { $0.updatedAt < $1.updatedAt }) {
            runGate.seed(mine.payload.runs, at: mine.updatedAt)
            published["device"] = try? PayloadCodec.encode(mine.payload)
        }
        func remember<Payload: Encodable>(_ kind: String, _ records: [Envelope<Payload>]) {
            for e in records where e.deviceID == deviceID { published[key(kind, e.provider, e.accountKey, e.day)] = try? PayloadCodec.encode(e.payload) }
        }
        remember("live", records.live)
        remember("archive", records.archives)
        remember("activity", records.activity)
    }

    // MARK: Publishing

    private func flush(force: Bool) async {
        pending = nil
        guard isSeeded, let store, let model else { return }
        // One at a time: two at once could leave the older of two readings in the record.
        guard !isFlushing else { return flush(within: 2) }
        isFlushing = true
        defer { isFlushing = false }
        let now = Date()
        /// The payload's bytes, when they aren't what was last written under `key`.
        func unpublished(_ payload: some Encodable, _ key: String) -> Data? {
            (try? PayloadCodec.encode(payload)).flatMap { $0 == published[key] ? nil : $0 }
        }
        // Held back until their interval is up; each wakes the flush at its own due time.
        let liveDue = force || now.timeIntervalSince(lastLiveWrite) >= environment.liveInterval
        var liveDeferred = false
        var activityDeferred = false
        let runsRetry = await writeDevice(force: force)
        do {
            for item in livePayloads(model, now: now) {
                let key = key("live", item.provider, item.accountKey)
                guard let data = unpublished(item.payload, key) else { continue }
                // Accounts no longer signed in here are written once (backfill), then left as they were.
                if !item.current, published[key] != nil { continue }
                let urgent = looks[key] != item.look
                if !liveDue, !urgent { liveDeferred = true; continue }
                try await store.upsertLive(deviceID: deviceID, provider: item.provider, accountKey: item.accountKey, payload: item.payload, now: now)
                published[key] = data
                looks[key] = item.look
                lastLiveWrite = now
            }

            for (hkey, account) in model.history.accounts where !account.weeks.isEmpty || !account.sessions.isEmpty {
                guard let (provider, accountKey) = syncAccount(hkey) else { continue }
                let payload = PayloadBuilder.archive(account), key = key("archive", provider, accountKey)
                guard let data = unpublished(payload, key) else { continue }
                try await store.upsertArchive(deviceID: deviceID, provider: provider, accountKey: accountKey, payload: payload, now: now)
                published[key] = data
            }

            if force || now.timeIntervalSince(lastActivityWrite) >= Self.activityInterval {
                for (k, payload) in activityPayloads(model, now: now) {
                    let key = key("activity", k.provider, k.accountKey, k.day)
                    guard let data = unpublished(payload, key) else { continue }
                    try await store.upsertActivity(deviceID: deviceID, provider: k.provider, accountKey: k.accountKey, payload: payload, now: now)
                    published[key] = data
                    // This Mac's new days can identify mirrors among the imported records.
                    remote.storeChanged()
                }
                lastActivityWrite = now
            } else {
                activityDeferred = true
            }

            if now.timeIntervalSince(lastCollect) > 86400 {
                try await store.collectGarbage(deviceID: deviceID, activityBefore: Self.firstActivityDay(now: now),
                                               staleBefore: now.addingTimeInterval(-Self.staleAfter))
                lastCollect = now
            }
            status = .synced(now)
        } catch {
            syncLog.error("publish failed: \(String(describing: error), privacy: .public)")
            status = .failed("Couldn't save to iCloud. Headroom will try again.")
        }
        let wakes = [liveDeferred ? max(5, environment.liveInterval - now.timeIntervalSince(lastLiveWrite)) : nil,
                     activityDeferred ? max(5, Self.activityInterval - now.timeIntervalSince(lastActivityWrite)) : nil,
                     runsRetry.map { max(5, $0) },
                     // While a run waits on input, keep saying you're here, so phones keep holding their alert.
                     lastActiveAt == nil ? nil : 60]
        if let wait = wakes.compactMap(\.self).min() { flush(within: wait) }
    }

    /// Writes the device record when it changed, else touches the heartbeat when due. Returns how
    /// long until held-back run changes may go out, when some are waiting.
    @discardableResult
    private func writeDevice(force: Bool) async -> TimeInterval? {
        guard isSeeded, let store, let model else { return nil }
        let now = Date()
        var payload = devicePayload(model)
        let s = model.settings
        let fresh = s.taskTracking
            ? RunSummaryBuilder.summaries(model.taskRuns, includeNames: s.syncTaskNames, includeQuestion: s.syncTaskNames && s.syncQuestionText, now: now)
            : nil
        let gated = runGate.pass(fresh, now: now, force: force)
        payload.runs = gated.runs
        payload.activeAt = activeAt(runs: gated.runs, now: now)
        guard let data = try? PayloadCodec.encode(payload) else { return gated.retryAfter }
        do {
            if data != published["device"] {
                try await store.upsertDevice(deviceID, payload: payload, lastSeenAt: now, now: now)
                published["device"] = data
                lastHeartbeat = now
            } else if force || now.timeIntervalSince(lastHeartbeat) >= Self.heartbeatInterval {
                try await store.touchDevice(deviceID, lastSeenAt: now)
                lastHeartbeat = now
            }
        } catch {
            syncLog.error("device write failed: \(String(describing: error), privacy: .public)")
        }
        return gated.retryAfter
    }

    /// When the user last touched this Mac, while a synced run waits on input, so phones can hold
    /// their alert while you're here to see the Mac's. It moves on at most once a minute, so it
    /// doesn't rewrite the record on every flush; nil the rest of the time.
    private func activeAt(runs: [RunSummaryPayload]?, now: Date) -> Date? {
        guard runs?.contains(where: { $0.state == .waiting && $0.waitReason == .input }) == true else {
            lastActiveAt = nil
            return nil
        }
        let idle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
        let touched = now.addingTimeInterval(-max(0, idle.isFinite ? idle : 0))
        if let last = lastActiveAt, touched.timeIntervalSince(last) < 60 { return last }
        lastActiveAt = Date(timeIntervalSince1970: (touched.timeIntervalSince1970 / 15).rounded(.down) * 15)
        return lastActiveAt
    }

    // MARK: Payloads

    /// What `published` and `looks` know a record by.
    private func key(_ kind: String, _ provider: Provider?, _ account: String, _ day: Int? = nil) -> String {
        "\(kind)|\(provider?.rawValue ?? "")|\(account)|\(day ?? 0)"
    }

    /// The synced key for an account: its hash, or a key scoped to this Mac when the provider gave none.
    func syncKey(_ p: Provider, _ account: String?) -> String {
        account ?? PayloadBuilder.deviceScopedKey(p, deviceID: deviceID)
    }

    /// The provider and synced key behind one of `HistoryStore`'s.
    private func syncAccount(_ historyKey: String) -> (Provider, String)? {
        Self.split(historyKey).map { ($0, syncKey($0, $1)) }
    }

    /// The account each provider is signed in with on this Mac now.
    private func currentAccounts(_ model: AppModel) -> [Provider: String] {
        Dictionary(uniqueKeysWithValues: model.settings.enabledProviders.compactMap { p in
            model.faults[p]?.lastGood.map { (p, syncKey(p, $0.accountKey)) }
        })
    }

    private func devicePayload(_ model: AppModel) -> DevicePayload {
        let s = model.settings
        func byName<T>(_ value: (Provider) -> T?) -> [String: T] {
            Dictionary(uniqueKeysWithValues: Provider.allCases.compactMap { p in value(p).map { (p.rawValue, $0) } })
        }
        let accounts = currentAccounts(model)
        return DevicePayload(
            name: DeviceIdentity.name, model: DeviceIdentity.model, appVersion: AppUpdater.currentVersion ?? "dev",
            enabledProviders: Provider.allCases.filter(s.enabledProviders.contains), currentAccounts: byName { accounts[$0] },
            sessionWarnAt: s.sessionWarnAt, planPriceOverrides: byName(s.planPriceOverride), outages: byName { model.majorOutages[$0] },
            state: power, syncSince: s.syncSince)
    }

    private func livePayloads(_ model: AppModel, now: Date) -> [(provider: Provider, accountKey: String, payload: AccountLivePayload, current: Bool, look: [Int])] {
        let current = currentAccounts(model)
        let policy = model.settings.policy
        return model.history.accounts.compactMap { hkey, acct in
            guard let (p, key) = syncAccount(hkey) else { return nil }
            let isCurrent = current[p] == key
            let machine = model.faults[p]
            let reading = isCurrent ? machine?.lastGood : nil
            let fault = isCurrent ? machine?.fault : nil
            let payload = PayloadBuilder.live(reading: reading, history: acct, fault: fault, faultAt: machine?.lastFailureAt,
                                              isCurrent: isCurrent, email: reading?.accountEmail)
            let level = SessionStatus(window: reading?.session, now: now, policy: policy)?.level.rawValue ?? -1
            // Which limit leads, and how tight it is: what the phone's first glance shows.
            let stack = reading.flatMap { LimitStack(reading: $0, samples: acct.windows.mapValues(\.samples), states: acct.shownStates, now: now, policy: policy) }
            let look = [acct.tracker?.shown?.rawValue ?? -1, level, fault == nil ? 0 : 1, stack.map { $0.lead.isScoped ? 1 : 0 } ?? -1, stack?.lead.rank ?? -1]
            return (p, key, payload, isCurrent, look)
        }
    }

    /// The last 35 days of this Mac's activity by quarter-hour and model, each slot attributed to
    /// the account signed in at the time. Projects never leave the Mac.
    private func activityPayloads(_ model: AppModel, now: Date) -> [ActivityDayKey: ActivityDayPayload] {
        let since = Int32(ActivitySlot.slot(for: now.addingTimeInterval(-Double(Self.activityDays) * 86400)))
        let current = currentAccounts(model)
        var merged: [String: (provider: Provider, accountKey: String, slot: ActivitySlot)] = [:]
        // The bucket store also splits by project; projects are summed away here.
        for s in model.buckets.allSlots where s.key.slot >= since {
            let p = s.key.provider, number = Int(s.key.slot), c = s.totals.cost
            let start = Date(timeIntervalSince1970: TimeInterval(number * ActivitySlot.seconds))
            let key = model.timeline.account(p, at: start) ?? current[p] ?? syncKey(p, nil)
            let empty = ActivitySlot(slot: number, model: s.model, tokens: .zero, micros: 0, unpricedTokens: 0, classMicros: [0, 0, 0, 0])
            func add(to slot: inout ActivitySlot) {
                slot.tokens += s.totals.tokens
                slot.micros += s.totals.micros
                slot.unpricedTokens += s.totals.unpricedTokens
                slot.classMicros = zip(slot.classMicros, [c.input, c.cacheWrite, c.cacheRead, c.output]).map(+)
            }
            add(to: &merged["\(p.rawValue)|\(key)|\(number)|\(s.model)", default: (p, key, empty)].slot)
        }
        return PayloadBuilder.activityDays(Array(merged.values))
    }

    /// The first UTC day whose activity is kept, as `floor(epochSeconds / 86400)`.
    static func firstActivityDay(now: Date) -> Int { Int((now.timeIntervalSince1970 / 86400).rounded(.down)) - activityDays }

    /// `HistoryStore` keys are `provider:accountKey` (or `provider:default`).
    nonisolated static func split(_ key: String) -> (Provider, String?)? {
        guard let colon = key.firstIndex(of: ":"), let p = Provider(rawValue: String(key[..<colon])) else { return nil }
        let account = String(key[key.index(after: colon)...])
        return (p, account == "default" ? nil : account)
    }
}
