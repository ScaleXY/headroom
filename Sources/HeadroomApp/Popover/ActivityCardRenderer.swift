import AppKit
import HeadroomKit

/// Activity card (redesign §5): the provider's cost leads the header with its tokens under the
/// name, the chart in the provider's tone ramp, one composition bar with a three-column key, and
/// the breakdown by model.
@MainActor
enum ActivityCardRenderer {
    @discardableResult
    static func draw(_ m: ActivityCardModel, mode: ActivityMode, breakdown: BreakdownKind, origin: CGPoint, width: CGFloat, theme: Theme, ctx: CGContext?,
                     out: RenderOutput? = nil) -> CGFloat {
        Canvas.card(origin, width, provider: m.provider, theme: theme, ctx: ctx, out: out) { c in
            c.y += 13
            c.header(m, mode: mode)
            c.y += 34 + 10
            c.bars(m, mode: mode)
            c.y += 10
            c.composition(m.composition(mode), m.provider)
            c.y += 10
            c.breakdown(m, breakdown)
            c.y += 12 - 2
        }
    }
}

private extension Canvas {
    /// The provider's tone for a token class (26 / 62 / 100%).
    private func color(_ part: TokenPart, _ p: Provider) -> NSColor { t.providerTone(p, part.kind.toneStrength) }

    /// The provider's tile and name over its tokens, the cost over "at API rates" on the right, and, while part of
    /// the range is selected, the selection's span as a chip with an × that clears it.
    func header(_ m: ActivityCardModel, mode: ActivityMode) {
        tile(m.provider, in: CGRect(x, y + 4, 26, 26))
        let cost = Text(NumberFormat.dollars(micros: m.micros, style: .precise), F.tab(19, 700), t.ink, kern: -0.475)
        let rates = Text("at API rates", F.sf(10.5, 500), t.muted), name = Text(m.provider.displayName, F.sf(15, 650), t.ink, kern: -0.075)
        let sub = Text(NumberFormat.tokens(m.shownTokens(mode)) + (mode.includesCachedReads ? " tokens" : " new tokens"), F.tab(11.5, 500), t.muted)
        let left = x + 26 + 9
        draw(cost, x: right, mid: y + 10, align: .right)
        draw(rates, x: right, mid: y + 27, align: .right)
        draw(name, x: left, mid: y + 9)
        draw(sub, x: left, mid: y + 27)
        guard m.isSubRange else { return }
        // After the tokens, or after the name when it only fits there; without its duration before it's cut short.
        let font = F.tab(10.5, 600), clear = Text("×", F.sf(12, 500), t.ink.fade(0.6)), chrome = 7 + 5 + clear.width + 4
        let edge = right - max(cost.width, rates.width) - 10
        let rows = [(x: left + sub.width + 6, mid: y + 27), (x: left + name.width + 8, mid: y + 9)]
        let labels = [m.spanLabel, m.spanLabel.components(separatedBy: " · ")[0]]
        let places = labels.flatMap { label in rows.map { (text: Text(label, font, t.ink), x: $0.x, mid: $0.mid) } }
        let place = places.first { $0.text.width + chrome <= edge - $0.x }
            ?? (Text(Text.shorten(m.spanLabel, font: font, width: edge - rows[0].x - chrome), font, t.ink), rows[0].x, rows[0].mid)
        let chip = CGRect(place.x, place.mid - 8, chrome + place.text.width, 16)
        ctx?.fill(rounded(chip, 6), t.tint(0.08, 0.05))
        draw(place.text, x: chip.minX + 7, mid: chip.midY)
        draw(clear, x: chip.maxX - 4 - clear.width, mid: chip.midY - 0.5)
        out?.add(chip, tooltip: m.spanLong + " · click to show the whole range", action: .clearSelection, hover: 6)
    }

    // MARK: Bars

