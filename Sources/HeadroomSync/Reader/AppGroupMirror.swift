import Foundation
import HeadroomKit

/// The iCloud mirror the iPhone, iPad and Watch apps keep in their App Group, opened when it's first
/// read. A launch can come before the device's first unlock (a sync's push after a restart), when the
/// store can't be opened yet: the read fails then, and the next one tries again.
public actor AppGroupMirror: SyncReading {
    private let open: @Sendable () throws -> any SyncReading
    private var store: (any SyncReading)?

    init(open: @escaping @Sendable () throws -> any SyncReading) { self.open = open }

    /// Nil where this build can't sync, which is the only reason an app shows sample data unasked.
    public static func ifSupported() -> AppGroupMirror? {
        // Signed builds carry the iCloud container and App Group; unsigned ones run on sample data.
        // The build setting arrives as the string "YES"/"NO", which `as? Bool` never matches.
        guard (Bundle.main.object(forInfoDictionaryKey: "HeadroomCloudKit") as? NSString)?.boolValue == true,
              // An unsigned build has no App Group, and SwiftData traps (rather than throws) without
              // one: open the live store only when the group's container is really there.
              FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: FeedFile.appGroup) != nil else { return nil }
        return AppGroupMirror { SyncStore(container: try SyncContainer.make(.appGroup(FeedFile.appGroup), cloudKit: true)) }
    }

    public func records() async throws -> SyncRecords {
        let opened = try store ?? open()
        store = opened
        return try await opened.records()
    }
}
