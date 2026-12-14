import AppKit
import HeadroomKit

/// Past weeks (redesign §5): each renewal week as a little level meter of 8 cells, lit for the
/// share used, in the provider's tone. A week that ran out is rose; this week is dimmer with a
/// dashed outline, and its projection is outlined above it.
@MainActor
enum PastWeeksRenderer {
    static let sectionHeaderHeight: CGFloat = 30
    static let legendHeight: CGFloat = 48
    static let cells = 8

    static func drawSectionHeader(x: CGFloat, y: CGFloat, width: CGFloat, theme: Theme, ctx: CGContext) {
        Canvas(ctx, theme, x: x, y: y, w: width).sectionTitle("Past weeks", right: Text("used by each renewal", F.sf(11.5, 500), theme.muted))
    }

    /// Lit cells for a share used: rounded, at least one for any real use, all of them when it ran out.
    static func litCells(used: Double, ranOut: Bool, cells n: Int = cells) -> Int {
        if ranOut { return n }
        let u = min(max(used, 0), 1)
        return min(n, max(Int((u * Double(n)).rounded()), u >= 0.03 ? 1 : 0))
    }

    @discardableResult
    static func draw(_ m: PastWeeksModel, origin: CGPoint, width: CGFloat, theme: Theme, ctx: CGContext?, out: RenderOutput? = nil) -> CGFloat {
        Canvas.card(origin, width, provider: m.provider, theme: theme, ctx: ctx, out: out) { c in
            c.y += 13
            c.header(m)
            c.y += 20 + 12
            if m.collecting {
                c.collecting()
                c.y += 40 + 12
            } else {
                c.weeks(m)
                c.y += 84 + 6 + 12 + 12
            }
        }
    }

    static func drawLegend(x: CGFloat, y: CGFloat, width: CGFloat, theme: Theme, ctx: CGContext) {
        let c = Canvas(ctx, theme)
        let color = theme.isDark ? rgb(0xF4F4F6, 0.48) : rgb(0x1C1C1E, 0.5)
        var cx = x + 3, cy = y + 14 + 7
        func item(_ iconW: CGFloat, _ label: String, _ icon: (CGFloat, CGFloat) -> Void) {
            let t = Text(label, F.sf(11, 500), color)
            if cx + iconW + 5 + t.width > x + width - 3 { (cx, cy) = (x + 3, cy + 18) }
            icon(cx, cy)
            t.draw(x: cx + iconW + 5, capCenter: cy, in: ctx)
            cx += iconW + 5 + t.width + 12
        }
        item(6.8, "hit 5-hour limit") { c.pause(x: $0, mid: $1, color) }
        item(9, "early reset") { c.spark(x: $0, mid: $1) }
        item(12, "ran out (hours early)") { ctx.fill(rounded(CGRect(x: $0, y: $1 - 3, width: 12, height: 6), 2), theme.rose) }
        item(12, "projected") { c.projected(CGRect(x: $0, y: $1 - 3, width: 12, height: 6), 0.4) }
    }
}

private extension Canvas {
    /// The marker for a 5-hour limit hit.
    func pause(x: CGFloat, mid: CGFloat, _ color: NSColor) {
        if let ctx { Glyph.pause(in: CGRect(x: x, y: mid - 4, width: 6.8, height: 8), color: color, ctx: ctx) }
    }

    /// The marker for an early reset.
    func spark(x: CGFloat, mid: CGFloat) {
        if let ctx { Glyph.spark(in: CGRect(x: x, y: mid - 4.5, width: 9, height: 9), color: rgb(0x8CC2FF), ctx: ctx) }
    }

    /// The dashed outline of a cell that isn't used yet, just inside `cell`.
    func projected(_ cell: CGRect, _ ink: CGFloat) {
        ctx?.stroke(rounded(cell.insetBy(dx: 0.4, dy: 0.4), 1.8), t.ink.fade(ink), width: 0.8, dash: [2, 1.5])
    }

    /// The provider's tile and name, with the chips right-aligned: the leftmost ones give way when they don't fit
    /// beside the name.
    func header(_ m: PastWeeksModel) {
        guard let ctx else { return }
        BrandMark.drawTile(m.provider, in: CGRect(x: x, y: y, width: 20, height: 20), theme: t, ctx: ctx)
        let name = Text(m.provider.displayName, F.sf(14, 650), t.ink, kern: -0.07)
        name.draw(x: x + 20 + 8, capCenter: y + 10, in: ctx)
        var cx = right
        for chip in m.chips.reversed() {
            let label = Text(chip.text, F.tab(10.5, 600), t.ink)
            let cw = 7 + 5 + 5 + label.width + 7
            guard cx - cw >= x + 20 + 8 + name.width + 10 else { break }
            let r = CGRect(x: cx - cw, y: y + 10 - 9, width: cw, height: 18)
            ctx.fill(rounded(r, 7), t.chipFill)
            let dots: [PastWeeksModel.ChipDot: NSColor] = [.rose: t.rose, .azure: t.azure, .amber: t.amber, .muted: t.ink.fade(0.4)]
            if let color = dots[chip.color] {
                dot(x: r.minX + 7, mid: r.midY, d: 5, color)
            } else {
                Glyph.spark(in: CGRect(x: r.minX + 5.5, y: r.midY - 4, width: 8, height: 8), color: rgb(0x8CC2FF), ctx: ctx)
            }
            label.draw(x: r.minX + 7 + 5 + 5, capCenter: r.midY, in: ctx)
            cx = r.minX - 5
        }
    }

