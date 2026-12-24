import AppKit
import CloudKit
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
///
/// Writing only saves to the store on this Mac; Core Data exports it to iCloud later. `mirror` follows
/// what got there, for the status in Settings and to open the store again when exports stop coming.
@MainActor
final class CloudPublisher {
    enum Status: Equatable {
        case off
        case unavailable(SyncCapability.Unavailable)
        case starting
        /// Everything saved until then has reached iCloud.
        case synced(Date)
        /// Something saved is taking its time to get there; when something last did.
        case waiting(Date?)
        case failed(String)
        /// Deleting what this Mac wrote.
        case removing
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
        /// How soon after a change it's published, for others to join it.
        var soon: TimeInterval = 2
        /// How often readings go out while no color changes.
        var liveInterval: TimeInterval = 60
        /// How long the store gets to settle after an import before it's looked over.
        var tidyAfter = Duration.seconds(10)
        /// How long a removal waits for the store's first import, which can bring records it hasn't seen.
        var importPatience: TimeInterval = 120
    }

    /// What the settings ask of it.
    private enum Goal { case off, publish, remove }

    let deviceID = DeviceIdentity.deviceID
    let mirror = MirrorMonitor()
    private let environment: Environment
    private var goal = Goal.off
    /// The step under way towards `goal`. Each waits for the one before to let go of the store.
    private var step: Task<Void, Never>?
    /// Times in a row iCloud or the store wasn't there.
    private var attempts = 0
    private var store: SyncStore?
    /// It knows what this Mac already has in iCloud. Until then nothing is written: every record would look new and go out again.
    private var isSeeded = false
    private weak var model: AppModel?
    /// Record key → the payload bytes last written.
    private var published: [String: Data] = [:]
    /// Live record key → what a reader would color it, to send color changes at once.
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
    /// The last flush couldn't save to the store.
    private var saveFailed = false
    private var dedupeTask: Task<Void, Never>?
    private var heartbeat: Timer?
    private var observers: [NSObjectProtocol] = []
    /// The user's other Macs, empty while sync isn't running.
    let remote = RemoteRuns()

    /// Sync is on and iCloud is there for it.
    var isRunning: Bool { if goal != .publish { false } else if case .unavailable = status { false } else { true } }

    init(environment: Environment = Environment()) { self.environment = environment }

    // MARK: Lifecycle

    /// Starts, stops or removes, as the settings now ask.
    func follow(_ model: AppModel) {
        self.model = model
        let settings = model.settings
        if settings.syncEnabled { settings.syncRemoving = false }
        let wanted: Goal = settings.syncEnabled ? .publish : settings.syncRemoving ? .remove : .off
        guard wanted != goal else { return }
        goal = wanted
        attempts = 0
        if wanted == .off {
            stopObserving()
            remote.stop()
            status = .off
        } else {
            if observers.isEmpty { observe(); power = .awake }
            status = wanted == .remove ? .removing : .starting
        }
        begin()
    }

    /// Takes the next step towards `goal`, once the one under way has stopped. `reopening` the store
    /// it had open skips the wait for a first import.
    private func begin(after delay: TimeInterval = 0, reopening: Bool = false) {
        let before = step
        before?.cancel()
        step = Task { [weak self] in
            await before?.value
            if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
            guard !Task.isCancelled else { return }
            await self?.take(reopening: reopening)
        }
    }

    private func take(reopening: Bool) async {
        await close()
        guard goal != .off, !Task.isCancelled else { return }
        let opened = Date()
        // How long an earlier store waited says nothing about this one.
        if !reopening { mirror.update { $0.startOver(at: opened) } }
        guard let store = await open(reopening: reopening), !Task.isCancelled else { return }
        self.store = store
        attempts = 0
        if goal == .remove { await remove(from: store, opened: opened) } else { await publish(to: store, reopening: reopening) }
    }

    /// Opens the store when iCloud is there; else says why not, and looks again in a while. A store that
    /// was open goes on without iCloud's answer, as it would have: there may just be no network.
    private func open(reopening: Bool) async -> SyncStore? {
        let reason = await environment.check()
        guard !Task.isCancelled else { return nil }
        if let reason, !(reopening && reason == .couldNotDetermine) {
            status = .unavailable(reason)
            remote.stop()
            guard reason != .unsignedBuild else { return nil }
        } else {
            do {
                return SyncStore(container: try environment.open())
            } catch {
                syncLog.error("sync store failed to open: \(String(describing: error), privacy: .public)")
                status = .failed("Couldn't open the sync store.")
            }
        }
        attempts += 1
        begin(after: min(60 * pow(2, Double(min(attempts, 7) - 1)), 3600))
        return nil
    }

