import Foundation
import HeadroomKit
import HeadroomWidgetUI
import WidgetKit

/// Keeps `feed.json` current for the widget extension and asks WidgetKit to redraw sparingly:
/// WidgetKit budgets background reloads, so only the kinds whose content changed reload, a change
/// of color at once and anything else at most every five minutes (the Mac's `WidgetPublisher` rules).
@MainActor
public final class FeedWriter {
    private var outbox = FeedOutbox()
    private var looks: [String: Look] = [:]
    private var reloaded: [String: Date] = [:]
    private var pending: [String: DispatchWorkItem] = [:]

    public init() {}

    public func write(_ feed: WidgetFeed, foreground: Bool) {
        guard outbox.write(feed).new else { return }
        let look = Look(feed)
        // Tokens and cost, no colors: nothing in an activity kind is urgent.
        let activity = Look(figures: feed.providers.flatMap { [Int($0.tokens24h / 10_000), Int($0.cost24hUSD)] })
        // Every widget and complication kind the app's extensions offer.
        for kind in HeadroomWidgetKind.allCases.map(\.kind) + ComplicationKind.allCases.map(\.kind) {
            let new = kind == HeadroomWidgetKind.activity.kind ? activity : look, old = looks.updateValue(new, forKey: kind)
            guard old != new else { continue }
            let wait = 300 - Date().timeIntervalSince(reloaded[kind] ?? .distantPast)
            // In the foreground reloads are free; in the background they spend the daily budget.
            if foreground || old?.colors != new.colors || wait <= 0 {
                reload(kind)
            } else if pending[kind] == nil {
                let work = DispatchWorkItem { [weak self] in self?.reload(kind) }
                pending[kind] = work
                DispatchQueue.main.asyncAfter(deadline: .now() + wait, execute: work)
            }
        }
    }

    private func reload(_ kind: String) {
        pending.removeValue(forKey: kind)?.cancel()
        reloaded[kind] = Date()
        WidgetCenter.shared.reloadTimelines(ofKind: kind)
    }
}

/// What a feed's widgets visibly show, coarsely: states and levels, then whole percents and burns.
struct Look: Equatable {
    var colors: [Int] = [], figures: [Int] = []
}

extension Look {
    init(_ feed: WidgetFeed) {
        for p in feed.providers {
            let burns = [p.week?.burn.ratio, p.session?.burn.ratio]
            colors += [p.week?.state.rawValue ?? -1, p.session?.level.rawValue ?? -1, p.blockedUntil == nil ? 0 : 1, p.fault == nil ? 0 : 1]
            colors += burns.map { BurnGauge.state($0 ?? 0).rawValue }
            figures += [p.week?.left, p.session?.left].map { Int((($0 ?? 0) * 100).rounded()) }
            figures += burns.map { $0.map { $0.isFinite ? Int(($0 * 10).rounded()) : 999 } ?? -1 }
        }
    }
}
