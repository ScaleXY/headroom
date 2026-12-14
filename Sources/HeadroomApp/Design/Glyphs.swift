import AppKit
import HeadroomArt

/// Small vector glyphs used across the popover, menu bar and share card. Each draws into a
/// rect using the mockup's viewBox geometry, scaled.
@MainActor
struct Glyph {
    private enum Mark {
        case fill(String)
        case stroke(String, CGFloat, CGLineCap = .round)
    }

    private let size: CGSize
    private let marks: [(path: CGPath, stroke: (width: CGFloat, cap: CGLineCap)?)]

    private init(_ marks: Mark..., size: CGSize = CGSize(width: 16, height: 16)) {
        self.size = size
        self.marks = marks.map { mark in
            switch mark {
            case .fill(let d): (SVGPath.parse(d), nil)
            case .stroke(let d, let width, let cap): (SVGPath.parse(d), (width, cap))
            }
        }
    }

    func callAsFunction(in rect: CGRect, color: NSColor, ctx: CGContext) {
        var t = CGAffineTransform(translationX: rect.minX, y: rect.minY).scaledBy(x: rect.width / size.width, y: rect.height / size.height)
        for mark in marks {
            guard let path = mark.path.copy(using: &t) else { continue }
            if let stroke = mark.stroke {
                ctx.stroke(path, color, width: stroke.width * rect.height / size.height, cap: stroke.cap, join: .round)
            } else {
                ctx.fill(path, color)
            }
        }
    }

    /// Hourglass (rect height h, width 0.7h).
    static let hourglass = Glyph(
        .stroke("M2 1.6h10M2 18.4h10", 2.2),
        .stroke("M3.3 2.2c0 4 3.7 5.4 3.7 7.8s-3.7 3.8-3.7 7.8M10.7 2.2c0 4-3.7 5.4-3.7 7.8s3.7 3.8 3.7 7.8", 1.7, .butt),
        .fill("M4.4 17.4c.7-2 2.6-2.9 2.6-2.9s1.9.9 2.6 2.9z"), .fill("M5.2 5.6h3.6c-.6 1.2-1.8 1.9-1.8 1.9s-1.2-.7-1.8-1.9z"),
        size: CGSize(width: 14, height: 20))
    /// Dollar coin.
    static let coin = Glyph(
        .stroke("M10.4 5.4c-.4-.8-1.3-1.2-2.4-1.2-1.4 0-2.3.7-2.3 1.7 0 2.4 4.9 1.3 4.9 3.9 0 1.1-1 1.8-2.5 1.8-1.3 0-2.2-.6-2.6-1.4M8 2.6v1.6m0 7.6v1.6", 1.6))
    static let calendar = Glyph(
        .stroke("M4.4 2.8h7.2a2.6 2.6 0 0 1 2.6 2.6v6.2a2.6 2.6 0 0 1-2.6 2.6H4.4a2.6 2.6 0 0 1-2.6-2.6V5.4a2.6 2.6 0 0 1 2.6-2.6z", 1.5),
        .stroke("M1.8 6.6h12.4M5.2 1.4v2.8M10.8 1.4v2.8", 1.5))
    static let refresh = Glyph(.stroke("M13.2 6.2A5.6 5.6 0 1 0 13.6 9", 1.6), .stroke("M13.8 2.2v4.2H9.6", 1.6))
    /// Four-point spark (early reset).
    static let spark = Glyph(.fill("M5 0c.4 2.6 1.4 3.6 5 5-3.6 1.4-4.6 2.4-5 5-.4-2.6-1.4-3.6-5-5 3.6-1.4 4.6-2.4 5-5z"), size: CGSize(width: 10, height: 10))
    /// Upward caret.
    static let caret = Glyph(.fill("M3.5 0 7 5H0z"), size: CGSize(width: 7, height: 5))
    private static let triangle = Glyph(.fill("M8 1.8 15 14.2H1z"), .stroke("M8 1.8 15 14.2H1z", 1.8))
    private static let exclamation = Glyph(.stroke("M8 6.2v3.4", 1.8))

    /// Warning triangle with an inked exclamation.
    static func warning(in rect: CGRect, fill: NSColor, ink: NSColor, ctx: CGContext) {
        let k = rect.width / 16
        triangle(in: rect, color: fill, ctx: ctx)
        exclamation(in: rect, color: ink, ctx: ctx)
        ctx.fill(circle(CGPoint(x: rect.minX + 8 * k, y: rect.minY + 12 * k), k), ink)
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

    static func gear(in rect: CGRect, color: NSColor, ctx: CGContext) {
        let k = rect.width / 16, center = CGPoint(x: rect.midX, y: rect.midY)
        // Eight teeth: sixteen flats, alternately at the tooth's and the gap's radius.
        let corners = (0..<16).flatMap { i in
            [(i, 0.08), (i + 1, -0.08)].map { end, inset -> (x: CGFloat, y: CGFloat) in
                let a = CGFloat(end) / 16 * 2 * .pi - .pi / 2 + inset, r = (i % 2 == 1 ? 5.1 : 6.6) * k
                return (x: center.x + cos(a) * r, y: center.y + sin(a) * r)
            }
        }
        ctx.stroke(polyline(corners, closed: true), color, width: 1.4 * k, join: .round)
        ctx.stroke(circle(center, 2.1 * k), color, width: 1.4 * k)
    }

    /// Pause bars, 8×9 viewBox; rect height = h.
    static func pause(in rect: CGRect, color: NSColor, ctx: CGContext) {
        let k = rect.height / 9
        for x in [1, 4.8] { ctx.fill(rounded(rect.part(x * k, width: 2.2 * k, height: 9 * k), 0.9 * k), color) }
    }

    /// Small "no connection" fault glyph for the menu bar (a slashed circle).
    static func fault(in rect: CGRect, color: NSColor, ctx: CGContext) {
        let k = rect.width / 10, slash = rect.insetBy(dx: 2.6 * k, dy: 2.6 * k)
        ctx.stroke(oval(rect.insetBy(dx: 0.9 * k, dy: 0.9 * k)), color, width: 1.4 * k)
        ctx.stroke(line(slash.minX, slash.maxY, slash.maxX, slash.minY), color, width: 1.4 * k, cap: .round)
    }
}
