import Foundation
import HeadroomKit
import HeadroomSync
#if canImport(WatchConnectivity) && os(iOS)
import WatchConnectivity

/// Hands the Watch a compact feed for its complications. The phone is woken by syncs far more
/// often than the watch, and complication transfers have their own daily budget (about 50), so a
/// transfer goes out only when a color changes or half an hour has passed.
@MainActor
public final class WatchRelay: NSObject, WCSessionDelegate {
    private var lastColors: [Int] = []
    private var lastSent = Date.distantPast
    /// The `generatedAt` last put into the application context, the copy a Watch gets when it
    /// activates later. The Watch drops a feed that isn't newer, so resending one is wasted. A
    /// complication transfer doesn't count: it leaves the context as it was.
    private var contextSentAt: Date?

    public override init() {
        super.init()
        guard WCSession.isSupported() else { return }
        WCSession.default.delegate = self
        WCSession.default.activate()
    }

    public func send(_ feed: WidgetFeed) {
        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        guard session.activationState == .activated, session.isPaired, session.isWatchAppInstalled,
              FeedFreshness.isNewer(feed.generatedAt, than: contextSentAt),
              let data = try? SnapshotFile.encoder().encode(feed.compact) else { return }
        let colors = Look(feed).colors
        if session.isComplicationEnabled, session.remainingComplicationUserInfoTransfers > 0,
           colors != lastColors || Date().timeIntervalSince(lastSent) > 30 * 60 {
            session.transferCurrentComplicationUserInfo(["feed": data])
            lastSent = Date()
        } else if (try? session.updateApplicationContext(["feed": data])) != nil {
            contextSentAt = feed.generatedAt
        }
        lastColors = colors
    }

    /// A fresh activation or a new pairing may have a Watch with nothing yet: send the next feed whatever its stamp.
    nonisolated public func session(_ session: WCSession, activationDidCompleteWith state: WCSessionActivationState, error: Error?) {
        Task { @MainActor in self.contextSentAt = nil }
    }
    nonisolated public func sessionWatchStateDidChange(_ session: WCSession) {
        Task { @MainActor in self.contextSentAt = nil }
    }
    nonisolated public func sessionDidBecomeInactive(_ session: WCSession) {}
    nonisolated public func sessionDidDeactivate(_ session: WCSession) { session.activate() }
}

extension WidgetFeed {
    /// The feed as the Watch needs it: no long histories, small enough for a complication transfer.
    fileprivate var compact: WidgetFeed {
        var out = self
        out.providers = providers.map { p in
            var p = p
            p.hourly7d = nil; p.daily30 = nil; p.topModels = nil; p.pastWeeks = nil; p.hourlyCostUSD = nil
            p.week?.chart?.thin()
            p.session?.chart?.thin()
            return p
        }
        return out
    }
}

extension WidgetChart {
    fileprivate mutating func thin() { points = BurnGauge.thin(points, limit: 60) }
}
#endif
