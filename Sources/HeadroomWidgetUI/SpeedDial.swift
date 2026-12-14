import HeadroomKit
import SwiftUI

@MainActor
extension Palette {
    /// The Burn-o-meter: a speedometer for how fast an allowance is going.
    ///
    /// The needle reads `ratio`, the current burn against the pace that lands on 0% exactly at the reset
    /// (1×; `.infinity` once nothing is left, nil without a reading); the readout is the speed itself, in
    /// percent of the allowance per hour, with its `unit` set smaller. The arc is built from the same lit
    /// cells as the five-cell meter, colored by zone (azure cruising, pearl on pace, amber, rose redline),
    /// with the zone bands drawn under it like a gauge's painted scale. A small notch marks the longer
    /// `average` so a burst reads as a burst.
    public func speedDial(_ ratio: Double?, average: Double? = nil, value: String, unit: String? = nil, caption: String? = nil,
                          dim: Bool = false) -> some View {
        // Height ÷ width: the dial's bottom gap holds the readout.
        let aspect: CGFloat = 0.94
        return GeometryReader { g in
            let d = min(g.size.width, g.size.height / aspect)
            let dial = SpeedDial(p: self, ratio: ratio, d: d, center: CGPoint(g.size.width / 2, d / 2))
            ZStack(alignment: .topLeading) {
                dial.face
                if let average, average.isFinite, average > 0.02 { dial.notch(average) }
                dial.needle
                dial.readout(value, unit, caption)
            }
            .opacity(dim ? 0.5 : 1)
            .frame(width: g.size.width, height: g.size.height, alignment: .top)
        }
        .aspectRatio(1 / aspect, contentMode: .fit)
    }
}

/// The dial's geometry and its parts: 240° clockwise from 7:30 round the top to 4:30, `d` across.
@MainActor
struct SpeedDial {
    let p: Palette, ratio: Double?, d: CGFloat, center: CGPoint
    private let zones = BurnGauge.zones
    private var outer: CGFloat { d / 2 - d * 0.015 }
    private var inner: CGFloat { outer - d * 0.088 }

    private func angle(_ ratio: Double) -> Double { (150 + 240 * min(max(ratio, 0), BurnGauge.maxRatio * 1.03) / BurnGauge.maxRatio) * .pi / 180 }
    private func point(_ angle: Double, _ r: CGFloat) -> CGPoint { CGPoint(center.x + r * cos(angle), center.y + r * sin(angle)) }
    private func shadow(_ onDark: Double, _ onLight: Double) -> Color { black(p.dark ? onDark : onLight) }

    /// An annular sector between two ratios, half the gap between two cells short of each end but the scale's own.
    private func sector(_ from: Double, _ to: Double, _ inner: CGFloat, _ outer: CGFloat, gapped: Bool = true) -> Path {
        let gap = 0.85 * Double.pi / 180
        let a = angle(from) + (gapped || from > 0 ? gap : 0), b = angle(to) - (gapped || to < BurnGauge.maxRatio ? gap : 0)
        let steps = max(2, Int(abs(b - a) / 0.03)), arc = (0...steps).map { a + (b - a) * Double($0) / Double(steps) }
        return Path(arc.map { point($0, outer) } + arc.reversed().map { point($0, inner) }, closed: true)
    }

    /// The cells the burn has reached in a zone, by their middles; with nil, those it hasn't.
    private func cells(_ zone: Int?) -> Path {
        let step = BurnGauge.maxRatio / 30
        return (0..<30).reduce(into: Path()) { path, i in
            let mid = (Double(i) + 0.5) * step, reached = ratio.map { $0 >= mid } ?? false
            guard zone == (reached ? zones.lastIndex { mid >= $0.from } : nil) else { return }
            path.addPath(sector(Double(i) * step, Double(i + 1) * step, inner, outer))
        }
    }

    /// The lit cells, the painted scale and the 0 · 1× · 2× · 3× marks.
    @ViewBuilder
    var face: some View {
        cells(nil).fill(p.meterEmpty)
        // One path per zone so each glows in its own color.
        Each(zones) { z, zone in cells(z).fill(p.tone(zone.state).fill).shadow(color: p.tone(zone.state).glow, radius: d * 0.03) }
        // Zone bands just inside the cells.
        Each(zones) { _, zone in
            sector(zone.from, zone.to, inner - d * 0.034, inner - d * 0.02, gapped: false)
                .fill(p.tone(zone.state).bottom.opacity(zone.state == .onPace ? (p.dark ? 0.55 : 0.45) : 0.62))
        }
        let r = inner - d * 0.052
        Path { path in
            for k in 0...12 {
                let a = angle(Double(k) * 0.25)
                path.addLines([point(a, r), point(a, r - d * (k % 4 == 0 ? 0.055 : k % 2 == 0 ? 0.034 : 0.022))])
            }
        }
        .stroke(p.chartLabel, style: StrokeStyle(lineWidth: max(0.8, d * 0.0085), lineCap: .round))
        let needleAt = min(ratio ?? 0, BurnGauge.maxRatio * 1.03)
        ForEach(0..<4, id: \.self) { k in
            Text(k == 0 ? "0" : "\(k)×").set(.number(max(7, d * 0.062), k == 1 ? .bold : .semibold), k == 1 ? p.ink(0.85) : p.chartLabel)
                .fixedSize()
                // A label the needle lies across steps back.
                .opacity(abs(needleAt - Double(k)) < 0.22 ? 0.2 : 1)
                .position(point(angle(Double(k)), r - d * 0.125))
        }
    }

    /// The longer average: a small notch on the band.
    func notch(_ average: Double) -> some View {
        let a = angle(average), foot = inner - d * 0.075
        return Path([point(a, inner - d * 0.017), point(a - 0.075, foot), point(a + 0.075, foot)], closed: true)
            .fill(p.ink(0.72)).shadow(color: shadow(0.5, 0.15), radius: 1)
    }

    @ViewBuilder
    var needle: some View {
        let tone = p.tone(ratio.map(BurnGauge.state) ?? .onPace), a = angle(ratio ?? 0), hub = d * 0.12
        Path([point(a, inner - d * 0.045), point(a + .pi / 2, d * 0.013), point(a + .pi, d * 0.085), point(a - .pi / 2, d * 0.013)], closed: true)
            .fill(tone.fill)
            .shadow(color: tone.glow, radius: d * 0.035)
            .shadow(color: shadow(0.45, 0.18), radius: d * 0.012, y: d * 0.006)
            .widgetAccentable()
        Circle().fill(LinearGradient([p.pick(0x34363D, 0xFFFFFF), p.pick(0x16171B, 0xE3E4E9)]))
            .overlay(Circle().strokeBorder(p.wash(0.12, 0.10), lineWidth: 0.7))
            .shadow(color: shadow(0.5, 0.2), radius: d * 0.02, y: d * 0.008)
            .square(hub).position(center)
        Circle().fill(tone.fill).square(hub * 0.4).shadow(color: tone.glow, radius: hub * 0.2).position(center)
    }

    /// The readout in the gap at the bottom.
    func readout(_ value: String, _ unit: String?, _ caption: String?) -> some View {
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
        .position(x: center.x, y: center.y + d * (caption == nil ? 0.26 : 0.29))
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
