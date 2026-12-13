import HeadroomKit
import HeadroomPresent
import HeadroomWidgetUI
import SwiftUI

/// The tiles under the reservoir, as the Mac draws them (`SiblingRenderer`): every other limit as a
/// small reservoir of its own. Two side by side, one across the whole row, more than two as rows.
struct SiblingTiles: View {
    var tiles: [SiblingModel]
    var provider: Provider

    var body: some View {
        if tiles.count > Reservoir.Tile.maxAcross {
            VStack(spacing: CGFloat(Reservoir.Tile.rowGap)) { ForEach(tiles, id: \.id) { SiblingTile(tile: $0, provider: provider, row: true) } }
        } else {
            HStack(spacing: CGFloat(Reservoir.Tile.gap)) { ForEach(tiles, id: \.id) { SiblingTile(tile: $0, provider: provider, row: false) } }
        }
    }
}

private struct SiblingTile: View {
    typealias Style = Reservoir.Tile
    var tile: SiblingModel
    var provider: Provider
    var row: Bool
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let p = Palette(scheme), track = Style.track(dark: p.dark)
        let shape = RoundedRectangle(cornerRadius: CGFloat(row ? Style.rowRadius : Style.radius), style: .continuous)
        HStack(spacing: 9) {
            number(p).frame(minWidth: row ? 38 : nil, alignment: .leading)
            if row {
                name(p)
                line(p).frame(maxWidth: .infinity, alignment: .leading)
            } else {
                // Takes the tile's whole width itself: beside a Spacer it would be offered only half.
                VStack(alignment: .leading, spacing: 2) { name(p); line(p) }.frame(maxWidth: .infinity, alignment: .leading)
            }
            if !row, let note = tile.note { Text(note).font(.system(size: 11, weight: .medium)).foregroundStyle(p.muted).lineLimit(1).fixedSize() }
        }
        .padding(.leading, 11).padding(.trailing, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: CGFloat(row ? Style.rowHeight : Style.height))
        .background {
            ZStack(alignment: .leading) {
                Color(track.fill)
                GeometryReader { g in
                    fill(p).frame(width: CGFloat(Reservoir.fillWidth(percentLeft: tile.percentLeft, width: Double(g.size.width))))
                }
            }
            .clipShape(shape)
        }
        .overlay(shape.strokeBorder(Color(track.stroke), lineWidth: 1))
        .opacity(tile.moot ? Style.mootAlpha : 1)
    }

    private func number(_ p: Palette) -> some View {
        let color = tile.warning.map { Color(Reservoir.palette($0, dark: p.dark).text) } ?? (tile.quiet ? p.muted : p.ink)
        return HStack(alignment: .top, spacing: 0.5) {
            Text("\(tile.percentLeft)").font(.system(size: row ? 17 : 22, weight: .bold).monospacedDigit()).tracking(-0.5)
            Text("%").font(.system(size: row ? 9.5 : 10.5, weight: .bold)).opacity(0.85).padding(.top, row ? 2.5 : 3.5)
        }
        .foregroundStyle(color).fixedSize()
    }

    private func name(_ p: Palette) -> some View {
        HStack(spacing: 5) {
            ViewThatFits(in: .horizontal) {
                Text(tile.name).lineLimit(1).fixedSize()
                Text(tile.shortName).lineLimit(1)
            }
            .font(.system(size: 12.5, weight: .semibold)).foregroundStyle(tile.quiet ? p.ink.opacity(0.82) : p.ink)
            if tile.inUse {
                let tone = p.providerTone(provider)
                Circle().fill(tone).frame(width: 6, height: 6).shadow(color: tone.opacity(0.8), radius: 2.5)
            }
        }
        .layoutPriority(row ? 1 : 0)
    }

    private func line(_ p: Palette) -> some View {
        ViewThatFits(in: .horizontal) {
            // Each wording at 11 pt, then a hair smaller, before the next shorter one.
            ForEach(Array(tile.lines.enumerated()), id: \.offset) { l in
                Text(l.element).font(.system(size: 11, weight: .medium)).lineLimit(1).fixedSize()
                Text(l.element).font(.system(size: 10.3, weight: .medium)).lineLimit(1).fixedSize()
            }
            Text(tile.lines.last ?? "").font(.system(size: 10.3, weight: .medium)).lineLimit(1).minimumScaleFactor(0.8)
        }
        .foregroundStyle(p.muted)
    }

    @ViewBuilder
    private func fill(_ p: Palette) -> some View {
        let full = Reservoir.isFull(percentLeft: tile.percentLeft)
        if let warning = tile.warning {
            let c = Reservoir.palette(warning, dark: p.dark)
            LinearGradient(colors: [Color(c.deep).opacity(Style.warnDeep), Color(c.light).opacity(Style.warnLight)], startPoint: .leading, endPoint: .trailing)
                .overlay(alignment: .trailing) { if !full, tile.percentLeft > 0 { Capsule().fill(Color(c.text)).frame(width: 1.5).padding(.vertical, 9) } }
        } else {
            let c = Style.fill(dark: p.dark)
            LinearGradient(colors: [Color(c.from), Color(c.to)], startPoint: .leading, endPoint: .trailing)
                .overlay(alignment: .trailing) { if !full, tile.percentLeft > 0 { Rectangle().fill(Color(c.edge)).frame(width: 1) } }
        }
    }
}
