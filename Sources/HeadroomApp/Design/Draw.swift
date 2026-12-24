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

    private enum Face: Int { case sf, tabular, mono }

    /// Fonts are cached: each new NSFont instance carries its own CoreText glyph caches, and the
    /// popover draws hundreds of runs per pass.
    nonisolated(unsafe) private static var cache: [Int: NSFont] = [:]
    private static let lock = NSLock()

    private static func font(_ face: Face, _ size: CGFloat, _ css: Int) -> NSFont {
        lock.withLock {
            let key = (Int(size * 100) * 10_000 + css) * 3 + face.rawValue
            if let font = cache[key] { return font }
            let font: NSFont = switch face {
            case .sf: .systemFont(ofSize: size, weight: weight(css))
            case .tabular: .monospacedDigitSystemFont(ofSize: size, weight: weight(css))
            case .mono: .monospacedSystemFont(ofSize: size, weight: weight(css))
            }
            cache[key] = font
            return font
        }
    }

    /// SF Pro (the system font picks Text or Display optics by size).
    static func sf(_ size: CGFloat, _ css: Int = 400, tabular: Bool = false) -> NSFont { font(tabular ? .tabular : .sf, size, css) }
    /// SF with tabular figures, for numbers that change in place.
    static func tab(_ size: CGFloat, _ css: Int = 400) -> NSFont { font(.tabular, size, css) }
    static func mono(_ size: CGFloat, _ css: Int = 400) -> NSFont { font(.mono, size, css) }
}

// MARK: - Text

/// CSS-like vertical metrics for SF: baseline for a line box of `lineHeight` starting at `top`.
func baseline(top: CGFloat, font: NSFont, lineHeight: CGFloat? = nil) -> CGFloat {
    let content = font.ascender - font.descender // descender is negative
    return top + ((lineHeight ?? content) - content) / 2 + font.ascender
}

private extension NSAttributedString {
    /// The first run's font. (Asking an empty string for an attribute raises.)
    var font: NSFont { (length > 0 ? attribute(.font, at: 0, effectiveRange: nil) as? NSFont : nil) ?? .systemFont(ofSize: 12) }
}

/// The longest `s` cut with an ellipsis that `fits`: at its end, or in its `middle`, for what's told apart by both (an email).
private func cut(_ s: String, middle: Bool = false, fits: (String) -> Bool) -> String {
    let chars = Array(s)
    func cut(_ n: Int) -> String {
        let tail = middle ? n / 2 : 0
        return String(chars[..<(n - tail)]).trimmingCharacters(in: .whitespaces) + "…" + String(chars[(chars.count - tail)...])
    }
    var lo = 0, hi = chars.count
    while lo < hi {
        let mid = (lo + hi + 1) / 2
        if fits(cut(mid)) { lo = mid } else { hi = mid - 1 }
    }
    return cut(lo)
}

/// One line of styled text that can be measured and drawn on a baseline.
struct Text {
    let string: NSAttributedString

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

    /// `s` in one line, cut with an ellipsis to fit `width`.
    init(_ s: String, _ font: NSFont, _ color: NSColor, kern: CGFloat = 0, fit width: CGFloat, middle: Bool = false) {
        func text(_ s: String) -> Text { Text(s, font, color, kern: kern) }
        self = text(s).width > width ? text(cut(s, middle: middle) { text($0).width <= width }) : text(s)
    }

    /// Typographic width (excludes the trailing kern CSS doesn't add either).
    var width: CGFloat { CTLineGetTypographicBounds(CTLineCreateWithAttributedString(string), nil, nil, nil) }
    var font: NSFont { string.font }

    /// Draws with the baseline at `y` in a flipped (top-left origin) context.
    func draw(x: CGFloat, baseline y: CGFloat, align: NSTextAlignment = .left, in ctx: CGContext) {
        let line = CTLineCreateWithAttributedString(string)
        let w = align == .left ? 0 : CTLineGetTypographicBounds(line, nil, nil, nil)
        ctx.draw(line, x: align == .center ? x - w / 2 : x - w, baseline: y)
    }

