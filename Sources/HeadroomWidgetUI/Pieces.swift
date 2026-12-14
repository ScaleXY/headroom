import HeadroomArt
import HeadroomKit
import SwiftUI

// MARK: - Glyphs

/// SVG path data scaled from its viewBox into the frame. Parsed once, when it's made: hold on to it.
/// A square drawing stays square, centered, in a frame the layout rounded to one that isn't.
public struct SVGShape: Shape {
    // Never changes once parsed, so it's safe to share.
    nonisolated(unsafe) let data: CGPath
    let box: CGSize

    init(_ path: CGPath, _ width: CGFloat, _ height: CGFloat) { data = path; box = CGSize(width: width, height: height) }
    init(_ d: String, _ width: CGFloat, _ height: CGFloat) { self.init(SVGPath.parse(d), width, height) }

    public func path(in r: CGRect) -> Path {
        let r = box.width == box.height ? r.insetBy(dx: max(0, r.width - r.height) / 2, dy: max(0, r.height - r.width) / 2) : r
        var fit = CGAffineTransform(translationX: r.minX, y: r.minY).scaledBy(x: r.width / box.width, y: r.height / box.height)
        return Path(data.copy(using: &fit) ?? data)
    }
}

extension Provider {
    /// The brand mark from `assets/brand`, for a square frame.
    public var mark: SVGShape { SVGShape(BrandPaths.path(named: markName), 24, 24) }
}

/// The hourglass glyph ("use it before it renews"), from the app's 14×20 viewBox.
public struct Hourglass: View {
    var color: Color, height: CGFloat
    public init(_ color: Color, _ height: CGFloat) { self.color = color; self.height = height }

    private static let caps = SVGShape("M2 1.6h10M2 18.4h10", 14, 20)
    private static let glass = SVGShape("M3.3 2.2c0 4 3.7 5.4 3.7 7.8s-3.7 3.8-3.7 7.8M10.7 2.2c0 4-3.7 5.4-3.7 7.8s3.7 3.8 3.7 7.8", 14, 20)
    private static let sand = SVGShape("M4.4 17.4c.7-2 2.6-2.9 2.6-2.9s1.9.9 2.6 2.9zM5.2 5.6h3.6c-.6 1.2-1.8 1.9-1.8 1.9s-1.2-.7-1.8-1.9z", 14, 20)

    public var body: some View {
        ZStack {
            Self.caps.stroke(color, 0.11 * height, round: true)
            Self.glass.stroke(color, 0.085 * height)
            Self.sand.fill(color)
        }
        .frame(width: height * 0.7, height: height)
    }
}

/// The warning triangle the graphs end on when the allowance runs out first.
public struct WarningGlyph: View {
    var fill: Color, ink: Color, size: CGFloat
    public init(_ fill: Color, ink: Color, size: CGFloat) { self.fill = fill; self.ink = ink; self.size = size }

    private static let triangle = SVGShape("M7 1.2c.5 0 .9.3 1.2.7l5.5 9.7c.5.9-.1 2-1.2 2H1.5c-1 0-1.7-1.1-1.2-2l5.5-9.7c.3-.4.7-.7 1.2-.7z", 14, 14)
    private static let bang = SVGShape("M7 4.8v3.6", 14, 14)

    public var body: some View {
        ZStack {
            Self.triangle.fill(fill)
            Self.bang.stroke(ink, 1.6, round: true)
            Circle().fill(ink).square(size * 0.13).offset(y: size * 0.22)
        }
        .square(size)
    }
}

/// The even-pace caret under a meter: a small upward triangle.
struct Caret: Shape {
    func path(in r: CGRect) -> Path { Path((r.midX, r.minY), (r.maxX, r.maxY), (r.minX, r.maxY), closed: true) }
}

/// The Headroom meter-H, for the empty state.
public struct HeadroomMarkView: View {
    var size: CGFloat
    public init(_ size: CGFloat) { self.size = size }

    public var body: some View {
        let s = size / 64, tile = RoundedRectangle(cornerRadius: 15 * s)
        ZStack(alignment: .topLeading) {
            tile.fill(LinearGradient([hex(0x2E313B), hex(0x0E0F13)], from: .topLeading, to: .bottomTrailing))
                .overlay(tile.strokeBorder(white(0.12), lineWidth: max(s, 0.5)))
                .shadow(color: black(0.3), radius: 4 * s, y: 2 * s)
            ForEach([16.0, 38], id: \.self) { x in
                Each([0x4A8EFF, 0x7DB4FF, 0xECEDF1, 0xFFC248, 0xFF6982] as [UInt32]) { cell($1, $0, x: x) }
            }
            // The crossbar: one more pearl cell in the "now" row, joining the legs.
            cell(0xECEDF1, 2, x: 27.5, width: 9)
        }
        .square(size)
    }

