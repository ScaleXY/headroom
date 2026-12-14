import AppKit
import HeadroomKit

/// Draws one Pace card (PLAN §7, mockup "Pace, dark"). Returns the card height.
@MainActor
enum PaceCardRenderer {
    static let padX: CGFloat = 14

    @discardableResult
    static func draw(_ m: PaceCardModel, origin: CGPoint, width: CGFloat, theme: Theme, ctx: CGContext?, out: RenderOutput? = nil) -> CGFloat {
        Canvas.card(origin, width, padX: padX, provider: m.provider, state: m.meter?.state ?? m.verdict?.state, theme: theme, ctx: ctx, out: out) { c in
            // 1. Header: tile, name, plan pill, freshness.
            c.y += 13
            c.paceHeader(m)
            // 2. Session banner (≥ 75% used), directly under the header. What's spending the 5-hour window sits with
            // it while the session warns.
            if let session = m.session {
                c.sessionBanner(session)
                c.spending(m)
            }
            // Fault banner replaces the callout; shown high so the reason is never missed.
            if let fault = m.fault { c.fault(fault) }
            // 3. The reservoir: what's left as a level, the number on it, and when it renews.
            if let hero = m.hero {
                let rect = CGRect(c.x, c.y + 14, c.w, Reservoir.height)
                c.reservoir(hero, state: m.meter?.state ?? .onPace, filled: m.showsMeter, dim: m.meter?.opacity ?? 1, rect: rect)
                c.out?.add(rect, tooltip: hero.tooltip)
                c.y = rect.maxY
            }
            // 4. Every other limit, each a small reservoir of its own.
            if !m.siblings.isEmpty {
                let rect = CGRect(c.x, c.y + 8, c.w, Reservoir.Tile.height(count: m.siblings.count))
                c.siblings(m.siblings, provider: m.provider, dim: m.fault == nil ? 1 : m.meter?.opacity ?? 1, rect: rect)
                c.y = rect.maxY
            }
            if let note = m.gapNote {
                c.text(note, F.sf(11.5, 450), theme.muted, x: c.x + 3, top: c.y + 7, line: 14)
                c.y += 7 + 14
            }
            // 5. Keys, then one chart: the lead's glide with the lane under it on the same time axis.
            if let glide = m.glide, m.showsGlide {
                c.y += m.hero == nil ? 18 : m.keys.isEmpty ? 12 : 14
                if !m.keys.isEmpty { c.keys(m.keys) }
                c.glide(glide, lane: m.lane)
            }
            if let verdict = m.verdict { c.verdict(verdict) }
            if m.session == nil { c.spending(m) }
            // At most one callout.
            if let callout = m.callout, m.fault == nil {
                c.y += 10
                c.callout(callout.text, tint: callout.kind == .limitOut ? theme.rose : theme.azure, spark: callout.kind == .earlyReset)
            }
            if !m.rows.isEmpty { c.detailRows(m.rows) }
            c.y += 12
        }
    }

    static func drawHeader(_ m: PaceCardModel, x: CGFloat, y: CGFloat, w: CGFloat, theme: Theme, ctx: CGContext, out: RenderOutput?) {
        Canvas(ctx, theme, out, x: x, y: y, w: w).paceHeader(m)
    }

    static func sessionModuleHeight(_ s: SessionModuleModel, width: CGFloat) -> CGFloat {
        let c = Canvas(nil, .dark, w: width)
        c.sessionModule(s, height: 0)
        return c.y
    }

    static func drawSessionModule(_ s: SessionModuleModel, rect: CGRect, theme: Theme, ctx: CGContext) {
        Canvas(ctx, theme, x: rect.minX, y: rect.minY, w: rect.width).sessionModule(s, height: rect.height)
    }
}

extension Canvas {
    // MARK: Header

    /// The provider's tile and name, 28 pt tall from `y`. Returns where the name ends.
    @discardableResult
    func providerTitle(_ p: Provider) -> CGFloat {
        let name = Text(p.displayName, F.sf(15, 650), t.ink, kern: -0.075)
        tile(p, in: CGRect(x, y, 28, 28))
        draw(name, x: x + 37, mid: y + 14)
        return x + 37 + name.width
    }