    /// Draws so the cap-height box is vertically centered on `midY`.
    func draw(x: CGFloat, capCenter midY: CGFloat, align: NSTextAlignment = .left, in ctx: CGContext) {
        draw(x: x, baseline: midY + font.capHeight / 2, align: align, in: ctx)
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
    private let string: NSAttributedString, lineHeight: CGFloat, lines: [CTLine]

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
        let path = rectangle(CGRect(0, 0, width, 10_000))
        let frame = CTFramesetterCreateFrame(CTFramesetterCreateWithAttributedString(m), CFRange(), path, nil)
        (string, self.lineHeight, lines) = (m, lineHeight, CTFrameGetLines(frame) as? [CTLine] ?? [])
    }

    var height: CGFloat { CGFloat(max(lines.count, 1)) * lineHeight }

    func draw(x: CGFloat, top: CGFloat, in ctx: CGContext) {
        for (i, line) in lines.enumerated() {
            ctx.draw(line, x: x, baseline: baseline(top: top + CGFloat(i) * lineHeight, font: string.font, lineHeight: lineHeight))
        }
    }
}

// MARK: - Geometry

extension CGRect {
    init(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat) { self.init(x: x, y: y, width: width, height: height) }
    init(center c: CGPoint, side: CGFloat) { self.init(c.x - side / 2, c.y - side / 2, side, side) }

    /// The square of `side` that starts `inset` from the left edge, centered vertically: a row's icon.
    func icon(_ inset: CGFloat, _ side: CGFloat) -> CGRect { CGRect(minX + inset, midY - side / 2, side, side) }

    /// The rect `left` in from the left edge, up to the right one when it has no `width`, and the same down the top edge.
    func part(_ left: CGFloat = 0, _ top: CGFloat = 0, width: CGFloat? = nil, height: CGFloat? = nil) -> CGRect {
        CGRect(minX + left, minY + top, width ?? self.width - left, height ?? self.height - top)
    }
}

func rectangle(_ r: CGRect) -> CGPath { CGPath(rect: r, transform: nil) }
func oval(_ r: CGRect) -> CGPath { CGPath(ellipseIn: r, transform: nil) }

/// A circle of radius `r` around `c`.
func circle(_ c: CGPoint, _ r: CGFloat) -> CGPath { oval(CGRect(center: c, side: r * 2)) }

func line(_ x1: CGFloat, _ y1: CGFloat, _ x2: CGFloat, _ y2: CGFloat) -> CGPath { polyline([(x1, y1), (x2, y2)]) }

/// Straight segments through `points`.
func polyline(_ points: [(x: CGFloat, y: CGFloat)], closed: Bool = false) -> CGPath {
    let p = CGMutablePath()
    p.addLines(between: points.map { CGPoint(x: $0.x, y: $0.y) })
    if closed { p.closeSubpath() }
    return p
}

/// A × reaching `r` from `c`.
func cross(_ c: CGPoint, _ r: CGFloat) -> CGPath {
    let p = CGMutablePath()
    for dy in [-r, r] { p.addPath(line(c.x - r, c.y + dy, c.x + r, c.y - dy)) }
    return p
}

func rounded(_ r: CGRect, _ radius: CGFloat) -> CGPath {
    let rad = min(radius, min(r.width, r.height) / 2)
    return CGPath(roundedRect: r, cornerWidth: rad, cornerHeight: rad, transform: nil)
}

/// Rounded rect with separate left/right corner radii (meter end segments).
func rounded(_ r: CGRect, left: CGFloat, right: CGFloat) -> CGPath {
    let l = min(left, r.height / 2, r.width / 2), rr = min(right, r.height / 2, r.width / 2)
    return rounded(r, corners: [l, rr, rr, l])
}

/// Rounded rect with a radius for each corner, clockwise from the top left.
func rounded(_ r: CGRect, corners radii: [CGFloat]) -> CGPath {
    let corners = [(r.minX, r.minY), (r.maxX, r.minY), (r.maxX, r.maxY), (r.minX, r.maxY)].map { CGPoint(x: $0, y: $1) }
    let p = CGMutablePath()
    p.move(to: CGPoint(x: r.minX + radii[0], y: r.minY))
    for i in 1...4 { p.addArc(tangent1End: corners[i % 4], tangent2End: corners[(i + 1) % 4], radius: radii[i % 4]) }
    p.closeSubpath()
    return p
}

