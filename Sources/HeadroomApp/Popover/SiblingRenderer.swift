import AppKit
import HeadroomKit

/// The tiles under the reservoir: every other limit on the plan as a small reservoir of its own.
/// Two sit side by side, one takes the whole row, and more than two stack as rows. They stay
/// neutral until a limit itself is getting tight, so the lead keeps the card's only color.
extension Canvas {
    private typealias Tile = Reservoir.Tile

    func siblings(_ tiles: [SiblingModel], provider: Provider, dim: Double, rect: CGRect) {
        guard ctx != nil else { return }
        let stacked = tiles.count > Tile.maxAcross, gap = stacked ? Tile.rowGap : Tile.gap, n = CGFloat(tiles.count)
        let size = stacked ? CGSize(width: rect.width, height: Tile.rowHeight) : CGSize(width: (rect.width - gap * (n - 1)) / n, height: rect.height)
        let numbers = tiles.map { tile in
            let color = tile.warning.map { ReservoirRenderer.color(Reservoir.palette($0, dark: t.isDark).text) } ?? (tile.quiet ? t.muted : t.ink)
            return PercentText(tile.percentLeft, F.tab(stacked ? 17 : 22, 700), sign: F.sf(stacked ? 9.5 : 10.5, 700), color, kern: -0.5, gap: 0.5)
        }
        // Stacked, one column for the numbers, so the names line up.
        let column = numbers.map(\.width).max() ?? 0
        for (i, (tile, number)) in zip(tiles, numbers).enumerated() {
            let step = CGFloat(i) * ((stacked ? size.height : size.width) + gap)
            let r = CGRect(origin: CGPoint(x: rect.minX + (stacked ? 0 : step), y: rect.minY + (stacked ? step : 0)), size: size)
            recessed(rounded(r, stacked ? Tile.rowRadius : Tile.radius), Tile.track(dark: t.isDark), alpha: dim * (tile.moot ? Tile.mootAlpha : 1)) {
                siblingFill(tile, rect: r)
                draw(number, x: r.minX + 11, baseline: r.midY + number.digits.font.capHeight / 2)
                let x = r.minX + 11 + (stacked ? column + 10 : number.width + 9)
                var right = r.maxX - (stacked ? 12 : 7)
                if stacked {
                    let end = siblingName(tile, provider: provider, x: x, room: (right - x) * 0.6, mid: r.midY) + 8
                    siblingLine(tile.lines, x: end, right: right, mid: r.midY)
                    return
                }
                if let note = tile.note {
                    let note = Text(note, F.sf(11, 500), t.muted.fade(0.85))
                    draw(note, x: r.maxX - 12, mid: r.midY, align: .right)
                    right = r.maxX - 12 - note.width - 10
                }
                _ = siblingName(tile, provider: provider, x: x, room: right - x, mid: r.midY - 8)
                siblingLine(tile.lines, x: x, right: right, mid: r.midY + 8.5)
            }
        }
    }

    private func siblingFill(_ tile: SiblingModel, rect: CGRect) {
        let r = rect.part(width: Reservoir.fillWidth(percentLeft: tile.percentLeft, width: rect.width))
        guard let ctx, r.width > 0 else { return }
        let full = Reservoir.isFull(percentLeft: tile.percentLeft), color = ReservoirRenderer.color
        if let warning = tile.warning {
            let p = Reservoir.palette(warning, dark: t.isDark)
            ctx.fillHorizontal(rectangle(r), [color(p.deep).fade(Tile.warnDeep), color(p.light).fade(Tile.warnLight)])
            if !full { ctx.fill(rounded(r.part(r.width - 1.5, 9, height: r.height - 18), 0.75), color(p.text)) }
        } else {
            let fill = Tile.fill(dark: t.isDark)
            ctx.fillHorizontal(rectangle(r), [color(fill.from), color(fill.to)])
            if !full { ctx.fill(r.part(r.width - 1), color(fill.edge)) }
        }
    }

    /// The name, with a glowing dot in the provider's tone while its model is in use; returns the right edge.
    private func siblingName(_ tile: SiblingModel, provider: Provider, x: CGFloat, room: CGFloat, mid: CGFloat) -> CGFloat {
        let font = F.sf(12.5, 600), dotRoom: CGFloat = tile.inUse ? 11 : 0
        let name = Text(Text.first([tile.name, tile.shortName], font: font, fitting: room - dotRoom), font, tile.quiet ? t.ink.fade(0.82) : t.ink)
        draw(name, x: x, mid: mid)
        let tone = t.providerTone(provider)
        if tile.inUse { ctx?.fill(oval(CGRect(x + name.width + 5, mid - 3, 6, 6)), tone, shadow: tone.fade(0.8), blur: 5) }
        return x + name.width + dotRoom
    }

    /// The first line that fits whole, a hair smaller if that's all it takes.
    private func siblingLine(_ lines: [String], x: CGFloat, right: CGFloat, mid: CGFloat) {
        let sizes = lines.flatMap { line in [11, 10.5].map { Text(line, F.sf($0, 500), t.muted) } }
        if let line = sizes.first(where: { $0.width <= right - x }) ?? sizes.last { draw(line, x: x, mid: mid) }
    }
}