    private func cell(_ color: UInt32, _ row: Int, x: CGFloat, width: CGFloat = 10) -> some View {
        let s = size / 64, lit = row < 3
        return RoundedRectangle(cornerRadius: 2.6 * s).fill(hex(color, lit ? 1 : 0.27))
            .shadow(color: lit ? hex(color, 0.55) : .clear, radius: 1.8 * s)
            .frame(width: width * s, height: 6.2 * s)
            .offset(x: x * s, y: (45.6 - 8.7 * CGFloat(row)) * s)
    }
}

// MARK: - Labels

/// The provider tile (redesign §2 rule 1): the real mark in the provider's tone on a neutral
/// Headroom tile, as on the Mac's cards.
public struct BrandTile: View {
    var provider: Provider, size: CGFloat
    public init(_ provider: Provider, _ size: CGFloat) { self.provider = provider; self.size = size }
    @Environment(\.palette) private var p

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: size * 0.3)
        ZStack {
            shape.fill(LinearGradient([p.pick(0x34363C, 0xFFFFFF), p.pick(0x232428, 0xF1F1F4)]))
            // inset 0 1px 0: a 1 pt highlight along the top edge.
            shape.fill(white(p.dark ? 0.10 : 1)).mask(shape.subtracting(shape.offset(y: 1)).square(size))
            shape.strokeBorder(p.wash(0.12, 0.08), lineWidth: 0.5)
            provider.mark.fill(p.providerTone(provider)).square(size * 0.58)
        }
        .square(size)
        .shadow(color: black(p.dark ? 0.35 : 0.10), radius: 1.5 * size / 26, y: size / 26)
    }
}

/// "ULTRA" in the provider's tone (rule 2): tone text, a 10% tone fill and a 0.5 pt stroke at 42%.
/// Nothing without a plan.
public struct PlanPill: View {
    var provider: Provider, plan: String?
    public init(_ provider: Provider, _ plan: String?) { self.provider = provider; self.plan = plan }
    @Environment(\.palette) private var p

    public var body: some View {
        if let plan {
            Text(plan.uppercased()).tracking(0.7).line(7.5, .heavy, p.providerTone(provider))
                .padding(.horizontal, 5).padding(.vertical, 2)
                .plate(4, p.providerTone(provider, ProviderTone.pillFill), edge: p.providerTone(provider, ProviderTone.pillStroke))
                .fixedSize()
        }
    }
}

/// A small-capitals label ("ON TRACK", "TO RESET").
public struct Caps: View {
    var text: String, size: CGFloat, color: Color?
    public init(_ text: String, _ size: CGFloat = 8, _ color: Color? = nil) { self.text = text; self.size = size; self.color = color }
    @Environment(\.palette) private var p

    public var body: some View { Text(text.uppercased()).tracking(size * 0.09).line(size, .bold, color ?? p.chartLabel) }
}

/// A status dot with a soft halo, colored by what it reports.
public struct Dot: View {
    var color: Color, size: CGFloat
    public init(_ color: Color, _ size: CGFloat) { self.color = color; self.size = size }

    public var body: some View {
        Circle().fill(color).square(size).background(Circle().fill(color.opacity(0.22)).square(size * 2.2))
    }
}

/// "Plenty available" with the state's dot.
public struct StateChip: View {
    var state: PacingState, title: String
    public init(_ state: PacingState, _ title: String) { self.state = state; self.title = title.isEmpty ? state.title : title }
    @Environment(\.palette) private var p

    public var body: some View {
        let color = p.tone(state).text
        HStack(spacing: 5) {
            Dot(color, 5)
            Text(title).line(9.5, .semibold, color)
        }
        .padding(.horizontal, 7).padding(.vertical, 3)
        .plate(Capsule(), color.opacity(p.dark ? 0.12 : 0.09), edge: color.opacity(0.22))
    }
}

// MARK: - Meters

/// The five-cell level meter, the same one the menu bar and the Pace card show.
public struct CellMeter: View {
    var state: PacingState, cells: Int, caret: Double?, height: CGFloat, dim: Bool
    public init(_ state: PacingState, cells: Int, caret: Double? = nil, height: CGFloat, dim: Bool = false) {
        self.state = state; self.cells = cells; self.caret = caret; self.height = height; self.dim = dim
    }
    @Environment(\.palette) private var p

