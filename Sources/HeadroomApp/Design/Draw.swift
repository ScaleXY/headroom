import AppKit
import HeadroomKit

// MARK: - Fonts

/// Font helpers mirroring the mockup's CSS weights (SF is variable, so in-between weights are real).
enum F {
    static func weight(_ css: Int) -> NSFont.Weight {
        switch css {
        case ..<450: .regular
        case ..<550: .medium
        case ..<625: .semibold
        case ..<675: NSFont.Weight(rawValue: 0.35)
        case ..<725: .bold
        case ..<775: NSFont.Weight(rawValue: 0.48)
        default: .heavy
        }
    }

    /// Fonts are cached: each new NSFont instance carries its own CoreText glyph caches, and the
    /// popover draws hundreds of runs per pass.
    nonisolated(unsafe) private static var cache: [Int: NSFont] = [:]
    private static let lock = NSLock()

    private static func cached(_ key: Int, _ make: () -> NSFont) -> NSFont {
        lock.lock(); defer { lock.unlock() }
        if let f = cache[key] { return f }
        let f = make()
        cache[key] = f
        return f
    }

    /// SF Pro (the system font picks Text or Display optics by size).
    static func sf(_ size: CGFloat, _ css: Int = 400, tabular: Bool = false) -> NSFont {
        cached(Int(size * 100) * 10_000 + css * 10 + (tabular ? 1 : 0)) {
            let base = NSFont.systemFont(ofSize: size, weight: weight(css))
            return tabular ? base.tabular : base
        }
    }

    static func mono(_ size: CGFloat, _ css: Int = 400) -> NSFont {
        cached(-(Int(size * 100) * 10_000 + css * 10)) { NSFont.monospacedSystemFont(ofSize: size, weight: weight(css)) }
    }
}

extension NSFont {
    /// Same font with tabular (monospaced) figures.
    var tabular: NSFont {
        let descriptor = fontDescriptor.addingAttributes([
            .featureSettings: [[
                NSFontDescriptor.FeatureKey.typeIdentifier: kNumberSpacingType,
                NSFontDescriptor.FeatureKey.selectorIdentifier: kMonospacedNumbersSelector,
            ]],
        ])
        return NSFont(descriptor: descriptor, size: pointSize) ?? self
    }
}

// MARK: - Text

/// A single run of styled text that can be measured and drawn at its top-left or baseline.
struct Text {
    var string: NSAttributedString

    init(_ s: String, _ font: NSFont, _ color: NSColor, kern: CGFloat = 0) {
        var attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
        if kern != 0 { attributes[.kern] = kern }
        string = NSAttributedString(string: s, attributes: attributes)
    }

    init(_ parts: [Text]) {
        let m = NSMutableAttributedString()
        for p in parts { m.append(p.string) }
        string = m
    }

    /// Typographic width (excludes the trailing kern CSS doesn't add either).
    var width: CGFloat {
        CTLineGetTypographicBounds(CTLineCreateWithAttributedString(string), nil, nil, nil)
    }

    /// Cap height of the first run's font, for optical vertical centering.
    /// (Asking an empty string for an attribute raises.)
    var capHeight: CGFloat {
        let font = string.length > 0 ? string.attribute(.font, at: 0, effectiveRange: nil) as? NSFont : nil
        return (font ?? .systemFont(ofSize: 12)).capHeight
    }

    /// Draws with the baseline at `y` in a flipped (top-left origin) context.
    func draw(x: CGFloat, baseline y: CGFloat, align: NSTextAlignment = .left, in ctx: CGContext) {
        let line = CTLineCreateWithAttributedString(string)
        let w = align == .left ? 0 : CTLineGetTypographicBounds(line, nil, nil, nil)
        ctx.saveGState()
        // Core Text draws in an unflipped space; flip locally around the baseline.
        ctx.textMatrix = .identity
        ctx.translateBy(x: align == .center ? x - w / 2 : x - w, y: y)
        ctx.scaleBy(x: 1, y: -1)
        ctx.textPosition = .zero
        CTLineDraw(line, ctx)
        ctx.restoreGState()
    }

