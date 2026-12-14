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
            let glideH = GlideChartRenderer.height(width: c.w)
            let top = c.y + 13
            c.y += 13 + 28 + 14 + glideH + 12 + 38 * 2 + 12
            guard let ctx = c.ctx else { return }
            BrandMark.drawTile(provider, in: CGRect(x: c.x, y: top, width: 28, height: 28), theme: theme, ctx: ctx)
            c.text(provider.displayName, F.sf(15, 650), theme.ink, kern: -0.075, x: c.x + 37, mid: top + 14)
            guard let r = record else {
                c.text("This week is still running — see the Limits tab.", F.sf(12.5), theme.muted, x: c.x, baseline: top + 60)
                return
            }
            let title = "Week to \(TimeFormat.monthDay(r.scheduledEnd, calendar: calendar, locale: locale)) · \(Int((r.finalUsed * 100).rounded()))% used"
            c.text(title, F.tab(12.5, 600), theme.muted, x: c.right, mid: top + 14, align: .right)
            let hours = max(r.scheduledEnd.timeIntervalSince(r.start) / 3600, 1)
            var points = r.samples.map { GlideModel.Point(t: $0.time.timeIntervalSince(r.start) / 3600, used: $0.used) }
            if points.first.map({ $0.t > 0.5 }) ?? true { points.insert(.init(t: 0, used: 0), at: 0) }
            let endT = r.end.timeIntervalSince(r.start) / 3600
            let glide = GlideModel(hours: hours, windowStart: r.start, nowT: min(endT, hours), points: points,
                                   projectionEnd: (min(endT, hours), max(0, 1 - r.finalUsed)), runsOut: false, endLabel: nil,
                                   state: .onPace, brandLine: provider)
            GlideChartRenderer.draw(glide, rect: CGRect(x: c.x, y: top + 28 + 14, width: c.w, height: glideH), theme: theme, ctx: ctx,
                calendar: calendar, locale: locale)
            let rows = Canvas(ctx, theme, x: c.x, y: top + 28 + 14 + glideH + 12, w: c.w)
            rows.detailRows([
                DetailRowModel(icon: .ring(used: min(r.finalUsed, 1), level: r.ranOut ? .rose : .normal), label: "Outcome", value: outcome(r),
                               suffix: r.earlyReset ? "reset early" : nil),
                DetailRowModel(icon: .hourglass(highlight: false), label: "5-hour limit hits", value: "\(r.sessionHits)", suffix: r.plan),
            ])
        }
    }
}
