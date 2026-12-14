import AppKit
import HeadroomKit

/// Copy Card (1200×675) and Copy Snapshot, drawn offscreen at 2× (PLAN §8, mockup "Copy Card").
@MainActor
struct ShareCardRenderer {
    private static let size = CGSize(width: 1200, height: 675), margin: CGFloat = 72
    private let ctx: CGContext, theme = Theme.dark

    static func card(_ s: ShareModel) -> NSBitmapImageRep? {
        renderImage(size: size, scale: 2) { ShareCardRenderer(ctx: $0).card(s) }
    }

    static func snapshot(_ shares: [ShareModel]) -> NSBitmapImageRep? {
        renderImage(size: size, scale: 2) { ShareCardRenderer(ctx: $0).snapshot(shares) }
    }

    /// The identity colors only a share uses: text in the provider's color, and the ends of its bars.
    private static func art(_ p: Provider) -> (accent: NSColor, top: NSColor, bottom: NSColor) {
        switch p {
        case .claude: (rgb(0xF2A385), rgb(0xF4AE92), rgb(0xC3623F))
        case .codex: (rgb(0x5FD9B4), rgb(0x7FE3C4), Brand.of(p).deep)
        case .gemini: (rgb(0xC4B7FA), rgb(0xC9BEFA), Brand.of(p).deep)
        }
    }

    // MARK: Copy Card

    private func card(_ s: ShareModel) {
        let accent = Self.art(s.provider).accent, right = Self.size.width - Self.margin
        backdrop(Brand.of(s.provider).base)
        dateChip(s.spanLong, right: s.plan.map { planPill($0, s.provider, right: right, mid: 88) - 12 } ?? right)
        name(s.provider, x: 72, mid: 197, tile: 42)
        let big = F.sf(196, 750, tabular: true)
        Text(NumberFormat.tokens(s.tokens), big, theme.ink, kern: -10.8).draw(x: 64, baseline: baseline(top: 236, font: F.sf(196, 750), lineHeight: 168.6), in: ctx)
        line("\(s.newOnly ? "new tokens" : "tokens") in \(s.spanDuration)", F.sf(28, 500), 0.55, x: 72, top: 418)
        if let cost = s.cost {
            let text = Text(cost, F.sf(40, 700, tabular: true), accent, kern: -0.8), base = baseline(top: 470, font: F.sf(40, 700))
            text.draw(x: 72, baseline: base, in: ctx)
            Text("at API rates", F.sf(24, 500), theme.ink.alpha(0.5)).draw(x: 72 + text.width + 12, baseline: base, in: ctx)
        }

        let panel = CGRect(x: right - 470, y: 150, width: 470, height: 372), mid = panel.minY + 36
        glassPanel(panel)
        let unit = ["hr": "HOUR", "day": "DAY"][s.barUnit] ?? s.barUnit.uppercased()
        ctx.text("TOKENS PER \(unit)", F.sf(15, 700), theme.ink.alpha(0.45), x: panel.minX + 30, mid: mid, kern: 1.8)
        if let peak = s.bars.max(), peak > 0 {
            ctx.text("peak \(NumberFormat.tokens(peak))/\(s.barUnit)", F.sf(22, 700, tabular: true), accent, x: panel.maxX - 30, mid: mid, .right)
        }
        bars(s, in: CGRect(x: panel.minX + 30, y: panel.minY + 76, width: panel.width - 60, height: 220), labels: panel.minY + 325)

        // Footer band: composition and meter.
        let width = (right - Self.margin - 56) / 2, x = Self.margin + width + 56
        compositionBar(s, in: CGRect(x: 72, y: 566, width: width, height: 12))
        line(s.composition, F.sf(21, 500), 0.55, x: 72, top: 566 + 12 + 14)
        if let pace = s.pace {
            meter(pace, CGRect(x: x, y: 560, width: width, height: 40))
            line(pace.whatsLeft, F.sf(21, 600), 1, x: x, top: 560 + 40 + 12)
            if let used = s.allowanceUsed {
                Text("≈ \(ShareBuilder.wholePercent(used)) used in \(s.spanDuration)", F.sf(21, 500), theme.ink.alpha(0.5))
                    .draw(x: right, baseline: baseline(top: 560 + 40 + 12, font: F.sf(21, 600)), align: .right, in: ctx)
            }
        }
        signature(x: 72, .left)
    }

