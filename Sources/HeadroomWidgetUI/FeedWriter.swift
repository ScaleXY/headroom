import Foundation
import HeadroomKit
import WidgetKit

/// Keeps `feed.json` current for this device's widgets and complications, and asks WidgetKit to
/// redraw sparingly: it budgets background reloads (40 to 70 a day for a widget that's looked at
/// often), so only the kinds whose content changed reload, a change of color at once and anything
/// else at most every five minutes (the Mac's `WidgetPublisher` rules).
@MainActor
public final class FeedWriter {
    /// Every widget and complication kind the app's extensions offer.
    #if os(watchOS)
    private let kinds = ComplicationKind.allCases.map(\.kind)
    #else
    private let kinds = HeadroomWidgetKind.allCases.map(\.kind) + ComplicationKind.allCases.map(\.kind)
    #endif
    private let url: URL?, defaults: UserDefaults?, reload: (String) -> Void
    private var last: Data?
    private var drawn: WidgetReloads { didSet { if drawn != oldValue { defaults?.set(try? JSONEncoder().encode(drawn), forKey: Self.key) } } }
    private var pending: [String: DispatchWorkItem] = [:]
    private static let key = "widgets.drawn"

    /// The parameters are for tests: the App Group, and WidgetKit, otherwise.
    public init(url: URL? = FeedFile.url, defaults: UserDefaults? = UserDefaults(suiteName: FeedFile.appGroup),
                reload: @escaping (String) -> Void = { WidgetCenter.shared.reloadTimelines(ofKind: $0) }) {
        self.url = url; self.defaults = defaults; self.reload = reload
        drawn = defaults?.data(forKey: Self.key).flatMap { try? JSONDecoder().decode(WidgetReloads.self, from: $0) } ?? WidgetReloads()
    }

    /// Leaves `feed` for the widgets. In the `foreground` reloads are free; in the background they spend the daily budget.
    public func write(_ feed: WidgetFeed, foreground: Bool, now: Date = Date()) {
        guard FeedFile.write(feed, to: url, previous: &last) else { return }
        for kind in kinds {
            #if os(watchOS)
            let look = Look(feed)
            #else
            let look = kind == HeadroomWidgetKind.activity.kind ? Look(activity: feed) : Look(feed)
            #endif
            let next = WidgetReloads.Drawn(look: look, at: now, heard: feed.generatedAt)
            guard let wait = drawn.wait(kind, for: next, free: foreground) else {
                // Back to what's on screen: nothing left to catch up on.
                pending.removeValue(forKey: kind)?.cancel()
                continue
            }
            if wait <= 0 {
                draw(kind, next)
            } else {
                // Late but the newest: a wait already under way is replaced by one ending at the same moment.
                pending.removeValue(forKey: kind)?.cancel()
                let work = DispatchWorkItem { [weak self] in
                    var late = next
                    late.at = Date()
                    self?.draw(kind, late)
                }
                pending[kind] = work
                DispatchQueue.main.asyncAfter(deadline: .now() + wait, execute: work)
            }
        }
    }

    private func draw(_ kind: String, _ next: WidgetReloads.Drawn) {
        pending.removeValue(forKey: kind)?.cancel()
        drawn.kinds[kind] = next
        reload(kind)
    }
}

/// What each kind of widget was last asked to draw. Kept between launches: iOS starts the app
/// afresh for many of a sync's wakes, and a writer that remembered nothing would reload every
/// widget each time and have no budget left when a color changes.
struct WidgetReloads: Codable, Equatable {
    struct Drawn: Codable, Equatable {
        var look: Look
        var at: Date
        /// When the Macs were last heard from, as the widget says it.
        var heard: Date
    }

    var kinds: [String: Drawn] = [:]

    /// Seconds until `kind` may reload to show `next`; nil when it already shows it.
    func wait(_ kind: String, for next: Drawn, free: Bool) -> TimeInterval? {
        guard let old = kinds[kind] else { return 0 }
        if old.look == next.look {
            // Nothing moved, but the widget is about to call the Macs quiet (or has) and they aren't.
            let quiet = next.at.timeIntervalSince(old.heard) > WidgetFeed.staleAfter - 300
            return quiet && next.heard.timeIntervalSince(old.heard) > 60 ? 0 : nil
        }
        return free || old.look.colors != next.look.colors ? 0 : max(0, 300 - next.at.timeIntervalSince(old.at))
    }
}

/// What a feed's widgets visibly show, coarsely: states and levels, then whole percents and burns.
public struct Look: Codable, Equatable {
    public var colors: [Int] = []
    var figures: [Int] = []

    public init(_ feed: WidgetFeed) {
        for p in feed.providers {
            let burns = [p.week?.burn.ratio, p.session?.burn.ratio]
            colors += [p.week?.state.rawValue ?? -1, p.session?.level.rawValue ?? -1, p.blockedUntil == nil ? 0 : 1, p.fault == nil ? 0 : 1]
            colors += burns.map { BurnGauge.state($0 ?? 0).rawValue }
            figures += [p.week?.left, p.session?.left].map { Int((($0 ?? 0) * 100).rounded()) }
            figures += burns.map { $0.map { $0.isFinite ? Int(($0 * 10).rounded()) : 999 } ?? -1 }
        }
    }

    /// Tokens and cost, no colors: nothing in an activity kind is urgent.
    init(activity feed: WidgetFeed) {
        figures = feed.providers.flatMap { [Int($0.tokens24h / 10_000), Int($0.cost24hUSD)] }
    }
}