    /// The provider, its plan pill ("MAX", "PLUS"; spec §2 rule 2: text in the tone, a 10% tone fill
    /// and a 0.5 pt inner stroke at 42%), and how fresh the reading is on the right.
    func paceHeader(_ m: PaceCardModel) {
        let edge = providerTitle(m.provider), mid = y + 14
        if let plan = m.plan {
            let label = Text(plan, F.sf(9.5, 700), t.providerTone(m.provider), kern: 0.95), r = CGRect(edge + 9, mid - 8.2, label.width + 12 - 0.95, 16.4)
            ctx?.box(r, 6, t.providerTone(m.provider, ProviderTone.pillFill), stroke: t.providerTone(m.provider, ProviderTone.pillStroke))
            draw(label, x: r.minX + 6, mid: mid + 0.5)
        }
        let fresh = Text(m.freshness.text, F.tab(11.5, 500), t.muted), dotX = right - fresh.width - 6 - 3
        draw(fresh, x: right, mid: mid, align: .right)
        dot(t.freshness(m.freshness.status), x: dotX, mid: mid)
        out?.add(CGRect(dotX - 8, mid - 9, right - dotX + 8, 18), tooltip: m.freshness.tooltip)
        y += 28
    }

    // MARK: Session

    /// A box for a group of rows or a panel inside a card.
    private func group(_ rect: CGRect) { ctx?.box(rect, 14, t.groupFill, stroke: t.groupBorder) }

    /// The amber or rose a warning session is washed and edged in.
    private func warning(_ level: SessionLevel) -> PacingColors { Theme.dark.pacing(level == .amber ? .tight : .veryTight) }

    /// A warning session's box: its color fading to `low` towards `end`, inside an edge of it.
    private func warningBox(_ rect: CGRect, _ radius: CGFloat, _ level: SessionLevel, low: CGFloat, to end: CGPoint) {
        let c = warning(level)
        ctx?.fillLinear(rounded(rect, radius), [c.bottom.fade(t.isDark ? 0.17 : 0.14), c.bottom.fade(low)], from: rect.origin, to: end)
        ctx?.innerStroke(rounded(rect, radius), c.text.fade(t.isDark ? 0.30 : 0.45))
    }

    /// The grammar the session's banner and its module share, in the 48 pt from the cursor: a ring of the window
    /// used (a pause once it's blocked), the title over its subtitle, and the countdown over its caption. A narrow
    /// card takes the titles with fewer words rather than collide with the countdown.
    private func sessionHead(_ level: SessionLevel, used: Double, titles: [String], subtitles: [String], count: Text, caption: Text, left: CGFloat,
                             right: CGFloat, ring: NSColor, track: NSColor, ink: NSColor) {
        guard let ctx else { return }
        let r = CGRect(left, y + 13, 22, 22), x = r.maxX + 10, titleFont = F.sf(12.5, 650), font = F.tab(12, 400)
        Glyph.ring(in: r, fraction: level == .blocked ? 1 : used, color: ring, track: track, ctx: ctx)
        if level == .blocked { Glyph.pause(in: CGRect(r.midX - 3.4, r.midY - 4, 6.8, 8), color: ring, ctx: ctx) }
        text(Text.first(titles, font: titleFont, fitting: right - count.width - 10 - x), titleFont, ink, x: x, top: y + 9, line: 15)
        text(Text.first(subtitles, font: font, fitting: right - caption.width - 10 - x), font, t.muted, x: x, top: y + 9 + 15 + 1, line: 14.4)
        draw(count, x: right, baseline: y + 9 + 15, align: .right)
        draw(caption, x: right + 0.765, baseline: y + 9 + 15 + 3 + 9.5, align: .right)
    }

    fileprivate func sessionBanner(_ s: SessionBannerModel) {
        y += 12
        let rect = CGRect(x, y, w, 48), c = t.session(s.level)
        warningBox(rect, 13, s.level, low: t.isDark ? 0.07 : 0.05, to: CGPoint(x: rect.maxX, y: rect.minY))
        sessionHead(s.level, used: s.used, titles: [s.title], subtitles: [s.subtitle], count: Text(s.countdown, F.tab(17, 700), c),
                    caption: Text(s.caption.uppercased(), F.sf(8.5, 650), c.fade(0.75), kern: 0.765), left: x + 9, right: right - 11,
                    ring: c, track: c.fade(0.18), ink: c)
        y += 48
    }

