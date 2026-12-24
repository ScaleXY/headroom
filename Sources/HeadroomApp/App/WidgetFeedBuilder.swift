import Foundation
import HeadroomCore
import HeadroomKit
import WidgetKit

extension Presenter {
    /// The widgets' feed, with each provider's last 24 hours read from the bucket store.
    func feed(_ inputs: [PaceInput], buckets: UsageBuckets, outages: [Provider: String] = [:]) -> WidgetFeed {
        WidgetFeed(generatedAt: now, providers: inputs.map { input in
            let hours = input.provider == .gemini ? [] : buckets.series(input.provider, edges: hourEdges)
            return widget(input, hours: hours.map { HourTotal(tokens: $0.tokens.total, dollars: $0.dollars) }, outage: outages[input.provider])
        })
    }
}

/// Keeps `widgets.json` current and asks WidgetKit to redraw, sparingly: WidgetKit budgets
/// reloads, so small moves wait a few minutes while a change of color goes out at once.
@MainActor
final class WidgetPublisher {
    private var file = FeedOutlet<WidgetFeed>(WidgetFeed.url, stamp: \.generatedAt)
    private var lastLook: [Int]?
    private var lastReload = Date.distantPast
    private var pending: DispatchWorkItem?

    func update(_ feed: WidgetFeed) {
        guard (try? file.write(feed)) != false else { return }
        let look = Self.look(feed), wait = 300 - Date().timeIntervalSince(lastReload)
        if look != lastLook || wait <= 0 {
            reload()
        } else if pending == nil {
            let work = DispatchWorkItem { [weak self] in self?.reload() }
            pending = work
            DispatchQueue.main.asyncAfter(deadline: .now() + wait, execute: work)
        }
        lastLook = look
    }

    private func reload() {
        pending?.cancel()
        pending = nil
        lastReload = Date()
        WidgetCenter.shared.reloadAllTimelines()
    }

    /// The states, levels and needle colors a widget shows: a change in one can't wait.
    private static func look(_ feed: WidgetFeed) -> [Int] {
        feed.providers.flatMap { p in
            [p.week?.state.rawValue ?? -1, p.session?.level.rawValue ?? -1, p.blockedUntil == nil ? 0 : 1, p.fault == nil ? 0 : 1,
             BurnGauge.state(p.week?.burn.ratio ?? 0).rawValue, BurnGauge.state(p.session?.burn.ratio ?? 0).rawValue]
        }
    }
}
