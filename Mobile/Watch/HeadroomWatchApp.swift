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
    }
}

final class WatchDelegate: NSObject, WKApplicationDelegate {
    func applicationDidFinishLaunching() {
        WKApplication.shared().registerForRemoteNotifications()
        _ = WatchServices.shared
    }

    func didReceiveRemoteNotification(_ userInfo: [AnyHashable: Any]) async -> WKBackgroundFetchResult {
        try? await Task.sleep(for: .seconds(6))
        await WatchServices.shared.model.reader.reload()
        return .newData
    }
}

@MainActor
final class WatchServices {
    static let shared = WatchServices()
    let model = WatchModel(live: SyncStore.appGroup())
    private let receiver: PhoneRelayReceiver

    private init() {
        model.start()
        receiver = PhoneRelayReceiver { [model] data in Task { @MainActor in model.receive(data) } }
    }
}
