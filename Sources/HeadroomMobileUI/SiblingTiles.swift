import HeadroomKit
import HeadroomWidgetUI
import SwiftUI

/// The tiles under the reservoir, as the Mac draws them (`SiblingRenderer`): every other limit as a
/// small reservoir of its own. Two side by side, one across the whole row, more than two as rows.
struct SiblingTiles: View {
    var tiles: [SiblingModel], provider: Provider

    var body: some View {
        let rows = tiles.count > Reservoir.Tile.maxAcross
        let layout = rows ? AnyLayout(VStackLayout(spacing: Reservoir.Tile.rowGap)) : AnyLayout(HStackLayout(spacing: Reservoir.Tile.gap))
        layout { ForEach(tiles, id: \.id) { SiblingTile(tile: $0, provider: provider, row: rows) } }
    }
}

private struct SiblingTile: View {
    typealias Style = Reservoir.Tile
    var tile: SiblingModel, provider: Provider, row: Bool
    @Environment(\.palette) private var p

    var body: some View {
        let track = Style.track(dark: p.dark), shape = RoundedRectangle(cornerRadius: row ? Style.rowRadius : Style.radius)
        HStack(spacing: 9) {
            number.frame(minWidth: row ? 38 : nil, alignment: .leading)
            if row {
                name
                line.fullWidth()
            } else {
                // Takes the tile's whole width itself: beside a Spacer it would be offered only half.
                VStack(alignment: .leading, spacing: 2) {
                    name
                    line
                }
                .fullWidth()
                if let note = tile.note { Text(note).line(11, p.muted).fixedSize() }
            }
        }
        .padding(.leading, 11).padding(.trailing, 8)
        .fullWidth()
        .frame(height: row ? Style.rowHeight : Style.height)
        .background {
            ZStack(alignment: .leading) {
                Color(track.fill)
                GeometryReader { g in fill.frame(width: Reservoir.fillWidth(percentLeft: tile.percentLeft, width: g.size.width)) }
            }
            .clipShape(shape)
        }
        .overlay(shape.strokeBorder(Color(track.stroke), lineWidth: 1))
        .opacity(tile.moot ? Style.mootAlpha : 1)
    }

    private var number: some View {
        HStack(alignment: .top, spacing: 0.5) {
            Text("\(tile.percentLeft)").font(.number(row ? 17 : 22, .bold)).tracking(-0.5)
            Text("%").font(.system(size: row ? 9.5 : 10.5, weight: .bold)).opacity(0.85).padding(.top, row ? 2.5 : 3.5)
        }
        .foregroundStyle(tile.warning.map { Color(Reservoir.palette($0, dark: p.dark).text) } ?? (tile.quiet ? p.muted : p.ink))
        .fixedSize()
    }

    private var name: some View {
        HStack(spacing: 5) {
            ViewThatFits(in: .horizontal) {
                Text(tile.name).lineLimit(1).fixedSize()
                Text(tile.shortName).lineLimit(1)
            }
            .font(.system(size: 12.5, weight: .semibold)).foregroundStyle(p.ink(tile.quiet ? 0.82 : 1))
            if tile.inUse {
                let tone = p.providerTone(provider)
                Circle().fill(tone).square(6).shadow(color: tone.opacity(0.8), radius: 2.5)
            }
        }
        .layoutPriority(row ? 1 : 0)
    }

    private var line: some View {
        ViewThatFits(in: .horizontal) {
            // Each wording at 11 pt, then a hair smaller, before the next shorter one.
            Each(tile.lines) { _, l in
                Text(l).line(11, p.muted).fixedSize()
                Text(l).line(10.3, p.muted).fixedSize()
            }
            Text(tile.lines.last ?? "").line(10.3, p.muted).minimumScaleFactor(0.8)
        }
    }

    /// The level, tinted only when the limit itself is getting tight, with a line at its edge.
    private var fill: some View {
        let tint = tile.warning.map { Reservoir.palette($0, dark: p.dark) }, plain = Style.fill(dark: p.dark)
        let ends = tint.map { [Color($0.deep).opacity(Style.warnDeep), Color($0.light).opacity(Style.warnLight)] } ?? [Color(plain.from), Color(plain.to)]
        return LinearGradient(ends, from: .leading, to: .trailing).overlay(alignment: .trailing) {
            if !Reservoir.isFull(percentLeft: tile.percentLeft), tile.percentLeft > 0 {
                if let tint { Capsule().fill(Color(tint.text)).frame(width: 1.5).padding(.vertical, 9) } else { Color(plain.edge).frame(width: 1) }
            }
        }
    }
}
