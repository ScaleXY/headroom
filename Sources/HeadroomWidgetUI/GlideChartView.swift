import HeadroomKit
import SwiftUI

/// The Limits card's glide graph: headroom over time, the dotted projection from now, the on-track
/// diagonal and the time axis. For the 5-hour session it is the last day's trail of dips and refills.
/// With `lane`, it leaves a band under the plot for a lane drawn on the same time axis (the phone's
/// Limits card draws its 5-hour sessions or each day's use there): the day lines run on through it
/// and the labels move under it.
public struct GlideChartView: View {
    var chart: WidgetChart
    var tone: Tone
    /// Draws the NOW chip next to the dot.
    var nowChip: Bool
    var labels: Bool
    /// Reserves the lane band (`laneGap` + `laneHeight`) between the plot and the labels.
    var lane: Bool
    /// The Limits card's extras: other limits' lines, renewals partway through, where the projection
    /// ends in words, and the line in ink, as the reservoir there carries the state's color.
    var extras: GlideModel?
    @Environment(\.palette) private var p

    public init(chart: WidgetChart, tone: Tone, nowChip: Bool = true, labels: Bool = true, lane: Bool = false, extras: GlideModel? = nil) {
        self.chart = chart; self.tone = tone; self.nowChip = nowChip; self.labels = labels; self.lane = lane; self.extras = extras
    }

    public static let labelBand: CGFloat = 14
    /// Space between the plot's baseline and the lane's top, and the lane's height.
    public static let laneGap: CGFloat = 16, laneHeight: CGFloat = 30, laneBand = laneGap + laneHeight

    /// The view's height for a plot `plotHeight` tall (from its top inset to its baseline).
    public static func height(plot plotHeight: CGFloat, lane: Bool) -> CGFloat { plotHeight + 6 + labelBand + (lane ? laneBand : 0) }

    /// The plot in the view's coordinates. The lane's top is `laneGap` below `bottom`.
    private struct Plot {
        var width: CGFloat, top: CGFloat, bottom: CGFloat, hours: Double
        func x(_ hour: Double) -> CGFloat { hour / hours * width }
        func y(_ remaining: Double) -> CGFloat { top + (1 - remaining) * (bottom - top) }
        func point(_ p: WidgetPoint) -> CGPoint { CGPoint(x(p.t), y(1 - p.u)) }
    }

    public var body: some View {
        GeometryReader { g in
            // Room over the plot for the names of renewals partway through.
            let top: CGFloat = extras?.ticks.isEmpty == false ? 14 : 6
            draw(Plot(width: g.size.width, top: top, bottom: g.size.height - (labels ? Self.labelBand : 2) - (lane ? Self.laneBand : 0),
                      hours: max(chart.hours, 1)), height: g.size.height)
        }
    }

    @ViewBuilder
    private func draw(_ f: Plot, height: CGFloat) -> some View {
        let axis = Self.axis(chart), runs = runs(f), joins = Self.joins(runs)
        let line = extras == nil ? tone.text : p.ink, strong = extras == nil
        let now = runs.last?.last ?? CGPoint(f.x(chart.nowT), f.y(1))
        let end = CGPoint(f.x(min(max(chart.endT, chart.nowT), chart.hours)), f.y(max(0, chart.endRemaining)))

        ZStack(alignment: .topLeading) {
            // Grid: a baseline and the axis lines, which run on through the lane.
            Path { path in
                path.addPath(Path((0, f.bottom), (f.width, f.bottom)))
                for x in axis.lines.map(f.x) {
                    path.addPath(Path((x, f.top), (x, f.bottom)))
                    if lane { path.addPath(Path((x, f.bottom + Self.laneGap - 2), (x, f.bottom + Self.laneBand))) }
                }
            }
            .stroke(p.chartGrid, lineWidth: 1)
            if labels { axisLabels(axis.labels, f) }
            if let from = chart.evenFrom { Path((f.x(from), f.top), (f.width, f.bottom)).stroke(p.chartDash, 1, dash: [3, 4]) }
            ticks(f)

            // Area under the whole history, then the line.
            Path { path in
                for run in runs { Self.smooth(run, &path) }
                path.addLine(to: CGPoint(now.x, f.bottom))
                path.addLine(to: CGPoint(runs.first?.first?.x ?? 0, f.bottom))
                path.closeSubpath()
            }
            .fill(LinearGradient(stops: [.init(color: line.opacity(strong ? 0.30 : 0.14), location: 0),
                                         .init(color: line.opacity(strong ? 0.07 : 0.04), location: 0.75), .init(color: line.opacity(0), location: 1)],
                                 startPoint: UnitPoint(x: 0, y: f.top / height), endPoint: UnitPoint(x: 0, y: f.bottom / height)))
            Path((now.x, now.y), (now.x, f.bottom)).stroke(line.opacity(0.45), 1, dash: [2, 3])
            ghosts(f, now, end)
            Path { path in
                for run in runs {
                    var sub = Path()
                    Self.smooth(run, &sub)
                    path.addPath(sub)
                }
            }
            .stroke(line, 2, round: true)
            .shadow(color: strong ? tone.glow : .clear, radius: 3)
            .widgetAccentable()

            // Resets step straight up; sleep gaps where usage moved are dotted.
            joins.refills.stroke(line.opacity(0.7), 1.3, round: true)
            joins.gaps.stroke(line.opacity(0.85), 2, round: true, dash: [0.1, 4.4])
            projection(f, now, end, line)

            Circle().fill(line.opacity(0.22)).square(16).position(now)
            Circle().fill(line).overlay(Circle().stroke(p.cardSolid, lineWidth: 2)).square(8).position(now)
            if nowChip { chip(f, now, runs.last ?? [], line) }
        }
    }