    public var body: some View {
        let t = p.tone(state), cell = RoundedRectangle(cornerRadius: height * 0.24)
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: height * 0.22) {
                ForEach(0..<5, id: \.self) { i in
                    if i < cells {
                        cell.fill(t.fill).shadow(color: t.glow, radius: height * 0.33)
                            .overlay(cell.strokeBorder(white(p.dark ? 0.18 : 0.25), lineWidth: 0.5).blendMode(.plusLighter).opacity(0.6))
                    } else {
                        cell.fill(p.meterEmpty)
                    }
                }
            }
            .padding(height * 0.16)
            .plate(height * 0.36, p.meterTrack, edge: p.meterTrackBorder)
            .frame(height: height + height * 0.32)
            .opacity(dim ? 0.45 : 1)
            if let caret {
                GeometryReader { g in
                    Caret().fill(p.chartLabel).frame(width: 6, height: 4)
                        .position(x: min(max(g.size.width * caret, 3), g.size.width - 3), y: 2)
                }
                .frame(height: 4)
            }
        }
    }
}

/// A progress ring from 12 o'clock, clockwise, with a glow on the lit arc.
public struct Ring: View {
    var fraction: Double, tone: Tone, width: CGFloat
    public init(_ fraction: Double, _ tone: Tone, width: CGFloat) { self.fraction = fraction; self.tone = tone; self.width = width }
    @Environment(\.palette) private var p

    public var body: some View {
        let f = fraction.unit, circle = Circle().inset(by: width / 2)
        ZStack {
            circle.stroke(p.meterEmpty, lineWidth: width)
            circle.trim(from: 0, to: f)
                .stroke(AngularGradient(colors: [tone.bottom, tone.top, tone.bottom], center: .center,
                                        startAngle: .degrees(-90), endAngle: .degrees(-90 + 360 * f)), style: StrokeStyle(width, round: true))
                .rotationEffect(.degrees(-90))
                .shadow(color: tone.glow, radius: width * 0.6)
                .opacity(f > 0 ? 1 : 0)
        }
    }
}

// MARK: - Surface

/// The provider's signature on a card (redesign §2 rules 3 and 4): a soft wash and a 1.5 pt light
/// along the top edge in the provider's tone, and, on cards that show a pacing state, a glow in the
/// state color from the top-right corner. Draws no fill of its own; clip it to the card's shape.
public struct SignatureLight: View {
    var provider: Provider?, state: PacingState?
    public init(_ provider: Provider?, state: PacingState?) { self.provider = provider; self.state = state }
    @Environment(\.palette) private var p

    public var body: some View {
        GeometryReader { g in
            let w = max(g.size.width, 1)
            ZStack(alignment: .topLeading) {
                if let provider {
                    // radial-gradient(75% 64px at 16% 0%, tone 11% / 9%, transparent)
                    glow(p.providerTone(provider, ProviderTone.edgeWash(dark: p.dark)), fades: 1, w * 0.75, 64).position(x: w * 0.16, y: 0)
                }
                if let light = state?.cardGlow(dark: p.dark) {
                    // radial-gradient(260px 170px at 100% 0%, glow, transparent 72%)
                    glow(hex(light.hex, light.alpha), fades: 0.72, 260, 170).position(x: w, y: 0)
                }
                if let provider {
                    LinearGradient(stops: [(0, 0), (0, 0.03), (ProviderTone.edgeLight(dark: p.dark), 0.20), (0, 0.72)].map {
                        .init(color: p.providerTone(provider, $0.0), location: $0.1)
                    }, startPoint: .leading, endPoint: .trailing)
                    .frame(width: w, height: 1.5)
                }
            }
            .frame(width: g.size.width, height: g.size.height, alignment: .topLeading)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func glow(_ color: Color, fades: CGFloat, _ rx: CGFloat, _ ry: CGFloat) -> some View {
        RadialGradient(stops: [.init(color: color, location: 0), .init(color: color.opacity(0), location: fades)],
                       center: .center, startRadius: 0, endRadius: rx)
            .square(rx * 2).scaleEffect(x: 1, y: ry / rx)
    }
}

/// The widget's surface: the popover's card with the provider's top-edge light and, when the
/// widget shows a pacing state, that state's glow from the top-right corner.
public struct WidgetSurface: View {
    var provider: Provider?, accent: PacingState?
    @Environment(\.palette) private var p

    public var body: some View {
        ZStack {
            LinearGradient([p.pick(0x1E1F25, 0xFFFFFF), p.pick(0x121317, 0xF1F1F5)])
            // A soft sheen along the top edge, like the popover's glass.
            LinearGradient([white(p.dark ? 0.045 : 0.6), .clear], to: UnitPoint(x: 0.5, y: 0.25))
            SignatureLight(provider, state: accent)
        }
    }
}
