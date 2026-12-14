import AppKit
import HeadroomKit

/// An interactive area produced while rendering (tooltips, menus, clicks).
struct HitRegion {
    enum Action: Equatable {
        case none
        case breakdownMenu(Provider)
        case openWeek(Provider, Int)
        case refresh
        case settings
        case tab(Int)
        case activityMode(Int)
        case activityRange(Int)
        /// The × on an Activity card's span chip: back to the whole range.
        case clearSelection
        case update
        case dismissUpdate
        /// Show or hide a run card's finished rows (and the rows past the cap).
        case toggleRun(String)
        /// Open or close one row's details: run id, row id.
        case toggleRow(String, String)
        /// The "···" menu on a run card.
        case runMenu(String)
        /// A button in a run card's question block.
        case runButton(String, RunButton)
        /// List every finished run of the last day, or go back to the few.
        case moreRecent
        /// The empty Runs tab's "Connect your agents".
        case connectAgents
        /// Open a run's own page from the Runs list.
        case openRun(String)
        /// Back from a run's page to the list.
        case closeRun
        /// Show or hide the finished runs folded into one line (Two-line's summary).
        case toggleFinished
    }

    enum RunButton: Equatable { case openSession, copyResume, close }
    var rect: CGRect
    var tooltip: String?
    var action: Action = .none
    /// Draws a hover fill of this corner radius over `rect` while the pointer is on it.
    var hover: CGFloat?
}

/// Collects hit regions during a render pass.
final class RenderOutput {
    var regions: [HitRegion] = []
    func add(_ rect: CGRect, tooltip: String? = nil, action: HitRegion.Action = .none, hover: CGFloat? = nil) {
        regions.append(HitRegion(rect: rect, tooltip: tooltip, action: action, hover: hover))
    }
}

/// One render pass over a card. While measuring, `ctx` is nil: every drawing call does nothing, so the
/// code that draws a card is also the code that measures it. Pieces lay themselves out from the cursor
/// (`x`, `y`, `w`: the content's left edge, the next free line, and the width) and move `y` past themselves.
@MainActor
final class Canvas {
    let ctx: CGContext?
    let t: Theme
    let out: RenderOutput?
    var x: CGFloat, y: CGFloat, w: CGFloat
    var right: CGFloat { x + w }

    init(_ ctx: CGContext?, _ t: Theme, _ out: RenderOutput? = nil, x: CGFloat = 0, y: CGFloat = 0, w: CGFloat = 0) {
        (self.ctx, self.t, self.out, self.x, self.y, self.w) = (ctx, t, out, x, y, w)
    }

    /// A card at `origin`: `body` runs once to measure and, when drawing, again over the card's surface,
    /// with the cursor at the card's top and `padX` in from its sides. Returns the height `body` advanced by.
    /// `region` makes the whole card one region, under the ones `body` adds.
    static func card(_ origin: CGPoint, _ width: CGFloat, padX: CGFloat = 14, provider: Provider?, state: PacingState? = nil, theme: Theme,
                     ctx: CGContext?, out: RenderOutput?, region: HitRegion? = nil, _ body: (Canvas) -> Void) -> CGFloat {
        func pass(_ ctx: CGContext?, _ out: RenderOutput?) -> CGFloat {
            let c = Canvas(ctx, theme, out, x: origin.x + padX, y: origin.y, w: width - padX * 2)
            body(c)
            return c.y - origin.y
        }
        // Measuring with regions wanted (tests, hit-testing without drawing) is one pass, unless the card's own
        // region needs the height first.
        if ctx == nil, region == nil || out == nil { return pass(nil, out) }
        let h = pass(nil, nil)
        let rect = CGRect(x: origin.x, y: origin.y, width: width, height: h)
        if var region {
            region.rect = rect
            out?.regions.append(region)
        }
        if let ctx { CardChrome.draw(rect, provider: provider, theme: theme, ctx: ctx, state: state) }
        _ = pass(ctx, out)
        return h
    }

    func draw(_ text: Text, x: CGFloat, mid: CGFloat, align: NSTextAlignment = .left) {
        if let ctx { text.draw(x: x, capCenter: mid, align: align, in: ctx) }
    }

    func draw(_ text: Text, x: CGFloat, baseline: CGFloat, align: NSTextAlignment = .left) {
        if let ctx { text.draw(x: x, baseline: baseline, align: align, in: ctx) }
    }

