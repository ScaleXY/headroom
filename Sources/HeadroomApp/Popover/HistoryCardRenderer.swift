import AppKit
import HeadroomKit

/// History view (PLAN §7): one week's glide path in the brand color, "Week to Sep 30 · 66% used".
@MainActor
enum HistoryCardRenderer {
    /// "Ran out 1 hour early", "Ran out", or "34% renewed unused".
    static func outcome(_ r: WeekRecord) -> String {
        guard r.ranOut else { return "\(Int(((1 - r.finalUsed) * 100).rounded()))% renewed unused" }
        return r.hoursEarly.map { "Ran out \($0) hour\($0 == 1 ? "" : "s") early" } ?? "Ran out"
    }

    static func draw(provider: Provider, record: WeekRecord?, origin: CGPoint, width: CGFloat, theme: Theme, ctx: CGContext?,
                     calendar: Calendar = Display.calendar, locale: Locale = Display.locale) -> CGFloat {
        Canvas.card(origin, width, provider: provider, theme: theme, ctx: ctx, out: nil) { c in
            c.y += 13
            c.providerTitle(provider)
            guard let r = record else {
                c.text("This week is still running — see the Limits tab.", F.sf(12.5), theme.muted, x: c.x, baseline: c.y + 60)
                // As tall as a week's card.
                c.y += 28 + 14 + GlideChartRenderer.height(width: c.w) + 12 + 38 * 2 + 12
                return
            }
            let title = "Week to \(TimeFormat.monthDay(r.scheduledEnd, calendar: calendar, locale: locale)) · \(Int((r.finalUsed * 100).rounded()))% used"
            c.text(title, F.tab(12.5, 600), theme.muted, x: c.right, mid: c.y + 14, .right)
            c.y += 28 + 14
            let hours = max(r.scheduledEnd.timeIntervalSince(r.start) / 3600, 1), end = min(r.end.timeIntervalSince(r.start) / 3600, hours)
            var points = r.samples.map { GlideModel.Point(t: $0.time.timeIntervalSince(r.start) / 3600, used: $0.used) }
            if points.first.map({ $0.t > 0.5 }) ?? true { points.insert(.init(t: 0, used: 0), at: 0) }
            c.glide(GlideModel(hours: hours, windowStart: r.start, nowT: end, points: points, projectionEnd: (end, max(0, 1 - r.finalUsed)),
                               runsOut: false, endLabel: nil, state: .onPace, brandLine: provider), calendar: calendar, locale: locale)
            c.detailRows([
                DetailRowModel(icon: .ring(used: min(r.finalUsed, 1), level: r.ranOut ? .rose : .normal), label: "Outcome", value: outcome(r),
                               suffix: r.earlyReset ? "reset early" : nil),
                DetailRowModel(icon: .hourglass(highlight: false), label: "5-hour limit hits", value: "\(r.sessionHits)", suffix: r.plan),
            ])
            c.y += 12
        }
    }
}