    /// The dots ahead of now, and what they end on: the warning, or what's left at the renewal.
    @ViewBuilder
    private func projection(_ f: Plot, _ now: CGPoint, _ end: CGPoint, _ line: Color) -> some View {
        Path((now.x, now.y), (end.x, end.y)).stroke((extras != nil && chart.runsOut ? p.rose : line).opacity(0.85), 2, round: true, dash: [0.1, 4.4])
        if !chart.runsOut {
            Circle().fill(p.cardSolid).overlay(Circle().stroke(line, lineWidth: 1.6)).square(6).position(x: min(end.x, f.width - 3.5), y: end.y)
            if let label = extras?.endLabel {
                // "11% renews unused": under the end point, or over the line when the axis is too close.
                let width = CGFloat(label.count) * 5.5, left = max(now.x, f.width - width - 4)
                let over = left < now.x + 12 || end.x <= now.x ? now.y - 5 : now.y + (end.y - now.y) * (left - now.x) / (end.x - now.x)
                Text(label).set(9.5, .semibold, p.ink).fixedSize().frame(width: width, alignment: .trailing)
                    .position(x: f.width - width / 2, y: end.y + 18 > f.bottom ? max(f.top + 6, over - 10) : end.y + 13)
            }
        } else if let extras {
            let x = min(end.x, f.width - 4)
            Path.cross(x, end.y, 3.2).stroke(p.rose, 1.6, round: true)
            if let label = extras.endLabel {
                // Past the ×, or before now when there's no room there.
                let width = CGFloat(label.count) * 5.4, fits = x + 10 + width <= f.width
                Text(label).set(9.5, .semibold, p.rose).fixedSize().frame(width: width, alignment: fits ? .leading : .trailing)
                    .position(x: (fits ? x + 10 : max(0, min(now.x, x) - 10 - width)) + width / 2, y: f.bottom - 8)
            }
        } else {
            let x = min(end.x, f.width - 7)
            Circle().fill(p.rose.opacity(0.18)).square(18).position(x: x, y: end.y - 3)
            WarningGlyph(p.rose, ink: p.cardSolid, size: 13).position(x: x, y: end.y - 5)
        }
    }

    // MARK: Extras

    /// Renewals partway through, marked across the plot and named over it.
    private func ticks(_ f: Plot) -> some View {
        Each((extras?.ticks ?? []).filter { $0.t > 0 && $0.t < f.hours }) { _, tick in
            let x = f.x(tick.t), foot = f.bottom + (lane ? Self.laneBand : 0), half = CGFloat(tick.label.count) * 2.95
            Path((x, f.top), (x, foot)).stroke(p.ink(0.34), 1, dash: [1, 3])
            Path((x, foot + 1), (x + 3.4, foot + 5.4), (x - 3.4, foot + 5.4), closed: true).fill(p.ink(0.55))
            Text(tick.label).tracking(0.5).set(8, .bold, p.ink(0.6)).fixedSize().position(x: min(max(x, half), f.width - half), y: f.top - 8)
        }
    }