/// Catmull-Rom smoothing to cubic Béziers (the mockup's `smooth()`), joined to what `p` already holds by a straight line.
@discardableResult
func smoothPath(_ pts: [CGPoint], onto p: CGMutablePath = CGMutablePath()) -> CGPath {
    guard let first = pts.first else { return p }
    if p.isEmpty { p.move(to: first) } else { p.addLine(to: first) }
    for i in pts.indices.dropLast() {
        let p0 = pts[max(i - 1, 0)], p1 = pts[i], p2 = pts[i + 1], p3 = pts[min(i + 2, pts.count - 1)]
        p.addCurve(to: p2, control1: CGPoint(x: p1.x + (p2.x - p0.x) / 6, y: p1.y + (p2.y - p0.y) / 6),
                   control2: CGPoint(x: p2.x - (p3.x - p1.x) / 6, y: p2.y - (p3.y - p1.y) / 6))
    }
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
    let n = CGFloat(weights.count), avail = total - gap * (n - 1)
    return weights.map { avail > minimum * n ? minimum + CGFloat($0) * max(0, avail - minimum * n) : avail / n }
}

// MARK: - Painting

extension NSColor {
    func alpha(_ a: CGFloat) -> NSColor { withAlphaComponent(a) }

    /// Multiplies the existing alpha.
    func fade(_ f: CGFloat) -> NSColor {
        let c = usingColorSpace(.sRGB) ?? self
        return c.withAlphaComponent(c.alphaComponent * f)
    }
}

extension CGContext {
    func withState(_ body: () -> Void) {
        saveGState()
        body()
        restoreGState()
    }

    func clipped(to path: CGPath, _ body: () -> Void) {
        withState { addPath(path); clip(); body() }
    }

    /// Runs `body` with its origin at `at`, `scale`d: in a mockup's viewBox.
    func viewBox(at p: CGPoint, scale: CGFloat, _ body: () -> Void) {
        withState {
            translateBy(x: p.x, y: p.y)
            scaleBy(x: scale, y: scale)
            body()
        }
    }

    /// Runs `body` at `alpha`, each shape on its own (`layer` fades them as one).
    func withAlpha(_ alpha: CGFloat, _ body: () -> Void) {
        withState { setAlpha(alpha); body() }
    }

    /// Draws `body` as one layer at `alpha`, so what overlaps inside it doesn't show through.
    func layer(alpha: CGFloat, _ body: () -> Void) {
        withAlpha(alpha) {
            beginTransparencyLayer(auxiliaryInfo: nil)
            body()
            endTransparencyLayer()
        }
    }

    /// Fills `path`, over a drop shadow (CSS `box-shadow: 0 dy blur shadow`) when one is given.
    func fill(_ path: CGPath, _ color: NSColor, shadow: NSColor? = nil, blur: CGFloat = 0, dy: CGFloat = 0, rule: CGPathFillRule = .winding) {
        withState {
            // Flipped view: shadow offsets are in base space (y up), so negate.
            if let shadow { setShadow(offset: CGSize(width: 0, height: -dy), blur: blur, color: shadow.cgColor) }
            addPath(path)
            setFillColor(color.cgColor)
            fillPath(using: rule)
        }
    }

    func fill(_ rect: CGRect, _ color: NSColor) { fill(rectangle(rect), color) }

    /// Fills `path` with `base` and a soft outer glow (CSS `box-shadow: 0 0 blur color`). Draw the real (gradient) fill on
    /// top afterwards; the zero offset keeps this correct regardless of the backing scale.
    func glow(_ path: CGPath, color: NSColor, blur: CGFloat, base: NSColor) { fill(path, base, shadow: color, blur: blur) }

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

    /// A lit edge along the top of `path`, or a shaded one along its bottom (CSS `inset 0 dy 0 color`): what the same
    /// shape moved by `dy` leaves uncovered.
    func fillEdge(_ path: CGPath, dy: CGFloat = 1, _ color: NSColor) {
        let ring = CGMutablePath()
        ring.addPath(path)
        ring.addPath(path, transform: CGAffineTransform(translationX: 0, y: dy))
        clipped(to: path) { fill(ring, color, rule: .evenOdd) }
    }

