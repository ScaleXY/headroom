import AppKit
import HeadroomArt

/// Small vector glyphs used across the popover, menu bar and share card. Each draws into a
/// rect using the mockup's viewBox geometry, scaled.
enum Glyph {
    nonisolated(unsafe) private static var parsed: [String: CGPath] = [:]
    private static let lock = NSLock()

    /// The path `d` of a `w`×`h` viewBox, parsed once per string, then transformed into `rect`.
    private static func svg(_ d: String, _ rect: CGRect, _ w: CGFloat = 16, _ h: CGFloat = 16) -> CGPath {
        var t = CGAffineTransform(translationX: rect.minX, y: rect.minY).scaledBy(x: rect.width / w, y: rect.height / h)
        let base = lock.withLock {
            let p = parsed[d] ?? SVGPath.parse(d)
            parsed[d] = p
            return p
        }
        return base.copy(using: &t) ?? CGMutablePath()
    }

    /// Hourglass, 14×20 viewBox (rect height h, width 0.7h).
    static func hourglass(in rect: CGRect, color: NSColor, ctx: CGContext) {
        let k = rect.height / 20
        func path(_ d: String) -> CGPath { svg(d, rect, 14, 20) }
        ctx.stroke(path("M2 1.6h10M2 18.4h10"), color, width: 2.2 * k, cap: .round)
        ctx.stroke(path("M3.3 2.2c0 4 3.7 5.4 3.7 7.8s-3.7 3.8-3.7 7.8M10.7 2.2c0 4-3.7 5.4-3.7 7.8s3.7 3.8 3.7 7.8"), color, width: 1.7 * k)
        ctx.fill(path("M4.4 17.4c.7-2 2.6-2.9 2.6-2.9s1.9.9 2.6 2.9z"), color)
        ctx.fill(path("M5.2 5.6h3.6c-.6 1.2-1.8 1.9-1.8 1.9s-1.2-.7-1.8-1.9z"), color)
    }

    /// Progress ring starting at 12 o'clock, clockwise. `lineWidth` defaults to the mockup's 2.4.
    static func ring(in rect: CGRect, fraction: CGFloat, color: NSColor, track: NSColor, lineWidth: CGFloat = 2.4, ctx: CGContext) {
        func arc(from start: CGFloat, _ turn: CGFloat) -> CGPath {
            let p = CGMutablePath()
            // Flipped context: increasing angle runs clockwise on screen.
            p.addArc(center: CGPoint(x: rect.midX, y: rect.midY), radius: rect.width / 2 - lineWidth * 2 / 3,
                     startAngle: start, endAngle: start + 2 * .pi * turn, clockwise: false)
            return p
        }
        ctx.stroke(arc(from: 0, 1), track, width: lineWidth)
        if fraction > 0 { ctx.stroke(arc(from: -.pi / 2, min(fraction, 1)), color, width: lineWidth, cap: .round) }
    }

    /// Dollar coin glyph, 16×16 viewBox.
    static func coin(in rect: CGRect, color: NSColor, ctx: CGContext) {
        let p = svg("M10.4 5.4c-.4-.8-1.3-1.2-2.4-1.2-1.4 0-2.3.7-2.3 1.7 0 2.4 4.9 1.3 4.9 3.9 0 1.1-1 1.8-2.5 1.8-1.3 0-2.2-.6-2.6-1.4M8 2.6v1.6m0 7.6v1.6", rect)
        ctx.stroke(p, color, width: 1.6 * rect.width / 16, cap: .round)
    }

    static func calendar(in rect: CGRect, color: NSColor, ctx: CGContext) {
        let width = 1.5 * (rect.width / 16)
        ctx.stroke(svg("M4.4 2.8h7.2a2.6 2.6 0 0 1 2.6 2.6v6.2a2.6 2.6 0 0 1-2.6 2.6H4.4a2.6 2.6 0 0 1-2.6-2.6V5.4a2.6 2.6 0 0 1 2.6-2.6z", rect),
                   color, width: width)
        ctx.stroke(svg("M1.8 6.6h12.4M5.2 1.4v2.8M10.8 1.4v2.8", rect), color, width: width, cap: .round)
    }

