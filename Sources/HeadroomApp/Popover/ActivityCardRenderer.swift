import AppKit
import HeadroomKit

/// Activity card (redesign §5): the provider's cost leads the header with its tokens under the
/// name, the chart in the provider's tone ramp, one composition bar with a three-column key, and
/// the breakdown by model.
@MainActor
enum ActivityCardRenderer {
    static let chartVB = CGSize(width: 300, height: 118)

    /// Where the chart landed, for dragging a selection across its bars.
    struct Layout {
        var chartRect: CGRect = .zero
        var barWidth: CGFloat = 0
        var barCount: Int = 0
    }

    @discardableResult
    static func draw(_ m: ActivityCardModel, mode: ActivityMode, breakdown: BreakdownKind, origin: CGPoint, width: CGFloat, theme: Theme, ctx: CGContext?,
                     out: RenderOutput? = nil, layout: UnsafeMutablePointer<Layout>? = nil) -> CGFloat {
        Canvas.card(origin, width, provider: m.provider, theme: theme, ctx: ctx, out: out) { c in
            let x0 = c.x, w = c.w, ctx = c.ctx
            // Header: tile, name over its tokens (and the selection chip), cost on the right.
            c.y += 13
            c.header(m, mode: mode)
            c.y += 34

            c.y += 10
            let ch = chartVB.height * w / chartVB.width
            if let ctx { drawBars(m, mode: mode, rect: CGRect(x: x0, y: c.y, width: w, height: ch), theme: theme, ctx: ctx) }
            let s = w / chartVB.width
            layout?.pointee = Layout(chartRect: CGRect(x: x0, y: c.y, width: (chartVB.width - 30) * s, height: (chartVB.height - 18) * s),
                                     barWidth: m.bars.isEmpty ? 0 : (chartVB.width - 30) * s / CGFloat(m.bars.count), barCount: m.bars.count)
            c.y += ch

            // One composition bar, then its key in three columns.
            let parts = m.composition(mode)
            c.y += 10
            if let ctx { drawComposition(parts, provider: m.provider, rect: CGRect(x: x0, y: c.y, width: w, height: 6), theme: theme, ctx: ctx) }
            c.y += 6 + 8
            if let ctx { drawKey(parts, provider: m.provider, x0: x0, y: c.y, w: w, theme: theme, ctx: ctx) }
            c.y += 13 + 2 + 17

            // Breakdown, under a hairline.
            c.y += 10
            ctx?.fill(CGRect(x: x0, y: c.y - 0.5, width: w, height: 0.5), theme.isDark ? white(0.08) : black(0.07))
            c.y += 9
            if let ctx {
                let head = Text(breakdown.title + " ▾", F.sf(11, 600), theme.muted)
                head.draw(x: x0, baseline: baseline(top: c.y, font: F.sf(11, 600), lineHeight: 13), in: ctx)
                c.out?.add(CGRect(x: x0 - 4, y: c.y - 4, width: head.width + 8, height: 21), tooltip: "Break down by model, project or token class",
                           action: .breakdownMenu(m.provider), hover: 6)
                c.text("incl. cached reads", F.sf(11, 500), theme.muted2, x: c.right, baseline: baseline(top: c.y, font: F.sf(11, 500),
                    lineHeight: 13), align: .right)
            }
            c.y += 13 + 3
            let rowH: CGFloat = 22.8
            for row in m.breakdown[breakdown] ?? [] {
                if let ctx {
                    let b = baseline(top: c.y, font: F.tab(12, 500), lineHeight: rowH)
                    let nameW: CGFloat = 82, costW: CGFloat = 58, pctW: CGFloat = 30, gap: CGFloat = 8
                    c.text(Text.shorten(row.name, font: F.sf(12, 500), width: nameW + 6), F.sf(12, 500), theme.ink, x: x0, baseline: b)
                    let barX = x0 + nameW + gap, barW = w - nameW - costW - pctW - gap * 3
                    let track = CGRect(x: barX, y: c.y + rowH / 2 - 2.5, width: barW, height: 5)
                    ctx.fill(rounded(track, 2.5), theme.isDark ? white(0.06) : black(0.05))
                    ctx.fill(rounded(CGRect(x: barX, y: track.minY, width: max(2, barW * CGFloat(min(max(row.share, 0), 1))), height: 5), 2.5),
                             theme.providerTone(m.provider, CGFloat(ProviderTone.modelBar)))
                    c.text(NumberFormat.dollars(micros: row.micros, style: .precise), F.tab(12, 650), theme.ink, x: c.right - pctW - gap, baseline: b,
                        align: .right)
                    c.text("\(Int((row.share * 100).rounded()))%", F.tab(11, 500), theme.ink.fade(0.5), x: c.right, baseline: b, align: .right)
                }
                c.y += rowH
            }
            if let note = m.footnote {
                c.y += 7
                let block = TextBlock(note, F.sf(10.5, 500), theme.muted2, width: w, lineHeight: 13)
                c.draw(block, x: x0, top: c.y)
                c.y += block.height
            }
            c.y += 12 - 2
        }
    }