    /// The detailed 5-hour panel, `height` tall: the head, then the session's meter, timeline or glide, and where
    /// it's heading as a toned dot and one plain sentence.
    fileprivate func sessionModule(_ s: SessionModuleModel, height: CGFloat) {
        let level = s.level >= .amber ? t.session(s.level) : nil, tone = t.pacing(s.tone).text, idle = s.outlook == .idle
        let rect = CGRect(x, y, w, height), inner = w - 24
        if level == nil {
            group(rect)
        } else {
            warningBox(rect, 14, s.level, low: t.isDark ? 0.06 : 0.04, to: CGPoint(x: rect.maxX, y: rect.maxY))
        }
        sessionHead(s.level, used: s.used, titles: [s.title, s.title.replacingOccurrences(of: "5-hour session ", with: "Session ")],
                    subtitles: [s.subtitle, s.subtitle.components(separatedBy: " · ")[0]],
                    count: Text(s.countdown, F.tab(17, 700), level ?? t.ink, kern: -0.2),
                    caption: Text(s.caption.uppercased(), F.sf(8.5, 650), (level ?? t.muted).fade(0.8), kern: 0.765), left: x + 11, right: right - 12,
                    ring: level ?? (idle ? t.muted : tone), track: level?.fade(0.18) ?? t.tint(0.12, 0.09), ink: level ?? t.ink)
        y += 48
        if let meter = s.meter {
            // The week's five cells, for the session.
            let track = CGRect(x + 12, y + 2, inner, MeterRenderer.height)
            if let ctx { MeterRenderer.draw(meter, rect: track, theme: t, ctx: ctx) }
            if let ctx, let caret = meter.caret { MeterRenderer.drawCaret(at: caret, trackRect: track, top: track.maxY + 4, theme: t, ctx: ctx) }
            y = track.maxY + (meter.caret == nil ? 0 : 4 + 15)
        } else if s.glide == nil, !idle {
            sessionTimeline(s, CGRect(x + 12, y + 6, inner, 6))
            y += 6 + 6 + 5 + 10
        }
        if let glide = s.glide {
            y += s.meter == nil ? 4 : 8
            self.glide(glide, inset: 12)
        }
        y += 9
        let block = TextBlock(s.forecast, F.sf(12, 450), t.ink.fade(0.86), width: inner - 13, lineHeight: 16)
        let color = idle ? t.muted2 : s.outlook == .blocked ? t.rose : tone
        ctx?.fill(oval(CGRect(x + 12, y + 8 - 3, 6, 6)), color, shadow: idle ? nil : color.fade(0.8), blur: 6)
        draw(block, x: x + 12 + 6 + 7, top: y)
        y += block.height + 12
    }

    /// The 5 hours as a track: used so far, where the recent burn takes it by the reset, and now.
    private func sessionTimeline(_ s: SessionModuleModel, _ rect: CGRect) {
        guard let ctx else { return }
        let colors = s.level == .normal ? t.pacing(s.tone) : warning(s.level), used = rect.width * min(max(s.used, 0), 1)
        ctx.fill(rounded(rect, 3), black(t.isDark ? 0.32 : 0.07))
        if t.isDark { ctx.innerStroke(rounded(rect, 3), white(0.05), width: 0.5) }
        if let p = s.projectedUsed, p > s.used + 0.005 {
            // Striped like a forecast, not a fact.
            let ahead = rounded(rect.part(used - 3, width: rect.width * (p - s.used) + 3), 3)
            ctx.fill(ahead, colors.bottom.fade(t.isDark ? 0.26 : 0.22))
            ctx.hatch(ahead, colors.bottom.fade(0.45), spacing: 4, width: 1.2)
        }
        if used > 0.5 {
            let fill = rounded(rect.part(width: max(used, rect.height)), 3)
            ctx.glow(fill, color: colors.glow, blur: 7, base: colors.bottom)
            ctx.fillVertical(fill, colors.top, colors.bottom)
        }
        // Now: where even pace would have the fill.
        let now = rect.minX + rect.width * min(max(s.elapsed, 0), 1), mid = rect.maxY + 5 + 5
        ctx.fill(rounded(CGRect(now - 1, rect.minY - 3, 2, rect.height + 6), 1), t.ink.fade(0.9), shadow: t.isDark ? black(0.6) : white(0.9), blur: 2)
        let start = Text(s.startLabel ?? "", F.tab(8.5, 600), t.chartLabel), end = Text(s.endLabel ?? "", F.tab(8.5, 600), t.chartLabel)
        draw(start, x: rect.minX, mid: mid)
        draw(end, x: rect.maxX, mid: mid, align: .right)
        let label = Text("NOW", F.sf(8, 700), t.ink.fade(0.62), kern: 0.6)
        if now - label.width / 2 > rect.minX + start.width + 6, now + label.width / 2 < rect.maxX - end.width - 6 {
            draw(label, x: now + 0.3, mid: mid, align: .center)
        }
    }