    /// Lets go of the store. The mirror stops only when its container is gone, and Core Data
    /// won't mirror a store that's still open elsewhere in the app.
    private func close() async {
        isSeeded = false
        pending?.task.cancel(); pending = nil
        dedupeTask?.cancel()
        await dedupeTask?.value
        dedupeTask = nil
        while isFlushing { await pause() }
        remote.detach()
        weak var container: ModelContainer?
        container = store?.modelContainer
        store = nil
        published.removeAll()
        looks.removeAll()
        runGate = RunPublishGate()
        lastActiveAt = nil
        for _ in 0..<100 where container != nil { await pause() }
    }

    /// A moment for others to finish in. Unlike `Task.sleep` it lasts even when this step was cancelled.
    private func pause() async {
        await withCheckedContinuation { done in DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) { done.resume() } }
    }

    private func publish(to store: SyncStore, reopening: Bool) async {
        guard let model else { return }
        // The other Macs can show from what's already imported, before the seed.
        remote.start(store: store)
        if model.settings.syncSince == nil { model.settings.syncSince = Date() }
        if !reopening {
            try? await Task.sleep(for: environment.settle)
            guard !Task.isCancelled else { return }
            _ = try? await store.dedupe(deviceID: deviceID)
        }
        await seed(from: store)
        guard !Task.isCancelled else { return }
        isSeeded = true
        await flush(force: !reopening)
    }

    /// Something changed on the Mac: publish soon (coalesced).
    func update() {
        if isSeeded { flush(within: environment.soon) }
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

    /// Deletes every record this Mac wrote and turns sync off. It carries on, over launches if need
    /// be, until iCloud has the deletions: with sync off nothing else would ever send them.
    func removeFromICloud() {
        guard let settings = model?.settings else { return }
        settings.syncSince = nil
        settings.syncRemoving = true
        settings.syncEnabled = false
    }

    private func remove(from store: SyncStore, opened: Date) async {
        status = .removing
        do {
            // Counts even when nothing is left here: an earlier try may have deleted it without getting to send that.
            mirror.update { $0.willSave(at: opened) }
            repeat {
                if try await holdsRecords(store) {
                    mirror.update { $0.willSave(at: Date()) }
                    try await store.removeAll(deviceID: deviceID)
                }
                while !(await mirror.waitUntilSent(within: 60)) {
                    guard !Task.isCancelled else { return }
                    if let due = mirror.health.reopenDue(now: Date()), due <= 0 { return reopen() }
                }
                await mirror.waitForImport(since: opened, within: environment.importPatience)
                guard !Task.isCancelled else { return }
            } while try await holdsRecords(store)
        } catch {
            guard !Task.isCancelled else { return }
            syncLog.error("remove failed: \(String(describing: error), privacy: .public)")
            return begin(after: 60)
        }
        model?.settings.syncRemoving = false
        if let model { follow(model) }
    }

    private func holdsRecords(_ store: SyncStore) async throws -> Bool {
        try await store.counts(deviceID: deviceID) != (0, 0, 0, 0)
    }

    /// Exports have stopped coming: a new mirror starts with a clean slate.
    private func reopen() {
        syncLog.notice("nothing reaches iCloud; opening the sync store again")
        mirror.update { $0.reopened(at: Date()) }
        begin(reopening: true)
    }

    private func observe() {
        let workspace = NSWorkspace.shared.notificationCenter, center = NotificationCenter.default
        observers = [
            workspace.observe(NSWorkspace.willSleepNotification) { [weak self] in self?.sleep() },
            workspace.observe(NSWorkspace.didWakeNotification) { [weak self] in
                self?.power = .awake
                self?.mirror.update { $0.woke(at: Date()) }
                self?.update()
            },
            // After each import, clean up any copies of this Mac's own records and read the other Macs.
            center.observe(.NSPersistentStoreRemoteChange) { [weak self] in
                self?.scheduleDedupe()
                self?.remote.storeChanged()
            },
            center.observe(.CKAccountChanged) { [weak self] in self?.accountChanged() },
            mirror.observe { [weak self] in self?.refreshStatus() },
        ]
        heartbeat = .onMain(every: Self.heartbeatInterval, tolerance: 60) { [weak self] in self?.update() }
    }

    private func stopObserving() {
        heartbeat?.invalidate(); heartbeat = nil
        for o in observers { NotificationCenter.default.removeObserver(o); NSWorkspace.shared.notificationCenter.removeObserver(o) }
        observers.removeAll()
    }

    /// Signed in, out, or as someone else. Core Data starts the store over for another account; what
    /// that leaves missing is written again (see `scheduleDedupe`).
    func accountChanged() {
        Task { [weak self] in
            guard let self, goal != .off else { return }
            let reason = await environment.check()
            if (reason == nil) != (store != nil) { begin() } else { scheduleDedupe() }
        }
    }

    /// The network is back: what waited for it is tried now, not when the wait since the last try is over.
    func networkReturned() {
        guard goal != .off else { return }
        attempts = 0
        mirror.update { $0.startOver(at: Date()) }
        if store == nil { begin() } else { update() }
    }

    /// Clears copies of this Mac's records, and forgets having written any that are gone: deleted
    /// in iCloud's settings, or with the account they were in. They're then written again.
    private func scheduleDedupe() {
        guard dedupeTask == nil, isSeeded, let store else { return }
        let id = deviceID, delay = environment.tidyAfter
        dedupeTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            self?.dedupeTask = nil
            guard let held = try? await store.dedupe(deviceID: id), let self, isSeeded else { return }
            let known = published.count
            published = published.filter { held.contains($0.key) }
            looks = looks.filter { held.contains($0.key) }
            if published.count < known { update() }
        }
    }

    /// Learns what this Mac already has in iCloud, so unchanged records aren't rewritten.
    private func seed(from store: SyncStore) async {
        guard let records = try? await store.records() else { return }
        func remember<Payload: Encodable>(_ kind: String, _ records: [Envelope<Payload>]) {
            for e in records where e.deviceID == deviceID { published[key(kind, e.provider, e.accountKey, e.day)] = try? PayloadCodec.encode(e.payload) }
        }
        remember("device", records.devices)
        remember("live", records.live)
        remember("archive", records.archives)
        remember("activity", records.activity)
        if let mine = records.devices.first(where: { $0.deviceID == deviceID }) { runGate.seed(mine.payload.runs, at: mine.updatedAt) }
    }

    func refreshStatus() {
        guard goal == .publish, store != nil else { return }
        let health = mirror.health
        status = switch health.problem {
        case .storageFull: .failed("Your iCloud storage is full, so nothing new syncs.")
        case .signedOut: .unavailable(.noAccount)
        case .other: .failed("Couldn't save to iCloud. Headroom will try again.")
        case _ where saveFailed: .failed("Couldn't save to iCloud. Headroom will try again.")
        case .unreachable: .waiting(health.lastExport)
        case nil: health.isLate(now: Date()) ? .waiting(health.lastExport) : health.lastExport.map(Status.synced) ?? .starting
        }
    }

    // MARK: Publishing

    /// One record to write, and what `published` and `looks` will know about it.
    private struct Write: Sendable {
        var key: String
        /// Nil for the heartbeat alone.
        var data: Data?
        var look: [Int]?
        var save: @Sendable (SyncStore) async throws -> Void
    }

    /// What's due now, and how long until something held back is.
    private struct Plan {
        var writes: [Write] = []
        var wakes: [TimeInterval] = []
    }

    private func flush(force: Bool) async {
        pending = nil
        guard isSeeded, let store, let model else { return }
        // One at a time: two at once could leave the older of two readings in the record.
        guard !isFlushing else { return flush(within: environment.soon) }
        isFlushing = true
        defer { isFlushing = false }
        let now = Date()
        var plan = plan(model, now: now, force: force)
        do {
            for write in plan.writes {
                mirror.update { $0.willSave(at: Date()) }
                try await write.save(store)
                wrote(write, at: now)
            }
            if lastCollect.age(at: now) > 86400 {
                try await store.collectGarbage(deviceID: deviceID, activityBefore: Self.firstActivityDay(now: now),
                                               staleBefore: now.addingTimeInterval(-Self.staleAfter))
                lastCollect = now
            }
            saveFailed = false
        } catch {
            syncLog.error("publish failed: \(String(describing: error), privacy: .public)")
            saveFailed = true
            lastActivityWrite = .distantPast
        }
        refreshStatus()
        guard isSeeded else { return }
        if let due = mirror.health.reopenDue(now: Date()) {
            guard due > 0 else { return reopen() }
            plan.wakes.append(due)
        }
        if let wait = plan.wakes.min() { flush(within: max(5, wait)) }
    }

    private func wrote(_ write: Write, at now: Date) {
        if let data = write.data { published[write.key] = data }
        if let look = write.look {
            looks[write.key] = look
            lastLiveWrite = now
        }
        if write.key == key("device") { lastHeartbeat = now }
        // This Mac's new days can identify mirrors among the imported records.
        if write.key.hasPrefix("activity") { remote.storeChanged() }
    }

    private func plan(_ model: AppModel, now: Date, force: Bool) -> Plan {
        var plan = Plan()
        let id = deviceID
        /// Adds the write, unless its bytes are what was last written under `key`.
        func add(_ key: String, _ payload: some Encodable, look: [Int]? = nil, save: @escaping @Sendable (SyncStore) async throws -> Void) {
            guard let data = try? PayloadCodec.encode(payload), data != published[key] else { return }
            plan.writes.append(Write(key: key, data: data, look: look, save: save))
        }
        planDevice(model, now: now, force: force, into: &plan)

        let liveDue = force || lastLiveWrite.age(at: now) >= environment.liveInterval
        for item in livePayloads(model, now: now) {
            let key = key("live", item.provider, item.accountKey), known = plan.writes.count
            // Accounts no longer signed in here are written once (backfill), then left as they were.
            if !item.current, published[key] != nil { continue }
            add(key, item.payload, look: item.look) {
                try await $0.upsertLive(deviceID: id, provider: item.provider, accountKey: item.accountKey, payload: item.payload, now: now)
            }
            if !liveDue, plan.writes.count > known, looks[key] == item.look {
                plan.writes.removeLast()
                plan.wakes.append(environment.liveInterval - now.timeIntervalSince(lastLiveWrite))
            }
        }

        for (hkey, account) in model.history.accounts where !account.weeks.isEmpty || !account.sessions.isEmpty {
            guard let (provider, accountKey) = syncAccount(hkey), !Self.isStale(account, now: now) else { continue }
            let payload = PayloadBuilder.archive(account)
            add(key("archive", provider, accountKey), payload) {
                try await $0.upsertArchive(deviceID: id, provider: provider, accountKey: accountKey, payload: payload, now: now)
            }
        }

        if force || lastActivityWrite.age(at: now) >= Self.activityInterval {
            for (k, payload) in activityPayloads(model, now: now) {
                add(key("activity", k.provider, k.accountKey, k.day), payload) {
                    try await $0.upsertActivity(deviceID: id, provider: k.provider, accountKey: k.accountKey, payload: payload, now: now)
                }
            }
            lastActivityWrite = now
        } else {
            plan.wakes.append(Self.activityInterval - now.timeIntervalSince(lastActivityWrite))
        }
        return plan
    }

    /// The device record when it changed, else its heartbeat when due.
    private func planDevice(_ model: AppModel, now: Date, force: Bool, into plan: inout Plan) {
        let s = model.settings, id = deviceID, key = key("device")
        var payload = devicePayload(model)
        let fresh = s.taskTracking
            ? RunSummaryBuilder.summaries(model.taskRuns, includeNames: s.syncTaskNames, includeQuestion: s.syncTaskNames && s.syncQuestionText, now: now)
            : nil
        let gated = runGate.pass(fresh, now: now, force: force)
        payload.runs = gated.runs
        payload.activeAt = activeAt(runs: gated.runs, now: now)
        if let retry = gated.retryAfter { plan.wakes.append(retry) }
        // While a run waits on input, keep saying you're here, so phones keep holding their alert.
        if lastActiveAt != nil { plan.wakes.append(60) }
        guard let data = try? PayloadCodec.encode(payload) else { return }
        if data != published[key] {
            plan.writes.append(Write(key: key, data: data) { [payload] in
                try await $0.upsertDevice(id, payload: payload, lastSeenAt: now, now: now)
            })
        } else if force || lastHeartbeat.age(at: now) >= Self.heartbeatInterval {
            plan.writes.append(Write(key: key) { try await $0.touchDevice(id, lastSeenAt: now) })
        }
    }

    /// The Mac is going to sleep, which waits while this handles it: says so and sends what's held
    /// back, or the phone goes on expecting this Mac. An export cut off by sleep also blocks the ones after it.
    private func sleep() {
        power = .sleeping
        sendLastWord(within: 3)
    }

    /// Writes "quitting" so readers stop expecting this Mac, and gives it a moment to get out.
    func quit() async {
        power = .quitting
        while isFlushing { await pause() }
        guard isSeeded, let store, let model else { return }
        // A flush now would only write all of this again.
        isFlushing = true
        defer { isFlushing = false }
        for write in plan(model, now: Date(), force: true).writes {
            mirror.update { $0.willSave(at: Date()) }
            try? await write.save(store)
        }
        await mirror.waitUntilSent(within: mirror.health.isLate(now: Date()) ? 0 : 2)
    }

    /// Writes everything due and waits for the export, holding the main thread for at most `seconds`.
    private func sendLastWord(within seconds: TimeInterval) {
        let now = Date()
        guard isSeeded, let store, let model, !isFlushing, !mirror.health.isLate(now: now) else { return }
        let writes = plan(model, now: now, force: true).writes, done = DispatchSemaphore(value: 0)
        Task.detached { [mirror] in
            for write in writes {
                mirror.update { $0.willSave(at: Date()) }
                try? await write.save(store)
            }
            await mirror.waitUntilSent(within: seconds)
            done.signal()
        }
        // Those not written by then are written again after waking.
        if done.wait(timeout: .now() + seconds + 0.5) == .success { for write in writes { wrote(write, at: now) } }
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
        if let last = lastActiveAt, abs(touched.timeIntervalSince(last)) < 60 { return last }
        lastActiveAt = Date(timeIntervalSince1970: (touched.timeIntervalSince1970 / 15).rounded(.down) * 15)
        return lastActiveAt
    }

    // MARK: Payloads

    /// What `published` and `looks` know a record by.
    private func key(_ kind: String, _ provider: Provider? = nil, _ account: String = "", _ day: Int? = nil) -> String {
        SyncStore.recordKey(kind, provider: provider?.rawValue ?? "", accountKey: account, day: day)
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
            guard isCurrent || !Self.isStale(acct, now: now) else { return nil }
            let machine = model.faults[p]
            let reading = isCurrent ? machine?.lastGood : nil
            let fault = isCurrent ? machine?.fault : nil
            let payload = PayloadBuilder.live(reading: reading, history: acct, fault: fault, faultAt: machine?.lastFailureAt,
                                              isCurrent: isCurrent, email: reading?.accountEmail)
            let level = SessionForecast(window: reading?.session, now: now, policy: policy)?.level.rawValue ?? -1
            // Which limit leads, and how tight it is: what the phone's first glance shows.
            let stack = reading.flatMap { LimitStack(reading: $0, samples: acct.windows.mapValues(\.samples), states: acct.shownStates, now: now, policy: policy) }
            let look = [acct.tracker?.shown?.rawValue ?? -1, level, fault == nil ? 0 : 1, stack.map { $0.lead.isScoped ? 1 : 0 } ?? -1, stack?.lead.rank ?? -1]
            return (p, key, payload, isCurrent, look)
        }
    }

    /// The last 35 days of this Mac's activity by quarter-hour and model, each slot attributed to
    /// the account signed in at the time. Projects never leave the Mac.
    private func activityPayloads(_ model: AppModel, now: Date) -> [ActivityDayKey: ActivityDayPayload] {
        let since = Self.firstActivitySlot(now: now)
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

    /// That day's first slot. The oldest day goes whole or not at all: cut at the hour, it would shrink
    /// and be sent again every quarter of an hour.
    static func firstActivitySlot(now: Date) -> Int32 { Int32(firstActivityDay(now: now) * 86400 / ActivitySlot.seconds) }

    /// Nothing heard of the account for `staleAfter`. `collectGarbage` has removed its records, and they stay removed.
    static func isStale(_ account: AccountHistory, now: Date) -> Bool {
        let heard = account.windows.values.compactMap(\.samples.last?.time) + [account.weeks.last?.end, account.sessions.last?.resetsAt].compactMap(\.self)
        return heard.max().map { now.timeIntervalSince($0) > staleAfter } ?? true
    }

    /// `HistoryStore` keys are `provider:accountKey` (or `provider:default`).
    nonisolated static func split(_ key: String) -> (Provider, String?)? {
        guard let colon = key.firstIndex(of: ":"), let p = Provider(rawValue: String(key[..<colon])) else { return nil }
        let account = String(key[key.index(after: colon)...])
        return (p, account == "default" ? nil : account)
    }
}
