import AppKit
import HeadroomKit

extension Canvas {
    /// "Recent runs" at the end of the Activity tab: the last two weeks of finished runs, one line
    /// each (outcome, title, when, how long, what it cost), with the totals in the header.
    func recentRuns(_ m: RecentRunsModel) {
        sectionTitle(RecentRunsModel.title, right: m.summary, F.tab(11.5, 500))
        card(nil) {
            y += 6
            for (i, r) in m.rows.enumerated() {
                let row = take(38), up = row.midY - 7, down = row.midY + 8, done = r.glyph == .done, tone = t.run(r.tone, glyph: r.glyph)
                out?.add(row.insetBy(dx: -14, dy: 0), tooltip: "\(r.title): \(r.outcome), took \(r.duration)")
                if i > 0 { ctx?.fill(row.part(22, height: 0.5), t.separator) }
                // The outcome in a soft disc, so a column of them reads at a glance.
                ctx?.fill(circle(CGPoint(x: x + 8, y: row.midY), 8), tone.fade(r.tone.calm ? 0.08 : 0.14))
                glyph(r.glyph, done ? t.ink.fade(0.7) : tone, x: x + 8, mid: row.midY, size: 9)
                // Right: cost over duration, figures aligned.
                var edge = right, under = right
                trailing(r.cost.map { Text($0, F.tab(12.5, 650), t.ink) }, &edge, mid: up, gap: 12)
                trailing(Text(r.duration, F.tab(11, 500), t.muted), &under, mid: r.cost == nil ? row.midY : down, gap: 12)
                let room = min(edge, under) - x - 26
                text(r.title, F.sf(12.5, 600), x: x + 26, mid: up, kern: -0.05, fit: room)
                text(done ? r.when : r.when + " · " + r.outcome.lowercased(), F.sf(11, 500), t.muted, x: x + 26, mid: down, fit: room)
            }
            if m.more > 0 {
                let row = take(26)
                ctx?.fill(row.part(height: 0.5), t.separator)
                text("+ \(m.more) more in the last two weeks", F.sf(11.5, 500), t.muted, x: x + 26, mid: row.midY)
            }
            y += 6
        }
    }
}
