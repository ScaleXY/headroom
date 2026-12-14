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
        for (r, p) in try load(FetchDescriptor<DeviceRecord>(), DevicePayload.self, into: &out) { out.devices.append(envelope(r, p)) }
        for (r, p) in try load(FetchDescriptor<AccountLiveRecord>(), AccountLivePayload.self, into: &out) { out.live.append(envelope(r, p)) }
        for (r, p) in try load(FetchDescriptor<AccountArchiveRecord>(), AccountArchivePayload.self, into: &out) {
            out.archives.append(envelope(r, p))
        }
        for (r, p) in try load(FetchDescriptor<ActivityDayRecord>(), ActivityDayPayload.self, into: &out) {
            out.activity.append(envelope(r, p, day: r.day))
        }
        return out
    }

    /// The records `descriptor` fetches with their payloads, decoded or from the cache; the cache
    /// then forgets every record of the type that wasn't fetched. Payloads that are too new or
    /// don't read are counted into `out` and left out. The version check comes first, so those
    /// counts don't depend on the cache.
    private func load<R: PayloadRecord, P: Decodable>(_ descriptor: FetchDescriptor<R>, _: P.Type, into out: inout SyncRecords) throws -> [(R, P)] {
        var cache = caches[ObjectIdentifier(R.self)] ?? [:]
        var seen = Set<PersistentIdentifier>()
        var loaded: [(R, P)] = []
        for r in try modelContext.fetch(descriptor) {
            let id = r.persistentModelID
            seen.insert(id)
            guard r.payloadVersion <= PayloadVersion.current else { out.tooNew += 1; out.unreadable += 1; continue }
            guard let data = r.payload else { out.unreadable += 1; continue }
            if let hit = cache[id], hit.data == data, let p = hit.value as? P { loaded.append((r, p)); continue }
            decodeCount += 1
            guard let p = try? PayloadCodec.decode(P.self, from: data) else { out.unreadable += 1; cache[id] = nil; continue }
            cache[id] = Decoded(data: data, value: p)
            loaded.append((r, p))
        }
        caches[ObjectIdentifier(R.self)] = cache.filter { seen.contains($0.key) }
        return loaded
    }

    private func envelope(_ r: DeviceRecord, _ p: DevicePayload) -> DeviceEnvelope {
        DeviceEnvelope(deviceID: r.deviceID, updatedAt: r.updatedAt, lastSeenAt: r.lastSeenAt, payload: p)
    }

    private func envelope<R: AccountRecord, P>(_ r: R, _ p: P, day: Int? = nil) -> Envelope<P> {
        Envelope(deviceID: r.deviceID, provider: Provider(rawValue: r.provider), accountKey: r.accountKey, day: day, updatedAt: r.updatedAt,
                 payload: p)
    }

    /// Other Macs' names, runs and activity from `day` on. Local days are read to identify mirrors.
    /// Copies are collapsed in memory so this read leaves every stored record intact.
    public func otherMacs(than deviceID: String, activitySince day: Int) throws -> OtherMacs {
        // Only a Mac reads this way, and after its first look it reads nothing else: what that
        // look decoded needn't stay in memory (`load` forgets what these two fetches leave out).
        var scratch = SyncRecords()
        var newest: [String: DeviceEnvelope] = [:]
        for (r, p) in try load(FetchDescriptor<DeviceRecord>(predicate: #Predicate { $0.deviceID != deviceID }), DevicePayload.self, into: &scratch) {
            if let kept = newest[r.deviceID], (kept.updatedAt, kept.lastSeenAt) >= (r.updatedAt, r.lastSeenAt) { continue }
            newest[r.deviceID] = envelope(r, p)
        }
        let activity = try load(FetchDescriptor<ActivityDayRecord>(predicate: #Predicate { $0.day >= day }), ActivityDayPayload.self, into: &scratch)
            .map { envelope($0, $1, day: $0.day) }
        let days = AccountReader.collapse(activity).sorted { $0.key < $1.key }
        let byAccount = Dictionary(grouping: days) { "\($0.provider?.rawValue ?? ""):\($0.accountKey)" }
        let distinct = byAccount.values.flatMap { AccountReader.distinctActivityDays($0, preferring: deviceID) }
            .filter { $0.deviceID != deviceID }.sorted { $0.key < $1.key }
        let priced = Set(newest.values.filter {
            $0.payload.runs?.contains { $0.state.isTerminal && $0.receipt?.models?.isEmpty == false } == true
        }.map(\.deviceID))
        return OtherMacs(devices: newest.values.sorted { $0.deviceID < $1.deviceID },
                         activity: distinct, runActivity: days.filter { priced.contains($0.deviceID) })
    }

    // MARK: Writing (Macs only, and only their own records)

    /// Puts `payload` in the newest of `found` (the other copies go), or in a record `make`s, stamped `now`.
    private func write<R: PayloadRecord>(_ found: [R], _ payload: some Encodable, now: Date, make: () -> R) throws -> R {
        let data = try PayloadCodec.encode(payload)
        let record = keepNewest(found) ?? { let r = make(); modelContext.insert(r); return r }()
        record.payload = data
        record.payloadVersion = PayloadVersion.current
        record.updatedAt = now
        return record
    }

    public func upsertDevice(_ deviceID: String, payload: DevicePayload, lastSeenAt: Date, now: Date = Date()) throws {
        let found = FetchDescriptor<DeviceRecord>(predicate: #Predicate { $0.deviceID == deviceID })
        try write(modelContext.fetch(found), payload, now: now) { DeviceRecord(deviceID: deviceID) }.lastSeenAt = lastSeenAt
        try modelContext.save()
    }

    /// Just the heartbeat, when nothing else changed.
    public func touchDevice(_ deviceID: String, lastSeenAt: Date) throws {
        let found = try modelContext.fetch(FetchDescriptor<DeviceRecord>(predicate: #Predicate { $0.deviceID == deviceID }))
        guard let record = keepNewest(found) else { return }
        record.lastSeenAt = lastSeenAt
        try modelContext.save()
    }

    public func upsertLive(deviceID: String, provider: Provider, accountKey: String, payload: AccountLivePayload, now: Date = Date()) throws {
        let p = provider.rawValue
        let found = FetchDescriptor<AccountLiveRecord>(
            predicate: #Predicate { $0.deviceID == deviceID && $0.provider == p && $0.accountKey == accountKey })
        try write(modelContext.fetch(found), payload, now: now) { AccountLiveRecord(deviceID: deviceID, provider: p, accountKey: accountKey) }
            .readingAt = payload.reading?.fetchedAt
        try modelContext.save()
    }

    public func upsertArchive(deviceID: String, provider: Provider, accountKey: String, payload: AccountArchivePayload, now: Date = Date()) throws {
        let p = provider.rawValue
        let found = FetchDescriptor<AccountArchiveRecord>(
            predicate: #Predicate { $0.deviceID == deviceID && $0.provider == p && $0.accountKey == accountKey })
        _ = try write(modelContext.fetch(found), payload, now: now) { AccountArchiveRecord(deviceID: deviceID, provider: p, accountKey: accountKey) }
        try modelContext.save()
    }

    public func upsertActivity(deviceID: String, provider: Provider, accountKey: String, payload: ActivityDayPayload, now: Date = Date()) throws {
        let p = provider.rawValue, day = payload.day
        let found = FetchDescriptor<ActivityDayRecord>(
            predicate: #Predicate { $0.deviceID == deviceID && $0.provider == p && $0.accountKey == accountKey && $0.day == day })
        _ = try write(modelContext.fetch(found), payload, now: now) {
            ActivityDayRecord(deviceID: deviceID, provider: p, accountKey: accountKey, day: day)
        }
        try modelContext.save()
    }

    /// The newest of several copies of one natural key, deleting the rest. Copies only appear when a
    /// reinstalled Mac wrote before its first import finished; they're all this Mac's own.
    private func keepNewest<R: PayloadRecord>(_ found: [R]) -> R? {
        guard let newest = found.max(by: { $0.updatedAt < $1.updatedAt }) else { return nil }
        for r in found where r.persistentModelID != newest.persistentModelID { modelContext.delete(r) }
        return newest
    }

    /// Removes duplicate copies of this Mac's records (run after each import).
    public func dedupe(deviceID: String) throws {
        func sweep<R: PayloadRecord>(_ records: [R], key: (R) -> String) {
            var newest: [String: R] = [:]
            for r in records {
                let k = key(r)
                if let kept = newest[k] {
                    if r.updatedAt > kept.updatedAt { modelContext.delete(kept); newest[k] = r } else { modelContext.delete(r) }
                } else {
                    newest[k] = r
                }
            }
        }
        sweep(try modelContext.fetch(FetchDescriptor<DeviceRecord>(predicate: #Predicate { $0.deviceID == deviceID }))) { $0.deviceID }
        sweep(try modelContext.fetch(FetchDescriptor<AccountLiveRecord>(predicate: #Predicate { $0.deviceID == deviceID }))) { $0.provider + "|" + $0.accountKey }
        sweep(try modelContext.fetch(FetchDescriptor<AccountArchiveRecord>(predicate: #Predicate { $0.deviceID == deviceID }))) { $0.provider + "|" + $0.accountKey }
        sweep(try modelContext.fetch(FetchDescriptor<ActivityDayRecord>(predicate: #Predicate { $0.deviceID == deviceID }))) {
            $0.provider + "|" + $0.accountKey + "|" + String($0.day)
        }
        if modelContext.hasChanges { try modelContext.save() }
    }

    /// Drops this Mac's activity before `day`, and live and archive records for accounts it hasn't
    /// reported since `staleBefore`.
    public func collectGarbage(deviceID: String, activityBefore day: Int, staleBefore: Date) throws {
        for r in try modelContext.fetch(FetchDescriptor<ActivityDayRecord>(predicate: #Predicate { $0.deviceID == deviceID && $0.day < day })) {
            modelContext.delete(r)
        }
        for r in try modelContext.fetch(FetchDescriptor<AccountLiveRecord>(predicate: #Predicate { $0.deviceID == deviceID && $0.updatedAt < staleBefore })) {
            let p = r.provider, k = r.accountKey
            for a in try modelContext.fetch(FetchDescriptor<AccountArchiveRecord>(
                predicate: #Predicate { $0.deviceID == deviceID && $0.provider == p && $0.accountKey == k })) {
                modelContext.delete(a)
            }
            modelContext.delete(r)
        }
        if modelContext.hasChanges { try modelContext.save() }
    }

    /// Deletes every record a Mac wrote ("Remove Headroom data from iCloud", or stale-Mac cleanup).
    public func removeAll(deviceID: String) throws {
        try modelContext.delete(model: DeviceRecord.self, where: #Predicate { $0.deviceID == deviceID })
        try modelContext.delete(model: AccountLiveRecord.self, where: #Predicate { $0.deviceID == deviceID })
        try modelContext.delete(model: AccountArchiveRecord.self, where: #Predicate { $0.deviceID == deviceID })
        try modelContext.delete(model: ActivityDayRecord.self, where: #Predicate { $0.deviceID == deviceID })
        try modelContext.save()
    }

    /// Record counts, for the Mac's Settings status line and tests.
    public func counts(deviceID: String? = nil) throws -> (devices: Int, live: Int, archives: Int, activity: Int) {
        if let deviceID {
            return (try modelContext.fetchCount(FetchDescriptor<DeviceRecord>(predicate: #Predicate { $0.deviceID == deviceID })),
                    try modelContext.fetchCount(FetchDescriptor<AccountLiveRecord>(predicate: #Predicate { $0.deviceID == deviceID })),
                    try modelContext.fetchCount(FetchDescriptor<AccountArchiveRecord>(predicate: #Predicate { $0.deviceID == deviceID })),
                    try modelContext.fetchCount(FetchDescriptor<ActivityDayRecord>(predicate: #Predicate { $0.deviceID == deviceID })))
        }
        return (try modelContext.fetchCount(FetchDescriptor<DeviceRecord>()), try modelContext.fetchCount(FetchDescriptor<AccountLiveRecord>()),
                try modelContext.fetchCount(FetchDescriptor<AccountArchiveRecord>()), try modelContext.fetchCount(FetchDescriptor<ActivityDayRecord>()))
    }

    /// Inserts decoded records as they are (fixtures and tests).
    public func insert(_ records: SyncRecords) throws {
        func add<R: PayloadRecord>(_ r: R, _ payload: some Encodable, _ updatedAt: Date) throws {
            r.payload = try PayloadCodec.encode(payload)
            r.updatedAt = updatedAt
            modelContext.insert(r)
        }
        for d in records.devices {
            let r = DeviceRecord(deviceID: d.deviceID)
            r.lastSeenAt = d.lastSeenAt
            try add(r, d.payload, d.updatedAt)
        }
        for e in records.live {
            let r = AccountLiveRecord(deviceID: e.deviceID, provider: e.provider?.rawValue ?? "", accountKey: e.accountKey)
            r.readingAt = e.payload.reading?.fetchedAt
            try add(r, e.payload, e.updatedAt)
        }
        for e in records.archives {
            try add(AccountArchiveRecord(deviceID: e.deviceID, provider: e.provider?.rawValue ?? "", accountKey: e.accountKey), e.payload,
                    e.updatedAt)
        }
        for e in records.activity {
            try add(ActivityDayRecord(deviceID: e.deviceID, provider: e.provider?.rawValue ?? "", accountKey: e.accountKey, day: e.payload.day),
                    e.payload, e.updatedAt)
        }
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

    /// Every write stamps `updatedAt`, so activity is compared by key and stamp, not slot by slot.
    public static func == (a: OtherMacs, b: OtherMacs) -> Bool {
        a.devices.elementsEqual(b.devices) {
            $0.deviceID == $1.deviceID && $0.updatedAt == $1.updatedAt && $0.lastSeenAt == $1.lastSeenAt && $0.payload == $1.payload
        } && a.activity.elementsEqual(b.activity) { $0.key == $1.key && $0.updatedAt == $1.updatedAt }
          && a.runActivity.elementsEqual(b.runActivity) { $0.key == $1.key && $0.updatedAt == $1.updatedAt }
    }
}

/// What the four records share: who wrote them and when, and the versioned payload.
protocol PayloadRecord: PersistentModel {
    var deviceID: String { get }
    var updatedAt: Date { get set }
    var payloadVersion: Int { get set }
    var payload: Data? { get set }
}

/// A record about one provider account.
protocol AccountRecord: PayloadRecord {
    var provider: String { get }
    var accountKey: String { get }
}

extension DeviceRecord: PayloadRecord {}
extension AccountLiveRecord: AccountRecord {}
extension AccountArchiveRecord: AccountRecord {}
extension ActivityDayRecord: AccountRecord {}
