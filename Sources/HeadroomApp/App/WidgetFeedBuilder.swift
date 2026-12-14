import Foundation
import HeadroomCore
import HeadroomKit
import WidgetKit

extension WidgetFeedBuilder {
    func build(model: AppModel) -> WidgetFeed {
        build(model.paceInputs(), presenter: model.presenter(now: now), buckets: model.buckets, outages: model.majorOutages)
    }

    /// The feed with each provider's last 24 hours read from the bucket store.
    func build(_ inputs: [PaceInput], presenter: Presenter, buckets: UsageBuckets, outages: [Provider: String] = [:]) -> WidgetFeed {
        build(inputs, presenter: presenter, hourly: { input in
            input.provider == .gemini ? [] : buckets.series(input.provider, edges: hourEdges).map { HourTotal(tokens: $0.tokens.total, dollars: $0.dollars) }
        }, outages: outages)
    }
}

/// Keeps `widgets.json` current and asks WidgetKit to redraw, sparingly: WidgetKit budgets
/// reloads, so small moves wait a few minutes while a change of color goes out at once.
@MainActor
final class WidgetPublisher {
    private var lastBody: Data?
    private var lastLook: [Int]?
    private var lastReload = Date.distantPast
    private var pending: DispatchWorkItem?

    func update(_ feed: WidgetFeed) {
        var body = feed
        body.generatedAt = .distantPast
        guard let encoded = try? SnapshotFile.encoder().encode(body), encoded != lastBody else { return }
        lastBody = encoded
        try? writeAtomically(SnapshotFile.encoder().encode(feed), to: WidgetFeed.url, as: "widgets", mode: 0o644)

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