    /// The other limits' lines, thin and quiet, each named at its end.
    private func ghosts(_ f: Plot, _ now: CGPoint, _ end: CGPoint) -> some View {
        Each(extras?.ghosts ?? []) { _, ghost in
            let points = thinned(past(ghost.points.map { WidgetPoint(t: $0.t, u: $0.used) })).map(f.point)
            if let last = points.last {
                Path { Self.smooth(points, &$0) }.stroke(p.ink(0.45), 1.35, round: true)
                Circle().fill(p.ink(0.62)).square(4.4).position(last)
                Text(ghost.label).set(9, .semibold, p.ink(0.66)).fixedSize()
                    .position(ghostLabel(last, width: CGFloat(ghost.label.count) * 5.2, lead: now, leadEnd: end, f))
            }
        }
    }

    /// Right of now when there's room, level with the line's end, or above or below it when the
    /// lead's dot or projection is in the way.
    private func ghostLabel(_ end: CGPoint, width w: CGFloat, lead: CGPoint, leadEnd: CGPoint, _ f: Plot) -> CGPoint {
        let right = end.x + 10 + w <= f.width
        let x = right ? end.x + 10 + w / 2 : max(end.x - 10 - w / 2, w / 2)
        func hits(_ y: CGFloat) -> Bool {
            let box = CGRect(x - w / 2 - 2, y - 7, w + 4, 14)
            if box.insetBy(dx: -6, dy: -5).contains(lead) { return true }
            // Where the NOW chip usually sits, over the dot.
            if nowChip, box.intersects(CGRect(lead.x - 13, lead.y - 22, 26, 12)) { return true }
            return right && (0...24).contains { i in
                let k = CGFloat(i) / 24
                return box.contains(CGPoint(lead.x + (leadEnd.x - lead.x) * k, lead.y + (leadEnd.y - lead.y) * k))
            }
        }
        let nudges: [CGFloat] = end.y <= lead.y ? [0, -8, -14, -20, -26, 10] : [0, 9, 15, 21, -10]
        let ys = nudges.map { end.y + $0 }.filter { $0 > 5 && $0 < f.bottom - 5 }
        return CGPoint(x, ys.first { !hits($0) } ?? ys.first ?? end.y)
    }

    // MARK: Runs

    private func past(_ points: [WidgetPoint]) -> [WidgetPoint] { points.filter { $0.t >= 0 && $0.t <= chart.nowT + 0.01 } }

    /// No two points closer than a 56th of the window, the last always kept.
    private func thinned(_ points: [WidgetPoint]) -> [WidgetPoint] {
        guard points.count > 2, let last = points.last else { return points }
        return points.dropFirst().dropLast().reduce(into: [points[0]]) { out, p in
            if p.t - out[out.count - 1].t >= chart.hours / 56 { out.append(p) }
        } + [last]
    }

    /// History split into runs at resets and at sleep gaps, in view coordinates.
    private func runs(_ f: Plot) -> [[CGPoint]] {
        let points = past(chart.points)
        var split: [[WidgetPoint]] = []
        for p in points {
            if let last = split.last?.last, p.refill != true, p.t - last.t <= min(2.0, chart.hours / 6) || abs(p.u - last.u) < 0.005 {
                split[split.count - 1].append(p)
            } else {
                split.append([p])
            }
        }
        var runs = split.map { thinned($0).map(f.point) }
        let now = CGPoint(f.x(chart.nowT), f.y(1 - (points.last?.u ?? 1 - chart.endRemaining)))
        if runs.isEmpty { runs = [[CGPoint(0, f.top), now]] }
        if let last = runs.last?.last, abs(last.x - now.x) > 0.5 { runs[runs.count - 1].append(now) }
        return runs
    }

    /// The straight lines between runs: up where a limit was refilled, level or down over a gap.
    private static func joins(_ runs: [[CGPoint]]) -> (refills: Path, gaps: Path) {
        zip(runs, runs.dropFirst()).reduce(into: (Path(), Path())) { paths, pair in
            guard let a = pair.0.last, let b = pair.1.first else { return }
            let step = Path((a.x, a.y), (b.x, b.y))
            if b.y < a.y - 1 { paths.0.addPath(step) } else { paths.1.addPath(step) }
        }
    }

    /// Catmull-Rom smoothing to cubic Béziers, joined to the current subpath by a straight line.
    private static func smooth(_ pts: [CGPoint], _ path: inout Path) {
        guard let first = pts.first else { return }
        if path.isEmpty { path.move(to: first) } else { path.addLine(to: first) }
        func handle(_ at: CGPoint, _ from: CGPoint, _ to: CGPoint, _ part: CGFloat) -> CGPoint {
            CGPoint(at.x + (to.x - from.x) / part, at.y + (to.y - from.y) / part)
        }
        for i in pts.indices.dropLast() {
            let a = pts[max(i - 1, 0)], b = pts[i], c = pts[i + 1], d = pts[min(i + 2, pts.count - 1)]
            path.addCurve(to: c, control1: handle(b, a, c, 6), control2: handle(c, b, d, -6))
        }
    }

