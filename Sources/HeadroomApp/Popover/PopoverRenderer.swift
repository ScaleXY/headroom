import AppKit
import HeadroomKit

/// The popover's fixed chrome: window surface, header (mark + tabs), Activity controls and footer.
@MainActor
enum PopoverChrome {
    static let width: CGFloat = 384
    static let pad: CGFloat = 12
    /// A Mac menu bar panel's corner, not a phone's.
    static let radius: CGFloat = 14
    static let headerHeight: CGFloat = 42
    static let footerHeight: CGFloat = 31

    static func drawWindow(_ rect: CGRect, theme: Theme, ctx: CGContext) {
        let shape = rounded(rect, radius)
        ctx.fill(shape, theme.windowFill)
        // Top sheen: radial-gradient(120% 45% at 50% 0%, sheen, transparent 60%)
        ctx.fillRadial(in: shape, center: CGPoint(x: rect.midX, y: rect.minY), radii: CGSize(width: rect.width * 1.2, height: rect.height * 0.45),
                       color: theme.windowSheen, fadeAt: 0.6)
        ctx.innerStroke(shape, theme.windowBorder)
        if theme.isDark { ctx.fillEdge(shape, white(0.08)) }
    }
}

/// The rows the window draws around its cards, each at the cursor.
extension Canvas {
    /// Header row: a slim toolbar. The mark and name at toolbar size, desktop tabs on the right
    /// (labels with an underline under the open one), and a hairline across the window below.
    func chromeHeader(tabs: [String], selected: Int) {
        guard let ctx else { return }
        let mid = y + 15, rule = y + PopoverChrome.headerHeight - 9
        HeadroomMark.draw(in: CGRect(x + 4, mid - 9, 18, 18), ctx: ctx)
        text("Headroom", F.sf(13, 650), x: x + 4 + 18 + 7, mid: mid, kern: -0.08)
        ctx.fill(CGRect(x - PopoverChrome.pad, rule, w + PopoverChrome.pad * 2, 0.5), t.separator)
        let labels = tabs.enumerated().map { Text($1, F.sf(12.5, 600), $0 == selected ? t.ink : t.muted) }
        var left = right - 4 + 16 - labels.reduce(0) { $0 + $1.width + 16 }
        for (i, label) in labels.enumerated() {
            draw(label, x: left, mid: mid)
            // The underline sits on the hairline, like a toolbar tab strip.
            if i == selected { ctx.fill(rounded(CGRect(left, rule - 2, label.width, 2), 1), t.ink) }
            out?.add(CGRect(left - 8, y + 2, label.width + 16, rule - y - 2), action: .tab(i), hover: 6)
            left += label.width + 16
        }
    }

    func chromeFooter(_ f: FooterModel) {
        guard let ctx else { return }
        let mid = y + 11 + 7, ink = t.ink.alpha(t.isDark ? 0.55 : 0.5)
        let gear = CGRect(right - 6 - 14, mid - 7, 14, 14), refresh = gear.offsetBy(dx: -14 - 14, dy: 0)
        dot(t.freshness(f.status), x: x + 6 + 3, mid: mid)
        text(f.text, F.sf(11.5, 500), t.muted, x: x + 6 + 12, mid: mid)
        Glyph.refresh(in: refresh, color: ink, ctx: ctx)
        Glyph.gear(in: gear, color: ink, ctx: ctx)
        out?.add(refresh.insetBy(dx: -6, dy: -6), tooltip: "Refresh now", action: .refresh)
        out?.add(gear.insetBy(dx: -6, dy: -6), tooltip: "Settings", action: .settings)
    }

