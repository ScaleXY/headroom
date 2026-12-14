import AppKit
import HeadroomKit

/// Past weeks (redesign §5): each renewal week as a little level meter of 8 cells, lit for the
/// share used, in the provider's tone. A week that ran out is rose; this week is dimmer with a
/// dashed outline, and its projection is outlined above it.
extension Canvas {
    /// The section: its title, a card per provider, and a legend once there are weeks to read.
    func pastWeeks(_ weeks: [PastWeeksModel]) {
        sectionTitle("Past weeks", right: "used by each renewal", F.sf(11.5, 500))
        column(weeks, \.provider) { m in
            card(m.provider) {
                y += 13
                header(m)
                if m.collecting { collecting() } else { columns(m) }
                y += 12
            }
        }
        if weeks.contains(where: { !$0.collecting }) { legend() }
    }

    private func legend() {
        let r = take(48), color = t.hex(0xF4F4F6, 0x1C1C1E).alpha(t.isDark ? 0.48 : 0.5)
        var left = x + 3, mid = r.minY + 21
        func item(_ width: CGFloat, _ label: String, _ icon: (CGRect) -> Void) {
            let label = Text(label, F.sf(11, 500), color), step = width + 5 + label.width
            if left + step > right - 3 { (left, mid) = (x + 3, mid + 18) }
            icon(CGRect(left, mid - 3, width, 6))
            draw(label, x: left + width + 5, mid: mid)
            left += step + 12
        }
        item(6.8, "hit 5-hour limit") { pause(color, in: $0.insetBy(dx: 0, dy: -1)) }
        item(9, "early reset") { spark($0.insetBy(dx: 0, dy: -1.5)) }
        item(12, "ran out (hours early)") { ctx?.fill(rounded($0, 2), t.rose) }
        item(12, "projected") { projected($0, 0.4) }
    }

    /// The marker for an early reset.
    private func spark(_ rect: CGRect) { glyph(.spark, rgb(0x8CC2FF), in: rect) }

    /// The dashed outline of a cell that isn't used yet, just inside `cell`.
    private func projected(_ cell: CGRect, _ ink: CGFloat) {
        ctx?.stroke(rounded(cell.insetBy(dx: 0.4, dy: 0.4), 1.8), t.ink.fade(ink), width: 0.8, dash: [2, 1.5])
    }

    /// The provider's tile and name, with the chips right-aligned: the leftmost ones give way when they don't fit
    /// beside the name. 12 pt under it.
    private func header(_ m: PastWeeksModel) {
        let r = take(20), name = Text(m.provider.displayName, F.sf(14, 650), t.ink, kern: -0.07)
        tile(m.provider, in: r.part(width: 20))
        draw(name, x: x + 28, mid: r.midY)
        let dots: [PastWeeksModel.ChipDot: NSColor] = [.rose: t.rose, .azure: t.azure, .amber: t.amber, .muted: t.ink.fade(0.4)]
        var edge = right
        for chip in m.chips.reversed() {
            let label = Text(chip.text, F.tab(10.5, 600), t.ink), width = label.width + 24, box = CGRect(edge - width, r.midY - 9, width, 18)
            guard box.minX >= x + 38 + name.width else { break }
            ctx?.fill(rounded(box, 7), t.chipFill)
            if let color = dots[chip.color] { dot(x: box.minX + 7, mid: r.midY, d: 5, color) } else { spark(CGRect(box.minX + 5.5, r.midY - 4, 8, 8)) }
            draw(label, x: box.minX + 17, mid: r.midY)
            edge = box.minX - 5
        }
        y += 12
    }

    private func collecting() {
        let r = take(40)
        ctx?.fill(rounded(r, 10), t.tileFill)
        glyph(.hourglass, t.muted, in: CGRect(x + 12, r.midY - 7, 9.8, 14))
        text("Collecting history", F.sf(12.5, 600), x: x + 32, baseline: r.minY + 17)
        text("Past weeks fill in from install. Two renewals needed.", F.sf(11, 400), t.muted, x: x + 32, baseline: r.minY + 31)
    }

    /// A column of cells per week under its "NOW" or "−3H", a divider where the plan changed, and under each week
    /// its markers: ‖ 5-hour hits, ✦ early resets.
    private func columns(_ m: PastWeeksModel) {
        let area = take(84), marks = take(12, gap: 6).midY, divider: CGFloat = m.planChange == nil ? 0 : 1, n = CGFloat(max(m.weeks.count, 1))
        let width = (w - 10 * (n - 1 + divider) - divider) / n
        var left = x
        for (i, week) in m.weeks.enumerated() {
            let r = CGRect(left, area.minY + 20, width, 64), ranOut = week.used >= 1 || week.ranOutHoursEarly != nil
            out?.add(CGRect(left, area.minY, width, 102), tooltip: week.caption, action: .openWeek(m.provider, i))
            left += width + 10
            if let change = m.planChange, change.after == i {
                let line = CGRect(left - 6.5, area.minY, 1, 84)
                ctx?.fillVertical(rectangle(line), t.tint(0.4, 0.3), t.tint(0.05, 0.03))
                text(change.pill, F.sf(8.5, 700), t.ink.fade(0.6), x: left - 1.5, baseline: area.minY + 7, kern: 0.68)
                left += 1
            }
            /// Lit cells for a share used: rounded, at least one for any real use, all of them when it ran out.
            func cells(_ used: Double, ranOut: Bool) -> Int { ranOut ? 8 : max(Int((min(max(used, 0), 1) * 8).rounded()), used >= 0.03 ? 1 : 0) }
            let lit = cells(week.used, ranOut: ranOut), ahead = week.isCurrent ? cells(week.projected ?? week.used, ranOut: false) : lit
            let color = ranOut ? t.rose : t.providerTone(m.provider, week.isCurrent ? ProviderTone.pastWeekCurrent : ProviderTone.pastWeek)
            for c in 0..<8 {
                let cell = CGRect(r.minX, r.maxY - CGFloat(c) * 8.25 - 6.25, width, 6.25)
                ctx?.fill(rounded(cell, 2), c < lit ? color : t.ink.fade(0.06))
                if c < lit ? week.isCurrent : c < ahead { projected(cell, c < lit ? 0.6 : 0.32) }
            }
            let early = week.ranOutHoursEarly.map { "−\($0)H" }
            text(week.isCurrent ? "NOW" : early, F.sf(9, week.isCurrent ? 700 : 750), week.isCurrent ? t.muted : t.rose, x: r.midX + 0.27,
                 baseline: r.minY - 7, .center, kern: 0.54)
            // The week's markers, centered as one.
            let count = Text(week.sessionHits > 1 ? "\(week.sessionHits)" : "", F.sf(9, 650), t.muted), hit = week.sessionHits > 0, reset = week.earlyResets > 0
            let hits = hit ? 6.8 + (week.sessionHits > 1 ? count.width + 2 : 0) : 0
            let mark = r.midX - (hits + (reset ? 9 : 0) + (hit && reset ? 2 : 0)) / 2
            if hit { pause(t.muted, in: CGRect(mark, marks - 4, 6.8, 8)) }
            draw(count, x: mark + 8.8, mid: marks)
            if reset { spark(CGRect(mark + (hit ? hits + 2 : 0), marks - 4.5, 9, 9)) }
        }
    }
}