    // MARK: What's spending it

    /// 12 pt under what's above, what's spending the 5-hour window: one slice per run, then the rest, as a bar with
    /// hairline gaps, and its legend (a dot, the name and its share), wrapping as needed.
    fileprivate func spending(_ m: PaceCardModel) {
        guard let split = m.spending else { return }
        let slices = split.slices, inner = w - 24, font = F.sf(11.5, 500)
        let names = slices.map { Text(Text.shorten($0.label, font: font, width: 150, minimum: 2), font, $0.isOther ? t.muted : t.ink.fade(0.88)) }
        let percents = slices.map { Text($0.percent, F.tab(11.5, 600), t.muted) }
        let placed = flow(zip(names, percents).map { 7 + 5 + $0.width + 4 + $1.width }, gap: 12, width: inner)
        let rect = CGRect(x, y + 12, w, 11 + 15 + 8 + 8 + 9 + CGFloat((placed.last?.line ?? 0) + 1) * 17 + 8)
        y = rect.maxY
        out?.add(rect, tooltip: "Share of what \(m.provider.displayName) is spending right now\n"
            + slices.map { "\($0.label) · \($0.percent)" }.joined(separator: "\n"))
        guard let ctx else { return }
        group(rect)
        let bar = CGRect(rect.minX + 12, rect.minY + 11 + 15 + 8, inner, 8), base = baseline(top: rect.minY + 11, font: F.sf(12.5, 650), lineHeight: 15)
        text(split.title, F.sf(12.5, 650), x: bar.minX, baseline: base)
        text("5-HOUR WINDOW · NOW", F.sf(8.5, 650), t.muted, x: bar.maxX + 0.765, baseline: base, .right, kern: 0.765)

        // The colors of the runs' slices: the provider's own family, then neutral for the rest.
        let b = Brand.of(m.provider)
        let family = t.isDark ? [b.light, b.base, b.deep.blended(withFraction: 0.25, of: .white) ?? b.deep] : [b.base, b.light, b.deep]
        let colors = slices.enumerated().map { i, s in s.isOther ? t.tint(0.22, 0.15) : family[i % family.count] }
        let room = inner - 2 * CGFloat(max(0, slices.count - 1))
        ctx.fill(rounded(bar, 4), black(t.isDark ? 0.32 : 0.07))
        ctx.clipped(to: rounded(bar, 4)) {
            var left: CGFloat = 0
            for (i, s) in slices.enumerated() {
                let width = i == slices.count - 1 ? bar.width - left : max(3, room * s.share)
                ctx.fillVertical(rectangle(bar.part(left, width: max(0, width))), colors[i].blended(withFraction: 0.18, of: .white) ?? colors[i], colors[i])
                left += width + 2
            }
        }
        for (i, at) in placed.enumerated() {
            let x = bar.minX + at.x, mid = bar.maxY + 9 + CGFloat(at.line) * 17 + 17 / 2
            dot(x: x, mid: mid, d: 7, colors[i])
            draw(names[i], x: x + 12, mid: mid)
            draw(percents[i], x: x + 12 + names[i].width + 4, mid: mid)
        }
    }

    // MARK: Keys

    /// "━ This week  ─ Fable  ▮ 5-hour sessions  × 1 limit hit", wrapping as needed, with 8 pt under: the first at full
    /// strength, the rest dimmed.
    fileprivate func keys(_ keys: [LimitsKey]) {
        let marks = keys.map { key -> CGFloat in key.mark == .bar ? 5 : key.mark == .cross ? 6 : 14 }
        let labels = keys.map { Text($0.text, F.sf(10.5, 600), t.ink, kern: 0.21) }
        let placed = flow(zip(marks, labels).map { $0 + 6 + $1.width }, gap: 12, width: w), top = y
        y += CGFloat(placed.last?.line ?? 0) * (13 + 4) + 13 + 8
        for (i, at) in placed.enumerated() {
            let x = self.x + at.x, mid = top + CGFloat(at.line) * (13 + 4) + 13 / 2
            ctx?.withAlpha(i > 0 ? 0.62 : 1) {
                switch keys[i].mark {
                case .line: ctx?.fill(rounded(CGRect(x, mid - 1, 14, 2), 1), t.ink)
                case .ghost: ctx?.fill(CGRect(x, mid - 0.5, 14, 1), t.ink.fade(0.7))
                case .bar: ctx?.fill(GlideChartRenderer.topRounded(CGRect(x, mid - 4.5, 5, 9), 1.5), GlideChartRenderer.laneBarStrong(t))
                case .cross: ctx?.stroke(cross(CGPoint(x: x + 3, y: mid), 2.4), t.rose, width: 1.6, cap: .round)
                }
                draw(labels[i], x: x + marks[i] + 6, mid: mid)
            }
        }
    }

