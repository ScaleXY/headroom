import HeadroomKit
import SwiftUI

/// The Burn-o-meter: a speedometer for how fast an allowance is going.
///
/// The needle reads against the pace that lands on 0% exactly at the reset (1×); the readout
/// is the speed itself, in percent of the allowance per hour. The arc is built from the same lit cells
/// as the five-cell meter, colored by zone (azure cruising, pearl on pace, amber, rose redline),
/// with the zone bands drawn under it like a gauge's painted scale. A small notch marks the longer
/// average so a burst reads as a burst.
public struct SpeedDial: View {
    /// Current burn ÷ lasting burn; `.infinity` once nothing is left; nil without a reading.
    var ratio: Double?
    var average: Double?
    var value: String
    /// Set smaller after the value: "%/h".
    var unit: String?
    var caption: String?
    var dim: Bool
    @Environment(\.palette) private var p

    public init(ratio: Double?, average: Double? = nil, value: String, unit: String? = nil, caption: String? = nil, dim: Bool = false) {
        self.ratio = ratio; self.average = average; self.value = value; self.unit = unit; self.caption = caption; self.dim = dim
    }

    private static let segments = 30, step = BurnGauge.maxRatio / Double(segments)
    /// Half the gap between two cells, in radians.
    private static let gap = 0.85 * Double.pi / 180
    /// Height ÷ width: the dial's bottom gap holds the readout.
    private static let aspect: CGFloat = 0.94

    public var body: some View {
        GeometryReader { g in
            let size = min(g.size.width, g.size.height / Self.aspect)
            dial(Face(size: size, left: (g.size.width - size) / 2)).frame(width: g.size.width, height: g.size.height, alignment: .top)
        }
        .aspectRatio(1 / Self.aspect, contentMode: .fit)
    }

    /// The dial's geometry: 240° clockwise from 7:30 round the top to 4:30.
    private struct Face {
        var size: CGFloat, left: CGFloat
        var center: CGPoint { CGPoint(left + size / 2, size / 2) }
        var outer: CGFloat { size / 2 - size * 0.015 }
        var inner: CGFloat { outer - size * 0.088 }

        func angle(_ ratio: Double) -> Double {
            (150 + 240 * min(max(ratio, 0), BurnGauge.maxRatio * 1.03) / BurnGauge.maxRatio) * .pi / 180
        }
        func point(_ angle: Double, _ r: CGFloat) -> CGPoint { CGPoint(center.x + r * cos(angle), center.y + r * sin(angle)) }

        /// An annular sector between two ratios, drawn in by `g0` and `g1` radians at its ends.
        func sector(_ from: Double, _ to: Double, _ g0: Double, _ g1: Double, _ inner: CGFloat, _ outer: CGFloat) -> Path {
            let a = angle(from) + g0, b = angle(to) - g1, steps = max(2, Int(abs(b - a) / 0.03))
            let arc = (0...steps).map { a + (b - a) * Double($0) / Double(steps) }
            var p = Path()
            p.addLines(arc.map { point($0, outer) } + arc.reversed().map { point($0, inner) })
            p.closeSubpath()
            return p
        }
    }

    private func dial(_ f: Face) -> some View {
        let zones = BurnGauge.zones, d = f.size
        // A cell by its middle, and the zone that colors it once the burn reaches it; -1 unlit.
        let cells = (0..<Self.segments).map { i in
            let mid = (Double(i) + 0.5) * Self.step
            return (i, zone: ratio.map { $0 >= mid } ?? false ? zones.lastIndex { mid >= $0.from }! : -1)
        }
        let cellsIn = { (zone: Int) in
            cells.filter { $0.zone == zone }.reduce(into: Path()) { path, cell in
                path.addPath(f.sector(Double(cell.0) * Self.step, Double(cell.0 + 1) * Self.step, Self.gap, Self.gap, f.inner, f.outer))
            }
        }
        let shadow = { (dark: Double, light: Double) in black(p.dark ? dark : light) }

        return ZStack(alignment: .topLeading) {
            cellsIn(-1).fill(p.meterEmpty)
            // Lit cells, one path per zone so each glows in its own color.
            Each(zones) { z, zone in
                let tone = p.tone(zone.state)
                cellsIn(z).fill(tone.fill).shadow(color: tone.glow, radius: d * 0.03)
            }
            // The painted scale: zone bands just inside the cells.
            Each(zones) { z, zone in
                f.sector(zone.from, zone.to, z == 0 ? 0 : Self.gap, z == zones.count - 1 ? 0 : Self.gap, f.inner - d * 0.034, f.inner - d * 0.02)
                    .fill(p.tone(zone.state).bottom.opacity(zone.state == .onPace ? (p.dark ? 0.55 : 0.45) : 0.62))
            }
            ticks(f)

            // The longer average: a small notch on the band.
            if let average, average.isFinite, average > 0.02 {
                let a = f.angle(average), foot = f.inner - d * 0.075
                polygon(f.point(a, f.inner - d * 0.017), f.point(a - 0.075, foot), f.point(a + 0.075, foot))
                    .fill(p.ink(0.72)).shadow(color: shadow(0.5, 0.15), radius: 1)
            }

            needle(f, p.tone(ratio.map(BurnGauge.state) ?? .onPace), shadow)

            // Readout in the gap at the bottom.
            VStack(spacing: d * 0.012) {
                HStack(alignment: .firstTextBaseline, spacing: d * 0.008) {
                    Text(value).tracking(-d * 0.005).set(.number(d * 0.165), ratio == nil ? p.muted : p.ink)
                        .contentTransition(.numericText()).widgetAccentable()
                    if let unit { Text(unit).set(d * 0.075, .semibold, p.muted) }
                }
                .lineLimit(1).minimumScaleFactor(0.7)
                .frame(width: d * 0.66)
                // Below the arc's ends, so a caption may run nearly the dial's width.
                if let caption { p.caps(caption, max(6.5, d * 0.052)).minimumScaleFactor(0.8).frame(width: d * 0.92) }
            }
            .position(x: f.center.x, y: f.center.y + d * (caption == nil ? 0.26 : 0.29))
        }
        .opacity(dim ? 0.5 : 1)
    }

