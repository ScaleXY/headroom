import AppKit
import HeadroomKit
import HeadroomPresent

/// The tiles under the reservoir: every other limit on the plan as a small reservoir of its own.
/// Two sit side by side, one takes the whole row, and more than two stack as rows. They stay
/// neutral until a limit itself is getting tight, so the lead keeps the card's only color.
@MainActor
enum SiblingRenderer {
    typealias Tile = Reservoir.Tile

    private static let numberFont = F.sf(22, 700, tabular: true), percentFont = F.sf(10.5, 700)
    private static let rowNumberFont = F.sf(17, 700, tabular: true), rowPercentFont = F.sf(9.5, 700)
    private static let nameFont = F.sf(12.5, 600)
    private static let lineFont = F.sf(11, 500), tightLineFont = F.sf(10.5, 500)

    static func height(_ count: Int) -> CGFloat { CGFloat(Tile.height(count: count)) }

    static func draw(_ tiles: [SiblingModel], provider: Provider, dim: Double, rect: CGRect, theme: Theme, ctx: CGContext) {
        if tiles.count > Tile.maxAcross {
            let h = CGFloat(Tile.rowHeight), gap = CGFloat(Tile.rowGap)
            // One column for the numbers, so the names line up.
            let column = tiles.map { numberWidth($0, font: rowNumberFont, percent: rowPercentFont) }.max() ?? 0
            for (i, t) in tiles.enumerated() {
                let r = CGRect(x: rect.minX, y: rect.minY + CGFloat(i) * (h + gap), width: rect.width, height: h)
                tile(t, rect: r, radius: CGFloat(Tile.rowRadius), dim: dim, theme: theme, ctx: ctx) { drawRow(t, provider: provider, column: column, rect: r, theme: theme, ctx: ctx) }
            }
            return
        }
        let gap = CGFloat(Tile.gap), n = CGFloat(tiles.count)
        let w = (rect.width - gap * (n - 1)) / n
        for (i, t) in tiles.enumerated() {
            let r = CGRect(x: rect.minX + CGFloat(i) * (w + gap), y: rect.minY, width: w, height: rect.height)
            tile(t, rect: r, radius: CGFloat(Tile.radius), dim: dim, theme: theme, ctx: ctx) { drawTile(t, provider: provider, rect: r, theme: theme, ctx: ctx) }
        }
    }

    /// The recessed track with its fill, then `content` on top.
    private static func tile(_ t: SiblingModel, rect: CGRect, radius: CGFloat, dim: Double, theme: Theme, ctx: CGContext, content: () -> Void) {
        let alpha = CGFloat(dim * (t.moot ? Tile.mootAlpha : 1))
        let track = Tile.track(dark: theme.isDark)
        let shape = rounded(rect, radius)
        ctx.withState {
            if alpha < 1 {
                ctx.setAlpha(alpha)
                ctx.beginTransparencyLayer(auxiliaryInfo: nil)
            }
            ctx.fill(shape, ReservoirRenderer.color(track.fill))
            ctx.withState {
                ctx.addPath(shape); ctx.clip()
                drawFill(t, rect: rect, theme: theme, ctx: ctx)
                content()
            }
            ctx.innerStroke(shape, ReservoirRenderer.color(track.stroke), width: 1)
            if alpha < 1 { ctx.endTransparencyLayer() }
        }
    }

    private static func drawFill(_ t: SiblingModel, rect: CGRect, theme: Theme, ctx: CGContext) {
        let w = CGFloat(Reservoir.fillWidth(percentLeft: t.percentLeft, width: Double(rect.width)))
        guard w > 0 else { return }
        let r = CGRect(x: rect.minX, y: rect.minY, width: w, height: rect.height)
        let path = CGPath(rect: r, transform: nil)
        let from = CGPoint(x: r.minX, y: r.midY), to = CGPoint(x: r.maxX, y: r.midY)
        let full = Reservoir.isFull(percentLeft: t.percentLeft)
        if let warning = t.warning {
            let p = Reservoir.palette(warning, dark: theme.isDark)
            ctx.fillLinear(path, [ReservoirRenderer.color(p.deep).fade(CGFloat(Tile.warnDeep)), ReservoirRenderer.color(p.light).fade(CGFloat(Tile.warnLight))], from: from, to: to)
            guard !full else { return }
            ctx.fill(rounded(CGRect(x: r.maxX - 1.5, y: r.minY + 9, width: 1.5, height: r.height - 18), 0.75), ReservoirRenderer.color(p.text))
            return
        }
        let fill = Tile.fill(dark: theme.isDark)
        ctx.fillLinear(path, [ReservoirRenderer.color(fill.from), ReservoirRenderer.color(fill.to)], from: from, to: to)
        if !full { ctx.fill(CGPath(rect: CGRect(x: r.maxX - 1, y: r.minY, width: 1, height: r.height), transform: nil), ReservoirRenderer.color(fill.edge)) }
    }

