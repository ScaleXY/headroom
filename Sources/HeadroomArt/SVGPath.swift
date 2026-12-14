import CoreGraphics
import Foundation

/// Parses SVG path data (`d`) into a CGPath, so the published brand marks render exactly as shipped in
/// `assets/brand`. Arcs are circular and unrotated: every one the marks and glyphs draw is.
public enum SVGPath {
    public static func parse(_ d: String) -> CGPath {
        let path = CGMutablePath()
        var control: CGPoint?
        for part in d.matches(of: #/([a-zA-Z])([^a-zA-Z]*)/#) {
            var command = part.1.lowercased()
            let relative = part.1 == command, numbers = part.2.matches(of: #/-?\d*\.?\d+/#).compactMap { Double($0.0) }
            let arity = ["m": 2, "l": 2, "h": 1, "v": 1, "c": 6, "s": 4, "q": 4, "t": 2, "a": 7][command] ?? 1
            // A command takes its numbers in turns; `z` has none and runs once.
            for i in stride(from: 0, to: max(numbers.count, 1), by: arity) {
                let at = path.currentPoint, origin = relative ? at : .zero
                func point(_ n: Int) -> CGPoint { CGPoint(x: origin.x + numbers[i + n], y: origin.y + numbers[i + n + 1]) }
                // The last curve's control point, mirrored: where a smooth curve sets off.
                let mirrored = control.map { CGPoint(x: 2 * at.x - $0.x, y: 2 * at.y - $0.y) } ?? at
                control = nil
                switch command {
                case "m":
                    path.move(to: point(0))
                    command = "l" // More pairs are lines.
                case "l": path.addLine(to: point(0))
                case "h": path.addLine(to: CGPoint(x: origin.x + numbers[i], y: at.y))
                case "v": path.addLine(to: CGPoint(x: at.x, y: origin.y + numbers[i]))
                case "c":
                    control = point(2)
                    path.addCurve(to: point(4), control1: point(0), control2: point(2))
                case "s":
                    control = point(0)
                    path.addCurve(to: point(2), control1: mirrored, control2: point(0))
                case "q":
                    control = point(0)
                    path.addQuadCurve(to: point(2), control: point(0))
                case "t":
                    control = mirrored
                    path.addQuadCurve(to: point(0), control: mirrored)
                case "a": addArc(to: path, end: point(5), radius: numbers[i], large: numbers[i + 3] == 1, sweep: numbers[i + 4] == 1)
                default: path.closeSubpath()
                }
            }
        }
        return path
    }

    /// An arc given by its ends (SVG 1.1 F.6.5, for a circle), as a Bézier curve per quarter turn.
    private static func addArc(to path: CGMutablePath, end: CGPoint, radius: CGFloat, large: Bool, sweep: Bool) {
        let start = path.currentPoint, dx = (start.x - end.x) / 2, dy = (start.y - end.y) / 2, radius = max(radius, hypot(dx, dy))
        let k = sqrt(max(0, (radius * radius - dx * dx - dy * dy) / (dx * dx + dy * dy))) * (large == sweep ? -1 : 1)
        // From the center to each end.
        let u = CGPoint(x: dx - k * dy, y: dy + k * dx), v = CGPoint(x: -dx - k * dy, y: -dy + k * dx)
        var turn = atan2(u.x * v.y - u.y * v.x, u.x * v.x + u.y * v.y)
        if sweep != (turn > 0) { turn += sweep ? 2 * .pi : -2 * .pi }
        let curves = max(1, ceil(abs(turn) / (.pi / 2))), step = turn / curves, reach = 4 / 3 * tan(step / 4)
        /// `ahead` of the point at `angle`, along the circle.
        func point(_ angle: CGFloat, ahead: CGFloat) -> CGPoint {
            CGPoint(x: (start.x + end.x) / 2 + k * dy + radius * (cos(angle) - ahead * sin(angle)),
                    y: (start.y + end.y) / 2 - k * dx + radius * (sin(angle) + ahead * cos(angle)))
        }
        for i in 0..<Int(curves) {
            let from = atan2(u.y, u.x) + step * CGFloat(i), to = from + step
            path.addCurve(to: point(to, ahead: 0), control1: point(from, ahead: reach), control2: point(to, ahead: -reach))
        }
    }
}