    /// The provider's tone for a token class (26 / 62 / 100%).
    static func color(_ kind: TokenPart.Kind, _ p: Provider, _ theme: Theme) -> NSColor {
        theme.providerTone(p, CGFloat(kind.toneStrength))
    }

    // MARK: Composition

    /// Widths for parts sharing `avail` points: each part with tokens gets at least `minimum`,
    /// taken from the widest.
    static func widths(_ shares: [Double], avail: CGFloat, minimum: CGFloat = 4) -> [CGFloat] {
        var widths = shares.map { $0 > 0 ? max(minimum, CGFloat($0) * avail) : 0 }
        let excess = widths.reduce(0, +) - avail
        if excess > 0, let big = widths.indices.max(by: { widths[$0] < widths[$1] }) { widths[big] = max(0, widths[big] - excess) }
        return widths
    }

    static func drawComposition(_ parts: [TokenPart], provider: Provider, rect: CGRect, theme: Theme, ctx: CGContext) {
        let shown = parts.filter { $0.tokens > 0 }
        guard !shown.isEmpty else {
            ctx.fill(rounded(rect, rect.height / 2), theme.isDark ? white(0.06) : black(0.05))
            return
        }
        let gaps = CGFloat(shown.count - 1) * 2
        let ws = widths(shown.map(\.share), avail: rect.width - gaps)
        ctx.clipped(to: rounded(rect, rect.height / 2)) {
            var x = rect.minX
            for (part, width) in zip(shown, ws) where width > 0 {
                ctx.fill(CGRect(x: x, y: rect.minY, width: width, height: rect.height), color(part.kind, provider, theme))
                x += width + 2
            }
        }
    }

    /// Three columns: a swatch and the class's name, then its tokens and share.
    static func drawKey(_ parts: [TokenPart], provider: Provider, x0: CGFloat, y: CGFloat, w: CGFloat, theme: Theme, ctx: CGContext) {
        let colW = (w - 12) / 3
        for (i, part) in parts.prefix(3).enumerated() {
            let x = x0 + CGFloat(i) * (colW + 6)
            ctx.fill(rounded(CGRect(x: x, y: y + 3, width: 7, height: 7), 2), color(part.kind, provider, theme))
            Text(part.label, F.sf(10.5, 500), theme.muted).draw(x: x + 12, capCenter: y + 6.5, in: ctx)
            let valueFont = F.tab(14, 700)
            let b = baseline(top: y + 13 + 2, font: valueFont, lineHeight: 17)
            let v = Text(NumberFormat.tokens(part.tokens), valueFont, theme.ink, kern: -0.14)
            v.draw(x: x, baseline: b, in: ctx)
            Text(NumberFormat.percent(part.share), F.tab(10, 500), theme.ink.fade(0.5)).draw(x: x + v.width + 3, baseline: b, in: ctx)
        }
    }