    func draw(_ block: TextBlock?, x: CGFloat, top: CGFloat) {
        if let ctx { block?.draw(x: x, top: top, in: ctx) }
    }

    /// One line of text, its cap height centered on `mid`.
    func text(_ s: String, _ font: NSFont, _ color: NSColor, kern: CGFloat = 0, x: CGFloat, mid: CGFloat, align: NSTextAlignment = .left) {
        if ctx != nil { draw(Text(s, font, color, kern: kern), x: x, mid: mid, align: align) }
    }

    func text(_ s: String, _ font: NSFont, _ color: NSColor, kern: CGFloat = 0, x: CGFloat, baseline: CGFloat, align: NSTextAlignment = .left) {
        if ctx != nil { draw(Text(s, font, color, kern: kern), x: x, baseline: baseline, align: align) }
    }

    /// A section's heading over its card: the title on the left, what it sums to on the right.
    func sectionTitle(_ title: String, right: Text) {
        text(title, F.sf(15, 650), t.ink, kern: -0.15, x: x + 3, mid: y + 14)
        draw(right, x: self.right - 3, mid: y + 14, align: .right)
    }

    /// A dot `d` across from `x`, centered on `mid`; `glow` haloes it in its own color.
    func dot(x: CGFloat, mid: CGFloat, d: CGFloat, _ color: NSColor, glow: CGFloat? = nil) {
        ctx?.fill(oval(CGRect(x: x, y: mid - d / 2, width: d, height: d)), color, shadow: glow == nil ? nil : color, blur: glow ?? 0)
    }
}

extension F {
    /// SF with tabular figures, for numbers that change in place.
    static func tab(_ size: CGFloat, _ css: Int = 400) -> NSFont { sf(size, css, tabular: true) }
}

// MARK: - Text

/// CSS-like vertical metrics for SF: baseline for a line box of `lineHeight` starting at `top`.
func baseline(top: CGFloat, font: NSFont, lineHeight: CGFloat? = nil) -> CGFloat {
    let content = font.ascender - font.descender // descender is negative
    let lh = lineHeight ?? content
    return top + (lh - content) / 2 + font.ascender
}

/// The longest `s` cut with an ellipsis that `fits`.
private func cut(_ s: String, fits: (String) -> Bool) -> String {
    let chars = Array(s)
    func cut(_ n: Int) -> String { String(chars[..<n]).trimmingCharacters(in: .whitespaces) + "…" }
    var lo = 0, hi = chars.count
    while lo < hi {
        let mid = (lo + hi + 1) / 2
        if fits(cut(mid)) { lo = mid } else { hi = mid - 1 }
    }
    return cut(lo)
}

extension Text {
    /// `s` in one line, cut with an ellipsis to fit `width`.
    init(_ s: String, _ font: NSFont, _ color: NSColor, kern: CGFloat = 0, fit width: CGFloat) {
        self.init(s, font, color, kern: kern)
        if self.width > width { self = Text(cut(s) { Text($0, font, color, kern: kern).width <= width }, font, color, kern: kern) }
    }

    /// The first of `candidates` that fits `width`, else the last.
    static func first(_ candidates: [String], font: NSFont, fitting width: CGFloat) -> String {
        candidates.first { Text($0, font, .black).width <= width } ?? candidates.last ?? ""
    }

    /// Shortens `s` two characters at a time, with an ellipsis, until it fits `width` or is down to `minimum` characters.
    static func shorten(_ s: String, font: NSFont, width: CGFloat, minimum: Int = 4) -> String {
        var t = s
        while Text(t, font, .black).width > width, t.count > minimum { t = String(t.dropLast(2)) + "…" }
        return t
    }
}

/// Wrapped paragraph (Core Text frame) with a fixed line height.
struct TextBlock {
    let string: NSAttributedString
    let lineHeight: CGFloat
    private let lines: [CTLine]

    /// `lines` caps the paragraph: the last line it may have is cut with an ellipsis.
    init(_ s: String, _ font: NSFont, _ color: NSColor, width: CGFloat, lineHeight: CGFloat, kern: CGFloat = 0, lines: Int? = nil) {
        func block(_ s: String) -> TextBlock { TextBlock(Text(s, font, color, kern: kern).string, width: width, lineHeight: lineHeight) }
        let whole = block(s), limit = lines.map { lineHeight * CGFloat($0) + 0.5 } ?? .infinity
        self = whole.height > limit ? block(cut(s) { block($0).height <= limit }) : whole
    }

