import HeadroomKit
import SwiftUI

// A run drawn as a map of its tasks rather than one bar: a block per task, as wide as its share
// of the run, filled as far as it has got, with a pearl tick under each must-have. The iPhone card,
// the iPad, the run Live Activity and the Watch draw it the same way the Mac does.

/// One block of the map, as resolved words and numbers (`RunSegment` on the presenter side).
public struct RunMapBlock: Codable, Hashable, Sendable {
    /// Share of the run; a map's weights sum to 1.
    var weight: Double
    /// How far along, 0…1.
    var fill: Double
    var hue: RunHue
    /// A must-have.
    var critical: Bool

    /// `plain` leaves out what only a larger map has room for: the failure's hatching and the must-have's caret.
    public init(_ s: RunSegment, plain: Bool = false) {
        weight = s.weight; fill = s.fill; hue = s.failed && !plain ? .failed : RunHue(s.tone); critical = s.critical && !plain
    }
}

@MainActor
extension Palette {
    /// The task map in the cell meter's grammar (`meter`): a recessed track, one cell per task as
    /// wide as its share, finished work lit with the tone's glow, work under way lit as far as it has
    /// got over a wash of its colour, something stuck amber, something that needs you rose, a failure
    /// hatched; a caret under each must-have, as the even-pace caret sits under the meter. The track
    /// adds its padding around cells `height` tall; `carets` are off where the map sits inside a line of text.
    public func taskMap(_ blocks: [RunMapBlock], height: CGFloat, gap: CGFloat = 2, carets: Bool = true) -> some View {
        let pad = max(1.5, height * 0.16), trackHeight = height + pad * 2
        return Canvas { ctx, size in
            let track = Path(roundedRect: CGRect(0, 0, size.width, trackHeight), cornerRadius: trackHeight * 0.36)
            ctx.fill(track, meterTrack)
            ctx.stroke(track, meterTrackBorder, 0.5)
            // Widths by weight, none thinner than 3 points, gaps between.
            let gap = blocks.count > 16 ? max(1, gap - 0.5) : gap, width = size.width - pad * 2
            guard width > 0 else { return }
            let room = max(0, width - gap * CGFloat(blocks.count - 1)), total = max(blocks.reduce(0) { $0 + $1.weight }, 1e-9)
            let widths = blocks.map { max(3, $0.weight / total * room) }, scale = room / max(widths.reduce(0, +), 1)
            var x: CGFloat = 0
            for (block, w) in zip(blocks, widths) {
                draw(block, in: CGRect(pad + x, pad, w * scale, height), &ctx)
                if block.critical, carets { ctx.fill(Caret().path(in: CGRect(pad + x + w * scale / 2 - 3, trackHeight + 2, 6, 4)), chartLabel) }
                x += w * scale + gap
            }
        }
        // Carets under must-haves need a little room below the track.
        .frame(height: trackHeight + (carets && blocks.contains(where: \.critical) ? 6 : 0))
        .accessibilityHidden(true)
    }

    private func draw(_ block: RunMapBlock, in box: CGRect, _ ctx: inout GraphicsContext) {
        let shape = Path(roundedRect: box, cornerRadius: min(box.height * 0.24, 4, box.width / 2)), fill = block.fill.unit
        let tone: Tone? = switch block.hue {
        case .neutral, .progress: tone(.plenty)
        case .warn: tone(.tight)
        case .alert: tone(.veryTight)
        case .quiet, .failed: nil
        }
        let lit = GraphicsContext.Shading.linearGradient(Gradient(colors: [tone?.top ?? muted2, tone?.bottom ?? muted2]),
                                                         startPoint: CGPoint(0, box.minY), endPoint: CGPoint(0, box.maxY))
        ctx.fill(shape, meterEmpty)
        if block.hue == .failed {
            ctx.fill(shape, ink(0.22, 0.16))
            ctx.hatch(shape, box, ink(0.6, 0.5), step: 3.5)
        } else if fill >= 1 {
            ctx.drawLayer { layer in
                if let tone { layer.addFilter(.shadow(color: tone.glow, radius: box.height * 0.33)) }
                layer.fill(shape, with: lit)
            }
        } else if fill > 0 {
            ctx.drawLayer { layer in
                layer.clip(to: shape)
                if let tone { layer.fill(Path(box), tone.bottom.opacity(dark ? 0.24 : 0.18)) }
                layer.fill(Path(CGRect(box.minX, box.minY, max(box.width * fill, min(box.width, 2)), box.height)), with: lit)
            }
        }
    }
}