    // MARK: Bars

    static func niceMax(_ v: Double) -> Double {
        guard v > 0 else { return 1 }
        let e = pow(10, floor(log10(v)))
        for m in [1.0, 2, 2.5, 4, 5, 8, 10] where m * e >= v * 1.04 { return m * e }
        return 10 * e
    }

    /// Heights of a bar's stacked parts (bottom first) that add up to `h`: a part with tokens
    /// shows at least `minimum` while the bar has room, and the top part takes what's left.
    static func stack(_ values: [Double], height h: CGFloat, minimum: CGFloat = 1.6) -> [CGFloat] {
        let total = values.reduce(0, +)
        guard total > 0, h > 0 else { return values.map { _ in 0 } }
        var hs = values.map { CGFloat($0 / total) * h }
        let lastIndex = values.lastIndex { $0 > 0 } ?? 0
        for i in hs.indices where i != lastIndex && values[i] > 0 { hs[i] = max(hs[i], minimum) }
        let below = hs.indices.filter { $0 != lastIndex }.reduce(CGFloat(0)) { $0 + hs[$1] }
        hs[lastIndex] = max(0, h - below)
        if below > h { let k = h / below; for i in hs.indices where i != lastIndex { hs[i] *= k } }
        return hs
    }

    static func drawBars(_ m: ActivityCardModel, mode: ActivityMode, rect: CGRect, theme: Theme, ctx: CGContext) {
        ctx.saveGState()
        ctx.translateBy(x: rect.minX, y: rect.minY)
        let s = rect.width / chartVB.width
        ctx.scaleBy(x: s, y: s)
        let W = chartVB.width, H = chartVB.height, R: CGFloat = 30, ch = H - 18
        let n = max(m.bars.count, 1)
        let cw = (W - R) / CGFloat(n)
        let values = m.bars.map { Double(mode.includesCachedReads ? $0.tokens.total : $0.tokens.fresh) }
        let maxV = niceMax(values.max() ?? 0)
        func Y(_ v: Double) -> CGFloat { ch - CGFloat(v / maxV) * (ch - 10) }
        let tone = theme.providerTone(m.provider)
        let labelColor = theme.chartLabel

        for g in [maxV, maxV / 2, 0] {
            let y = Y(g)
            ctx.stroke(line(0, y, W - R + 2, y), g > 0 ? theme.chartGrid : theme.chartBaseline, width: 1)
            Text(g > 0 ? NumberFormat.tokens(Int64(g)) : "0", F.tab(9.5, 550), labelColor).draw(x: W, baseline: y + 3.5, align: .right, in: ctx)
        }

        let sel = m.selection.clamped(to: 0..<n)
        let sx = CGFloat(sel.lowerBound) * cw, sw = CGFloat(sel.count) * cw
        let lens = rounded(CGRect(x: sx, y: 2, width: sw, height: ch - 2), 8)
        if m.isSubRange {
            ctx.fill(lens, tone.fade(theme.isDark ? 0.10 : 0.08))
            ctx.stroke(lens, tone.fade(0.5), width: 0.8)
        }

        for (i, bar) in m.bars.enumerated() {
            let v = values[i]
            guard v > 0 else { continue }
            let inset = min(2.2, cw * 0.18)
            let x = CGFloat(i) * cw + inset, bw = cw - 2 * inset
            let y = Y(v), h = ch - y
            // Bottom up: output, then new input, then cached reads (or cache writes) on top.
            let parts = Array(TokenPart.parts(bar.tokens, mode: mode).reversed())
            let hs = stack(parts.map { Double($0.tokens) }, height: h)
            ctx.layer(alpha: sel.contains(i) ? 1 : 0.42) {
                ctx.addPath(roundedTop(CGRect(x: x, y: y, width: bw, height: h), min(2.5, bw / 2)))
                ctx.clip()
                var top = ch
                for (part, height) in zip(parts, hs) where height > 0 {
                    top -= height
                    ctx.fill(CGRect(x: x, y: top, width: bw, height: height), color(part.kind, m.provider, theme))
                }
            }
        }

        // Lens handles.
        for gx in [sx, sx + sw] {
            let handle = rounded(CGRect(x: gx - 2.5, y: ch / 2 - 11, width: 5, height: 22), 2.5)
            ctx.fill(handle, theme.isDark ? rgb(0xF4F4F6) : .white, shadow: black(0.18), blur: 1.5, dy: 1)
            ctx.stroke(handle, m.isSubRange ? tone : theme.chartDash, width: 1)
            ctx.stroke(line(gx, ch / 2 - 5, gx, ch / 2 + 5), (m.isSubRange ? tone : theme.chartDash).fade(0.6), width: 1)
        }

        for label in m.axisLabels {
            Text(label.text, F.sf(9.5, 550), labelColor).draw(x: CGFloat(label.index) * cw + 1, baseline: H - 3, in: ctx)
        }
        ctx.restoreGState()
    }
}

