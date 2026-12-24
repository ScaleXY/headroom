import Foundation
import HeadroomKit
import HeadroomSync
import HeadroomWidgetUI
#if canImport(WatchConnectivity) && os(iOS)
import WatchConnectivity
#endif

/// What the phone last sent the Watch, and so what's worth sending next. Kept between launches: iOS
/// starts the app afresh for many of a sync's wakes, and complication transfers have their own daily
/// budget (about 50).
struct RelayLedger: Codable, Equatable {
    /// The feed last put into the application context, the copy a Watch gets when it activates
    /// later. A complication transfer doesn't count: it leaves the context as it was.
    struct Context: Codable, Equatable {
        var generatedAt: Date, sample: Bool, empty: Bool
    }

    var context: Context?
    var colors: [Int] = []
    var transferredAt = Date.distantPast

    /// Whether the Watch would take `next`: it drops a feed that isn't newer, except one that takes
    /// over from sample data (stamped now) or says there's nothing left.
    func isNews(_ next: Context) -> Bool {
        guard let context, context.sample == next.sample, context.empty == next.empty else { return true }
        return !next.empty && FeedFreshness.isNewer(next.generatedAt, than: context.generatedAt)
    }

    /// Whether to spend a complication transfer: when a color changes, or half an hour has passed
    /// and there are enough left for the day's color changes.
    func wantsTransfer(_ colors: [Int], remaining: Int, now: Date) -> Bool {
        colors != self.colors ? remaining > 0 : remaining > 10 && now.timeIntervalSince(transferredAt) > 30 * 60
    }
}

#if canImport(WatchConnectivity) && os(iOS)
/// Hands the Watch a compact feed for its complications. The phone is woken by syncs far more
/// often than the watch.
@MainActor
public final class WatchRelay: NSObject, WCSessionDelegate {
    private static let key = "relay.sent", defaults = UserDefaults(suiteName: FeedFile.appGroup)
    private var ledger: RelayLedger { didSet { if ledger != oldValue { Self.defaults?.set(try? JSONEncoder().encode(ledger), forKey: Self.key) } } }
    /// The newest feed, sent when a session activates or a Watch app appears after it was built.
    private var latest: (feed: WidgetFeed, sample: Bool)?

    public override init() {
        ledger = Self.defaults?.data(forKey: Self.key).flatMap { try? JSONDecoder().decode(RelayLedger.self, from: $0) } ?? RelayLedger()
        super.init()
        guard WCSession.isSupported() else { return }
        WCSession.default.delegate = self
        WCSession.default.activate()
    }

    /// `sample` when the feed is sample data.
    public func send(_ feed: WidgetFeed, sample: Bool) {
        latest = (feed, sample)
        guard WCSession.isSupported() else { return }
        let session = WCSession.default, next = RelayLedger.Context(generatedAt: feed.generatedAt, sample: sample, empty: feed.providers.isEmpty)
        guard session.activationState == .activated, session.isPaired, session.isWatchAppInstalled, ledger.isNews(next),
              let data = try? SnapshotFile.encoder().encode(feed.compact) else { return }
        let colors = Look(feed).colors, message: [String: Any] = ["feed": data, "sample": sample]
        if session.isComplicationEnabled, ledger.wantsTransfer(colors, remaining: session.remainingComplicationUserInfoTransfers, now: Date()) {
            session.transferCurrentComplicationUserInfo(message)
            ledger.transferredAt = Date()
        } else if (try? session.updateApplicationContext(message)) != nil {
            ledger.context = next
        }
        ledger.colors = colors
    }

    /// A fresh activation or a new pairing may have a Watch with nothing yet: send it the newest feed whatever its stamp.
    private func resend() {
        ledger.context = nil
        if let latest { send(latest.feed, sample: latest.sample) }
    }

    nonisolated public func session(_ session: WCSession, activationDidCompleteWith state: WCSessionActivationState, error: Error?) {
        Task { @MainActor in self.resend() }
    }
    nonisolated public func sessionWatchStateDidChange(_ session: WCSession) {
        Task { @MainActor in self.resend() }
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