    // MARK: Chip

    /// Above the dot unless the line dives in from above; then down and to the left.
    private func chip(_ f: Plot, _ now: CGPoint, _ run: [CGPoint], _ line: Color) -> some View {
        let diving = run.last { $0.x < now.x - 10 }.map { $0.y < now.y - 6 } ?? false, above = now.y - 20 > 0 && !diving
        let x: CGFloat = above ? min(max(now.x, 14), f.width - 14) : max(now.x - 20, 14)
        let y: CGFloat = above ? now.y - 16 : min(now.y + 14, f.bottom - 7)
        return Text("NOW").tracking(0.7).set(7, .heavy, line)
            .frame(width: 26, height: 12)
            .background(Capsule().fill(p.cardSolid.opacity(0.85)))
            .plate(Capsule(), line.opacity(0.16), edge: line.opacity(0.4), width: 0.6)
            .position(x: x, y: y)
    }

    // MARK: Axis

    private typealias Label = (t: Double, text: String, current: Bool)

    private func axisLabels(_ labels: [Label], _ f: Plot) -> some View {
        // A label that would touch the one before it is dropped (the current one wins), so a short
        // first day doesn't run into the next.
        let placed = labels.reduce(into: [(label: Label, x: CGFloat)]()) { out, l in
            let x = min(max(f.x(l.t), 14), f.width - 14), width = CGFloat(l.text.count) * 5.6 + (l.current ? 10 : 0)
            if let last = out.last, x - last.x < (width + CGFloat(last.label.text.count) * 5.6) / 2 + 4 {
                guard l.current else { return }
                out.removeLast()
            }
            out.append((l, x))
        }
        return Each(placed) { _, l in
            let current = l.label.current
            Text(l.label.text).tracking(0.5).set(7.5, current ? .heavy : .semibold, current ? p.ink : p.chartLabel)
                .fixedSize()
                .padding(.horizontal, current ? 5 : 0).padding(.vertical, current ? 1.5 : 0)
                .background(Capsule().fill(current ? p.chartPill : .clear))
                .position(x: l.x, y: f.bottom + (lane ? Self.laneBand : 0) + Self.labelBand / 2 + 1)
        }
    }

    /// Hour lines every 4 hours for a day-long trail (every hour for 5), day lines for a week,
    /// week lines for a month.
    private static func axis(_ c: WidgetChart) -> (lines: [Double], labels: [Label]) {
        let hours = max(c.hours, 1), calendar = Calendar.current
        func date(_ h: Double) -> Date { c.start.addingTimeInterval(h * 3600) }
        func text(_ h: Double, _ format: Date.FormatStyle) -> String { date(h).formatted(format).uppercased() }
        if hours <= 30 {
            let step: Double = hours <= 12 ? 1 : 4
            var first = (calendar.dateInterval(of: .hour, for: c.start)?.end ?? c.start).timeIntervalSince(c.start) / 3600
            if step > 1 {
                let hour = Double(calendar.component(.hour, from: date(first)))
                first += (step - hour.truncatingRemainder(dividingBy: step)).truncatingRemainder(dividingBy: step)
            }
            let lines = stride(from: first, to: hours - 0.4, by: step).filter { $0 > 0.4 }
            return (lines, lines.map { ($0, text($0, .dateTime.hour()), false) })
        }
        let monthly = hours > 240
        var lines: [Double] = []
        var day = calendar.nextDate(after: c.start, matching: DateComponents(hour: 0, minute: 0), matchingPolicy: .nextTime)
        while let d = day, d < date(hours) {
            lines.append(d.timeIntervalSince(c.start) / 3600)
            day = calendar.date(byAdding: .day, value: monthly ? 7 : 1, to: d)
        }
        lines.removeAll { $0 <= 0.01 }
        let bounds = [0] + lines + [hours]
        return (lines, zip(bounds, bounds.dropFirst()).filter { $1 - $0 >= (monthly ? 72 : 12) }.map { from, to in
            let name = text(from + 0.5, monthly ? .dateTime.month(.abbreviated).day() : .dateTime.weekday(.abbreviated))
            return ((from + to) / 2, name.replacingOccurrences(of: ".", with: ""), c.nowT >= from && c.nowT < to)
        })
    }
}