    private static func numberWidth(_ t: SiblingModel, font: NSFont, percent: NSFont) -> CGFloat {
        Text("\(t.percentLeft)", font, .black, kern: -0.5).width + 0.5 + Text("%", percent, .black).width
    }

    private static func numberColor(_ t: SiblingModel, theme: Theme) -> NSColor {
        if let w = t.warning { return ReservoirRenderer.color(Reservoir.palette(w, dark: theme.isDark).text) }
        return t.quiet ? theme.muted : theme.ink
    }

    /// The digits with a small raised "%"; returns the right edge.
    private static func drawNumber(_ t: SiblingModel, x: CGFloat, midY: CGFloat, font: NSFont, percent: NSFont, theme: Theme, ctx: CGContext) -> CGFloat {
        let color = numberColor(t, theme: theme)
        let digits = Text("\(t.percentLeft)", font, color, kern: -0.5)
        let base = midY + font.capHeight / 2
        digits.draw(x: x, baseline: base, in: ctx)
        let pct = Text("%", percent, color.fade(0.85))
        pct.draw(x: x + digits.width + 0.5, baseline: base - font.capHeight + percent.capHeight, in: ctx)
        return x + digits.width + 0.5 + pct.width
    }

    /// The name, with a glowing dot in the provider's tone while its model is in use; returns the right edge.
    private static func drawName(_ t: SiblingModel, provider: Provider, x: CGFloat, room: CGFloat, capCenter: CGFloat, theme: Theme, ctx: CGContext) -> CGFloat {
        let dotRoom: CGFloat = t.inUse ? 11 : 0
        let name = Text(PaceCardRenderer.fit([t.name, t.shortName], font: nameFont, width: room - dotRoom), nameFont, t.quiet ? theme.ink.fade(0.82) : theme.ink)
        name.draw(x: x, capCenter: capCenter, in: ctx)
        guard t.inUse else { return x + name.width }
        let tone = Brand.of(provider).tone(theme)
        let dot = CGMutablePath(); dot.addEllipse(in: CGRect(x: x + name.width + 5, y: capCenter - 3, width: 6, height: 6))
        ctx.withState {
            ctx.setShadow(offset: .zero, blur: 5, color: tone.fade(0.8).cgColor)
            ctx.fill(dot, tone)
        }
        return x + name.width + 11
    }

    /// The first line that fits whole, a hair smaller if that's all it takes.
    private static func fitLine(_ lines: [String], width: CGFloat, color: NSColor) -> Text {
        for l in lines {
            for f in [lineFont, tightLineFont] where Text(l, f, color).width <= width { return Text(l, f, color) }
        }
        return Text(lines.last ?? "", tightLineFont, color)
    }

    private static func drawTile(_ t: SiblingModel, provider: Provider, rect: CGRect, theme: Theme, ctx: CGContext) {
        let tx = drawNumber(t, x: rect.minX + 11, midY: rect.midY, font: numberFont, percent: percentFont, theme: theme, ctx: ctx) + 9
        var right = rect.maxX - 7
        if let note = t.note {
            let n = Text(note, lineFont, theme.muted.fade(0.85))
            n.draw(x: rect.maxX - 12, capCenter: rect.midY, align: .right, in: ctx)
            right = rect.maxX - 12 - n.width - 10
        }
        _ = drawName(t, provider: provider, x: tx, room: right - tx, capCenter: rect.midY - 8, theme: theme, ctx: ctx)
        fitLine(t.lines, width: right - tx, color: theme.muted).draw(x: tx, capCenter: rect.midY + 8.5, in: ctx)
    }

    private static func drawRow(_ t: SiblingModel, provider: Provider, column: CGFloat, rect: CGRect, theme: Theme, ctx: CGContext) {
        let x = rect.minX + 11
        _ = drawNumber(t, x: x, midY: rect.midY, font: rowNumberFont, percent: rowPercentFont, theme: theme, ctx: ctx)
        let tx = x + column + 10, right = rect.maxX - 12
        let nameEnd = drawName(t, provider: provider, x: tx, room: (right - tx) * 0.6, capCenter: rect.midY, theme: theme, ctx: ctx)
        fitLine(t.lines, width: right - nameEnd - 8, color: theme.muted).draw(x: nameEnd + 8, capCenter: rect.midY, in: ctx)
    }
}