    static func refresh(in rect: CGRect, color: NSColor, ctx: CGContext) {
        let width = 1.6 * (rect.width / 16)
        ctx.stroke(svg("M13.2 6.2A5.6 5.6 0 1 0 13.6 9", rect), color, width: width, cap: .round)
        ctx.stroke(svg("M13.8 2.2v4.2H9.6", rect), color, width: width, cap: .round, join: .round)
    }

    static func gear(in rect: CGRect, color: NSColor, ctx: CGContext) {
        let k = rect.width / 16, p = CGMutablePath()
        // Eight teeth: sixteen flats, alternately at the tooth's and the gap's radius.
        var corners: [CGPoint] = []
        for i in 0..<16 {
            let r: CGFloat = i % 2 == 1 ? 5.1 : 6.6
            for (end, inset) in [(i, 0.08), (i + 1, -0.08)] {
                let a = CGFloat(end) / 16 * 2 * .pi - .pi / 2 + inset
                corners.append(CGPoint(x: rect.minX + (8 + cos(a) * r) * k, y: rect.minY + (8 + sin(a) * r) * k))
            }
        }
        p.addLines(between: corners)
        p.closeSubpath()
        ctx.stroke(p, color, width: 1.4 * k, join: .round)
        ctx.stroke(ellipse(CGRect(x: rect.minX + (8 - 2.1) * k, y: rect.minY + (8 - 2.1) * k, width: 4.2 * k, height: 4.2 * k)), color,
                   width: 1.4 * k)
    }

    /// Pause bars, 8×9 viewBox; rect height = h.
    static func pause(in rect: CGRect, color: NSColor, ctx: CGContext) {
        let k = rect.height / 9
        for x in [1, 4.8] { ctx.fill(rounded(CGRect(x: rect.minX + x * k, y: rect.minY, width: 2.2 * k, height: 9 * k), 0.9 * k), color) }
    }

    /// Four-point spark (early reset), 10×10 viewBox.
    static func spark(in rect: CGRect, color: NSColor, ctx: CGContext) {
        ctx.fill(svg("M5 0c.4 2.6 1.4 3.6 5 5-3.6 1.4-4.6 2.4-5 5-.4-2.6-1.4-3.6-5-5 3.6-1.4 4.6-2.4 5-5z", rect, 10, 10), color)
    }

    /// Warning triangle with an inked exclamation, 16×16 viewBox.
    static func warning(in rect: CGRect, fill: NSColor, ink: NSColor, ctx: CGContext) {
        let k = rect.width / 16, triangle = svg("M8 1.8 15 14.2H1z", rect)
        ctx.fill(triangle, fill)
        ctx.stroke(triangle, fill, width: 1.8 * k, join: .round)
        ctx.stroke(svg("M8 6.2v3.4", rect), ink, width: 1.8 * k, cap: .round)
        ctx.fill(ellipse(CGRect(x: rect.minX + 7 * k, y: rect.minY + 11 * k, width: 2 * k, height: 2 * k)), ink)
    }

    /// Upward caret, 7×5.
    static func caret(in rect: CGRect, color: NSColor, ctx: CGContext) {
        ctx.fill(svg("M3.5 0 7 5H0z", rect, 7, 5), color)
    }

    /// Small "no connection" fault glyph for the menu bar (a slashed circle).
    static func fault(in rect: CGRect, color: NSColor, ctx: CGContext) {
        let k = rect.width / 10, slash = rect.insetBy(dx: 2.6 * k, dy: 2.6 * k)
        ctx.stroke(ellipse(rect.insetBy(dx: 0.9 * k, dy: 0.9 * k)), color, width: 1.4 * k)
        ctx.stroke(line(CGPoint(x: slash.minX, y: slash.maxY), CGPoint(x: slash.maxX, y: slash.minY)), color, width: 1.4 * k, cap: .round)
    }
}
