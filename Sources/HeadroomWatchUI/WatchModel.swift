import Foundation
import HeadroomKit
import HeadroomSync
import HeadroomWidgetUI
import Observation
#if canImport(WatchConnectivity)
import WatchConnectivity
#endif
#if canImport(WidgetKit)
import WidgetKit
#endif

/// What the Watch shows: the newer of its own iCloud mirror and the feed the iPhone relays.
/// The mirror works without the phone; the relay arrives more often, for complications.
@MainActor
@Observable
public final class WatchModel {
    public let reader: SyncReaderModel
    private var relayed: WidgetFeed?
    @ObservationIgnored private var outbox = FeedOutbox()

    public init(live: (any SyncReading)?) {
        reader = SyncReaderModel(source: live ?? FixtureSyncStore(DemoRecords.make(DemoRecords.launchScenario)), isDemo: live == nil)
        reader.onRebuild = { [weak self] _ in self?.publish() }
    }

    public func start() { reader.start() }

    /// The feed to draw: whichever source heard from the Macs more recently.
    var feed: WidgetFeed {
        guard let relayed, reader.feed.providers.isEmpty || relayed.generatedAt > reader.feed.generatedAt else { return reader.feed }
        return relayed
    }

    var accounts: [WidgetProvider] { feed.providers.filter { $0.hasReading && $0.isActive != false }.sorted { $0.pressure() > $1.pressure() } }

    /// A feed from the iPhone.
    public func receive(_ data: Data) {
        guard let feed = try? SnapshotFile.decoder().decode(WidgetFeed.self, from: data),
              feed.generatedAt > (relayed?.generatedAt ?? .distantPast) else { return }
        relayed = feed
        publish()
    }

    /// Leaves the current feed for the complications and asks them to redraw when it changed.
    private func publish() {
        guard outbox.write(feed).written else { return }
        #if canImport(WidgetKit)
        WidgetCenter.shared.reloadAllTimelines()
        #endif
    }
}

#if canImport(WatchConnectivity) && os(watchOS)
/// Receives the iPhone's compact feed (complication transfers and application context).
public final class PhoneRelayReceiver: NSObject, WCSessionDelegate, @unchecked Sendable {
    private let deliver: @Sendable (Data) -> Void

    public init(deliver: @escaping @Sendable (Data) -> Void) {
        self.deliver = deliver
        super.init()
        guard WCSession.isSupported() else { return }
        WCSession.default.delegate = self
        WCSession.default.activate()
    }

    private func open(_ message: [String: Any]) { if let data = message["feed"] as? Data { deliver(data) } }

    public func session(_ session: WCSession, activationDidCompleteWith state: WCSessionActivationState, error: Error?) {
        open(session.receivedApplicationContext)
    }
    public func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any] = [:]) { open(userInfo) }
    public func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) { open(applicationContext) }
}
#endif