    func collecting() {
        guard let ctx else { return }
        let r = CGRect(x: x, y: y, width: w, height: 40)
        ctx.fill(rounded(r, 10), t.tileFill)
        Glyph.hourglass(in: CGRect(x: r.minX + 12, y: r.midY - 7, width: 9.8, height: 14), color: t.muted, ctx: ctx)
        Text("Collecting history", F.sf(12.5, 600), t.ink).draw(x: r.minX + 32, baseline: r.minY + 17, in: ctx)
        Text("Past weeks fill in from install. Two renewals needed.", F.sf(11, 400), t.muted).draw(x: r.minX + 32, baseline: r.minY + 31, in: ctx)
    }

    /// A column of cells per week under its "NOW" or "−3H", a divider where the plan changed, and under each week
    /// its markers: ‖ 5-hour hits, ✦ early resets.
    func weeks(_ m: PastWeeksModel) {
        let cells = PastWeeksRenderer.cells
        let dividers = m.planChange == nil ? 0 : 1
        let gap: CGFloat = 10
        let n = max(m.weeks.count, 1)
        let colW = (w - gap * CGFloat(n - 1 + dividers) - CGFloat(dividers)) / CGFloat(n)
        let colTop = y + 20, colH: CGFloat = 64
        let cellGap: CGFloat = 2
        let cellH = (colH - cellGap * CGFloat(cells - 1)) / CGFloat(cells)
        var x = x
        for (i, week) in m.weeks.enumerated() {
            let r = CGRect(x: x, y: colTop, width: colW, height: colH)
            out?.add(CGRect(x: r.minX, y: y, width: r.width, height: 84 + 18), tooltip: week.caption, action: .openWeek(m.provider, i))
            x += colW + gap
            let change = m.planChange.flatMap { $0.after == i ? $0 : nil }
            let lx = x - gap / 2 - 0.5 + 2
            if change != nil { x += 1 }
            guard let ctx else { continue }
            let ranOut = week.used >= 1 || week.ranOutHoursEarly != nil
            let lit = PastWeeksRenderer.litCells(used: week.used, ranOut: ranOut)
            let projected = week.isCurrent ? max(lit, PastWeeksRenderer.litCells(used: week.projected ?? week.used, ranOut: false)) : lit
            let litColor = ranOut ? t.rose : t.providerTone(m.provider, CGFloat(week.isCurrent ? ProviderTone.pastWeekCurrent : ProviderTone.pastWeek))
            for c in 0..<cells {
                let cell = CGRect(x: r.minX, y: r.maxY - CGFloat(c + 1) * cellH - CGFloat(c) * cellGap, width: r.width, height: cellH)
                ctx.fill(rounded(cell, 2), c < lit ? litColor : t.ink.fade(0.06))
                if c < lit ? week.isCurrent : c < projected { self.projected(cell, c < lit ? 0.6 : 0.32) }
            }
            if week.isCurrent {
                Text("NOW", F.sf(9, 700), t.muted, kern: 0.54).draw(x: r.midX + 0.27, baseline: colTop - 7, align: .center, in: ctx)
            } else if let early = week.ranOutHoursEarly {
                Text("−\(early)H", F.sf(9, 750), t.rose, kern: 0.54).draw(x: r.midX + 0.27, baseline: colTop - 7, align: .center, in: ctx)
            }
            if let change {
                ctx.fillLinear(CGPath(rect: CGRect(x: lx - 3, y: y, width: 1, height: 84), transform: nil),
                               [t.isDark ? white(0.4) : black(0.3), t.isDark ? white(0.05) : black(0.03)],
                               from: CGPoint(x: lx, y: y), to: CGPoint(x: lx, y: y + 84))
                Text(change.pill, F.sf(8.5, 700), t.ink.fade(0.6), kern: 0.68).draw(x: lx + 2, baseline: y + 7, in: ctx)
            }
            let mid = colTop + colH + 6 + 6
            let count = week.sessionHits > 1 ? Text("\(week.sessionHits)", F.sf(9, 650), t.muted) : nil
            let hits: CGFloat = week.sessionHits > 0 ? 6.8 + (count.map { $0.width + 2 } ?? 0) : 0
            let resets: CGFloat = week.earlyResets > 0 ? 9 : 0
            var px = r.midX - (hits + resets + (hits > 0 && resets > 0 ? 2 : 0)) / 2
            if hits > 0 {
                pause(x: px, mid: mid, t.muted)
                count?.draw(x: px + 6.8 + 2, capCenter: mid, in: ctx)
                px += hits + 2
            }
            if resets > 0 { spark(x: px, mid: mid) }
        }
    }
}
