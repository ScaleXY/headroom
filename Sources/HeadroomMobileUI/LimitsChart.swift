import HeadroomKit
import HeadroomWidgetUI
import SwiftUI

/// The Limits card's one chart (redesign §3): the week glide, and under it on the same time axis
/// the lane, either each 5-hour session this week or each day's share of the week. The glide's
/// chart is built from the card's own `GlideModel`, so the lane's hours (since the same window
/// start) land on the same x.
struct LimitsChartView: View {
    var glide: GlideModel, lane: LimitsLaneModel?, plotHeight: CGFloat
    @Environment(\.palette) private var p

    var body: some View {
        let chart = WidgetFeedBuilder(now: Date()).chart(glide, limit: 400)
        ZStack(alignment: .topLeading) {
            GlideChartView(chart: chart, tone: p.tone(glide.state), lane: lane != nil, extras: glide.neutral ? glide : nil)
            if let lane {
                LaneView(lane: lane, nowT: chart.nowT, state: glide.state).frame(height: GlideChartView.laneBand)
                    .padding(.top, GlideChartView.height(plot: plotHeight, lane: false) - GlideChartView.labelBand)
            }
        }
        .frame(height: GlideChartView.height(plot: plotHeight, lane: lane != nil))
    }
}

/// The lane itself: `laneGap` of headroom for the × and ⚠ marks, then the 30 pt lane.
private struct LaneView: View {
    var lane: LimitsLaneModel, nowT: Double, state: PacingState
    @Environment(\.palette) private var p

    private let top = GlideChartView.laneGap, bottom = GlideChartView.laneBand

