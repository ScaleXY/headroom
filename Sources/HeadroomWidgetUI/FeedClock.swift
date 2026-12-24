import Foundation
import HeadroomKit

// What a feed says once its moment has passed. The app writes it when it hears from a Mac; widgets,
// complications and the Watch may draw it hours later, with resets behind it.

extension WidgetFeed {
    /// The Macs count as quiet this long after the last word from them.
    public static let staleAfter: TimeInterval = 20 * 60

    /// When this account's Macs were last heard from.
    public func heard(_ p: WidgetProvider) -> Date { p.heardAt ?? generatedAt }

    /// The feed as it stands at `date` with no newer word: a 5-hour session past its reset is ready
    /// again, a renewed week is whole, and a block that ended is over.
    public func asOf(_ date: Date) -> WidgetFeed {
        var out = self
        out.providers = providers.map { $0.asOf(date) }
        return out
    }

    /// When what's drawn from this feed changes by itself after `now`: a reset, a forecast run-out, going stale.
    public func turns(after now: Date) -> Set<Date> {
        let dates = [generatedAt + Self.staleAfter] + providers.flatMap { p in
            [p.heardAt.map { $0 + Self.staleAfter }, p.session?.resetsAt, p.session?.runsOutAt, p.week?.resetsAt, p.blockedUntil].compactMap { $0 }
                + (p.limits ?? []).compactMap(\.resetsAt)
        }
        return Set(dates.filter { $0 > now })
    }

    /// The moments a widget's timeline draws: every two minutes until it asks for the next one half
    /// an hour on, then hourly for half a day, in case WidgetKit is slow to ask, with every turn in between.
    public func moments(from now: Date) -> [Date] {
        let next = now + Self.timelineLength
        let steps = Array(stride(from: now, to: next, by: 120)) + stride(from: next, to: now + 12 * 3600, by: 3600)
        return turns(after: now).filter { $0 < now + 8 * 86400 }.union(steps).sorted()
    }

    /// How long until a widget asks for a new timeline.
    public static let timelineLength: TimeInterval = 30 * 60
}

extension WidgetProvider {
    fileprivate func asOf(_ date: Date) -> WidgetProvider {
        var p = self
        if let until = blockedUntil, until <= date { p.blockedUntil = nil }
        if let s = session, let resetsAt = s.resetsAt, resetsAt <= date {
            p.session = WidgetSession(used: 0, resetsAt: nil, startedAt: nil, level: .normal, outlook: .idle, runsOutAt: nil, leftAtReset: nil,
                                      burn: WidgetBurn(perHour: 0, averagePerHour: nil, lastingPerHour: 1), chart: s.chart?.settled)
        }
        if let w = week, w.resetsAt <= date {
            let length = (w.monthly == true ? 30.0 : 7) * 86400
            let next = w.resetsAt + ((date.timeIntervalSince(w.resetsAt) / length).rounded(.down) + 1) * length
            p.week = WidgetWeek(caption: w.caption, left: 1, state: .plenty, multiple: nil, cells: PacingEngine.cells(remaining: 1), caret: nil,
                                resetsAt: next, hourglass: false, verdictTitle: PacingState.plenty.title,
                                verdict: "Renewed since your Mac last synced.",
                                burn: WidgetBurn(perHour: 0, averagePerHour: nil, lastingPerHour: 1 / (next.timeIntervalSince(date) / 3600)),
                                chart: nil, scope: w.scope, monthly: w.monthly)
            p.weekCostUSD = nil
        }
        return p
    }
}

extension WidgetChart {
    /// The line as far as it got, with no forecast after it.
    fileprivate var settled: WidgetChart {
        var c = self
        (c.endT, c.endRemaining, c.runsOut) = (nowT, 1 - (points.last?.u ?? 0), false)
        return c
    }
}