    /// Draws so the cap-height box is vertically centered on `midY`.
    func draw(x: CGFloat, capCenter midY: CGFloat, align: NSTextAlignment = .left, in ctx: CGContext) {
        draw(x: x, baseline: midY + capHeight / 2, align: align, in: ctx)
    }
}

// MARK: - Geometry

extension CGRect {
    init(center c: CGPoint, side: CGFloat) { self.init(x: c.x - side / 2, y: c.y - side / 2, width: side, height: side) }

    /// The square of `side` that starts `inset` from the left edge, centered vertically: a row's icon.
    func icon(_ inset: CGFloat, _ side: CGFloat) -> CGRect { CGRect(x: minX + inset, y: midY - side / 2, width: side, height: side) }
}

func rectangle(_ r: CGRect) -> CGPath { CGPath(rect: r, transform: nil) }
func ellipse(_ r: CGRect) -> CGPath { CGPath(ellipseIn: r, transform: nil) }

func line(_ points: CGPoint...) -> CGPath {
    let p = CGMutablePath()
    p.addLines(between: points)
    return p
}

func rounded(_ r: CGRect, _ radius: CGFloat) -> CGPath {
    let rad = min(radius, min(r.width, r.height) / 2)
    return CGPath(roundedRect: r, cornerWidth: rad, cornerHeight: rad, transform: nil)
}

/// Rounded rect with separate left/right corner radii (meter end segments).
func rounded(_ r: CGRect, left: CGFloat, right: CGFloat) -> CGPath {
    let l = min(left, r.height / 2, r.width / 2), rr = min(right, r.height / 2, r.width / 2)
    return rounded(r, topLeft: l, topRight: rr, bottomRight: rr, bottomLeft: l)
}

/// Rounded rect with only the top corners rounded.
func roundedTop(_ r: CGRect, _ radius: CGFloat) -> CGPath {
    let rad = min(radius, r.width / 2, r.height)
    return rounded(r, topLeft: rad, topRight: rad, bottomRight: 0, bottomLeft: 0)
}

private func rounded(_ r: CGRect, topLeft: CGFloat, topRight: CGFloat, bottomRight: CGFloat, bottomLeft: CGFloat) -> CGPath {
    let tl = r.origin, tr = CGPoint(x: r.maxX, y: r.minY), br = CGPoint(x: r.maxX, y: r.maxY), bl = CGPoint(x: r.minX, y: r.maxY)
    let p = CGMutablePath()
    p.move(to: CGPoint(x: r.minX + topLeft, y: r.minY))
    p.addArc(tangent1End: tr, tangent2End: br, radius: topRight)
    p.addArc(tangent1End: br, tangent2End: bl, radius: bottomRight)
    p.addArc(tangent1End: bl, tangent2End: tl, radius: bottomLeft)
    p.addArc(tangent1End: tl, tangent2End: tr, radius: topLeft)
    p.closeSubpath()
    return p
}

// MARK: - Painting

extension CGContext {
    /// Fills `path`, over a drop shadow (CSS `box-shadow: 0 dy blur shadow`) when one is given.
    func fill(_ path: CGPath, _ color: NSColor, shadow: NSColor? = nil, blur: CGFloat = 0, dy: CGFloat = 0) {
        withState {
            // Flipped view: shadow offsets are in base space (y up), so negate.
            if let shadow { setShadow(offset: CGSize(width: 0, height: -dy), blur: blur, color: shadow.cgColor) }
            addPath(path)
            setFillColor(color.cgColor)
            fillPath()
        }
    }

    func fill(_ rect: CGRect, _ color: NSColor) { fill(rectangle(rect), color) }

