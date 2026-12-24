import HeadroomKit
import HeadroomWidgetUI
import SwiftUI

private typealias Style = Reservoir.Tile

@MainActor
extension Palette {
    /// The tiles under the reservoir, as the Mac draws them (`SiblingRenderer`): every other limit as a
    /// small reservoir of its own. Two side by side, one across the whole row, more than two as rows.
    func siblings(_ tiles: [SiblingModel], _ provider: Provider) -> some View {
        let rows = tiles.count > Style.maxAcross
        let layout = rows ? AnyLayout(VStackLayout(spacing: Style.rowGap)) : AnyLayout(HStackLayout(spacing: Style.gap))
        return layout { ForEach(tiles, id: \.id) { sibling($0, provider, row: rows) } }
    }

    private func sibling(_ tile: SiblingModel, _ provider: Provider, row: Bool) -> some View {
        let track = Style.track(dark: dark), shape = RoundedRectangle(cornerRadius: row ? Style.rowRadius : Style.radius)
        let number = HStack(alignment: .top, spacing: 0.5) {
            Text("\(tile.percentLeft)").font(.number(row ? 17 : 22, .bold)).tracking(-0.5)
            Text("%").font(.fixed(row ? 9.5 : 10.5, .bold)).opacity(0.85).padding(.top, row ? 2.5 : 3.5)
        }
        let name = HStack(spacing: 5) {
            ViewThatFits(in: .horizontal) {
                Text(tile.name).lineLimit(1).fixedSize()
                Text(tile.shortName).lineLimit(1)
            }
            .font(.fixed(12.5, .semibold)).foregroundStyle(ink(tile.quiet ? 0.82 : 1))
            if tile.inUse {
                let tone = providerTone(provider)
                Circle().fill(tone).square(6).shadow(color: tone.opacity(0.8), radius: 2.5)
            }
        }
        // Each wording at 11 pt, then a hair smaller, before the next shorter one.
        let line = ViewThatFits(in: .horizontal) {
            Each(tile.lines) { _, l in
                Text(l).line(11, muted).fixedSize()
                Text(l).line(10.3, muted).fixedSize()
            }
            Text(tile.lines.last ?? "").line(10.3, muted).minimumScaleFactor(0.8)
        }
        return HStack(spacing: 9) {
            number
                .foregroundStyle(tile.warning.map { Color(Reservoir.palette($0, dark: dark).text) } ?? (tile.quiet ? muted : ink))
                .fixedSize().frame(minWidth: row ? 38 : nil, alignment: .leading)
            if row {
                name.layoutPriority(1)
                line.fullWidth()
            } else {
                // Takes the tile's whole width itself: beside a Spacer it would be offered only half.
                Column(2) {
                    name
                    line
                }
                .fullWidth()
                if let note = tile.note { Text(note).line(11, muted).fixedSize() }
            }
        }
        .padding(.leading, 11).padding(.trailing, 8)
        .fullWidth()
        .frame(height: row ? Style.rowHeight : Style.height)
        .background {
            ZStack(alignment: .leading) {
                Color(track.fill)
                GeometryReader { g in level(tile).frame(width: Reservoir.fillWidth(percentLeft: tile.percentLeft, width: g.size.width)) }
            }
            .clipShape(shape)
        }
        .overlay(shape.strokeBorder(Color(track.stroke), lineWidth: 1))
        .opacity(tile.moot ? Style.mootAlpha : 1)
    }

    /// The level, tinted only when the limit itself is getting tight, with a line at its edge.
    private func level(_ tile: SiblingModel) -> some View {
        let tint = tile.warning.map { Reservoir.palette($0, dark: dark) }, plain = Style.fill(dark: dark)
        let ends = tint.map { [Color($0.deep).opacity(Style.warnDeep), Color($0.light).opacity(Style.warnLight)] } ?? [Color(plain.from), Color(plain.to)]
        return LinearGradient(ends, from: .leading, to: .trailing).overlay(alignment: .trailing) {
            if !Reservoir.isFull(percentLeft: tile.percentLeft), tile.percentLeft > 0 {
                if let tint { Capsule().fill(Color(tint.text)).frame(width: 1.5).padding(.vertical, 9) } else { Color(plain.edge).frame(width: 1) }
            }
        }
    }
}
