import HeadroomKit
import HeadroomWidgetUI
import SwiftUI

/// The Limits card's reservoir, as the Mac draws it (`ReservoirRenderer`): a recessed track filled
/// from the left to what's left in the state's colors, the big number on the fill (or just past its
/// edge when the level is low), and the renewal in a frosted tag at the right end. Drawn in one
/// Canvas so the real text widths decide where the number goes (`Reservoir.place`).
struct ReservoirView: View {
    var hero: HeroModel
    var state: PacingState
    /// Settings → Meter off: the track, the number and the tag, without the level.
    var filled: Bool
    var dim: Double
    @Environment(\.palette) private var p
    // Dynamic Type grows the words a little, capped so the 88 pt reservoir keeps its shape.
    @ScaledMetric(relativeTo: .largeTitle) private var numberSize: CGFloat = 48
    @ScaledMetric(relativeTo: .footnote) private var labelSize: CGFloat = 11.5
    @ScaledMetric(relativeTo: .headline) private var countSize: CGFloat = 17
    @ScaledMetric(relativeTo: .caption) private var dateSize: CGFloat = 11

    private typealias Line = GraphicsContext.ResolvedText

    var body: some View {
        Canvas { ctx, size in draw(&ctx, CGRect(origin: .zero, size: size)) }
            .frame(height: Reservoir.height)
            .opacity(dim)
            .accessibilityElement()
            .accessibilityLabel(hero.spoken)
    }