    /// A 1 pt light along the top edge of the `radius`-rounded `rect`.
    func topHighlight(_ rect: CGRect, _ radius: CGFloat, _ color: NSColor) { fillEdge(rounded(rect, radius), color) }

    /// A 0.75 pt light line along the top of `path`, the shape of `rect` (a lit pill or cell).
    func topLight(_ path: CGPath, _ r: CGRect, _ color: NSColor) {
        clipped(to: path) { fill(r.part(height: 0.75), color) }
    }

    /// The meter's recessed track.
    func track(_ path: CGPath, _ theme: Theme) {
        fill(path, theme.meterTrack)
        let around = CGMutablePath()
        around.addRect(path.boundingBox.insetBy(dx: -40, dy: -40))
        around.addPath(path)
        clipped(to: path) { fill(around, black(1), shadow: black(theme.isDark ? 0.45 : 0.08), blur: 2, dy: 1, rule: .evenOdd) }
        if theme.isDark { innerStroke(path, theme.meterTrackBorder, width: 0.5) }
    }

    /// Diagonal hatching inside `path`: the failure texture, and the paused stretch of a timeline.
    func hatch(_ path: CGPath, _ color: NSColor, spacing: CGFloat = 3, width: CGFloat = 1) {
        let b = path.boundingBox, p = CGMutablePath()
        for x in stride(from: b.minX - b.height, to: b.maxX, by: spacing) { p.addPath(line(x, b.maxY, x + b.height, b.minY)) }
        clipped(to: path) { stroke(p, color, width: width) }
    }

    private func gradient(_ colors: [NSColor], _ locations: [CGFloat]?) -> CGGradient {
        CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: colors.map { $0.usingColorSpace(.sRGB)?.cgColor ?? $0.cgColor } as CFArray,
                   locations: locations)!
    }

    /// Linear gradient fill clipped to `path`. Points are in user space.
    func fillLinear(_ path: CGPath, _ colors: [NSColor], from a: CGPoint, to b: CGPoint, locations: [CGFloat]? = nil) {
        let g = gradient(colors, locations)
        clipped(to: path) { drawLinearGradient(g, start: a, end: b, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]) }
    }

    /// Vertical gradient over the path's bounding box.
    func fillVertical(_ path: CGPath, _ top: NSColor, _ bottom: NSColor) {
        let b = path.boundingBox
        fillLinear(path, [top, bottom], from: CGPoint(x: b.midX, y: b.minY), to: CGPoint(x: b.midX, y: b.maxY))
    }

    /// Horizontal gradient over the path's bounding box.
    func fillHorizontal(_ path: CGPath, _ colors: [NSColor], locations: [CGFloat]? = nil) {
        let b = path.boundingBox
        fillLinear(path, colors, from: CGPoint(x: b.minX, y: b.midY), to: CGPoint(x: b.maxX, y: b.midY), locations: locations)
    }

    /// Elliptical radial wash (CSS `radial-gradient(w h at x y, color, transparent stop)`).
    func fillRadial(in clipPath: CGPath, center: CGPoint, radii: CGSize, color: NSColor, fadeAt: CGFloat = 1) {
        let g = gradient([color, color.alpha(0)], [0, fadeAt])
        clipped(to: clipPath) {
            translateBy(x: center.x, y: center.y)
            scaleBy(x: 1, y: radii.height / max(radii.width, 0.001))
            drawRadialGradient(g, startCenter: .zero, startRadius: 0, endCenter: .zero, endRadius: radii.width, options: [])
        }
    }

    /// Runs `body` with y up and its origin at `x`, `y`: how Core Text and images draw in a flipped (top-left origin) context.
    private func upright(_ x: CGFloat, _ y: CGFloat, _ body: () -> Void) {
        withState {
            translateBy(x: x, y: y)
            scaleBy(x: 1, y: -1)
            body()
        }
    }

    func drawUpright(_ image: CGImage, in rect: CGRect) {
        upright(rect.minX, rect.maxY) { draw(image, in: CGRect(origin: .zero, size: rect.size)) }
    }

    /// One Core Text line with its baseline at `y`.
    func draw(_ line: CTLine, x: CGFloat, baseline y: CGFloat) {
        textMatrix = .identity
        upright(x, y) {
            textPosition = .zero
            CTLineDraw(line, self)
        }
    }
}