private extension Canvas {
    /// The provider's tile and name over its tokens, the cost over "at API rates" on the right, and, while part of
    /// the range is selected, the selection's span as a chip with an × that clears it.
    func header(_ m: ActivityCardModel, mode: ActivityMode) {
        guard let ctx else { return }
        BrandMark.drawTile(m.provider, in: CGRect(x: x, y: y + 17 - 13, width: 26, height: 26), theme: t, ctx: ctx)
        let cost = Text(NumberFormat.dollars(micros: m.micros, style: .precise), F.tab(19, 700), t.ink, kern: -0.475)
        cost.draw(x: right, capCenter: y + 10, align: .right, in: ctx)
        let rates = Text("at API rates", F.sf(10.5, 500), t.muted)
        rates.draw(x: right, capCenter: y + 27, align: .right, in: ctx)

        let tx = x + 26 + 9
        let name = Text(m.provider.displayName, F.sf(15, 650), t.ink, kern: -0.075)
        name.draw(x: tx, capCenter: y + 9, in: ctx)
        let sub = Text(NumberFormat.tokens(m.shownTokens(mode)) + (mode.includesCachedReads ? " tokens" : " new tokens"), F.tab(11.5, 500), t.muted)
        sub.draw(x: tx, capCenter: y + 27, in: ctx)
        guard m.isSubRange else { return }
        // After the tokens, or after the name when it only fits there; without its duration before it's cut short.
        let font = F.tab(10.5, 600)
        let clear = Text("×", F.sf(12, 500), t.ink.fade(0.6))
        let chrome = 7 + 5 + clear.width + 4
        let edge = right - max(cost.width, rates.width) - 10
        let short = m.spanLabel.components(separatedBy: " · ").first ?? m.spanLabel
        let rows: [(x: CGFloat, mid: CGFloat)] = [(tx + sub.width + 6, y + 27), (tx + name.width + 8, y + 9)]
        let fits = [m.spanLabel, short].lazy.flatMap { text in rows.lazy.filter { Text(text, font,
            .black).width + chrome <= edge - $0.x }.map { ($0.x, $0.mid, text) } }
        let place = fits.first ?? (rows[0].x, rows[0].mid, Text.shorten(m.spanLabel, font: font, width: edge - rows[0].x - chrome))
        let label = Text(place.2, font, t.ink)
        let chip = CGRect(x: place.0, y: place.1 - 8, width: chrome + label.width, height: 16)
        ctx.fill(rounded(chip, 6), t.isDark ? white(0.08) : black(0.05))
        label.draw(x: chip.minX + 7, capCenter: chip.midY, in: ctx)
        clear.draw(x: chip.maxX - 4 - clear.width, capCenter: chip.midY - 0.5, in: ctx)
        out?.add(chip, tooltip: m.spanLong + " · click to show the whole range", action: .clearSelection, hover: 6)
    }
}