    private func draw(_ ctx: inout GraphicsContext, _ rect: CGRect) {
        let palette = Reservoir.palette(state, dark: p.dark), track = Reservoir.track(dark: p.dark)
        let shape = Path(roundedRect: rect, cornerRadius: Reservoir.radius)
        ctx.fill(shape, Color(track.fill))

        // Measure: the tag, then the number and its line, to place the number.
        let tag: [Line] = hero.renewIn.map { count in
            [ctx.resolve(Text("RENEWS IN").tracking(0.9).set(8.5, .bold, p.muted)),
             ctx.resolve(Text(count).tracking(-0.3).set(.number(min(countSize, 20), .bold), p.ink))]
                + (hero.renewAt.map { [ctx.resolve(Text($0).set(min(dateSize, 13), .semibold, p.muted))] } ?? [])
        } ?? []
        var right = rect.maxX - Reservoir.outsideMinX, tagRect = CGRect.zero
        if !tag.isEmpty {
            let width = Reservoir.tagWidth(textWidth: tag.map { Double($0.width) }.max() ?? 0)
            tagRect = CGRect(rect.maxX - Reservoir.tagInset - width, rect.midY - Reservoir.tagHeight / 2, width, Reservoir.tagHeight)
            right = tagRect.minX - Reservoir.tagGap
        }
        let fill = filled ? Reservoir.fillWidth(percentLeft: hero.percentLeft, width: rect.width) : 0
        let whole = figure(ctx, 1, .black, .black), font = Font.system(size: min(labelSize, 13.5), weight: .semibold)
        let width = { [ctx] (s: String) -> Double in ctx.resolve(Text(s).font(font)).width }
        let (lines, place) = Reservoir.fit(hero.captions, fill: fill, number: whole.digits.width + 1 + whole.percent.width, right: right, width: width)

        var inner = ctx
        inner.clip(to: shape)
        if fill > 0 { level(&inner, palette, CGRect(0, 0, fill, rect.height)) }

        // The number: the state's ink on the fill, the state's color on the track.
        let ink = Color(palette.ink), two = lines.count > 1
        let color = place.inside ? ink : palette.plainOnTrack ? p.ink : Color(palette.text)
        let scale = place.scale * (two ? Reservoir.twoLineScale : 1), number = min(numberSize, 54)
        let base = rect.midY + (two ? Reservoir.twoLineNumberBaseline : Reservoir.numberBaseline) * number / Reservoir.numberSize
        let (digits, percent) = figure(inner, scale, color, color.opacity(0.85))
        inner.set(digits, place.x, baseline: base)
        inner.set(percent, place.x + digits.width + scale, baseline: base - number * scale * 0.44)
        for (line, dy) in zip(lines, two ? Reservoir.twoLineLabelBaselines : [Reservoir.labelBaseline]) {
            // Cut with an ellipsis to the room it has.
            var shown = line
            if width(line) > place.labelRoom - 1 {
                while shown.count > 1, width(shown + "…") > place.labelRoom - 1 { shown.removeLast() }
                shown = shown.trimmingCharacters(in: .whitespaces) + "…"
            }
            inner.set(inner.resolve(Text(shown).set(font, (place.inside ? ink : p.muted).opacity(0.8))), place.x + 1, baseline: rect.midY + dy)
        }
        if !tag.isEmpty { draw(tag, &inner, tagRect) }
        ctx.stroke(Path(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), cornerRadius: Reservoir.radius - 0.5), Color(track.stroke))
    }

    private func figure(_ ctx: GraphicsContext, _ scale: Double, _ color: Color, _ percentColor: Color) -> (digits: Line, percent: Line) {
        let size = min(numberSize, 54) * scale
        return (ctx.resolve(Text("\(hero.percentLeft)").tracking(-2.2 * size / Reservoir.numberSize).set(.number(size, .heavy), color)),
                ctx.resolve(Text("%").set(size * Reservoir.percentScale, .bold, percentColor)))
    }

    /// The level: deep to light toward the edge, its glow on the track, a sheen across the top, and
    /// a lit edge (none when full).
    private func level(_ ctx: inout GraphicsContext, _ palette: Reservoir.Palette, _ rect: CGRect) {
        ctx.drawLayer { layer in
            layer.addFilter(.shadow(color: Color(palette.glow), radius: 7))
            layer.fill(Path(rect), with: .linearGradient(Gradient(colors: [Color(palette.deep), Color(palette.light)]),
                                                         startPoint: CGPoint(0, rect.midY), endPoint: CGPoint(rect.maxX, rect.midY)))
        }
        ctx.fill(Path(rect), with: .linearGradient(Gradient(colors: [.white.opacity(0.24), .white.opacity(0)]),
                                                   startPoint: .zero, endPoint: CGPoint(0, rect.height * 0.55)))
        guard !Reservoir.isFull(percentLeft: hero.percentLeft) else { return }
        ctx.drawLayer { layer in
            layer.addFilter(.shadow(color: .white.opacity(0.75), radius: 2.5))
            layer.fill(Path(roundedRect: CGRect(rect.maxX - Reservoir.edgeWidth, Reservoir.edgeInset, Reservoir.edgeWidth,
                                                rect.height - Reservoir.edgeInset * 2), cornerRadius: 1), .white.opacity(p.dark ? 0.92 : 0.85))
        }
    }

    /// The frosted tag: "RENEWS IN", the countdown, and the day and time.
    private func draw(_ lines: [Line], _ ctx: inout GraphicsContext, _ rect: CGRect) {
        let style = Reservoir.tag(dark: p.dark)
        ctx.drawLayer { layer in
            layer.addFilter(.shadow(color: Color(style.shadow), radius: 3.5, x: 0, y: 2))
            layer.fill(Path(roundedRect: rect, cornerRadius: Reservoir.tagRadius), Color(style.fill))
        }
        ctx.stroke(Path(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), cornerRadius: Reservoir.tagRadius - 0.5), Color(style.stroke))
        if let highlight = style.highlight { ctx.fill(Path(CGRect(rect.minX + 10, rect.minY + 0.5, rect.width - 20, 1)), Color(highlight)) }
        for (line, baseline) in zip(lines, [18.0, 37, 51]) { ctx.set(line, rect.minX + Reservoir.tagPadding, baseline: rect.minY + baseline) }
    }
}

private let free = CGSize(width: 1000, height: 200)

extension GraphicsContext.ResolvedText {
    fileprivate var width: CGFloat { measure(in: free).width }
}

extension GraphicsContext {
    /// Sets a line of text by its left edge and baseline.
    fileprivate func set(_ text: ResolvedText, _ x: CGFloat, baseline: CGFloat) {
        draw(text, at: CGPoint(x, baseline - text.firstBaseline(in: free)), anchor: .topLeading)
    }
}
