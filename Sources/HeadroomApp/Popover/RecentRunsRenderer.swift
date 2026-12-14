import AppKit
import HeadroomKit

/// "Recent runs" at the end of the Activity tab: the last two weeks of finished runs, one line
/// each (outcome, title, when, how long, what it cost), with the totals in the header.
@MainActor
enum RecentRunsRenderer {
    static let sectionHeaderHeight: CGFloat = 30
    static let rowHeight: CGFloat = 38

    static func drawSectionHeader(_ m: RecentRunsModel, x: CGFloat, y: CGFloat, width: CGFloat, theme t: Theme, ctx: CGContext) {
        Canvas(ctx, t, x: x, y: y, w: width).sectionTitle(RecentRunsModel.title, right: Text(m.summary, F.tab(11.5, 500), t.muted))
    }

    /// The list in one card. Returns its height.
    @discardableResult
    static func draw(_ m: RecentRunsModel, origin: CGPoint, width: CGFloat, theme t: Theme, ctx: CGContext?, out: RenderOutput? = nil) -> CGFloat {
        Canvas.card(origin, width, provider: nil, theme: t, ctx: ctx, out: out) { c in
            c.y += 6
            for (i, r) in m.rows.enumerated() {
                let top = c.y, mid = top + rowHeight / 2
                c.y += rowHeight
                defer { c.out?.add(CGRect(x: origin.x, y: top, width: width, height: rowHeight), tooltip: "\(r.title): \(r.outcome), took \(r.duration)") }
                guard let ctx = c.ctx else { continue }
                if i > 0 { ctx.fill(CGRect(x: c.x + 22, y: top, width: c.w - 22, height: 0.5), t.separator) }
                let tone = t.run(r.tone, glyph: r.glyph)
                // The outcome in a soft disc, so a column of them reads at a glance.
                ctx.fill(circle(CGPoint(x: c.x + 8, y: mid), 8), tone.fade(r.tone.calm ? 0.08 : 0.14))
                c.glyph(r.glyph, r.glyph == .done ? t.ink.fade(0.7) : tone, center: CGPoint(x: c.x + 8, y: mid), size: 9)
                // Right: cost over duration, figures aligned.
                let cost = r.cost.map { Text($0, F.tab(12.5, 650), t.ink) }
                let duration = Text(r.duration, F.tab(11, 500), t.muted)
                cost?.draw(x: c.right, capCenter: mid - 7, align: .right, in: ctx)
                duration.draw(x: c.right, capCenter: cost == nil ? mid : mid + 8, align: .right, in: ctx)
                let tx = c.x + 26, room = c.right - max(cost?.width ?? 0, duration.width) - 12 - tx
                Text(r.title, F.sf(12.5, 600), t.ink, kern: -0.05, fit: room).draw(x: tx, capCenter: mid - 7, in: ctx)
                Text(r.glyph == .done ? r.when : r.when + " · " + r.outcome.lowercased(), F.sf(11, 500), t.muted, fit: room).draw(x: tx,
                    capCenter: mid + 8, in: ctx)
            }
            if m.more > 0 {
                c.ctx?.fill(CGRect(x: c.x, y: c.y, width: c.w, height: 0.5), t.separator)
                c.text("+ \(m.more) more in the last two weeks", F.sf(11.5, 500), t.muted, x: c.x + 26, mid: c.y + 13)
                c.y += 26
            }
            c.y += 6
        }
    }
}
