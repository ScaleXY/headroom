import SwiftUI

// The vocabulary every surface is written in: type, plates, gradients and lines.

extension Font {
    /// Figures of one width, at a fixed size.
    public static func number(_ size: CGFloat, _ weight: Font.Weight = .semibold) -> Font {
        .system(size: size, weight: weight).monospacedDigit()
    }
    public static func fixed(_ size: CGFloat, _ weight: Font.Weight) -> Font { .system(size: size, weight: weight) }
    public var medium: Font { weight(.medium) }
    public var semibold: Font { weight(.semibold) }
    public var bold: Font { weight(.bold) }
    public var digits: Font { monospacedDigit() }
}

extension Text {
    /// Type in one color: a Dynamic Type style, or a fixed size (medium unless it says otherwise).
    public func set(_ font: Font, _ color: some ShapeStyle) -> Text { self.font(font).foregroundStyle(color) }
    public func set(_ size: CGFloat, _ color: some ShapeStyle) -> Text { set(size, .medium, color) }
    public func set(_ size: CGFloat, _ weight: Font.Weight, _ color: some ShapeStyle) -> Text { set(.fixed(size, weight), color) }

    /// The same, kept to one line.
    public func line(_ font: Font, _ color: some ShapeStyle) -> some View { set(font, color).lineLimit(1) }
    public func line(_ size: CGFloat, _ color: some ShapeStyle) -> some View { set(size, color).lineLimit(1) }
    public func line(_ size: CGFloat, _ weight: Font.Weight, _ color: some ShapeStyle) -> some View { set(size, weight, color).lineLimit(1) }
}

/// An SF Symbol in one size and color.
@MainActor
public func Icon(_ name: String, _ font: Font, _ color: some ShapeStyle) -> some View {
    Image(systemName: name).font(font).foregroundStyle(color)
}

extension View {
    /// A filled shape behind, and a hairline edge on top.
    public func plate(_ shape: some Shape, _ fill: Color) -> some View { background(shape.fill(fill)) }
    public func plate(_ shape: some InsettableShape, _ fill: Color, edge: Color, width: CGFloat = 0.5) -> some View {
        plate(shape, fill).overlay(shape.strokeBorder(edge, lineWidth: width))
    }
    public func plate(_ radius: CGFloat, _ fill: Color) -> some View { plate(.rect(cornerRadius: radius), fill) }
    public func plate(_ radius: CGFloat, _ fill: Color, edge: Color, width: CGFloat = 0.5) -> some View {
        plate(.rect(cornerRadius: radius), fill, edge: edge, width: width)
    }

    /// Padding to each side, and above and below.
    public func inset(_ x: CGFloat, _ y: CGFloat) -> some View { padding(.horizontal, x).padding(.vertical, y) }
    public func square(_ side: CGFloat) -> some View { frame(width: side, height: side) }
    public func fullWidth(_ alignment: Alignment = .leading) -> some View { frame(maxWidth: .infinity, alignment: alignment) }
    public func fullHeight() -> some View { frame(maxHeight: .infinity) }
    /// Takes the height its lines need rather than cutting them.
    public func wraps() -> some View { fixedSize(horizontal: false, vertical: true) }
}

extension LinearGradient {
    public init(_ colors: [Color], from start: UnitPoint = .top, to end: UnitPoint = .bottom) {
        self.init(colors: colors, startPoint: start, endPoint: end)
    }
}

/// Lines one under the other, flush left.
@MainActor
public func Column(_ spacing: CGFloat? = nil, @ViewBuilder _ lines: () -> some View) -> some View {
    VStack(alignment: .leading, spacing: spacing, content: lines)
}

/// Rows for values with no identity of their own, by position.
@MainActor
public func Each<T, Row: View>(_ items: some Sequence<T>, @ViewBuilder row: @escaping (Int, T) -> Row) -> some View {
    let items = Array(items)
    return ForEach(items.indices, id: \.self) { row($0, items[$0]) }
}

extension Double {
    /// Kept to 0…1.
    public var unit: Double { min(max(self, 0), 1) }
    /// "62%".
    public var percent: String { "\(Int((max(0, self) * 100).rounded()))%" }
}

// MARK: - Lines

extension CGPoint {
    public init(_ x: CGFloat, _ y: CGFloat) { self.init(x: x, y: y) }
}

extension CGRect {
    public init(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat) { self.init(x: x, y: y, width: width, height: height) }
}

extension Path {
    /// Straight lines through `points` in turn.
    public init(_ points: [CGPoint], closed: Bool = false) {
        self.init()
        addLines(points)
        if closed { closeSubpath() }
    }
    public init(_ points: (CGFloat, CGFloat)..., closed: Bool = false) { self.init(points.map { CGPoint($0.0, $0.1) }, closed: closed) }

    /// An × reaching `r` from its center each way.
    public static func cross(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat) -> Path {
        var p = Path((x - r, y - r), (x + r, y + r))
        p.addPath(Path((x + r, y - r), (x - r, y + r)))
        return p
    }
}

extension StrokeStyle {
    public init(_ width: CGFloat, round: Bool = false, dash: [CGFloat] = []) {
        self.init(lineWidth: width, lineCap: round ? .round : .butt, lineJoin: round ? .round : .miter, dash: dash)
    }
}

extension Shape {
    public func stroke(_ color: Color, _ width: CGFloat, round: Bool = false, dash: [CGFloat] = []) -> some View {
        stroke(color, style: StrokeStyle(width, round: round, dash: dash))
    }
}

extension GraphicsContext {
    public func fill(_ path: Path, _ color: Color) { fill(path, with: .color(color)) }
    public func stroke(_ path: Path, _ color: Color, _ width: CGFloat = 1, round: Bool = false, dash: [CGFloat] = []) {
        stroke(path, with: .color(color), style: StrokeStyle(width, round: round, dash: dash))
    }

    /// 45° stripes across `box`, kept inside `shape`.
    public func hatch(_ shape: Path, _ box: CGRect, _ color: Color, step: CGFloat) {
        var inner = self, stripes = Path()
        inner.clip(to: shape)
        for x in stride(from: box.minX - box.height, to: box.maxX, by: step) {
            stripes.addPath(Path((x, box.maxY), (x + box.height, box.minY)))
        }
        inner.stroke(stripes, color)
    }
}
