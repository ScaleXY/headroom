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
}

extension Palette {
    /// A title over a quieter line about it.
    @MainActor
    func titled(_ title: String, _ font: Font = .subheadline.semibold, _ note: String? = nil, _ noteColor: Color? = nil, gap: CGFloat = 2) -> some View {
        Column(gap) {
            Text(title).set(font, ink)
            if let note { Text(note).set(.caption, noteColor ?? muted) }
        }
    }

    /// What a color stands for, beside its name.
    @MainActor
    func swatch(_ color: Color) -> some View { RoundedRectangle(cornerRadius: 2).fill(color).square(7) }

    /// "Done ~11:45 AM": a figure in strong ink, or a state in its color, and the quiet words around it.
    func said(_ figure: String, _ after: String = "", _ strong: Color? = nil, before: String = "") -> Text {
        Text(before).foregroundStyle(muted) + Text(figure).fontWeight(.semibold).foregroundStyle(strong ?? ink) + Text(after).foregroundStyle(muted)
    }
}

@MainActor
extension Palette {
    /// An icon and a sentence on a wash of their color.
    func note(_ symbol: String, _ color: Color, _ text: String, _ detail: String? = nil, alignment: VerticalAlignment = .top) -> some View {
        HStack(alignment: alignment, spacing: 8) {
            Image(systemName: symbol).foregroundStyle(color)
            titled(text, .footnote.medium, detail).fullWidth()
        }
        .padding(10)
        .plate(12, color.opacity(0.10))
    }

    /// A note above the cards: roomier, perhaps with a button at the end.
    func banner(_ symbol: String, _ color: Color, _ text: String, @ViewBuilder button: () -> some View = { EmptyView() }) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: symbol).foregroundStyle(color)
            Text(text).set(.footnote.medium, ink).fullWidth()
            button().font(.footnote.semibold)
        }
        .padding(12)
        .plate(14, color.opacity(0.12))
    }
}

/// Type and marks on one baseline.
@MainActor
func Line(_ spacing: CGFloat? = nil, @ViewBuilder _ parts: () -> some View) -> some View {
    HStack(alignment: .firstTextBaseline, spacing: spacing, content: parts)
}

/// A hairline between the rows of a card.
@MainActor
func Hairline(_ p: Palette) -> some View { Rectangle().fill(p.separator).frame(height: 0.5) }

extension View {
    /// A card on the phone: the solid card fill with the provider's top-edge light, plus the state
    /// glow on Limits cards (redesign §2 rules 3 and 4).
    func signatureCard(_ p: Palette, _ provider: Provider? = nil, state: PacingState? = nil) -> some View {
        let shape = RoundedRectangle(cornerRadius: 20)
        return background { shape.fill(p.cardSolid).overlay(p.signature(provider, state: state)).clipShape(shape) }
            .overlay(shape.strokeBorder(p.groupBorder, lineWidth: 0.5))
    }
    /// A plain card: its title over its rows.
    func panel(_ p: Palette) -> some View { padding(16).plate(20, p.cardSolid) }
    /// The full width, on a wash of `color` with its edge.
    func washed(_ radius: CGFloat, _ color: Color, _ fill: Double, edge: Double) -> some View {
        fullWidth().plate(radius, color.opacity(fill), edge: color.opacity(edge))
    }
    /// Read as one by VoiceOver.
    func together() -> some View { accessibilityElement(children: .combine) }
}

/// A screen: cards in a scrolling column no wider than reads well, or why there's nothing to show yet.
struct Screen<Content: View>: View {
    var title: String, model: MobileModel, empty: EmptyState?, maxWidth: CGFloat = 760
    @ViewBuilder var content: Content
    @Environment(\.palette) private var p

    var body: some View {
        ScrollView {
            Group { if let empty { p.nothingYet(empty, model) } else { content } }
                .padding(16).frame(maxWidth: maxWidth).frame(maxWidth: .infinity)
        }
        .background(p.pageBackground)
        .navigationTitle(title)
    }
}

/// Lays its children out left to right, wrapping onto new lines, across the width it's offered.
/// Measuring and placing break the lines at the same width, so the height it reports is the height it draws.
struct FlowRow: Layout {
    var spacing: CGFloat, lineSpacing: CGFloat = 5

    /// Each child's origin and the total size, for children laid out within `width`.
    private func arrange(_ subviews: Subviews, width: CGFloat) -> (origins: [CGPoint], size: CGSize) {
        var origins: [CGPoint] = [], at = CGPoint.zero, line: CGFloat = 0, widest: CGFloat = 0
        for s in subviews {
            let size = s.sizeThatFits(ProposedViewSize(width: width.isFinite ? width : nil, height: nil))
            if at.x > 0, at.x + size.width > width { at = CGPoint(0, at.y + line + lineSpacing); line = 0 }
            origins.append(at)
            at.x += size.width + spacing
            line = max(line, size.height)
            widest = max(widest, at.x - spacing)
        }
        return (origins, CGSize(width: width.isFinite ? width : widest, height: at.y + line))
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrange(subviews, width: proposal.width ?? .infinity).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (s, at) in zip(subviews, arrange(subviews, width: proposal.width ?? bounds.width).origins) {
            s.place(at: CGPoint(bounds.minX + at.x, bounds.minY + at.y), proposal: ProposedViewSize(width: proposal.width, height: nil))
        }
    }
}
