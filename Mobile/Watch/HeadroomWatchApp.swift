import HeadroomKit
import HeadroomSync
import HeadroomWatchUI
import SwiftUI
import WatchKit

/// Headroom for Apple Watch: its own iCloud mirror, plus the compact feed the iPhone relays for
/// the complications.
@main
struct HeadroomWatchApp: App {
    @WKApplicationDelegateAdaptor(WatchDelegate.self) private var delegate
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            WatchRootView(model: WatchServices.shared.model)
        }
        .onChange(of: phase) { _, now in if now == .active { Task { await WatchServices.shared.model.reader.reload() } } }
        // The iPhone sent a feed for the complications: stay awake until it's in.
        .backgroundTask(.watchConnectivity) { await WatchServices.shared.receiver.receivePending() }
    }
}

final class WatchDelegate: NSObject, WKApplicationDelegate {
    func applicationDidFinishLaunching() {
        WKApplication.shared().registerForRemoteNotifications()
        _ = WatchServices.shared
    }

    func didReceiveRemoteNotification(_ userInfo: [AnyHashable: Any]) async -> WKBackgroundFetchResult {
        await WatchServices.shared.model.reader.reloadAfterImport(within: .seconds(20))
        return .newData
    }
}

@MainActor
final class WatchServices {
    static let shared = WatchServices()
    let model = WatchModel(live: AppGroupMirror.ifSupported())
    let receiver: PhoneRelayReceiver

    private init() {
        model.start()
        receiver = PhoneRelayReceiver(model)
    }
}