    /// Mixed runs (a command in mono, say). Line height is applied over the whole string.
    init(_ s: NSAttributedString, width: CGFloat, lineHeight: CGFloat) {
        let para = NSMutableParagraphStyle()
        para.minimumLineHeight = lineHeight
        para.maximumLineHeight = lineHeight
        para.lineBreakMode = .byWordWrapping
        let m = NSMutableAttributedString(attributedString: s)
        m.addAttribute(.paragraphStyle, value: para, range: NSRange(location: 0, length: m.length))
        string = m
        self.lineHeight = lineHeight
        let setter = CTFramesetterCreateWithAttributedString(string)
        let path = CGPath(rect: CGRect(x: 0, y: 0, width: width, height: 10_000), transform: nil)
        lines = (CTFrameGetLines(CTFramesetterCreateFrame(setter, CFRange(location: 0, length: 0), path, nil)) as? [CTLine]) ?? []
    }

    var height: CGFloat { CGFloat(max(lines.count, 1)) * lineHeight }

    func draw(x: CGFloat, top: CGFloat, in ctx: CGContext) {
        // Nothing to draw, and asking an empty string for an attribute raises.
        guard string.length > 0, let font = string.attribute(.font, at: 0, effectiveRange: nil) as? NSFont else { return }
        for (i, line) in lines.enumerated() {
            ctx.draw(line, x: x, baseline: baseline(top: top + CGFloat(i) * lineHeight, font: font, lineHeight: lineHeight))
        }
    }
}

// MARK: - Paths and painting

func oval(_ r: CGRect) -> CGPath { CGPath(ellipseIn: r, transform: nil) }

/// A circle of radius `r` around `c`.
func circle(_ c: CGPoint, _ r: CGFloat) -> CGPath { oval(CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2)) }

func line(_ x1: CGFloat, _ y1: CGFloat, _ x2: CGFloat, _ y2: CGFloat) -> CGPath { polyline([(x1, y1), (x2, y2)]) }

/// Straight segments through `points`.
func polyline(_ points: [(x: CGFloat, y: CGFloat)], closed: Bool = false) -> CGPath {
    let p = CGMutablePath()
    p.addLines(between: points.map { CGPoint(x: $0.x, y: $0.y) })
    if closed { p.closeSubpath() }
    return p
}

/// Where items of `widths` go when they flow left to right, `gap` apart, wrapping at `width`: each one's x and line.
func flow(_ widths: [CGFloat], gap: CGFloat, width: CGFloat) -> [(x: CGFloat, line: Int)] {
    var x: CGFloat = 0, line = 0
    return widths.map { w in
        if x > 0, x + w > width { x = 0; line += 1 }
        defer { x += w + gap }
        return (x, line)
    }
}

/// Widths for `weights` (shares of the whole) across `avail`, `gap` apart: each gets `minimum` and its share of what's
/// left, or an equal part when there isn't room for the minimums.
func shareWidths(_ weights: [Double], avail total: CGFloat, gap: CGFloat, minimum: CGFloat) -> [CGFloat] {
    let n = CGFloat(weights.count)
    let avail = total - gap * (n - 1)
    let spare = max(0, avail - minimum * n)
    return weights.map { avail > minimum * n ? minimum + CGFloat($0) * spare : avail / n }
}

extension CGContext {
    func fill(_ rect: CGRect, _ color: NSColor) { fill(CGPath(rect: rect, transform: nil), color) }

    /// Fills `path` under a shadow of `blur` (CSS `box-shadow: 0 -dy blur shadow`: the context is flipped, and CG
    /// shadow offsets are in base space, y up). No shadow, a plain fill.
    func fill(_ path: CGPath, _ color: NSColor, shadow: NSColor?, blur: CGFloat, dy: CGFloat = 0) {
        saveGState()
        if let shadow { setShadow(offset: CGSize(width: 0, height: dy), blur: blur, color: shadow.cgColor) }
        fill(path, color)
        restoreGState()
    }

    /// A rounded box: `fill`, with a hairline of `stroke` just inside its edge.
    func box(_ rect: CGRect, _ radius: CGFloat, _ fill: NSColor, stroke: NSColor, _ width: CGFloat = 0.5) {
        let shape = rounded(rect, radius)
        self.fill(shape, fill)
        innerStroke(shape, stroke, width: width)
    }

