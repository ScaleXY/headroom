import Foundation
import HeadroomKit
import SwiftData

// The records Macs write to the private iCloud database. CloudKit's production schema only ever
// grows, so the columns stay to keys, timestamps and a version; content lives in the encrypted,
// versioned `payload`. No relationships and no unique constraints: CloudKit allows neither. Each
// record has exactly one writer, the Mac named by `deviceID`, so writes never conflict.

public enum HeadroomSchemaV1: VersionedSchema {
    public static var versionIdentifier: Schema.Version { Schema.Version(1, 0, 0) }
    public static var models: [any PersistentModel.Type] {
        [DeviceRecord.self, AccountLiveRecord.self, AccountArchiveRecord.self, ActivityDayRecord.self]
    }

    /// One per Mac: identity, heartbeat and the settings readers need.
    @Model
    public final class DeviceRecord {
        public var deviceID: String = ""
        public var updatedAt: Date = Date.distantPast
        /// Heartbeat, every 10 minutes while the Mac is awake.
        public var lastSeenAt: Date = Date.distantPast
        public var payloadVersion: Int = 1
        /// `DevicePayload`.
        @Attribute(.allowsCloudEncryption) public var payload: Data? = nil

        public init() {}
    }

    /// One per (Mac, provider, account): the latest reading and the current windows.
    @Model
    public final class AccountLiveRecord {
        public var deviceID: String = ""
        public var provider: String = ""
        @Attribute(.allowsCloudEncryption) public var accountKey: String = ""
        public var readingAt: Date? = nil
        public var updatedAt: Date = Date.distantPast
        public var payloadVersion: Int = 1
        /// `AccountLivePayload`.
        @Attribute(.allowsCloudEncryption) public var payload: Data? = nil

        public init() {}
    }

    /// One per (Mac, provider, account): finished weeks and sessions.
    @Model
    public final class AccountArchiveRecord {
        public var deviceID: String = ""
        public var provider: String = ""
        @Attribute(.allowsCloudEncryption) public var accountKey: String = ""
        public var updatedAt: Date = Date.distantPast
        public var payloadVersion: Int = 1
        /// `AccountArchivePayload`.
        @Attribute(.allowsCloudEncryption) public var payload: Data? = nil

        public init() {}
    }

    /// One per (Mac, provider, account, UTC day): quarter-hour token and cost buckets by model.
    @Model
    public final class ActivityDayRecord {
        public var deviceID: String = ""
        public var provider: String = ""
        @Attribute(.allowsCloudEncryption) public var accountKey: String = ""
        /// `floor(epochSeconds / 86400)`.
        public var day: Int = 0
        public var updatedAt: Date = Date.distantPast
        public var payloadVersion: Int = 1
        /// `ActivityDayPayload`.
        @Attribute(.allowsCloudEncryption) public var payload: Data? = nil

        public init() {}
    }
}

public enum HeadroomMigrationPlan: SchemaMigrationPlan {
    public static var schemas: [any VersionedSchema.Type] { [HeadroomSchemaV1.self] }
    public static var stages: [MigrationStage] { [] }
}

public typealias DeviceRecord = HeadroomSchemaV1.DeviceRecord
public typealias AccountLiveRecord = HeadroomSchemaV1.AccountLiveRecord
public typealias AccountArchiveRecord = HeadroomSchemaV1.AccountArchiveRecord
public typealias ActivityDayRecord = HeadroomSchemaV1.ActivityDayRecord

// MARK: - What the store needs of a record

/// What the four records share: who wrote them and when, and the versioned payload. SwiftData can't
/// see through a protocol's properties in a predicate, so each record writes its own.
protocol PayloadRecord: PersistentModel {
    associatedtype Payload: Codable & Sendable
    init()
    var deviceID: String { get set }
    var updatedAt: Date { get set }
    var payloadVersion: Int { get set }
    var payload: Data? { get set }
    /// What `SyncStore.recordKey` calls the type.
    static var kind: String { get }
    /// What tells one Mac's records apart (`SyncStore.recordKey`).
    var key: String { get }
    static func written(by deviceID: String) -> Predicate<Self>
    /// Every copy of the record `e` came from or goes to.
    static func copies(of e: Envelope<Payload>) -> Predicate<Self>
    /// The columns past the ones above, to an envelope and from one.
    func describe(_ e: inout Envelope<Payload>)
    func take(_ e: Envelope<Payload>)
}