    private func bars(_ s: ShareModel, in rect: CGRect, labels: CGFloat) {
        let count = CGFloat(max(s.bars.count, 1)), gap: CGFloat = count > 12 ? 6 : 16, width = (rect.width - gap * (count - 1)) / count
        let most = Double(max(s.bars.max() ?? 1, 1)), base = Brand.of(s.provider).base, art = Self.art(s.provider)
        let labelEvery = max(1, Int(ceil(count / 6)))
        for (i, tokens) in s.bars.enumerated() {
            let height = max(tokens > 0 ? 6 : 0, rect.height * CGFloat(Double(tokens) / most))
            let bar = CGRect(x: rect.minX + CGFloat(i) * (width + gap), y: rect.maxY - height, width: width, height: height)
            if height > 0 {
                let radius = min(14, width / 2), shape = rounded(bar, radius)
                ctx.fill(shape, base, shadow: base.alpha(0.25), blur: 30, dy: 10)
                ctx.fillLinear(shape, [art.top, base, art.bottom], from: CGPoint(x: 0, y: bar.minY), to: CGPoint(x: 0, y: bar.maxY), locations: [0, 0.7, 1])
                ctx.topHighlight(bar, radius, white(0.45))
            }
            if i % labelEvery == 0, i < s.barLabels.count { ctx.text(s.barLabels[i], F.sf(18, 600), theme.ink.alpha(0.42), x: bar.midX, mid: labels, .center) }
        }
    }

    /// Cached, new and output tokens as shares of the bar; slivers stay wide enough to see.
    private func compositionBar(_ s: ShareModel, in rect: CGRect) {
        let brand = Brand.of(s.provider), out = max(10, rect.width * s.outputShare)
        let new = s.newOnly ? rect.width * (s.newShare / max(s.newShare + s.outputShare, 0.0001)) - 4 : max(26, rect.width * s.newShare)
        let cached = s.newOnly ? 0 : max(0, rect.width - new - out - 8)
        var x = rect.minX
        func part(_ width: CGFloat) -> CGRect {
            defer { x += width + 4 }
            return CGRect(x: x, y: rect.minY, width: width, height: rect.height)
        }
        ctx.clipped(to: rounded(rect, 6)) {
            if cached > 0 {
                let r = part(cached)
                ctx.fillLinear(rectangle(r), [brand.base.alpha(0.28), brand.base.alpha(0.5)], from: CGPoint(x: r.minX, y: 0), to: CGPoint(x: r.maxX, y: 0))
            }
            ctx.fill(part(new), brand.newInput)
            ctx.fill(part(s.newOnly ? rect.maxX - x : out), brand.deep)
        }
    }

    // MARK: Copy Snapshot (both providers)

    private func snapshot(_ shares: [ShareModel]) {
        let right = Self.size.width - Self.margin, gap: CGFloat = 32, count = CGFloat(max(shares.count, 1))
        backdrop(rgb(0xD97757))
        if let first = shares.first { dateChip(first.spanLong, right: right) }
        let width = (right - Self.margin - gap * (count - 1)) / count
        for (i, s) in shares.enumerated() {
            let r = CGRect(x: 72 + CGFloat(i) * (width + gap), y: 160, width: width, height: 451), x = r.minX + 36, mid = r.minY + 56
            glassPanel(r)
            ctx.fillRadial(in: rounded(r, 30), center: r.origin, radii: CGSize(width: 420, height: 280), color: Brand.of(s.provider).base.alpha(0.3), fadeAt: 0.72)
            name(s.provider, x: x, mid: mid, tile: 44)
            if let plan = s.plan { planPill(plan, s.provider, right: r.maxX - 36, mid: mid) }
            if let p = s.pace {
                let left = Text("\(p.percentLeft)", F.sf(120, 750, tabular: true), theme.ink, kern: -6)
                let base = baseline(top: r.minY + 112, font: F.sf(120, 750), lineHeight: 103)
                left.draw(x: x - 4, baseline: base, in: ctx)
                Text("%", F.sf(46, 650), theme.ink.alpha(0.88)).draw(x: x - 4 + left.width + 10, baseline: base - 120 * 0.7 + 46 * 0.7 + 4, in: ctx)
                Text("\(p.scope.map { "\($0) " } ?? "")left this \(p.period) · \(p.renewCaption)", F.sf(21, 500), theme.ink.alpha(0.55)).draw(x: x, baseline: base + 40, in: ctx)
                meter(p, CGRect(x: x, y: r.minY + 290, width: width - 72, height: 40))
                ctx.withState {
                    ctx.translateBy(x: x, y: r.minY + 344)
                    ctx.scaleBy(x: 1.7, y: 1.7)
                    BadgeRenderer.draw(p.state.title, state: p.state, origin: .zero, theme: theme, ctx: ctx)
                }
            }
            let total = ["\(NumberFormat.tokens(s.tokens)) tokens", s.cost].compactMap { $0 }.joined(separator: " · ")
            Text(total, F.sf(24, 650, tabular: true), Self.art(s.provider).accent).draw(x: x, baseline: r.maxY - 36, in: ctx)
        }
        signature(x: right, .right)
    }
    // MARK: Pieces