    func stroke(_ path: CGPath, _ color: NSColor, width: CGFloat, dash: [CGFloat]? = nil, cap: CGLineCap = .butt, join: CGLineJoin = .miter) {
        withState {
            addPath(path)
            setStrokeColor(color.cgColor)
            setLineWidth(width)
            setLineCap(cap)
            setLineJoin(join)
            if let dash { setLineDash(phase: 0, lengths: dash) }
            strokePath()
        }
    }

    /// Strokes a hairline just inside the path's edge (CSS `inset 0 0 0 1px`).
    func innerStroke(_ path: CGPath, _ color: NSColor, width: CGFloat = 1) {
        clipped(to: path) { stroke(path, color, width: width * 2) }
    }

    /// A rounded box: `fill`, over a shadow when one is given, with a line of `stroke` just inside its edge.
    func box(_ rect: CGRect, _ radius: CGFloat, _ fill: NSColor, stroke: NSColor, _ width: CGFloat = 0.5, shadow: NSColor? = nil, blur: CGFloat = 0,
             dy: CGFloat = 0) {
        self.fill(rounded(rect, radius), fill, shadow: shadow, blur: blur, dy: dy)
        innerStroke(rounded(rect, radius), stroke, width: width)
    }

    /// A 1 pt light along the top edge of the `radius`-rounded `rect` (CSS `inset 0 1px 0`).
    func topHighlight(_ rect: CGRect, _ radius: CGFloat, _ color: NSColor) {
        let shape = rounded(rect, radius)
        clipped(to: shape) {
            addPath(shape)
            addPath(rounded(rect.offsetBy(dx: 0, dy: 1), radius))
            setFillColor(color.cgColor)
            fillPath(using: .evenOdd)
        }
    }

    /// Linear gradient fill clipped to `path`. Points are in user space.
    func fillLinear(_ path: CGPath, _ colors: [NSColor], from a: CGPoint, to b: CGPoint, locations: [CGFloat]? = nil) {
        guard let g = gradient(colors, locations) else { return }
        clipped(to: path) { drawLinearGradient(g, start: a, end: b, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]) }
    }

    /// Vertical gradient over the path's bounding box.
    func fillVertical(_ path: CGPath, _ top: NSColor, _ bottom: NSColor) {
        let b = path.boundingBox
        fillLinear(path, [top, bottom], from: CGPoint(x: b.midX, y: b.minY), to: CGPoint(x: b.midX, y: b.maxY))
    }

    /// Elliptical radial wash (CSS `radial-gradient(w h at x y, color, transparent stop)`).
    func fillRadial(in clipPath: CGPath, center: CGPoint, radii: CGSize, color: NSColor, fadeAt: CGFloat = 1) {
        guard let g = gradient([color, color.alpha(0)], [0, fadeAt]) else { return }
        clipped(to: clipPath) {
            translateBy(x: center.x, y: center.y)
            scaleBy(x: 1, y: radii.height / max(radii.width, 0.001))
            drawRadialGradient(g, startCenter: .zero, startRadius: 0, endCenter: .zero, endRadius: radii.width, options: [])
        }
    }

    /// Fills `path` with `base` and a soft outer glow (CSS `box-shadow: 0 0 blur color`).
    /// Draw the real (gradient) fill on top afterwards; the zero offset keeps this correct
    /// regardless of the backing scale.
    func glow(_ path: CGPath, color: NSColor, blur: CGFloat, base: NSColor) {
        fill(path, base, shadow: color, blur: blur)
    }

    /// Strokes `path` with a blurred halo (chart line glow copy).
    func glowStroke(_ path: CGPath, color: NSColor, width: CGFloat, blur: CGFloat) {
        withState {
            setShadow(offset: .zero, blur: blur, color: color.cgColor)
            stroke(path, color, width: width, cap: .round, join: .round)
        }
    }

    private func gradient(_ colors: [NSColor], _ locations: [CGFloat]?) -> CGGradient? {
        CGGradient(
            colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
            colors: colors.map { $0.usingColorSpace(.sRGB)?.cgColor ?? $0.cgColor } as CFArray,
            locations: locations
        )
    }

    func withState(_ body: () -> Void) {
        saveGState()
        body()
        restoreGState()
    }

    func clipped(to path: CGPath, _ body: () -> Void) {
        withState { addPath(path); clip(); body() }
    }

    /// Draws `body` as one layer at `alpha`, so what overlaps inside it doesn't show through.
    func layer(alpha: CGFloat, _ body: () -> Void) {
        withState {
            setAlpha(alpha)
            beginTransparencyLayer(auxiliaryInfo: nil)
            body()
            endTransparencyLayer()
        }
    }

    /// An image, the right way up in a flipped (top-left origin) context.
    func drawUpright(_ image: CGImage, in rect: CGRect) {
        withState {
            translateBy(x: rect.minX, y: rect.maxY)
            scaleBy(x: 1, y: -1)
            draw(image, in: CGRect(origin: .zero, size: rect.size))
        }
    }
}

