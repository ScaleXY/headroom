import AppKit
import HeadroomKit

/// Activity's summary card (redesign §5): the API value of the range across the enabled
/// providers, the "Include cached reads" switch, and the split between Claude and Codex in 20
/// meter cells.
@MainActor
enum SummaryCardRenderer {
    @discardableResult
    static func draw(_ m: ActivitySummaryModel, origin: CGPoint, width: CGFloat, theme: Theme, ctx: CGContext?, out: RenderOutput? = nil) -> CGFloat {
        Canvas.card(origin, width, provider: nil, theme: theme, ctx: ctx, out: out) { c in
            c.y += 13
            c.text(m.eyebrow.uppercased(), F.sf(9, 650), c.t.muted, x: c.x, mid: c.y + 7.5, kern: 1.08)
            c.cachedReadsSwitch(on: m.includesCachedReads)
            c.y += 15 + 10
            c.value(m)
            if m.showsSplit { c.split(m) }
            c.y += 12
        }
    }
}

private extension Canvas {
    /// "Include cached reads" and its switch, right-aligned, 15 pt tall. On, it's drawn in Headroom ink (not green).
    func cachedReadsSwitch(on: Bool) {
        let track = CGRect(right - 26, y, 26, 15), label = Text("Include cached reads", F.sf(11, 600), t.muted)
        ctx?.fill(rounded(track, 7.5), on ? t.hex(0xECEDF1, 0x2A2C31) : t.tint(0.16, 0.14))
        ctx?.fill(oval(track.part(on ? 13 : 2, 2, width: 11, height: 11)), on && t.isDark ? rgb(0x131418) : .white, shadow: black(on ? 0.2 : 0.3), blur: 2,
                  dy: 1)
        draw(label, x: track.minX - 7, mid: track.midY, align: .right)
        out?.add(CGRect(track.minX - 7 - label.width - 6, y - 4, label.width + 7 + 26 + 10, 23),
                 tooltip: on ? "Counting cached reads. Turn off to count only new tokens."
                     : "Counting new tokens only. Turn on to count cached reads too.",
                 action: .activityMode((on ? ActivityMode.newOnly : .all).rawValue), hover: 8)
    }

    /// The hero: dollars with the cents small ("$12.3K" has none) over what they are, the tokens on the right, their
    /// caption's bottom on the label's.
    func value(_ m: ActivitySummaryModel) {
        let money = NumberFormat.dollars(micros: m.micros, style: .precise)
        let cents = money.firstMatch(of: /\.\d\d$/).map { String($0.0) } ?? ""
        let big = Text(String(money.dropLast(cents.count)), F.tab(40, 700), t.ink, kern: -1.8)
        let base = baseline(top: y, font: big.font, lineHeight: 34.4)
        draw(big, x: x - 1, baseline: base)
        text(cents, F.tab(20, 650), t.ink.fade(0.55), x: x - 1 + big.width + 1, baseline: base, kern: -0.4)
        text("what this would cost at API rates", F.sf(12, 500), t.muted, x: x, top: y + 34.4 + 7, line: 14.4)
        y += 34.4 + 7 + 14.4
        text(m.tokensCaption, F.sf(11.5, 500), t.muted, x: right, top: y - 15.5, line: 15.5, .right)
        text(NumberFormat.tokens(m.tokens), F.tab(18, 700), x: right, top: y - 15.5 - 18.9, line: 18.9, .right, kern: -0.36)
    }

    /// The split: 20 cells, the first provider's share in its tone, the rest in the other's. Then the legend: swatch,
    /// tile, name, dollars and share; the first on the left, the last on the right.
    func split(_ m: ActivitySummaryModel) {
        let n = ActivitySummaryModel.splitCells, k = m.leadingCells(n), step = (w + 2) / CGFloat(n)
        let cells = y + 13, mid = cells + 10 + 7 + 8
        y = mid + 8
        for (slice, first) in [(m.slices[0], true), (m.slices[m.slices.count - 1], false)] {
            let range = first ? 0..<k : k..<n
            let tone = t.providerTone(slice.provider, 0.92), dollars = NumberFormat.dollars(micros: slice.micros, style: .precise)
            for i in range {
                ctx?.fill(rounded(CGRect(x + CGFloat(i) * step, cells, step - 2, 10), left: i == 0 ? 5 : 2.5, right: i == n - 1 ? 5 : 2.5), tone)
            }
            if !range.isEmpty {
                out?.add(CGRect(x + CGFloat(range.lowerBound) * step, cells - 3, CGFloat(range.count) * step - 2, 16),
                         tooltip: "\(slice.provider.displayName) · \(dollars) · \(NumberFormat.percent(slice.share)) of the API value")
            }
            let name = Text("\(slice.provider.displayName) \(dollars)", F.tab(11.5, 600), t.ink)
            let share = Text(" \(Int((slice.share * 100).rounded()))%", F.tab(11.5, 500), t.ink.fade(0.55))
            let x = first ? self.x : right - (7 + 6 + 16 + 6 + name.width + share.width)
            ctx?.fill(rounded(CGRect(x, mid - 3.5, 7, 7), 2), tone)
            tile(slice.provider, in: CGRect(x + 13, mid - 8, 16, 16))
            draw(name, x: x + 35, mid: mid)
            draw(share, x: x + 35 + name.width, mid: mid)
        }
    }
}