    // MARK: Verdict, fault, rows

    fileprivate func verdict(_ v: VerdictModel) {
        y += 12
        if let ctx { BadgeRenderer.draw(v.title, state: v.state, origin: CGPoint(x: x, y: y), theme: t, ctx: ctx) }
        text(v.multiple, F.mono(11, 600), t.muted, x: right, mid: y + 11.5, .right)
        let primary = TextBlock(v.primary, F.sf(14), t.ink, width: w, lineHeight: 19.3, kern: -0.07)
        let secondary = v.secondary.isEmpty ? nil : TextBlock(v.secondary, F.sf(12.5), t.muted, width: w, lineHeight: 17.25)
        draw(primary, x: x, top: y + 23 + 8)
        draw(secondary, x: x, top: y + 23 + 8 + primary.height + 3)
        y += 23 + 8 + primary.height + (secondary.map { 3 + $0.height } ?? 0)
    }

    fileprivate func fault(_ f: FaultBannerModel) {
        let message = TextBlock(f.message, F.sf(12.5, 600), t.ink, width: w - 54, lineHeight: 16)
        let rect = CGRect(x, y + 12, w, message.height + (f.detail == nil ? 0 : 16) + 18), icon = CGRect(rect.minX + 10, rect.minY + 9, 22, 22)
        y = rect.maxY
        ctx?.box(rect, 13, t.rose.fade(t.isDark ? 0.11 : 0.08), stroke: t.rose.fade(t.isDark ? 0.28 : 0.32), 1)
        ctx?.fill(rounded(icon, 6.5), t.rose.fade(0.18))
        if let ctx { Glyph.warning(in: icon.insetBy(dx: 4.5, dy: 4.5), fill: t.rose, ink: t.cardSolid, ctx: ctx) }
        draw(message, x: icon.maxX + 10, top: rect.minY + 9 + 3)
        text(f.detail ?? "", F.tab(11.5, 500), t.muted, x: icon.maxX + 10, top: rect.minY + 12 + message.height, line: 16)
    }

    /// 12 pt under what's above, label · value rows in one group, each 38 pt behind its icon tile.
    func detailRows(_ rows: [DetailRowModel]) {
        let box = CGRect(x, y + 12, w, CGFloat(rows.count) * 38)
        y = box.maxY
        group(box)
        for (i, row) in rows.enumerated() {
            let r = box.part(0, CGFloat(i) * 38, height: 38), icon = r.icon(10, 22)
            if row.tooltip != nil { out?.add(r, tooltip: row.tooltip) }
            guard let ctx else { continue }
            if i > 0 { ctx.fill(r.part(height: 0.5), t.separator) }
            func iconTile(_ color: NSColor? = nil) { ctx.fill(rounded(icon, 6.5), color ?? t.tint(0.07, 0.05)) }
            switch row.icon {
            case .ring(let used, let level):
                iconTile()
                Glyph.ring(in: icon.insetBy(dx: 4, dy: 4), fraction: used, color: level == .normal ? t.ink.fade(t.isDark ? 0.93 : 0.8) : t.session(level),
                           track: t.tint(0.14, 0.12), ctx: ctx)
            case .hourglass(let highlight):
                let lit = highlight || row.highlight
                iconTile(lit ? rgb(0x4A8EFF, 0.18) : nil)
                Glyph.hourglass(in: icon.insetBy(dx: 6.8, dy: 5), color: lit ? t.azureLight : t.muted, ctx: ctx)
            case .coin(let p):
                let b = Brand.of(p)
                iconTile(b.base.fade(0.2))
                Glyph.coin(in: icon.insetBy(dx: 4.5, dy: 4.5), color: t.isDark ? b.light : b.base, ctx: ctx)
            }
            text(row.label, F.sf(12.5), t.muted, x: icon.maxX + 10, mid: r.midY)
            let suffix = row.suffix.map { Text($0, F.tab(12.5, 500), t.muted) }
            if let suffix { draw(suffix, x: r.maxX - 10, mid: r.midY, align: .right) }
            text(row.value, F.tab(12.5, 600), row.highlight ? t.azureLight : t.ink, x: r.maxX - 10 - (suffix.map { $0.width + 5 } ?? 0), mid: r.midY, .right)
        }
    }
}