/// A record about one provider account.
protocol AccountRecord: PayloadRecord {
    var provider: String { get set }
    var accountKey: String { get set }
}

extension AccountRecord {
    var key: String { SyncStore.recordKey(Self.kind, provider: provider, accountKey: accountKey) }
    func describe(_ e: inout Envelope<Payload>) { (e.provider, e.accountKey) = (Provider(rawValue: provider), accountKey) }
    func take(_ e: Envelope<Payload>) { (provider, accountKey) = (e.provider?.rawValue ?? "", e.accountKey) }
}

extension DeviceRecord: PayloadRecord {
    typealias Payload = DevicePayload
    static var kind: String { "device" }
    var key: String { SyncStore.recordKey(Self.kind) }
    static func written(by id: String) -> Predicate<DeviceRecord> { #Predicate { $0.deviceID == id } }
    static func copies(of e: Envelope<DevicePayload>) -> Predicate<DeviceRecord> { written(by: e.deviceID) }
    func describe(_ e: inout Envelope<DevicePayload>) { e.lastSeenAt = lastSeenAt }
    func take(_ e: Envelope<DevicePayload>) { lastSeenAt = e.lastSeenAt }
}

extension AccountLiveRecord: AccountRecord {
    typealias Payload = AccountLivePayload
    static var kind: String { "live" }
    static func written(by id: String) -> Predicate<AccountLiveRecord> { #Predicate { $0.deviceID == id } }
    static func copies(of e: Envelope<AccountLivePayload>) -> Predicate<AccountLiveRecord> {
        let id = e.deviceID, p = e.provider?.rawValue ?? "", k = e.accountKey
        return #Predicate { $0.deviceID == id && $0.provider == p && $0.accountKey == k }
    }
    func take(_ e: Envelope<AccountLivePayload>) {
        (provider, accountKey, readingAt) = (e.provider?.rawValue ?? "", e.accountKey, e.payload.reading?.fetchedAt)
    }
}

extension AccountArchiveRecord: AccountRecord {
    typealias Payload = AccountArchivePayload
    static var kind: String { "archive" }
    static func written(by id: String) -> Predicate<AccountArchiveRecord> { #Predicate { $0.deviceID == id } }
    static func copies(of e: Envelope<AccountArchivePayload>) -> Predicate<AccountArchiveRecord> {
        let id = e.deviceID, p = e.provider?.rawValue ?? "", k = e.accountKey
        return #Predicate { $0.deviceID == id && $0.provider == p && $0.accountKey == k }
    }
}

extension ActivityDayRecord: AccountRecord {
    typealias Payload = ActivityDayPayload
    static var kind: String { "activity" }
    var key: String { SyncStore.recordKey(Self.kind, provider: provider, accountKey: accountKey, day: day) }
    static func written(by id: String) -> Predicate<ActivityDayRecord> { #Predicate { $0.deviceID == id } }
    static func copies(of e: Envelope<ActivityDayPayload>) -> Predicate<ActivityDayRecord> {
        let id = e.deviceID, p = e.provider?.rawValue ?? "", k = e.accountKey, d = e.payload.day
        return #Predicate { $0.deviceID == id && $0.provider == p && $0.accountKey == k && $0.day == d }
    }
    func describe(_ e: inout Envelope<ActivityDayPayload>) { (e.provider, e.accountKey, e.day) = (Provider(rawValue: provider), accountKey, day) }
    func take(_ e: Envelope<ActivityDayPayload>) { (provider, accountKey, day) = (e.provider?.rawValue ?? "", e.accountKey, e.payload.day) }
}
