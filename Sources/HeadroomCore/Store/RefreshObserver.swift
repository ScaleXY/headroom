import Foundation
import HeadroomKit
import notify

/// Listens for a Darwin notification on the main queue: `com.scalexy.headroom.refresh` (posted by
/// `headroom --refresh`) by default, or another such as `TaskJournal.notification`.
public final class RefreshObserver: Sendable {
    private let token: Int32?

    public init(name: String = SnapshotFile.refreshNotification, handler: @escaping @Sendable () -> Void) {
        var token: Int32 = 0
        let status = notify_register_dispatch(name, &token, .main) { _ in handler() }
        self.token = status == UInt32(NOTIFY_STATUS_OK) ? token : nil
    }

    deinit { token.map { _ = notify_cancel($0) } }
}