    /// Runs `body` clipped to `path`.
    func clip(to path: CGPath, _ body: () -> Void) {
        saveGState()
        addPath(path)
        clip()
        body()
        restoreGState()
    }

    /// The part of `path` that `nudged` (the same shape, moved a point) leaves uncovered: a lit or shaded edge
    /// (CSS `inset 0 1px 0 color`).
    func fillEdge(_ path: CGPath, outside nudged: CGPath, _ color: NSColor) {
        clip(to: path) {
            let ring = CGMutablePath()
            ring.addPath(path)
            ring.addPath(nudged)
            addPath(ring)
            setFillColor(color.cgColor)
            fillPath(using: .evenOdd)
        }
    }

    /// A 0.75 pt light line along the top of `path`, the shape of `rect` (a lit pill or cell).
    func topLight(_ path: CGPath, _ r: CGRect, _ color: NSColor) {
        clip(to: path) { fill(CGRect(x: r.minX, y: r.minY, width: r.width, height: 0.75), color) }
    }

    /// CSS `inset 0 dy blur color` shadow inside `path`.
    func innerShadow(_ path: CGPath, color: NSColor, blur: CGFloat, dy: CGFloat) {
        clip(to: path) {
            let ring = CGMutablePath()
            ring.addRect(path.boundingBox.insetBy(dx: -40, dy: -40))
            ring.addPath(path)
            // Flipped view: CG shadow offsets are in base space (y up), so negate.
            setShadow(offset: CGSize(width: 0, height: -dy), blur: blur, color: color.cgColor)
            addPath(ring)
            setFillColor(color.withAlphaComponent(1).cgColor)
            fillPath(using: .evenOdd)
        }
    }

    /// The meter's recessed track.
    func track(_ path: CGPath, _ theme: Theme) {
        fill(path, theme.meterTrack)
        innerShadow(path, color: black(theme.isDark ? 0.45 : 0.08), blur: 2, dy: 1)
        if theme.isDark { innerStroke(path, theme.meterTrackBorder, width: 0.5) }
    }

    /// Diagonal hatching inside `path`: the failure texture, and the paused stretch of a timeline.
    func hatch(_ path: CGPath, _ color: NSColor, spacing: CGFloat = 3, width: CGFloat = 1) {
        let b = path.boundingBox
        clip(to: path) {
            let p = CGMutablePath()
            var x = b.minX - b.height
            while x < b.maxX {
                p.move(to: CGPoint(x: x, y: b.maxY))
                p.addLine(to: CGPoint(x: x + b.height, y: b.minY))
                x += spacing
            }
            stroke(p, color, width: width)
        }
    }

    /// Runs `body` at `alpha`, each shape on its own (`layer` fades them as one).
    func withAlpha(_ alpha: CGFloat, _ body: () -> Void) {
        saveGState()
        setAlpha(alpha)
        body()
        restoreGState()
    }

    /// Runs `body` at `alpha` as one layer, so overlapping shapes don't show through each other.
    func layer(alpha: CGFloat, _ body: () -> Void) {
        saveGState()
        setAlpha(alpha)
        beginTransparencyLayer(auxiliaryInfo: nil)
        body()
        endTransparencyLayer()
        restoreGState()
    }

    /// One Core Text line with its baseline at `y`, in a flipped (top-left origin) context.
    func draw(_ line: CTLine, x: CGFloat, baseline y: CGFloat) {
        saveGState()
        textMatrix = .identity
        translateBy(x: x, y: y)
        scaleBy(x: 1, y: -1)
        textPosition = .zero
        CTLineDraw(line, self)
        restoreGState()
    }
}

