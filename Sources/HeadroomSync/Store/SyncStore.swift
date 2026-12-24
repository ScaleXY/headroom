import Foundation
import HeadroomKit
import SwiftData

/// Where the store lives and whether it mirrors to iCloud.
public enum SyncContainer {
    /// The iCloud container shared by the Mac, iPhone, iPad and Watch apps.
    public static let cloudKitIdentifier = "iCloud.com.scalexy.headroom"

    public enum Location: Sendable {
        /// A file the Mac owns (`~/Library/Application Support/Headroom/Sync/Headroom.store`).
        case file(URL)
        /// The App Group container, shared by the iOS or watchOS app and nothing else that writes.
        case appGroup(String)
        /// Tests and fixtures.
        case memory
    }

    public static func make(_ location: Location, cloudKit: Bool) throws -> ModelContainer {
        let schema = Schema(versionedSchema: HeadroomSchemaV1.self)
        let database: ModelConfiguration.CloudKitDatabase = cloudKit ? .private(cloudKitIdentifier) : .none
        let config: ModelConfiguration
        switch location {
        case .file(let url):
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            config = ModelConfiguration("Headroom", schema: schema, url: url, cloudKitDatabase: database)
        case .appGroup(let group):
            config = ModelConfiguration("Headroom", schema: schema, groupContainer: .identifier(group), cloudKitDatabase: database)
        case .memory:
            config = ModelConfiguration("Headroom", schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        }
        return try ModelContainer(for: schema, migrationPlan: HeadroomMigrationPlan.self, configurations: [config])
    }
}

/// The SwiftData store, off the main actor. Macs write through it (only their own records);
/// iPhone, iPad and Watch only read.
public actor SyncStore: ModelActor, SyncReading {
    public nonisolated let modelContainer: ModelContainer
    public nonisolated let modelExecutor: any ModelExecutor

    public init(container: ModelContainer) {
        modelContainer = container
        modelExecutor = DefaultSerialModelExecutor(modelContext: ModelContext(container))
    }

    // MARK: Reading

    /// A payload as decoded, with the bytes it came from: a record whose bytes haven't changed
    /// since the last read skips the decompress and JSON decode (about 20 ms for an account's
    /// activity, and nearly all of 35 days of it is unchanged between reloads).
    private struct Decoded {
        let data: Data
        let value: Any
    }

    /// Decoded payloads by record type, then by record.
    private var caches: [ObjectIdentifier: [PersistentIdentifier: Decoded]] = [:]
    /// How many payloads `records()` has really decoded (the rest came from the caches). For tests.
    private(set) var decodeCount = 0

    public func records() throws -> SyncRecords {
        var out = SyncRecords()
        out.devices = try load(DeviceRecord.self, into: &out)
        out.live = try load(AccountLiveRecord.self, into: &out)
        out.archives = try load(AccountArchiveRecord.self, into: &out)
        out.activity = try load(ActivityDayRecord.self, into: &out)
        return out
    }

    /// The records `predicate` picks (all of them without one), payloads decoded or from the cache;
    /// the cache then forgets every record of the type that wasn't fetched. Payloads that are too
    /// new or don't read are counted into `out` and left out. The version check comes first, so
    /// those counts don't depend on the cache.
    private func load<R: PayloadRecord>(_: R.Type, _ predicate: Predicate<R>? = nil, into out: inout SyncRecords) throws -> [Envelope<R.Payload>] {
        let old = caches[ObjectIdentifier(R.self)] ?? [:]
        var cache: [PersistentIdentifier: Decoded] = [:], loaded: [Envelope<R.Payload>] = []
        for r in try modelContext.fetch(FetchDescriptor(predicate: predicate)) {
            let id = r.persistentModelID, hit = old[id]
            cache[id] = hit
            guard r.payloadVersion <= PayloadVersion.current else { out.tooNew += 1; out.unreadable += 1; continue }
            guard let data = r.payload else { out.unreadable += 1; continue }
            var value = hit?.data == data ? hit?.value as? R.Payload : nil
            if value == nil {
                decodeCount += 1
                value = try? PayloadCodec.decode(R.Payload.self, from: data)
                cache[id] = value.map { Decoded(data: data, value: $0) }
            }
            guard let value else { out.unreadable += 1; continue }
            var e = Envelope(deviceID: r.deviceID, updatedAt: r.updatedAt, payload: value)
            r.describe(&e)
            loaded.append(e)
        }
        caches[ObjectIdentifier(R.self)] = cache
        return loaded
    }

    /// Other Macs' names, runs and activity from `day` on. Local days are read to identify mirrors.
    /// Copies are collapsed in memory so this read leaves every stored record intact.
    public func otherMacs(than deviceID: String, activitySince day: Int) throws -> OtherMacs {
        // Only a Mac reads this way, and after its first look it reads nothing else: what that
        // look decoded needn't stay in memory (`load` forgets what these two fetches leave out).
        var scratch = SyncRecords()
        let found = try load(DeviceRecord.self, #Predicate { $0.deviceID != deviceID }, into: &scratch)
        let devices = Dictionary(grouping: found, by: \.deviceID).values
            .compactMap { $0.max { ($0.updatedAt, $0.lastSeenAt) < ($1.updatedAt, $1.lastSeenAt) } }.sorted { $0.deviceID < $1.deviceID }
        let activity = try load(ActivityDayRecord.self, #Predicate { $0.day >= day }, into: &scratch)
        let days = AccountReader.collapse(activity).sorted { $0.key < $1.key }
        let byAccount = Dictionary(grouping: days) { "\($0.provider?.rawValue ?? ""):\($0.accountKey)" }
        let distinct = byAccount.values.flatMap { AccountReader.distinctActivityDays($0, preferring: deviceID) }
            .filter { $0.deviceID != deviceID }.sorted { $0.key < $1.key }
        let priced = Set(devices.filter {
            $0.payload.runs?.contains { $0.state.isTerminal && $0.receipt?.tokensByModel.isEmpty == false } == true
        }.map(\.deviceID))
        return OtherMacs(devices: devices, activity: distinct, runActivity: days.filter { priced.contains($0.deviceID) })
    }

    // MARK: Writing (Macs only, and only their own records)

    /// Puts `e` in the newest copy of its record (the others go), or in a new one.
    private func write<R: PayloadRecord>(_: R.Type, _ e: Envelope<R.Payload>) throws {
        let data = try PayloadCodec.encode(e.payload)
        try fill(keepNewest(copies(R.copies(of: e))) ?? R(), e, data)
        try modelContext.save()
    }

    private func fill<R: PayloadRecord>(_ record: R, _ e: Envelope<R.Payload>, _ data: Data) {
        if record.modelContext == nil { modelContext.insert(record) }
        record.deviceID = e.deviceID
        record.payload = data
        record.payloadVersion = PayloadVersion.current
        record.updatedAt = e.updatedAt
        record.take(e)
    }

    private func copies<R: PayloadRecord>(_ predicate: Predicate<R>) throws -> [R] { try modelContext.fetch(FetchDescriptor(predicate: predicate)) }

    public func upsertDevice(_ deviceID: String, payload: DevicePayload, lastSeenAt: Date, now: Date = Date()) throws {
        try write(DeviceRecord.self, Envelope(deviceID: deviceID, updatedAt: now, lastSeenAt: lastSeenAt, payload: payload))
    }

    /// Just the heartbeat, when nothing else changed.
    public func touchDevice(_ deviceID: String, lastSeenAt: Date) throws {
        guard let record = try keepNewest(copies(DeviceRecord.written(by: deviceID))) else { return }
        record.lastSeenAt = lastSeenAt
        try modelContext.save()
    }

    public func upsertLive(deviceID: String, provider: Provider, accountKey: String, payload: AccountLivePayload, now: Date = Date()) throws {
        try write(AccountLiveRecord.self, Envelope(deviceID: deviceID, provider: provider, accountKey: accountKey, updatedAt: now, payload: payload))
    }

    public func upsertArchive(deviceID: String, provider: Provider, accountKey: String, payload: AccountArchivePayload, now: Date = Date()) throws {
        try write(AccountArchiveRecord.self,
                  Envelope(deviceID: deviceID, provider: provider, accountKey: accountKey, updatedAt: now, payload: payload))
    }

    public func upsertActivity(deviceID: String, provider: Provider, accountKey: String, payload: ActivityDayPayload, now: Date = Date()) throws {
        try write(ActivityDayRecord.self, Envelope(deviceID: deviceID, provider: provider, accountKey: accountKey, updatedAt: now, payload: payload))
    }

    /// The newest of several copies of one natural key, deleting the rest. Copies only appear when a
    /// reinstalled Mac wrote before its first import finished; they're all this Mac's own.
    @discardableResult
    private func keepNewest<R: PayloadRecord>(_ found: [R]) -> R? {
        let newest = found.max { $0.updatedAt < $1.updatedAt }
        for r in found where r.persistentModelID != newest?.persistentModelID { modelContext.delete(r) }
        return newest
    }

    private static let recordTypes: [any PayloadRecord.Type] = [DeviceRecord.self, AccountLiveRecord.self, AccountArchiveRecord.self,
                                                                ActivityDayRecord.self]

    /// What one of a Mac's records is known by among all of them.
    public static func recordKey(_ kind: String, provider: String = "", accountKey: String = "", day: Int? = nil) -> String {
        "\(kind)|\(provider)|\(accountKey)|\(day ?? 0)"
    }

    /// Removes duplicate copies of this Mac's records (run after each import). Returns the keys of those it has.
    @discardableResult
    public func dedupe(deviceID: String) throws -> Set<String> {
        var keys: Set<String> = []
        func sweep<R: PayloadRecord>(_: R.Type) throws {
            for (key, same) in Dictionary(grouping: try copies(R.written(by: deviceID)), by: \.key) {
                keepNewest(same)
                keys.insert(key)
            }
        }
        for type in Self.recordTypes { try sweep(type) }
        if modelContext.hasChanges { try modelContext.save() }
        return keys
    }

    /// Drops this Mac's activity before `day`, and live and archive records for accounts it hasn't
    /// reported since `staleBefore`.
    public func collectGarbage(deviceID: String, activityBefore day: Int, staleBefore: Date) throws {
        try modelContext.fetch(FetchDescriptor<ActivityDayRecord>(predicate: #Predicate { $0.deviceID == deviceID && $0.day < day }))
            .forEach(modelContext.delete)
        for r in try modelContext.fetch(FetchDescriptor<AccountLiveRecord>(predicate: #Predicate { $0.deviceID == deviceID && $0.updatedAt < staleBefore })) {
            let p = r.provider, k = r.accountKey
            try modelContext.fetch(FetchDescriptor<AccountArchiveRecord>(
                predicate: #Predicate { $0.deviceID == deviceID && $0.provider == p && $0.accountKey == k })).forEach(modelContext.delete)
            modelContext.delete(r)
        }
        if modelContext.hasChanges { try modelContext.save() }
    }

    /// Deletes every record a Mac wrote ("Remove Headroom data from iCloud", or stale-Mac cleanup).
    public func removeAll(deviceID: String) throws {
        func remove<R: PayloadRecord>(_: R.Type) throws { try modelContext.delete(model: R.self, where: R.written(by: deviceID)) }
        for type in Self.recordTypes { try remove(type) }
        try modelContext.save()
    }

    /// Record counts, for the Mac's Settings status line and tests.
    public func counts(deviceID: String? = nil) throws -> (devices: Int, live: Int, archives: Int, activity: Int) {
        func count<R: PayloadRecord>(_: R.Type) throws -> Int {
            try modelContext.fetchCount(FetchDescriptor(predicate: deviceID.map(R.written)))
        }
        return (try count(DeviceRecord.self), try count(AccountLiveRecord.self), try count(AccountArchiveRecord.self),
                try count(ActivityDayRecord.self))
    }

    /// Inserts decoded records as they are (fixtures and tests).
    public func insert(_ records: SyncRecords) throws {
        func add<R: PayloadRecord>(_: R.Type, _ list: [Envelope<R.Payload>]) throws {
            for e in list { fill(R(), e, try PayloadCodec.encode(e.payload)) }
        }
        try add(DeviceRecord.self, records.devices)
        try add(AccountLiveRecord.self, records.live)
        try add(AccountArchiveRecord.self, records.archives)
        try add(ActivityDayRecord.self, records.activity)
        try modelContext.save()
    }
}

/// The other Macs' device records and activity, in a fixed order so unchanged reads compare equal.
public struct OtherMacs: Sendable, Equatable {
    public var devices: [DeviceEnvelope]
    public var activity: [Envelope<ActivityDayPayload>]
    /// Finished runs use each Mac's own rates, including Macs whose activity mirrors another.
    public var runActivity: [Envelope<ActivityDayPayload>]

    public init(devices: [DeviceEnvelope] = [], activity: [Envelope<ActivityDayPayload>] = [],
                runActivity: [Envelope<ActivityDayPayload>] = []) {
        self.devices = devices; self.activity = activity
        self.runActivity = runActivity
    }

    public var isEmpty: Bool { devices.isEmpty && activity.isEmpty && runActivity.isEmpty }

    /// Activity is compared by key and stamp, not slot by slot.
    public static func == (a: OtherMacs, b: OtherMacs) -> Bool {
        a.devices.elementsEqual(b.devices) { $0.sameWrite(as: $1) && $0.lastSeenAt == $1.lastSeenAt && $0.payload == $1.payload }
            && a.activity.elementsEqual(b.activity) { $0.sameWrite(as: $1) } && a.runActivity.elementsEqual(b.runActivity) { $0.sameWrite(as: $1) }
    }
}
