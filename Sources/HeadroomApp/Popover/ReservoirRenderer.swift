import AppKit
import HeadroomKit

/// A percentage: its digits, and a "%" raised to their cap line unless `raise` says how far.
struct PercentText {
    let digits: Text, sign: Text, gap: CGFloat, raise: CGFloat
    var width: CGFloat { digits.width + gap + sign.width }

    init(_ percent: Int, _ font: NSFont, sign signFont: NSFont, _ color: NSColor, kern: CGFloat, gap: CGFloat, raise: CGFloat? = nil) {
        digits = Text("\(percent)", font, color, kern: kern)
        sign = Text("%", signFont, color.fade(0.85))
        (self.gap, self.raise) = (gap, raise ?? font.capHeight - signFont.capHeight)
    }
}

extension Painter {
    func draw(_ p: PercentText, x: CGFloat, baseline: CGFloat) {
        draw(p.digits, x: x, baseline: baseline)
        draw(p.sign, x: x + p.digits.width + p.gap, baseline: baseline - p.raise)
    }
}

/// The Limits card's reservoir (`Reservoir`): a recessed track filled from the left to what's left
/// in the state's colors, the big number on the fill (or just past its edge when the level is low),
/// and the renewal in a frosted tag at the right end, which the fill passes under.
@MainActor
enum ReservoirRenderer {
    static let labelFont = F.sf(Reservoir.labelSize, 600)

    static func color(_ c: Reservoir.Color) -> NSColor { rgb(c.hex, c.alpha) }

    /// Where everything goes: the fill's width, the tag (nil without a known renewal), and the number.
    struct Layout {
        var fill: CGFloat
        var tag: CGRect?
        var placement: Reservoir.Placement
        var numberWidth: CGFloat
        var lines: [String]
    }

    static func number(_ percentLeft: Int, _ color: NSColor = .black, scale: CGFloat = 1) -> PercentText {
        let size = Reservoir.numberSize * scale
        return PercentText(percentLeft, F.tab(size, 750), sign: F.sf(size * Reservoir.percentScale, 700), color, kern: -2.2 * scale, gap: scale,
                           raise: size * 0.44)
    }

    /// The tag's lines and their baselines: "RENEWS IN", the countdown, and the day and time.
    static func tagLines(_ h: HeroModel, _ t: Theme) -> [(text: Text, baseline: CGFloat)] {
        guard let count = h.renewIn else { return [] }
        let date = h.renewAt.map { (Text($0, F.sf(11, 600), t.muted), 51 as CGFloat) }
        return [(Text("RENEWS IN", F.sf(8.5, 700), t.muted, kern: 0.9), 18), (Text(count, F.tab(17, 700), t.ink, kern: -0.3), 37), date].compactMap(\.self)
    }

    static func layout(_ h: HeroModel, filled: Bool, rect: CGRect) -> Layout {
        let fill = filled ? Reservoir.fillWidth(percentLeft: h.percentLeft, width: rect.width) : 0
        let tag = tagLines(h, .dark).map(\.text.width).max().map { text in
            let w = Reservoir.tagWidth(textWidth: text)
            return CGRect(rect.maxX - Reservoir.tagInset - w, rect.midY - Reservoir.tagHeight / 2, w, Reservoir.tagHeight)
        }
        let right = tag.map { $0.minX - Reservoir.tagGap } ?? rect.maxX - Reservoir.outsideMinX
        let number = number(h.percentLeft).width
        let (lines, placement) = Reservoir.fit(h.captions, fill: fill, number: number, right: right - rect.minX) { Text($0, labelFont, .black).width }
        return Layout(fill: fill, tag: tag, placement: placement, numberWidth: number,
                      lines: lines.map { Text($0, labelFont, .black, fit: placement.labelRoom - 1).string.string })
    }
}

extension Canvas {
    /// A recessed track of `shape`: its fill, `content` clipped to it, then its edge. Below full `alpha`, all of it fades as one.
    func recessed(_ shape: CGPath, _ track: (fill: Reservoir.Color, stroke: Reservoir.Color), alpha: CGFloat, content: () -> Void) {
        dimmed(alpha < 1 ? alpha : nil) {
            ctx?.fill(shape, ReservoirRenderer.color(track.fill))
            ctx?.clipped(to: shape, content)
            ctx?.innerStroke(shape, ReservoirRenderer.color(track.stroke))
        }
    }

    func reservoir(_ h: HeroModel, state: PacingState, filled: Bool, dim: Double, rect: CGRect) {
        guard let ctx else { return }
        let color = ReservoirRenderer.color
        let l = ReservoirRenderer.layout(h, filled: filled, rect: rect), p = Reservoir.palette(state, dark: t.isDark)
        recessed(rounded(rect, Reservoir.radius), Reservoir.track(dark: t.isDark), alpha: dim) {
            if l.fill > 0 {
                // The level: a gradient from the deep color to the light one at the edge, its glow spilling onto
                // the track, a sheen across the top, and a lit edge (none when full).
                let r = rect.part(width: l.fill), path = rectangle(r)
                ctx.glow(path, color: color(p.glow), blur: 12, base: color(p.deep))
                ctx.fillHorizontal(path, [color(p.deep), color(p.light)])
                ctx.fillLinear(path, [white(0.24), white(0)], from: r.origin, to: CGPoint(x: r.minX, y: r.minY + r.height * 0.55))
                if !Reservoir.isFull(percentLeft: h.percentLeft) {
                    let edge = r.part(r.width - Reservoir.edgeWidth, Reservoir.edgeInset, height: r.height - Reservoir.edgeInset * 2)
                    ctx.fill(rounded(edge, 1), white(t.isDark ? 0.92 : 0.85), shadow: white(0.75), blur: 4)
                }
            }
            // The number and the line under it: in the state's ink on the fill, in the state's color on the track. Drawn
            // smaller over a two-line caption, or in a squeeze between a low level and a wide tag.
            let inside = l.placement.inside, two = l.lines.count > 1, x = rect.minX + l.placement.x
            let ink = inside ? color(p.ink) : p.plainOnTrack ? t.ink : color(p.text)
            draw(ReservoirRenderer.number(h.percentLeft, ink, scale: l.placement.scale * (two ? Reservoir.twoLineScale : 1)), x: x,
                 baseline: rect.midY + (two ? Reservoir.twoLineNumberBaseline : Reservoir.numberBaseline))
            for (line, dy) in zip(l.lines, two ? Reservoir.twoLineLabelBaselines : [Reservoir.labelBaseline]) {
                text(line, ReservoirRenderer.labelFont, (inside ? color(p.ink) : t.muted).fade(0.8), x: x + 1, baseline: rect.midY + dy)
            }
            guard let tag = l.tag else { return }
            let style = Reservoir.tag(dark: t.isDark)
            ctx.box(tag, Reservoir.tagRadius, color(style.fill), stroke: color(style.stroke), 1, shadow: color(style.shadow), blur: 6, dy: 2)
            if let highlight = style.highlight { ctx.fill(tag.part(10, 0.5, width: tag.width - 20, height: 1), color(highlight)) }
            for (text, baseline) in ReservoirRenderer.tagLines(h, t) { draw(text, x: tag.minX + Reservoir.tagPadding, baseline: tag.minY + baseline) }
        }
    }
}