/// Card surface (PLAN §3.3, redesign §2): glass gradient, hairline and top highlight; on a provider
/// card, a top-edge light in the provider's tone; on a Limits card, a top-right glow in its state color.
enum CardChrome {
    /// - Parameters:
    ///   - provider: draws the top-edge light and wash in this provider's tone (rule 3). Nil for
    ///     cards that belong to no provider.
    ///   - state: the Limits card's pacing state, for the top-right state glow (rule 4). Only the
    ///     Limits card passes it; every other card gets the edge light alone.
    static func draw(_ rect: CGRect, provider: Provider?, theme: Theme, ctx: CGContext, radius: CGFloat = 14, state: PacingState? = nil) {
        let shape = rounded(rect, radius)
        if theme.isDark {
            ctx.fillVertical(shape, theme.cardTop, theme.cardBottom)
        } else {
            ctx.fill(shape, .white, shadow: black(0.05), blur: 22, dy: -8)
            ctx.fill(shape, .white, shadow: black(0.04), blur: 2, dy: -1)
        }
        if let provider {
            // radial-gradient(75% 64px at 16% 0%, tone 11% / 9%, transparent)
            ctx.fillRadial(in: shape, center: CGPoint(x: rect.minX + rect.width * 0.16, y: rect.minY),
                           radii: CGSize(width: rect.width * 0.75, height: 64),
                           color: theme.providerTone(provider, ProviderTone.edgeWash(dark: theme.isDark)))
        }
        if let state {
            // radial-gradient(260px 170px at 100% 0%, glow, transparent 72%)
            ctx.fillRadial(in: shape, center: CGPoint(x: rect.maxX, y: rect.minY), radii: CGSize(width: 260, height: 170),
                           color: theme.stateGlow(state), fadeAt: 0.72)
        }
        if theme.isDark {
            ctx.innerStroke(shape, theme.cardBorder, width: 1)
            ctx.fillEdge(shape, outside: rounded(rect.offsetBy(dx: 0, dy: 1), radius), theme.cardHighlight)
        } else {
            ctx.stroke(rounded(rect.insetBy(dx: -0.5, dy: -0.5), radius + 0.5), theme.cardBorder, width: 1)
        }
        guard let provider else { return }
        // The 1.5 pt top-edge light: clear at 3% of the width, the tone at 90% (dark) or 75% (light)
        // at 20%, clear again from 72%. Clipped to the card's corners.
        let tone = theme.providerTone(provider)
        ctx.clip(to: shape) {
            ctx.fillLinear(CGPath(rect: CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: 1.5), transform: nil),
                           [tone.alpha(0), tone.alpha(0), tone.fade(CGFloat(ProviderTone.edgeLight(dark: theme.isDark))), tone.alpha(0)],
                           from: CGPoint(x: rect.minX, y: rect.minY), to: CGPoint(x: rect.maxX, y: rect.minY), locations: [0, 0.03, 0.20, 0.72])
        }
    }
}

/// The segmented capsule meter with the even-pace caret (PLAN §3.4).
enum MeterRenderer {
    static let height: CGFloat = 22

    static func draw(_ m: MeterModel, rect: CGRect, theme: Theme, ctx: CGContext, segmentHeight: CGFloat = 16, gap: CGFloat = 3, pad: CGFloat = 3,
                     trackRadius: CGFloat = 12, endRadius: CGFloat = 9, innerRadius: CGFloat = 4, glow: CGFloat = 12) {
        ctx.track(rounded(rect, trackRadius), theme)
        let colors = theme.pacing(m.state)
        let inner = rect.insetBy(dx: pad, dy: pad)
        let w = (inner.width - gap * 4) / 5
        ctx.layer(alpha: CGFloat(m.opacity)) {
            for i in 0..<5 {
                let r = CGRect(x: inner.minX + CGFloat(i) * (w + gap), y: inner.minY, width: w, height: segmentHeight)
                func cell(_ dy: CGFloat) -> CGPath {
                    rounded(r.offsetBy(dx: 0, dy: dy), left: i == 0 ? endRadius : innerRadius, right: i == 4 ? endRadius : innerRadius)
                }
                guard i < m.cells else { ctx.fill(cell(0), theme.meterEmpty); continue }
                ctx.glow(cell(0), color: colors.glow, blur: glow, base: colors.bottom)
                ctx.fillVertical(cell(0), colors.top, colors.bottom)
                ctx.fillEdge(cell(0), outside: cell(1), white(0.62))
                ctx.fillEdge(cell(0), outside: cell(-1), black(0.12))
            }
        }
    }

