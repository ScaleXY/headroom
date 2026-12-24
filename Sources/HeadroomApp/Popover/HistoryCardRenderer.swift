import AppKit
import HeadroomKit

extension Canvas {
    /// History view (PLAN §7): one week's glide path in the brand color, "Week to Sep 30 · 66% used".
    func historyCard(_ provider: Provider, _ record: WeekRecord?) {
        card(provider) {
            y += 13
            providerTitle(provider)
            guard let record else {
                text("This week is still running — see the Limits tab.", F.sf(12.5), t.muted, x: x, baseline: y + 60)
                // As tall as a week's card.
                y += 28 + 14 + GlideChartRenderer.height(width: w) + 12 + 38 * 2 + 12
                return
            }
            let week = Presenter(now: record.end).pastWeek(record, provider)
            text(week.title, F.tab(12.5, 600), t.muted, x: right, mid: y + 14, .right)
            y += 28 + 14
            glide(week.glide)
            detailRows(week.rows)
            y += 12
        }
    }
}
