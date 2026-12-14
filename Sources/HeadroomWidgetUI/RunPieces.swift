import HeadroomKit
import SwiftUI

// The pieces an agent run is drawn with on iPhone, iPad and Watch (the Mac's `RunCardRenderer`
// in SwiftUI), and in the run Live Activity.

/// A run's or row's state mark. Part of the Live Activity's stored state, so its names stay as they are.
public enum RunMark: String, Codable, Sendable, Hashable {
    case planned, running, stale, needsInput, waiting, parked, stopped, done, partial, failed, skipped, more
    /// The agent ended its turn: a ring around a dot, the ball with you.
    case yourTurn

    /// The presenter's mark, which shares these names. Settled with work open (`left`) is half done, as a parked task reads.
    public init(_ glyph: RunGlyph) { self = glyph == .left ? .parked : RunMark(rawValue: "\(glyph)") ?? .running }
}

/// What a mark or word means, for its color: blue for work moving, ink for settled,
/// amber for something to look at, rose only for something that needs you. Something that broke
/// is `failed`: strong ink, told apart by its ✕ and its words rather than a color.
public enum RunHue: String, Codable, Sendable, Hashable {
    case progress, neutral, warn, alert, quiet, failed

    /// The presenter's tone, which shares these names.
    public init(_ tone: RunTone) { self = RunHue(rawValue: "\(tone)") ?? .quiet }
    /// Rose only for needing you: an alert on anything else (a failure) draws as `failed`.
    public init(_ tone: RunTone, glyph: RunGlyph) { self = tone == .alert && glyph != .needsInput ? .failed : RunHue(tone) }
}

extension Palette {
    public func run(_ hue: RunHue) -> Color {
        switch hue {
        case .progress: azure
        case .neutral: ink
        case .warn: amber
        case .alert: rose
        case .quiet: muted
        case .failed: ink(0.9)
        }
    }
}

/// The state mark in a `size` box, drawn as the Mac draws it.
public struct RunMarkView: View {
    var mark: RunMark, color: Color, size: CGFloat
    public init(_ mark: RunMark, _ color: Color, size: CGFloat = 10) { self.mark = mark; self.color = color; self.size = size }

    public var body: some View {
        Canvas { ctx, box in
            // Drawn around the center in a box ten units wide.
            ctx.translateBy(x: box.width / 2, y: box.height / 2)
            ctx.scaleBy(x: box.width / 10, y: box.width / 10)
            func circle(_ r: CGFloat, _ x: CGFloat = 0, _ y: CGFloat = 0) -> Path { Path(ellipseIn: CGRect(x - r, y - r, r * 2, r * 2)) }
            switch mark {
            case .planned: ctx.stroke(circle(3.9), color.opacity(0.8), 1.3)
            case .running:
                ctx.fill(circle(5), color.opacity(0.2))
                ctx.fill(circle(3), color)
            case .stale:
                ctx.stroke(circle(3.9), color, 1.3)
                ctx.fill(circle(1.5), color)
            case .yourTurn:
                ctx.stroke(circle(4.4), color.opacity(0.85), 1.1)
                ctx.fill(circle(2.3), color)
            case .needsInput:
                ctx.fill(circle(5), color)
                ctx.stroke(Path((0, -2.6), (0, 0.6)), .white, 1.5, round: true)
                ctx.fill(circle(0.85, 0, 2.6), .white)
            case .waiting:
                for x in [-3.3, 1.1] { ctx.fill(Path(roundedRect: CGRect(x, -4, 2.2, 8), cornerRadius: 0.8), color) }
            case .parked, .partial:
                ctx.stroke(circle(3.9), color, 1.3)
                var half = Path()
                half.addArc(center: .zero, radius: 3.9, startAngle: .degrees(90), endAngle: .degrees(270), clockwise: false)
                half.closeSubpath()
                ctx.fill(half, color)
            case .stopped: ctx.fill(Path(roundedRect: CGRect(-3.5, -3.5, 7, 7), cornerRadius: 1.6), color)
            case .done: ctx.stroke(Path((-3.6, 0.2), (-1.1, 2.7), (3.7, -2.6)), color, 1.6, round: true)
            case .failed: for y in [-3.0, 3] { ctx.stroke(Path((-3, y), (3, -y)), color, 1.6, round: true) }
            case .skipped:
                ctx.stroke(circle(3.9), color.opacity(0.8), 1.2)
                ctx.stroke(Path((-2.6, 2.6), (2.6, -2.6)), color.opacity(0.8), 1.2, round: true)
            case .more: for x in [-3.0, 0, 3] { ctx.fill(circle(0.95, x), color) }
            }
        }
        .square(size)
        .accessibilityHidden(true)
    }
}

/// Done solid, in flight a lighter wash of the same blue, not started the empty track.
public struct RunProgressBar: View {
    var done: Double, inFlight: Double, height: CGFloat
    public init(done: Double, inFlight: Double, height: CGFloat) { self.done = done; self.inFlight = inFlight; self.height = height }
    @Environment(\.palette) private var p

    public var body: some View {
        let tone = p.tone(.plenty), d = done.unit, f = min(max(inFlight, 0), 1 - d)
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(p.meterTrack)
                if p.dark { Capsule().strokeBorder(p.meterTrackBorder, lineWidth: 0.5) }
                Rectangle().fill(tone.bottom.opacity(p.dark ? 0.32 : 0.22)).frame(width: g.size.width * (d + f))
                if d > 0 { Capsule().fill(tone.fill).frame(width: max(g.size.width * d, height)) }
            }
            .clipShape(Capsule())
        }
        .frame(height: height)
        .accessibilityHidden(true)
    }
}

/// The run's state as a tinted capsule with a dot.
public struct RunStateCapsule: View {
    var text: String, hue: RunHue, compact: Bool
    public init(_ text: String, hue: RunHue, compact: Bool = false) { self.text = text; self.hue = hue; self.compact = compact }
    @Environment(\.palette) private var p

    public var body: some View {
        let c = p.run(hue), strong = hue != .neutral
        HStack(spacing: 5) {
            Circle().fill(c).square(6)
            Text(text).line(compact ? .system(size: 11, weight: .semibold) : .caption.semibold, c)
        }
        .padding(.leading, 7).padding(.trailing, 8).padding(.vertical, 3)
        .plate(Capsule(), c.opacity(strong ? 0.13 : 0.08), edge: c.opacity(strong ? 0.32 : 0.18))
    }
}