    private func polygon(_ points: CGPoint...) -> Path { Path { $0.addLines(points); $0.closeSubpath() } }

    /// The 0 · 1× · 2× · 3× scale.
    @ViewBuilder
    private func ticks(_ f: Face) -> some View {
        let d = f.size, r = f.inner - d * 0.052
        Path { path in
            for k in 0...12 {
                let a = f.angle(Double(k) * 0.25)
                path.addLines([f.point(a, r), f.point(a, r - d * (k % 4 == 0 ? 0.055 : k % 2 == 0 ? 0.034 : 0.022))])
            }
        }
        .stroke(p.chartLabel, style: StrokeStyle(lineWidth: max(0.8, d * 0.0085), lineCap: .round))
        let needleAt = min(ratio ?? 0, BurnGauge.maxRatio * 1.03)
        ForEach(0..<4, id: \.self) { k in
            Text(k == 0 ? "0" : "\(k)×").set(.number(max(7, d * 0.062), k == 1 ? .bold : .semibold), k == 1 ? p.ink(0.85) : p.chartLabel)
                .fixedSize()
                // A label the needle lies across steps back.
                .opacity(abs(needleAt - Double(k)) < 0.22 ? 0.2 : 1)
                .position(f.point(f.angle(Double(k)), r - d * 0.125))
        }
    }

    @ViewBuilder
    private func needle(_ f: Face, _ tone: Tone, _ shadow: (Double, Double) -> Color) -> some View {
        let d = f.size, a = f.angle(ratio ?? 0), hub = d * 0.12
        polygon(f.point(a, f.inner - d * 0.045), f.point(a + .pi / 2, d * 0.013), f.point(a + .pi, d * 0.085), f.point(a - .pi / 2, d * 0.013))
            .fill(tone.fill)
            .shadow(color: tone.glow, radius: d * 0.035)
            .shadow(color: shadow(0.45, 0.18), radius: d * 0.012, y: d * 0.006)
            .widgetAccentable()
        Circle().fill(LinearGradient([p.pick(0x34363D, 0xFFFFFF), p.pick(0x16171B, 0xE3E4E9)]))
            .overlay(Circle().strokeBorder(p.wash(0.12, 0.10), lineWidth: 0.7))
            .shadow(color: shadow(0.5, 0.2), radius: d * 0.02, y: d * 0.008)
            .square(hub).position(f.center)
        Circle().fill(tone.fill).square(hub * 0.4).shadow(color: tone.glow, radius: hub * 0.2).position(f.center)
    }

    /// "3.7" with "%/h", "OUT" or "—".
    static func readout(perHour: Double?, ratio: Double?) -> (value: String, unit: String?) {
        guard let ratio, let perHour else { return ("—", nil) }
        return ratio.isFinite ? (rate(perHour), "%/h") : ("OUT", nil)
    }

    /// Percent of the allowance per hour, without the sign: "0", "0.6", "3.7", "42".
    static func rate(_ perHour: Double) -> String {
        let pct = max(0, perHour) * 100
        return pct >= 9.95 ? "\(Int(pct.rounded()))" : pct < 0.05 ? "0" : pct.formatted(.number.precision(.fractionLength(1)))
    }
}