    /// Activity's fixed control row: what the range covers on the left ("Last 24 hours" over
    /// "since Sat 11 AM"), the 24H · 7D · 30D control on the right.
    func activityControls(title: (title: String, since: String), range: ActivityRange) {
        let font = F.sf(11.5, 600), widths = ActivityRange.allCases.map { Text($0.label, font, .black).width + 20 }
        let track = CGRect(right - 1 - widths.reduce(4, +), y, widths.reduce(4, +), 26), room = track.minX - 8 - (x + 3)
        segmentTrack(track)
        var left = track.minX + 2
        for (option, width) in zip(ActivityRange.allCases, widths) {
            let r = CGRect(left, y + 2, width, 22), on = option == range
            if on { raisedSegment(r) }
            if on, t.isDark { ctx?.fillEdge(rounded(r, 8), dy: 0.5, white(0.2)) }
            if on, !t.isDark { ctx?.stroke(rounded(r.insetBy(dx: -0.25, dy: -0.25), 8), black(0.04), width: 0.5) }
            text(option.label, font, t.ink.fade(on ? 1 : 0.5), x: r.midX, mid: r.midY, .center)
            out?.add(r, action: .activityRange(option.rawValue))
            left += width
        }
        let titleFont = F.sf(13, 650), sinceFont = F.sf(11, 500)
        text(Text.shorten(title.title, font: titleFont, width: room), titleFont, x: x + 3, mid: y + 6, kern: -0.065)
        text(Text.shorten(title.since, font: sinceFont, width: room), sinceFont, t.muted, x: x + 3, mid: y + 21)
    }

    /// The Activity tab's stack: the summary, a card per provider, past weeks and recent runs.
    func activityTab(_ summary: ActivitySummaryModel?, _ cards: [ActivityCardModel], mode: ActivityMode, breakdown: BreakdownKind,
                     weeks: [PastWeeksModel], recent: RecentRunsModel? = nil) {
        if let summary {
            summaryCard(summary)
            y += 10
        }
        column(cards, \.provider) { activityCard($0, mode: mode, breakdown: breakdown) }
        y += 16
        pastWeeks(weeks)
        if let recent {
            y += 12
            recentRuns(recent)
            y += 4
        }
        y += 2
    }

    /// A run's page: "‹ Runs" back to the list on the left, where the run sits on the right.
    func runCrumb(position: String?) {
        let label = Text("Runs", F.sf(12.5, 600), t.azure), mid = y + 13
        ctx?.stroke(polyline([(x + 8, mid - 4.5), (x + 3.5, mid), (x + 8, mid + 4.5)]), t.azure, width: 1.8, cap: .round, join: .round)
        draw(label, x: x + 12, mid: mid)
        out?.add(CGRect(x - 4, y, label.width + 24, 26), tooltip: "Back to every run (Esc)", action: .closeRun, hover: 8)
        if let position { draw(Text(position, F.tab(11.5, 550), t.muted, fit: w - label.width - 40), x: right - 3, mid: mid, align: .right) }
    }

    /// More sits below `area`: its foot fades into the window's color, under a small "↓ Scroll for more" capsule while `pill`.
    func scrollCue(_ area: CGRect, pill: Bool) {
        ctx?.fillVertical(rectangle(area.part(0, area.height - 46)), t.windowFill.alpha(0), t.windowFill)
        guard pill else { return }
        let label = Text("Scroll for more", F.sf(11, 600), t.ink), width = 8 + 9 + 5 + label.width + 10
        let r = CGRect((area.midX - width / 2).rounded(), area.maxY - 8 - 21, width, 21), x = r.minX + 8 + 4.5, tip = r.midY + 3.5
        ctx?.box(r, 10.5, t.isDark ? rgb(0x2A2B30) : white(0.96), stroke: t.tint(0.12, 0.08), shadow: black(t.isDark ? 0.4 : 0.12), blur: 14, dy: 4)
        let arrow = CGMutablePath()
        arrow.addPath(line(x, r.midY - 3.5, x, tip))
        arrow.addPath(polyline([(x - 3, r.midY + 0.5), (x, tip), (x + 3, r.midY + 0.5)]))
        ctx?.stroke(arrow, t.ink, width: 1.5, cap: .round, join: .round)
        draw(label, x: r.minX + 8 + 9 + 5, mid: r.midY)
    }
}