    /// The chart in its 300×118 space: 30 on the right for the scale, 18 under the bars for the times.
    func bars(_ m: ActivityCardModel, mode: ActivityMode) {
        let bottom: CGFloat = 100, plot: CGFloat = 270, s = w / 300
        let top = y
        y += 118 * s
        if !m.bars.isEmpty { out?.add(CGRect(x, top, plot * s, bottom * s).insetBy(dx: 0, dy: -6), action: .bars(count: m.bars.count)) }
        guard let ctx else { return }
        ctx.viewBox(at: CGPoint(x: x, y: top), scale: s) {
            let values = m.bars.map { Double(mode.includesCachedReads ? $0.tokens.total : $0.tokens.fresh) }
            let most = niceMax(values.max() ?? 0), n = max(m.bars.count, 1), step = plot / CGFloat(n), tone = t.providerTone(m.provider)
            func level(_ v: Double) -> CGFloat { bottom - v / most * (bottom - 10) }
            for v in [most, most / 2, 0] {
                ctx.stroke(line(0, level(v), plot + 2, level(v)), v > 0 ? t.chartGrid : t.chartBaseline, width: 1)
                text(v > 0 ? NumberFormat.tokens(Int64(v)) : "0", F.tab(9.5, 550), t.chartLabel, x: 300, baseline: level(v) + 3.5, .right)
            }
            let selected = m.selection.clamped(to: 0..<n), lens = CGRect(CGFloat(selected.lowerBound) * step, 2, CGFloat(selected.count) * step, bottom - 2)
            if m.isSubRange {
                ctx.fill(rounded(lens, 8), tone.fade(t.isDark ? 0.10 : 0.08))
                ctx.stroke(rounded(lens, 8), tone.fade(0.5), width: 0.8)
            }
            for (i, (bar, value)) in zip(m.bars, values).enumerated() where value > 0 {
                let inset = min(2.2, step * 0.18), r = CGRect(CGFloat(i) * step + inset, level(value), step - 2 * inset, bottom - level(value))
                // Bottom up: output, then new input, then cached reads (or cache writes) on top.
                let parts = TokenPart.parts(bar.tokens, mode: mode).reversed(), radius = min(2.5, r.width / 2, r.height)
                ctx.layer(alpha: selected.contains(i) ? 1 : 0.42) {
                    ctx.clipped(to: rounded(r, corners: [radius, radius, 0, 0])) {
                        var top = bottom
                        for (part, height) in zip(parts, stack(parts.map { Double($0.tokens) }, height: r.height)) where height > 0 {
                            top -= height
                            ctx.fill(CGRect(r.minX, top, r.width, height), color(part, m.provider))
                        }
                    }
                }
            }
            // Lens handles.
            for x in [lens.minX, lens.maxX] {
                let handle = rounded(CGRect(x - 2.5, bottom / 2 - 11, 5, 22), 2.5), edge = m.isSubRange ? tone : t.chartDash
                ctx.fill(handle, t.hex(0xF4F4F6, 0xFFFFFF), shadow: black(0.18), blur: 1.5, dy: 1)
                ctx.stroke(handle, edge, width: 1)
                ctx.stroke(line(x, bottom / 2 - 5, x, bottom / 2 + 5), edge.fade(0.6), width: 1)
            }
            for label in m.axisLabels { text(label.text, F.sf(9.5, 550), t.chartLabel, x: CGFloat(label.index) * step + 1, baseline: 115) }
        }
    }

    private func niceMax(_ v: Double) -> Double {
        guard v > 0 else { return 1 }
        let e = pow(10, floor(log10(v)))
        return ([1.0, 2, 2.5, 4, 5, 8].first { $0 * e >= v * 1.04 } ?? 10) * e
    }

    /// Heights of a bar's stacked parts (bottom first) that add up to `h`: a part with tokens
    /// shows at least 1.6 while the bar has room, and the top part takes what's left.
    private func stack(_ values: [Double], height h: CGFloat) -> [CGFloat] {
        guard let last = values.lastIndex(where: { $0 > 0 }) else { return values.map { _ in 0 } }
        let total = values.reduce(0, +)
        var heights = values.enumerated().map { i, v -> CGFloat in i == last || v <= 0 ? 0 : max(1.6, v / total * h) }
        let below = heights.reduce(0, +)
        if below > h { heights = heights.map { $0 * (h / below) } }
        heights[last] = max(0, h - below)
        return heights
    }

    // MARK: Composition