    /// Caret row under the meter: ▲ ON TRACK at fraction τ along the track.
    static func drawCaret(at tau: Double, trackRect: CGRect, top: CGFloat, theme: Theme, ctx: CGContext) {
        let color = theme.isDark ? rgb(0xF4F4F6, 0.45) : rgb(0x1C1C1E, 0.45)
        let usable = trackRect.insetBy(dx: 3, dy: 0)
        let x = usable.minX + usable.width * CGFloat(min(max(tau, 0), 1))
        let label = Text("ON TRACK", F.sf(8.5, 650), color, kern: 0.765)
        Glyph.caret(in: CGRect(x: x - 3.5, y: top + 3.5, width: 7, height: 5), color: color, ctx: ctx)
        let onLeft = x + 4 + label.width + 4 > trackRect.maxX
        label.draw(x: onLeft ? x - 3.5 - 4 : x + 3.5 + 4, capCenter: top + 6, align: onLeft ? .right : .left, in: ctx)
    }
}

/// Verdict badge: glowing dot + state name in a tinted capsule.
enum BadgeRenderer {
    static func draw(_ title: String, state: PacingState, origin: CGPoint, theme: Theme, ctx: CGContext) {
        let c = theme.pacing(state).text
        let label = Text(title, F.sf(12.5, 650), c)
        let r = CGRect(origin: origin, size: CGSize(width: 8 + 7 + 7 + label.width + 10, height: 23))
        ctx.box(r, 11.5, c.fade(0.13), stroke: c.fade(0.38))
        ctx.fill(oval(CGRect(x: r.minX + 8, y: r.midY - 3.5, width: 7, height: 7)), c, shadow: c, blur: 8)
        label.draw(x: r.minX + 8 + 7 + 7, capCenter: r.midY, in: ctx)
    }
}

/// Status dot with a soft halo (freshness and footer).
func drawStatusDot(center: CGPoint, color: NSColor, ctx: CGContext) {
    ctx.fill(circle(center, 6), color.fade(0.16))
    ctx.fill(circle(center, 3), color)
}

extension Theme {
    func freshness(_ status: Freshness.Status) -> NSColor {
        switch status {
        case .fresh: ok
        case .stale: stale
        case .error: error
        }
    }
}

/// Draws into an offscreen bitmap and returns it (shares, previews, measurement).
@MainActor
func renderImage(size: CGSize, scale: CGFloat = 2, appearance: NSAppearance? = nil, _ body: @escaping (CGContext) -> Void) -> NSBitmapImageRep? {
    guard let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale), pixelsHigh: Int(size.height * scale),
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
    ) else { return nil }
    rep.size = size
    guard let gc = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = gc
    let ctx = gc.cgContext
    // The context already maps points to pixels via rep.size.
    // Flip to a top-left origin like the popover's views.
    ctx.translateBy(x: 0, y: size.height)
    ctx.scaleBy(x: 1, y: -1)
    let work = { body(ctx) }
    if let appearance { appearance.performAsCurrentDrawingAppearance(work) } else { work() }
    NSGraphicsContext.restoreGraphicsState()
    return rep
}

/// Renders a view's content on the CPU into a bitmap and hands it to the view's layer as contents.
///
/// When AppKit draws a view through `draw(_:)`, CoreAnimation may promote frequently redrawn
/// content to its accelerated CG renderer, which maps a ~190 MB Metal shader archive into the
/// process (measured: 135–171 MB peaks). Layer contents set from a finished CGImage are only
/// composited, so all popover views render through here.
@MainActor
enum CPUCanvas {
    static func image(for view: NSView, rect: NSRect? = nil, _ body: (CGContext) -> Void) -> CGImage? {
        let scale = view.window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        let r = (rect ?? view.bounds).integral
        let w = Int(r.width * scale), h = Int(r.height * scale)
        guard w > 0, h > 0, let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return nil }
        ctx.scaleBy(x: scale, y: scale)
        ctx.translateBy(x: 0, y: r.height)
        ctx.scaleBy(x: 1, y: -1)
        ctx.translateBy(x: -r.minX, y: -r.minY)
        let gc = NSGraphicsContext(cgContext: ctx, flipped: true)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = gc
        view.effectiveAppearance.performAsCurrentDrawingAppearance { body(ctx) }
        NSGraphicsContext.restoreGraphicsState()
        return ctx.makeImage()
    }

    /// Sets the rendered image as the view's layer contents (call from `updateLayer`).
    static func update(_ view: NSView, _ body: (CGContext) -> Void) {
        guard let layer = view.layer else { return }
        let image = Self.image(for: view, body)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.contents = image
        layer.contentsScale = view.window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        layer.contentsGravity = .topLeft
        CATransaction.commit()
    }
}