/// Something that draws in one theme into one context: the drawn windows, the stage beside them, a share image.
@MainActor
protocol Painter {
    var t: Theme { get }
    var ctx: CGContext { get }
}

extension Painter {
    /// One run of text in `color` (ink unless told otherwise), its capitals centered on `mid`.
    func text(_ s: String, _ font: NSFont, _ color: NSColor? = nil, x: CGFloat, mid: CGFloat, _ align: NSTextAlignment = .left, kern: CGFloat = 0) {
        Text(s, font, color ?? t.ink, kern: kern).draw(x: x, capCenter: mid, align: align, in: ctx)
    }

    func text(_ s: String, _ font: NSFont, _ color: NSColor? = nil, x: CGFloat, baseline: CGFloat, _ align: NSTextAlignment = .left,
              kern: CGFloat = 0) {
        Text(s, font, color ?? t.ink, kern: kern).draw(x: x, baseline: baseline, align: align, in: ctx)
    }

    func symbol(_ name: String, _ color: NSColor, in rect: CGRect, weight: NSFont.Weight = .semibold) {
        CanvasControlView.drawSymbol(name, in: rect, color: color, weight: weight, ctx: ctx)
    }

    func dot(_ color: NSColor, x: CGFloat, mid: CGFloat) { drawStatusDot(center: CGPoint(x: x, y: mid), color: color, ctx: ctx) }

    func tile(_ p: Provider, in rect: CGRect, shadow: Bool = true) { BrandMark.drawTile(p, in: rect, theme: t, ctx: ctx, shadow: shadow) }

    /// Draws `body` faded as one, or as it is.
    func dimmed(_ alpha: CGFloat?, _ body: () -> Void) {
        if let alpha { ctx.layer(alpha: alpha, body) } else { body() }
    }
}

extension NSColor {
    func alpha(_ a: CGFloat) -> NSColor { withAlphaComponent(a) }

    /// Multiplies the existing alpha.
    func fade(_ f: CGFloat) -> NSColor {
        let c = usingColorSpace(.sRGB) ?? self
        return c.withAlphaComponent(c.alphaComponent * f)
    }
}

/// Catmull-Rom smoothing to cubic Béziers (the mockup's `smooth()`).
func smoothPath(_ pts: [CGPoint]) -> CGMutablePath {
    let p = CGMutablePath()
    guard let first = pts.first else { return p }
    p.move(to: first)
    guard pts.count > 1 else { return p }
    for i in 0..<(pts.count - 1) {
        let p0 = i > 0 ? pts[i - 1] : pts[i]
        let p1 = pts[i], p2 = pts[i + 1]
        let p3 = i + 2 < pts.count ? pts[i + 2] : p2
        p.addCurve(
            to: p2,
            control1: CGPoint(x: p1.x + (p2.x - p0.x) / 6, y: p1.y + (p2.y - p0.y) / 6),
            control2: CGPoint(x: p2.x - (p3.x - p1.x) / 6, y: p2.y - (p3.y - p1.y) / 6)
        )
    }
    return p
}
