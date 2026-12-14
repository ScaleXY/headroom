import Foundation
import HeadroomKit

extension SyncStore {
    /// The iCloud mirror the iPhone, iPad and Watch apps keep in their App Group; nil where this build can't sync.
    public static func appGroup() -> SyncStore? {
        // Signed builds carry the iCloud container and App Group; unsigned ones run on sample data.
        // The build setting arrives as the string "YES"/"NO", which `as? Bool` never matches.
        guard (Bundle.main.object(forInfoDictionaryKey: "HeadroomCloudKit") as? NSString)?.boolValue == true,
              // An unsigned build has no App Group, and SwiftData traps (rather than throws) without
              // one: open the live store only when the group's container is really there.
              FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: FeedFile.appGroup) != nil else { return nil }
        return (try? SyncContainer.make(.appGroup(FeedFile.appGroup), cloudKit: true)).map { SyncStore(container: $0) }
    }
}
