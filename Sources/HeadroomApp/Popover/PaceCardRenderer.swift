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
            c.y += 28
            // 2. Session banner (≥ 75% used), directly under the header. What's spending the 5-hour window sits with
            // it while the session warns.
            if let s = m.session {
                c.y += 12
                c.sessionBanner(s)
                c.spending(m)
            }
            // Fault banner replaces the callout; shown high so the reason is never missed.
            if let f = m.fault {
                c.y += 12
                c.fault(f)
            }
            // 3. The reservoir: what's left as a level, the number on it, and when it renews.
            if let hero = m.hero {
                let rect = CGRect(x: c.x, y: c.y + 14, width: c.w, height: CGFloat(Reservoir.height))
                if let ctx = c.ctx {
                    ReservoirRenderer.draw(hero, state: m.meter?.state ?? .onPace, filled: m.showsMeter, dim: m.meter?.opacity ?? 1,
                                           rect: rect, theme: theme, ctx: ctx)
                }
                c.out?.add(rect, tooltip: hero.tooltip)
                c.y = rect.maxY
            }
            // 4. Every other limit, each a small reservoir of its own.
            if !m.siblings.isEmpty {
                let rect = CGRect(x: c.x, y: c.y + 8, width: c.w, height: SiblingRenderer.height(m.siblings.count))
                if let ctx = c.ctx {
                    SiblingRenderer.draw(m.siblings, provider: m.provider, dim: m.fault == nil ? 1 : m.meter?.opacity ?? 1, rect: rect, theme: theme,
                        ctx: ctx)
                }
                c.y = rect.maxY
            }
            if let note = m.gapNote {
                c.text(note, F.sf(11.5, 450), theme.muted, x: c.x + 3, baseline: baseline(top: c.y + 7, font: F.sf(11.5, 450), lineHeight: 14))
                c.y += 7
                c.y += 14
            }
            // 5. Keys, then one chart: the lead's glide with the lane under it on the same time axis.
            if let g = m.glide, m.showsGlide {
                if m.keys.isEmpty {
                    c.y += m.hero != nil ? 12 : 18
                } else {
                    c.y += m.hero != nil ? 14 : 18
                    c.keys(m.keys)
                }
                let h = GlideChartRenderer.height(width: c.w, lane: m.lane != nil)
                if let ctx = c.ctx {
                    GlideChartRenderer.draw(g, lane: m.lane, rect: CGRect(x: c.x, y: c.y, width: c.w, height: h), theme: theme, ctx: ctx, out: c.out)
                }
                c.y += h
            }
            // 6. Verdict.
            if let v = m.verdict {
                c.y += 12
                c.verdict(v)
            }
            if m.session == nil { c.spending(m) }
            // 7. Callout (at most one).
            if let callout = m.callout, m.fault == nil {
                c.y += 10
                c.callout(callout.text, tint: callout.kind == .limitOut ? theme.rose : theme.azure, spark: callout.kind == .earlyReset)
            }
            // 8. Detail rows.
            if !m.rows.isEmpty {
                c.y += 12
                c.detailRows(m.rows)
            }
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

    /// The provider's tile and name, its plan pill ("MAX", "PLUS"; spec §2 rule 2: text in the tone, a 10% tone fill
    /// and a 0.5 pt inner stroke at 42%), and how fresh the reading is on the right.
    func paceHeader(_ m: PaceCardModel) {
        guard let ctx else { return }
        BrandMark.drawTile(m.provider, in: CGRect(x: x, y: y, width: 28, height: 28), theme: t, ctx: ctx)
        let mid = y + 14
        let name = Text(m.provider.displayName, F.sf(15, 650), t.ink, kern: -0.075)
        name.draw(x: x + 28 + 9, capCenter: mid, in: ctx)
        if let plan = m.plan {
            let brand = Brand.of(m.provider)
            let label = Text(plan, F.sf(9.5, 700), brand.tone(t), kern: 0.95)
            let r = CGRect(x: x + 37 + name.width + 9, y: mid - 8.2, width: label.width + 12 - 0.95, height: 16.4)
            ctx.box(r, 6, brand.tone(t, ProviderTone.pillFill), stroke: brand.tone(t, ProviderTone.pillStroke))
            label.draw(x: r.minX + 6, capCenter: r.midY + 0.5, in: ctx)
        }
        let fresh = Text(m.freshness.text, F.tab(11.5, 500), t.muted)
        fresh.draw(x: right, capCenter: mid, align: .right, in: ctx)
        let dotX = right - fresh.width - 6 - 3
        drawStatusDot(center: CGPoint(x: dotX, y: mid), color: t.freshness(m.freshness.status), ctx: ctx)
        out?.add(CGRect(x: dotX - 8, y: mid - 9, width: right - dotX + 8, height: 18), tooltip: m.freshness.tooltip)
    }

    // MARK: Session

    /// A box for a group of rows or a panel inside a card.
    private func group(_ rect: CGRect) { ctx?.box(rect, 14, t.groupFill, stroke: t.groupBorder) }

    /// The amber or rose a warning session is washed and edged in.
    private func warning(_ level: SessionLevel) -> (base: NSColor, edge: NSColor) {
        level == .amber ? (rgb(0xF4A51F), rgb(0xFFC248)) : (rgb(0xEE3459), rgb(0xFF6982))
    }

    /// The grammar the session's banner and its module share, in the 48 pt from the cursor: a ring of the window
    /// used (a pause once it's blocked), the title over its subtitle, and the countdown over its caption.
    private func sessionHead(_ level: SessionLevel, used: Double, title: String, subtitle: String, count: Text, caption: Text, left: CGFloat, right: CGFloat,
                             ring: NSColor, track: NSColor, ink: NSColor) {
        guard let ctx else { return }
        let ringRect = CGRect(x: left, y: y + 13, width: 22, height: 22)
        Glyph.ring(in: ringRect, fraction: level == .blocked ? 1 : CGFloat(used), color: ring, track: track, ctx: ctx)
        if level == .blocked { Glyph.pause(in: CGRect(x: ringRect.midX - 3.4, y: ringRect.midY - 4, width: 6.8, height: 8), color: ring, ctx: ctx) }
        let tx = ringRect.maxX + 10
        Text(title, F.sf(12.5, 650), ink).draw(x: tx, baseline: baseline(top: y + 9, font: F.sf(12.5, 650), lineHeight: 15), in: ctx)
        Text(subtitle, F.tab(12, 400), t.muted).draw(x: tx, baseline: baseline(top: y + 9 + 15 + 1, font: F.sf(12), lineHeight: 14.4), in: ctx)
        count.draw(x: right, baseline: y + 9 + 15, align: .right, in: ctx)
        caption.draw(x: right + 0.765, baseline: y + 9 + 15 + 3 + 9.5, align: .right, in: ctx)
    }

    fileprivate func sessionBanner(_ s: SessionBannerModel) {
        let rect = CGRect(x: x, y: y, width: w, height: 48)
        if let ctx {
            let c = t.session(s.level), (base, edge) = warning(s.level), shape = rounded(rect, 13)
            ctx.fillLinear(shape, [base.fade(t.isDark ? 0.17 : 0.14), base.fade(t.isDark ? 0.07 : 0.05)],
                           from: CGPoint(x: rect.minX, y: rect.midY), to: CGPoint(x: rect.maxX, y: rect.midY))
            ctx.innerStroke(shape, edge.fade(t.isDark ? 0.30 : 0.45), width: 1)
            sessionHead(s.level, used: s.used, title: s.title, subtitle: s.subtitle, count: Text(s.countdown, F.tab(17, 700), c),
                        caption: Text(s.caption.uppercased(), F.sf(8.5, 650), c.fade(0.75), kern: 0.765), left: x + 9, right: right - 11,
                        ring: c, track: c.fade(0.18), ink: c)
        }
        y += 48
    }

    /// The detailed 5-hour panel, `height` tall: the head, then the session's meter, timeline or glide, and where
    /// it's heading as a toned dot and one plain sentence.
    fileprivate func sessionModule(_ s: SessionModuleModel, height: CGFloat) {
        let warn = s.level >= .amber, level = t.session(s.level), tone = t.pacing(s.tone)
        let inner = w - 24
        if let ctx {
            let rect = CGRect(x: x, y: y, width: w, height: height)
            if warn {
                let (base, edge) = warning(s.level), shape = rounded(rect, 14)
                ctx.fillLinear(shape, [base.fade(t.isDark ? 0.17 : 0.14), base.fade(t.isDark ? 0.06 : 0.04)],
                               from: CGPoint(x: rect.minX, y: rect.minY), to: CGPoint(x: rect.maxX, y: rect.maxY))
                ctx.innerStroke(shape, edge.fade(t.isDark ? 0.30 : 0.45), width: 1)
            } else {
                group(rect)
            }
            let count = Text(s.countdown, F.tab(17, 700), warn ? level : t.ink, kern: -0.2)
            let caption = Text(s.caption.uppercased(), F.sf(8.5, 650), (warn ? level : t.muted).fade(0.8), kern: 0.765)
            // Narrow cards drop words rather than collide with the countdown.
            let tx = x + 11 + 22 + 10, edge = right - 12
            sessionHead(s.level, used: s.used,
                        title: Text.first([s.title, s.title.replacingOccurrences(of: "5-hour session ", with: "Session ")], font: F.sf(12.5, 650),
                                          fitting: edge - count.width - 10 - tx),
                        subtitle: Text.first([s.subtitle, s.subtitle.components(separatedBy: " · ").first ?? s.subtitle], font: F.tab(12, 400),
                                             fitting: edge - caption.width - 10 - tx),
                        count: count, caption: caption, left: x + 11, right: edge, ring: warn ? level : (s.outlook == .idle ? t.muted : tone.text),
                        track: warn ? level.fade(0.18) : (t.isDark ? white(0.12) : black(0.09)), ink: warn ? level : t.ink)
        }
        y += 48
        if let meter = s.meter {
            // The week's five cells, for the session.
            let track = CGRect(x: x + 12, y: y + 2, width: inner, height: MeterRenderer.height)
            if let ctx {
                MeterRenderer.draw(meter, rect: track, theme: t, ctx: ctx)
                if let caret = meter.caret { MeterRenderer.drawCaret(at: caret, trackRect: track, top: track.maxY + 4, theme: t, ctx: ctx) }
            }
            y += 2 + MeterRenderer.height + (meter.caret == nil ? 0 : 4 + 15)
        }
        if s.meter == nil, s.glide == nil, s.outlook != .idle {
            sessionTimeline(s, CGRect(x: x + 12, y: y + 6, width: inner, height: 6))
            y += 6 + 6 + 5 + 10
        }
        if let g = s.glide {
            let gap: CGFloat = s.meter == nil ? 4 : 8, h = GlideChartRenderer.height(width: inner)
            if let ctx { GlideChartRenderer.draw(g, rect: CGRect(x: x + 12, y: y + gap, width: inner, height: h), theme: t, ctx: ctx) }
            y += gap + h
        }
        y += 9
        let block = TextBlock(s.forecast, F.sf(12, 450), t.ink.fade(0.86), width: w - 24 - 13, lineHeight: 16)
        let dotColor = s.outlook == .idle ? t.muted2 : (s.outlook == .blocked ? t.rose : tone.text)
        ctx?.fill(oval(CGRect(x: x + 12, y: y + 8 - 3, width: 6, height: 6)), dotColor, shadow: s.outlook == .idle ? nil : dotColor.fade(0.8), blur: 6)
        draw(block, x: x + 12 + 6 + 7, top: y)
        y += block.height + 12
    }

    /// The 5 hours as a track: used so far, where the recent burn takes it by the reset, and now.
    private func sessionTimeline(_ s: SessionModuleModel, _ rect: CGRect) {
        guard let ctx else { return }
        let track = rounded(rect, 3)
        ctx.fill(track, t.isDark ? black(0.32) : black(0.07))
        if t.isDark { ctx.innerStroke(track, white(0.05), width: 0.5) }
        let pacing = t.pacing(s.tone)
        let colors: (top: NSColor, bottom: NSColor, glow: NSColor) = switch s.level {
        case .amber: (rgb(0xFFDA7A), rgb(0xF4A51F), rgb(0xF4A51F, 0.5))
        case .rose, .blocked: (rgb(0xFF8FA2), rgb(0xEE3459), rgb(0xEE3459, 0.55))
        case .normal: (pacing.top, pacing.bottom, pacing.glow)
        }
        let usedW = rect.width * CGFloat(min(max(s.used, 0), 1))
        if let p = s.projectedUsed, p > s.used + 0.005 {
            // Striped like a forecast, not a fact.
            let shape = rounded(CGRect(x: rect.minX + usedW - 3, y: rect.minY, width: rect.width * CGFloat(p - s.used) + 3, height: rect.height), 3)
            ctx.fill(shape, colors.bottom.fade(t.isDark ? 0.26 : 0.22))
            ctx.hatch(shape, colors.bottom.fade(0.45), spacing: 4, width: 1.2)
        }
        if usedW > 0.5 {
            let fill = rounded(CGRect(x: rect.minX, y: rect.minY, width: max(usedW, rect.height), height: rect.height), 3)
            ctx.glow(fill, color: colors.glow, blur: 7, base: colors.bottom)
            ctx.fillVertical(fill, colors.top, colors.bottom)
        }
        // Now: where even pace would have the fill.
        let nx = rect.minX + rect.width * CGFloat(min(max(s.elapsed, 0), 1))
        ctx.fill(rounded(CGRect(x: nx - 1, y: rect.minY - 3, width: 2, height: rect.height + 6), 1), t.ink.fade(0.9),
                 shadow: t.isDark ? black(0.6) : white(0.9), blur: 2)
        let mid = rect.maxY + 5 + 5
        let start = s.startLabel.map { Text($0, F.tab(8.5, 600), t.chartLabel) }, end = s.endLabel.map { Text($0, F.tab(8.5, 600), t.chartLabel) }
        start?.draw(x: rect.minX, capCenter: mid, in: ctx)
        end?.draw(x: rect.maxX, capCenter: mid, align: .right, in: ctx)
        let now = Text("NOW", F.sf(8, 700), t.ink.fade(0.62), kern: 0.6)
        if nx - now.width / 2 > rect.minX + (start?.width ?? 0) + 6, nx + now.width / 2 < rect.maxX - (end?.width ?? 0) - 6 {
            now.draw(x: nx + 0.3, capCenter: mid, align: .center, in: ctx)
        }
    }

    // MARK: What's spending it

    /// 12 pt under what's above, what's spending the 5-hour window: one slice per run, then the rest, as a bar with
    /// hairline gaps, and its legend (a dot, the name and its share), wrapping as needed.
    fileprivate func spending(_ m: PaceCardModel) {
        guard let split = m.spending else { return }
        let slices = split.slices
        let inner = w - 24, labelFont = F.sf(11.5, 500), percentFont = F.tab(11.5, 600)
        let labels = slices.map { Text.shorten($0.label, font: labelFont, width: 150, minimum: 2) }
        let widths = zip(slices, labels).map { 7 + 5 + Text($1, labelFont, .black).width + 4 + Text($0.percent, percentFont, .black).width }
        let placed = flow(widths, gap: 12, width: inner)
        let rect = CGRect(x: x, y: y + 12, width: w, height: 11 + 15 + 8 + 8 + 9 + CGFloat((placed.last?.line ?? 0) + 1) * 17 + 8)
        y = rect.maxY
        out?.add(rect, tooltip: "Share of what \(m.provider.displayName) is spending right now\n"
            + slices.map { "\($0.label) · \($0.percent)" }.joined(separator: "\n"))
        guard let ctx else { return }
        group(rect)
        let left = rect.minX + 12, top = rect.minY + 11
        let titleBase = baseline(top: top, font: F.sf(12.5, 650), lineHeight: 15)
        Text(split.title, F.sf(12.5, 650), t.ink).draw(x: left, baseline: titleBase, in: ctx)
        Text("5-HOUR WINDOW · NOW", F.sf(8.5, 650), t.muted, kern: 0.765).draw(x: left + inner + 0.765, baseline: titleBase, align: .right, in: ctx)

        // The colors of the runs' slices: the provider's own family, then neutral for the rest.
        let b = Brand.of(m.provider)
        let family = t.isDark ? [b.light, b.base, b.deep.blended(withFraction: 0.25, of: .white) ?? b.deep] : [b.base, b.light, b.deep]
        let colors = slices.enumerated().map { i, s in s.isOther ? (t.isDark ? white(0.22) : black(0.15)) : family[i % family.count] }
        let bar = CGRect(x: left, y: top + 15 + 8, width: inner, height: 8)
        ctx.fill(rounded(bar, 4), t.isDark ? black(0.32) : black(0.07))
        let gap: CGFloat = 2
        let room = inner - gap * CGFloat(max(0, slices.count - 1))
        ctx.clipped(to: rounded(bar, 4)) {
            var sx = bar.minX
            for (i, s) in slices.enumerated() {
                let sw = i == slices.count - 1 ? bar.maxX - sx : max(3, room * CGFloat(s.share))
                ctx.fillVertical(CGPath(rect: CGRect(x: sx, y: bar.minY, width: max(0, sw), height: bar.height), transform: nil),
                                 colors[i].blended(withFraction: 0.18, of: .white) ?? colors[i], colors[i])
                sx += sw + gap
            }
        }
        for (i, at) in placed.enumerated() {
            let lx = left + at.x, mid = bar.maxY + 9 + CGFloat(at.line) * 17 + 17 / 2
            dot(x: lx, mid: mid, d: 7, colors[i])
            let name = Text(labels[i], labelFont, slices[i].isOther ? t.muted : t.ink.fade(0.88))
            name.draw(x: lx + 12, capCenter: mid, in: ctx)
            Text(slices[i].percent, percentFont, t.muted).draw(x: lx + 12 + name.width + 4, capCenter: mid, in: ctx)
        }
    }

    // MARK: Keys

    /// "━ This week  ─ Fable  ▮ 5-hour sessions  × 1 limit hit", wrapping as needed, with 8 pt under: the first at full
    /// strength, the rest dimmed.
    fileprivate func keys(_ keys: [LimitsKey]) {
        let font = F.sf(10.5, 600)
        let marks: [LimitsKey.Mark: CGFloat] = [.line: 14, .ghost: 14, .bar: 5, .cross: 6]
        let placed = flow(keys.map { marks[$0.mark]! + 6 + Text($0.text, font, .black, kern: 0.21).width }, gap: 12, width: w)
        let top = y
        y += CGFloat((placed.last?.line ?? 0) + 1) * 13 + CGFloat(placed.last?.line ?? 0) * 4 + 8
        guard let ctx else { return }
        for (i, (key, at)) in zip(keys, placed).enumerated() {
            let mx = x + at.x, mid = top + CGFloat(at.line) * (13 + 4) + 13 / 2
            ctx.withAlpha(i > 0 ? 0.62 : 1) {
                switch key.mark {
                case .line: ctx.fill(rounded(CGRect(x: mx, y: mid - 1, width: 14, height: 2), 1), t.ink)
                case .ghost: ctx.fill(CGRect(x: mx, y: mid - 0.5, width: 14, height: 1), t.ink.fade(0.7))
                case .bar: ctx.fill(GlideChartRenderer.topRounded(mx, mid - 4.5, 5, 9, 1.5), GlideChartRenderer.laneBarStrong(t))
                case .cross:
                    let p = CGMutablePath()
                    p.addPath(line(mx + 0.6, mid - 2.4, mx + 5.4, mid + 2.4))
                    p.addPath(line(mx + 5.4, mid - 2.4, mx + 0.6, mid + 2.4))
                    ctx.stroke(p, t.rose, width: 1.6, cap: .round)
                }
                Text(key.text, font, t.ink, kern: 0.21).draw(x: mx + marks[key.mark]! + 6, capCenter: mid, in: ctx)
            }
        }
    }

    // MARK: Verdict, fault, rows

    fileprivate func verdict(_ v: VerdictModel) {
        let primary = TextBlock(v.primary, F.sf(14), t.ink, width: w, lineHeight: 19.3, kern: -0.07)
        let secondary = v.secondary.isEmpty ? nil : TextBlock(v.secondary, F.sf(12.5), t.muted, width: w, lineHeight: 17.25)
        if let ctx { BadgeRenderer.draw(v.title, state: v.state, origin: CGPoint(x: x, y: y), theme: t, ctx: ctx) }
        text(v.multiple, F.mono(11, 600), t.muted, x: right, mid: y + 11.5, align: .right)
        draw(primary, x: x, top: y + 23 + 8)
        draw(secondary, x: x, top: y + 23 + 8 + primary.height + 3)
        y += 23 + 8 + primary.height + (secondary.map { 3 + $0.height } ?? 0)
    }

    fileprivate func fault(_ f: FaultBannerModel) {
        let message = TextBlock(f.message, F.sf(12.5, 600), t.ink, width: w - 54, lineHeight: 16)
        let rect = CGRect(x: x, y: y, width: w, height: message.height + (f.detail == nil ? 0 : 16) + 18)
        y += rect.height
        guard let ctx else { return }
        ctx.box(rect, 13, t.rose.fade(t.isDark ? 0.11 : 0.08), stroke: t.rose.fade(t.isDark ? 0.28 : 0.32), 1)
        let icon = CGRect(x: rect.minX + 10, y: rect.minY + 9, width: 22, height: 22)
        ctx.fill(rounded(icon, 6.5), t.rose.fade(0.18))
        Glyph.warning(in: icon.insetBy(dx: 4.5, dy: 4.5), fill: t.rose, ink: t.cardSolid, ctx: ctx)
        message.draw(x: icon.maxX + 10, top: rect.minY + 9 + 3, in: ctx)
        if let d = f.detail {
            Text(d, F.tab(11.5, 500), t.muted)
                .draw(x: icon.maxX + 10, baseline: baseline(top: rect.minY + 12 + message.height, font: F.sf(11.5, 500), lineHeight: 16), in: ctx)
        }
    }

    /// Label · value rows in one group, each 38 pt behind its icon tile.
    func detailRows(_ rows: [DetailRowModel]) {
        let rowHeight: CGFloat = 38, top = y
        group(CGRect(x: x, y: y, width: w, height: CGFloat(rows.count) * rowHeight))
        y += CGFloat(rows.count) * rowHeight
        for (i, row) in rows.enumerated() {
            let r = CGRect(x: x, y: top + CGFloat(i) * rowHeight, width: w, height: rowHeight)
            if row.tooltip != nil { out?.add(r, tooltip: row.tooltip) }
            guard let ctx else { continue }
            if i > 0 { ctx.fill(CGRect(x: r.minX, y: r.minY, width: r.width, height: 0.5), t.separator) }
            let icon = CGRect(x: r.minX + 10, y: r.midY - 11, width: 22, height: 22)
            let plain = t.isDark ? white(0.07) : black(0.05)
            switch row.icon {
            case .ring(let used, let level):
                ctx.fill(rounded(icon, 6.5), plain)
                Glyph.ring(in: icon.insetBy(dx: 4, dy: 4), fraction: CGFloat(used),
                    color: level == .normal ? t.ink.fade(t.isDark ? 0.93 : 0.8) : t.session(level),
                           track: t.isDark ? white(0.14) : black(0.12), ctx: ctx)
            case .hourglass(let highlight):
                let lit = highlight || row.highlight
                ctx.fill(rounded(icon, 6.5), lit ? rgb(0x4A8EFF, 0.18) : plain)
                Glyph.hourglass(in: CGRect(x: icon.midX - 4.2, y: icon.midY - 6, width: 8.4, height: 12), color: lit ? t.azureLight : t.muted, ctx: ctx)
            case .coin(let p):
                let b = Brand.of(p)
                ctx.fill(rounded(icon, 6.5), b.base.fade(0.2))
                Glyph.coin(in: CGRect(x: icon.midX - 6.5, y: icon.midY - 6.5, width: 13, height: 13), color: t.isDark ? b.light : b.base, ctx: ctx)
            }
            Text(row.label, F.sf(12.5), t.muted).draw(x: icon.maxX + 10, capCenter: r.midY, in: ctx)
            let suffix = row.suffix.map { Text($0, F.tab(12.5, 500), t.muted) }
            suffix?.draw(x: r.maxX - 10, capCenter: r.midY, align: .right, in: ctx)
            Text(row.value, F.tab(12.5, 600), row.highlight ? t.azureLight : t.ink)
                .draw(x: suffix.map { r.maxX - 10 - $0.width - 5 } ?? r.maxX - 10, capCenter: r.midY, align: .right, in: ctx)
        }
    }
}