    private func backdrop(_ brand: NSColor) {
        let full = rectangle(CGRect(origin: .zero, size: Self.size))
        ctx.fillLinear(full, [rgb(0x17181D), rgb(0x0E0F13)], from: CGPoint(x: 400, y: 0), to: CGPoint(x: 800, y: 675))
        ctx.fillRadial(in: full, center: CGPoint(x: 72, y: 675), radii: CGSize(width: 660, height: 506), color: brand.alpha(0.42), fadeAt: 0.7)
        ctx.fillRadial(in: full, center: CGPoint(x: 1200, y: 0), radii: CGSize(width: 540, height: 371), color: rgb(0x4A8EFF, 0.2), fadeAt: 0.7)
        HeadroomMark.draw(in: CGRect(x: 72, y: 60, width: 52, height: 52), ctx: ctx)
        ctx.text("Headroom", F.sf(34, 650), theme.ink, x: 72 + 52 + 16, mid: 86, kern: -0.34)
    }

    private func pill(_ width: CGFloat, _ height: CGFloat, right: CGFloat, mid: CGFloat, fill: NSColor, edge: NSColor) -> CGRect {
        let r = CGRect(x: right - width, y: mid - height / 2, width: width, height: height)
        ctx.fill(rounded(r, 14), fill)
        ctx.innerStroke(rounded(r, 14), edge)
        return r
    }

    private func dateChip(_ span: String, right: CGFloat) {
        let text = Text(span, F.sf(22, 600), theme.ink.alpha(0.85))
        let r = pill(18 + 20 + 10 + text.width + 18, 46, right: right, mid: 88, fill: white(0.07), edge: white(0.08))
        Glyph.calendar(in: r.icon(18, 20), color: theme.ink.alpha(0.7), ctx: ctx)
        text.draw(x: r.minX + 18 + 20 + 10, capCenter: r.midY, in: ctx)
    }

    /// Returns its left edge.
    @discardableResult
    private func planPill(_ plan: String, _ provider: Provider, right: CGFloat, mid: CGFloat) -> CGFloat {
        let brand = Brand.of(provider), text = Text(plan, F.sf(18, 750), brand.light, kern: 1.8)
        let r = pill(16 + text.width - 1.8 + 16, 44, right: right, mid: mid, fill: brand.base.alpha(0.2), edge: brand.light.alpha(0.25))
        text.draw(x: r.minX + 16, capCenter: r.midY, in: ctx)
        return r.minX
    }

    private func name(_ provider: Provider, x: CGFloat, mid: CGFloat, tile: CGFloat) {
        BrandMark.drawTile(provider, in: CGRect(x: x, y: mid - tile / 2, width: tile, height: tile), theme: theme, ctx: ctx)
        ctx.text(provider.displayName, F.sf(30, 650), theme.ink, x: x + tile + 14, mid: mid)
    }

    private func line(_ s: String, _ font: NSFont, _ alpha: CGFloat, x: CGFloat, top: CGFloat) {
        Text(s, font, theme.ink.alpha(alpha)).draw(x: x, baseline: baseline(top: top, font: font), in: ctx)
    }

    private func glassPanel(_ r: CGRect) {
        ctx.fillVertical(rounded(r, 30), white(0.07), white(0.025))
        ctx.innerStroke(rounded(r, 30), white(0.08))
        ctx.topHighlight(r, 30, white(0.1))
    }

    private func meter(_ p: ShareModel.Pace, _ rect: CGRect) {
        MeterRenderer.draw(MeterModel(state: p.state, cells: p.cells, caret: nil, opacity: 1), rect: rect, theme: theme, ctx: ctx,
                           segmentHeight: 30, gap: 5, pad: 5, trackRadius: 20, endRadius: 15, innerRadius: 6, glow: 20)
    }

    private func signature(x: CGFloat, _ align: NSTextAlignment) {
        Text("local · read-only", F.sf(15, 600), theme.ink.alpha(0.3), kern: 0.6).draw(x: x, baseline: 651, align: align, in: ctx)
    }
}