    var body: some View {
        GeometryReader { g in
            let width = g.size.width
            let x = { (hour: Double) -> CGFloat in hour / max(lane.hours, 1) * width }
            ZStack(alignment: .topLeading) {
                Canvas { ctx, _ in
                    ctx.stroke(Path((0, bottom), (width, bottom)), p.chartGrid, 1.2)
                    switch lane.kind {
                    case .sessions: drawSessions(ctx, x, width)
                    case .daily: drawDays(ctx, x)
                    }
                    // Now runs on through the lane.
                    ctx.stroke(Path((x(nowT), 0), (x(nowT), bottom)), p.chartDash, 0.8, dash: [1.5, 2.5])
                }
                if lane.kind == .sessions, let out = lane.current?.runsOutAt {
                    ZStack {
                        Circle().fill(p.rose.opacity(0.18)).square(14)
                        WarningGlyph(p.rose, ink: p.cardSolid, size: 11)
                    }
                    .position(x: min(max(x(out), 7), width - 7), y: top - 8)
                }
                if lane.kind == .daily {
                    Each(lane.days) { _, d in
                        if let used = d.used, let label = d.label, x(d.end) - x(d.start) >= 24 {
                            Text(label).set(.number(8.5, .bold), d.isToday ? p.tone(state).text : d.isHeavy ? p.amber : p.chartLabel).fixedSize()
                                .position(x: (x(d.start) + x(d.end)) / 2, y: y(used / dayScale) - 7)
                        }
                    }
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spoken)
    }

    /// Where a share of the lane's scale reaches.
    private func y(_ share: Double) -> CGFloat { bottom - share.unit * (bottom - top) }

    private func drawSessions(_ ctx: GraphicsContext, _ x: (Double) -> CGFloat, _ width: CGFloat) {
        func span(_ start: Double, _ end: Double) -> (left: CGFloat, right: CGFloat) { (x(start) + 0.6, max(x(start) + 3.2, x(end) - 0.6)) }
        func limitHit(_ s: (left: CGFloat, right: CGFloat)) { ctx.stroke(.cross((s.left + s.right) / 2, top - 6, 2.4), p.rose, 1.5, round: true) }
        ctx.stroke(Path((0, y(lane.warnAt)), (width, y(lane.warnAt))), p.amber.opacity(0.45), 0.8, dash: [2, 2])
        for s in lane.sessions {
            let at = span(s.start, s.end)
            bar(ctx, at.left, at.right, y(s.peak), 1.5, p.laneSession(peak: s.peak, hit: s.hitLimit, warnAt: lane.warnAt))
            if s.hitLimit { limitHit(at) }
        }
        guard let c = lane.current else { return }
        let at = span(c.start, c.end), now = x(nowT)
        let color = c.level == .normal ? p.laneBarStrong : p.laneSession(peak: c.used, hit: c.hitLimit, warnAt: lane.warnAt)
        let track = Path(roundedRect: CGRect(at.left, top, at.right - at.left, bottom - top), cornerRadius: 2)
        ctx.fill(track, p.wash(0.045, 0.04))
        ctx.stroke(track, color, 0.8, dash: [1.6, 1.4])
        // Where the recent rate takes it by the reset.
        if let ahead = c.projectedUsed, !c.hitLimit, at.right - 0.4 > now {
            ctx.stroke(Path((now, y(ahead)), (at.right - 0.4, y(ahead))), color, 1.3, round: true, dash: [0.1, 2.4])
        }
        bar(ctx, at.left, max(at.left + 1.5, min(now, at.right)), y(c.used), 1.5, color)
        if c.hitLimit { limitHit(at) }
    }

    private var dayScale: Double { max(lane.days.compactMap(\.used).max() ?? 0, (lane.days.map(\.even).max() ?? 0) * 1.5, 0.01) }

    private func drawDays(_ ctx: GraphicsContext, _ x: (Double) -> CGFloat) {
        let scale = dayScale
        for d in lane.days where x(d.end) - x(d.start) >= 9 {
            let left = x(d.start) + 3, right = x(d.end) - 3, even = y(d.even / scale)
            ctx.stroke(Path((left - 1, even), (right + 1, even)), p.chartDash, 0.9, dash: [2, 2])
            guard let used = d.used else { continue }
            bar(ctx, left, right, y(used / scale), 2, d.isToday ? p.tone(state).text.opacity(0.85) : d.isHeavy ? p.amber : p.laneBar)
        }
    }

    /// A bar with rounded top corners standing on the lane's floor.
    private func bar(_ ctx: GraphicsContext, _ left: CGFloat, _ right: CGFloat, _ y: CGFloat, _ radius: CGFloat, _ color: Color) {
        guard bottom - y > 0.2, right > left else { return }
        let r = min(radius, (right - left) / 2, bottom - y)
        ctx.fill(Path {
            $0.move(to: CGPoint(left, bottom))
            $0.addLine(to: CGPoint(left, y + r))
            $0.addQuadCurve(to: CGPoint(left + r, y), control: CGPoint(left, y))
            $0.addLine(to: CGPoint(right - r, y))
            $0.addQuadCurve(to: CGPoint(right, y + r), control: CGPoint(right, y))
            $0.addLine(to: CGPoint(right, bottom))
            $0.closeSubpath()
        }, color)
    }

    private var spoken: String {
        switch lane.kind {
        case .sessions: "5-hour sessions this week. " + (lane.sessions.map(\.tooltip) + [lane.current?.tooltip].compactMap { $0 }).joined(separator: ". ")
        case .daily: "Use each day. " + lane.days.compactMap(\.tooltip).joined(separator: ". ")
        }
    }
}

/// "━ This week  ─ Fable  ▮ 5-hour sessions  × 1 limit hit": the first at full strength, the rest dimmed.
struct LimitsKeysRow: View {
    var keys: [LimitsKey]
    @Environment(\.palette) private var p

    var body: some View {
        FlowRow(spacing: 12, lineSpacing: 4, keys: true) {
            Each(keys) { i, key in
                HStack(spacing: 6) {
                    switch key.mark {
                    case .line: RoundedRectangle(cornerRadius: 1).fill(p.ink).frame(width: 14, height: 2)
                    case .bar: UnevenRoundedRectangle(topLeadingRadius: 1.5, topTrailingRadius: 1.5).fill(p.laneBarStrong).frame(width: 5, height: 9)
                    case .ghost: Rectangle().fill(p.ink(0.7)).frame(width: 14, height: 1)
                    case .cross: Path.cross(3, 3, 2.4).stroke(p.rose, 1.6, round: true).square(6)
                    }
                    Text(key.text).tracking(0.2).line(11, .semibold, p.ink)
                }
                .opacity(i == 0 ? 1 : 0.62)
            }
        }
        .accessibilityElement(children: .combine)
    }
}
