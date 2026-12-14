import HeadroomKit
import HeadroomWidgetUI
import SwiftUI

// What the phone's screens are laid out on and share.

extension Palette {
    /// Behind the cards: the Mac Settings window's backdrop.
    public var pageBackground: Color { dark ? rgb(0.08, 0.086, 0.10) : rgb(0.95, 0.95, 0.96) }
    /// The empty part of a thin bar.
    var barTrack: Color { wash(0.06, 0.05) }
}

extension Color {
    init(_ c: Reservoir.Color) { self = hex(c.hex, c.alpha) }
    /// An early reset's spark.
    static let spark = hex(0x8CC2FF)
}

extension View {
    /// A card on the phone: the solid card fill with the provider's top-edge light, plus the state
    /// glow on Limits cards (redesign §2 rules 3 and 4).
    func signatureCard(_ provider: Provider?, state: PacingState? = nil) -> some View { modifier(SignatureCard(provider: provider, state: state)) }
    /// A plain card: its title over its rows.
    func panel(_ p: Palette) -> some View { padding(16).plate(20, p.cardSolid) }
    /// A tab's scrolling column, no wider than reads well.
    func readableColumn() -> some View { padding(16).frame(maxWidth: 760).frame(maxWidth: .infinity) }
}

private struct SignatureCard: ViewModifier {
    var provider: Provider?, state: PacingState?
    @Environment(\.palette) private var p

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 20)
        content
            .background { shape.fill(p.cardSolid).overlay(p.signature(provider, state: state)).clipShape(shape) }
            .overlay(shape.strokeBorder(p.groupBorder, lineWidth: 0.5))
    }
}

/// An icon and a sentence on a wash of their color.
struct Note: View {
    var symbol: String, color: Color, text: String
    var detail: String?
    var alignment = VerticalAlignment.top
    /// The banners above the cards: roomier, with a button at the end.
    var banner = false
    var button: (title: String, action: () -> Void)?
    @Environment(\.palette) private var p

    var body: some View {
        HStack(alignment: alignment, spacing: banner ? 10 : 8) {
            Image(systemName: symbol).foregroundStyle(color)
            Column(2) {
                Text(text).set(.footnote.medium, p.ink)
                if let detail { Text(detail).set(.caption, p.muted) }
            }
            .fullWidth()
            if let button { Button(button.title, action: button.action).font(.footnote.semibold) }
        }
        .padding(banner ? 12 : 10)
        .plate(banner ? 14 : 12, color.opacity(banner ? 0.12 : 0.10))
    }
}

/// Lays its children out left to right, wrapping onto new lines. Measuring and placing break the
/// lines at the same width, so the height it reports is the height it draws.
struct FlowRow: Layout {
    var spacing: CGFloat, lineSpacing: CGFloat = 5
    /// A chart's keys: each child at its ideal size however wide that is, centered in its line, and the row as wide as it's offered.
    var keys = false

    /// Each child's frame and the total size, for children laid out within `width`.
    private func arrange(_ subviews: Subviews, width: CGFloat) -> (frames: [CGRect], size: CGSize) {
        var frames: [CGRect] = [], first = 0
        var x: CGFloat = 0, y: CGFloat = 0, line: CGFloat = 0, widest: CGFloat = 0
        func center() { if keys { for i in first..<frames.count { frames[i].origin.y += (line - frames[i].height) / 2 } } }
        for s in subviews {
            let size = s.sizeThatFits(ProposedViewSize(width: keys || !width.isFinite ? nil : width, height: nil))
            if x > 0, x + size.width > width { center(); first = frames.count; y += line + lineSpacing; x = 0; line = 0 }
            frames.append(CGRect(origin: CGPoint(x, y), size: size))
            x += size.width + spacing
            line = max(line, size.height)
            widest = max(widest, x - spacing)
        }
        center()
        return (frames, CGSize(width: keys && width.isFinite ? width : min(widest, width), height: y + line))
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrange(subviews, width: proposal.width ?? .infinity).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (s, f) in zip(subviews, arrange(subviews, width: proposal.width ?? bounds.width).frames) {
            s.place(at: CGPoint(bounds.minX + f.minX, bounds.minY + f.minY),
                    proposal: keys ? ProposedViewSize(f.size) : ProposedViewSize(width: proposal.width.map { min($0, bounds.width) }, height: nil))
        }
    }
}