    /// One bar of every token class's share, each at least 4 wide at the widest's expense, then the key in three columns: a
    /// swatch and the class's name over its tokens and share.
    func composition(_ parts: [TokenPart], _ p: Provider) {
        let shown = parts.filter { $0.tokens > 0 }, bar = CGRect(x, y, w, 6), avail = w - CGFloat(shown.count - 1) * 2
        var widths: [CGFloat] = shown.map { $0.share > 0 ? max(4, $0.share * avail) : 0 }
        let excess = widths.reduce(0, +) - avail
        if excess > 0, let widest = widths.indices.max(by: { widths[$0] < widths[$1] }) { widths[widest] = max(0, widths[widest] - excess) }
        if shown.isEmpty { ctx?.fill(rounded(bar, 3), t.tint(0.06, 0.05)) }
        ctx?.clipped(to: rounded(bar, 3)) {
            var x = bar.minX
            for (part, width) in zip(shown, widths) where width > 0 {
                ctx?.fill(CGRect(x, bar.minY, width, 6), color(part, p))
                x += width + 2
            }
        }
        y += 6 + 8
        for (i, part) in parts.prefix(3).enumerated() {
            let x = self.x + CGFloat(i) * ((w - 12) / 3 + 6), tokens = Text(NumberFormat.tokens(part.tokens), F.tab(14, 700), t.ink, kern: -0.14)
            let base = baseline(top: y + 13 + 2, font: tokens.font, lineHeight: 17)
            ctx?.fill(rounded(CGRect(x, y + 3, 7, 7), 2), color(part, p))
            text(part.label, F.sf(10.5, 500), t.muted, x: x + 12, mid: y + 6.5)
            draw(tokens, x: x, baseline: base)
            text(NumberFormat.percent(part.share), F.tab(10, 500), t.ink.fade(0.5), x: x + tokens.width + 3, baseline: base)
        }
        y += 13 + 2 + 17
    }

    /// The breakdown, under a hairline: each row's name, its share as a bar, its dollars and its percentage.
    func breakdown(_ m: ActivityCardModel, _ kind: BreakdownKind) {
        ctx?.fill(CGRect(x, y - 0.5, w, 0.5), t.tint(0.08, 0.07))
        y += 9
        let head = Text(kind.title + " ▾", F.sf(11, 600), t.muted), small = F.sf(11, 500), font = F.sf(12, 500)
        draw(head, x: x, baseline: baseline(top: y, font: head.font, lineHeight: 13))
        out?.add(CGRect(x - 4, y - 4, head.width + 8, 21), tooltip: "Break down by model, project or token class", action: .breakdownMenu(m.provider), hover: 6)
        text("incl. cached reads", small, t.muted2, x: right, top: y, line: 13, .right)
        y += 13 + 3
        for row in m.breakdown[kind] ?? [] {
            let rowH: CGFloat = 22.8, base = baseline(top: y, font: F.tab(12, 500), lineHeight: rowH)
            text(Text.shorten(row.name, font: font, width: 82 + 6), font, x: x, baseline: base)
            // Between an 82 pt column for the name and 58 and 30 pt ones for the numbers, 8 apart.
            let track = CGRect(x + 82 + 8, y + rowH / 2 - 2.5, w - 82 - 58 - 30 - 8 * 3, 5)
            ctx?.fill(rounded(track, 2.5), t.tint(0.06, 0.05))
            ctx?.fill(rounded(track.part(width: max(2, track.width * min(max(row.share, 0), 1))), 2.5), t.providerTone(m.provider, ProviderTone.modelBar))
            text(NumberFormat.dollars(micros: row.micros, style: .precise), F.tab(12, 650), x: right - 30 - 8, baseline: base, .right)
            text("\(Int((row.share * 100).rounded()))%", F.tab(11, 500), t.ink.fade(0.5), x: right, baseline: base, .right)
            y += rowH
        }
        if let note = m.footnote {
            let block = TextBlock(note, F.sf(10.5, 500), t.muted2, width: w, lineHeight: 13)
            draw(block, x: x, top: y + 7)
            y += 7 + block.height
        }
    }
}
