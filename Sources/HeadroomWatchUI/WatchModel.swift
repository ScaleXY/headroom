import Foundation
import HeadroomKit
import HeadroomSync
import HeadroomWidgetUI
import Observation
#if canImport(WatchConnectivity)
import WatchConnectivity
#endif

/// What the Watch shows: the newer of its own iCloud mirror and the feed the iPhone relays.
/// The mirror works without the phone; the relay arrives more often, for complications.
@MainActor
@Observable
public final class WatchModel {
    public let reader: SyncReaderModel
    private var relayed: (feed: WidgetFeed, sample: Bool)?
    @ObservationIgnored private let writer: FeedWriter

    public init(live: (any SyncReading)?, writer: FeedWriter = FeedWriter()) {
        self.writer = writer
        reader = SyncReaderModel(source: live ?? FixtureSyncStore(DemoRecords.make(DemoRecords.launchScenario)), isDemo: live == nil)
        reader.onRebuild = { [weak self] _ in self?.publish() }
    }

    public func start() { reader.start() }

    /// The feed to draw: whichever source heard from the Macs more recently. The phone's sample data
    /// only fills in for a mirror with nothing in it.
    var feed: WidgetFeed {
        guard let relayed, reader.feed.providers.isEmpty || (!relayed.sample && relayed.feed.generatedAt > reader.feed.generatedAt) else {
            return reader.feed
        }
        return relayed.feed.asOf(reader.now)
    }

    var accounts: [WidgetProvider] { feed.providers.filter { $0.hasReading && $0.isActive != false }.sorted { $0.pressure() > $1.pressure() } }

    /// A feed from the iPhone; `sample` when it's showing sample data.
    public func receive(_ data: Data, sample: Bool = false) {
        guard let feed = try? SnapshotFile.decoder().decode(WidgetFeed.self, from: data) else { return }
        if feed.providers.isEmpty {
            // The phone has nothing: it hasn't imported yet, or the data was removed from iCloud.
            // Either way this Watch's own mirror knows better.
            guard relayed != nil else { return }
            relayed = nil
        } else {
            // Sample data is stamped now, so the real feed that follows it is always older.
            guard relayed?.sample == true && !sample || FeedFreshness.isNewer(feed.generatedAt, than: relayed?.feed.generatedAt) else { return }
            relayed = (feed, sample)
        }
        publish()
    }

    /// Leaves the current feed for the complications, which redraw when what they show changed.
    private func publish() { writer.write(feed, foreground: false) }
}

#if canImport(WatchConnectivity) && os(watchOS)
/// Receives the iPhone's compact feed (complication transfers and application context).
public final class PhoneRelayReceiver: NSObject, WCSessionDelegate, @unchecked Sendable {
    private let model: WatchModel

    public init(_ model: WatchModel) {
        self.model = model
        super.init()
        guard WCSession.isSupported() else { return }
        WCSession.default.delegate = self
        WCSession.default.activate()
    }

    /// Waits for what a background wake was for: the session to activate and hand over all it holds.
    public func receivePending() async {
        let session = WCSession.default, deadline = ContinuousClock.now + .seconds(10)
        while session.activationState != .activated || session.hasContentPending, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(200))
        }
        // The delegate hands each feed to the main actor; let the last one land.
        try? await Task.sleep(for: .milliseconds(300))
    }

    private func open(_ message: [String: Any]) {
        guard let data = message["feed"] as? Data else { return }
        let sample = message["sample"] as? Bool ?? false
        Task { @MainActor in model.receive(data, sample: sample) }
    }

    public func session(_ session: WCSession, activationDidCompleteWith state: WCSessionActivationState, error: Error?) {
        open(session.receivedApplicationContext)
    }
    public func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any] = [:]) { open(userInfo) }
    public func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) { open(applicationContext) }
}
#endif
