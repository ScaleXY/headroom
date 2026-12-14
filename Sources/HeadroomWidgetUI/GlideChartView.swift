import HeadroomKit
import SwiftUI

@MainActor
extension Palette {
    /// The Limits card's glide graph: headroom over time, the dotted projection from now, the on-track
    /// diagonal and the time axis. For the 5-hour session it is the last day's trail of dips and refills.
    /// `nowChip` draws the NOW chip next to the dot.
    /// With `lane`, it leaves a band (`laneBand`) between the plot and the labels for a lane drawn on the same
    /// time axis (the phone's Limits card draws its 5-hour sessions or each day's use there): the day lines
    /// run on through it and the labels move under it.
    /// `extras` are the Limits card's: other limits' lines, renewals partway through, where the projection
    /// ends in words, and the line in ink, as the reservoir there carries the state's color.
    public func glide(_ chart: WidgetChart, _ tone: Tone, nowChip: Bool = true, labels: Bool = true, lane: Bool = false,
                      extras: GlideModel? = nil) -> some View {
        GeometryReader {
            GlideChartView(p: self, chart: chart, tone: tone, nowChip: nowChip, labels: labels, lane: lane, extras: extras, size: $0.size)
        }
    }
}

/// `Palette.glide`, drawn at a known size.
public struct GlideChartView: View {
    let p: Palette, chart: WidgetChart, tone: Tone, nowChip: Bool, labels: Bool, lane: Bool, extras: GlideModel?, size: CGSize

    public static let labelBand: CGFloat = 14
    /// Space between the plot's baseline and the lane's top, and the lane's height.
    public static let laneGap: CGFloat = 16, laneHeight: CGFloat = 30, laneBand = laneGap + laneHeight

    /// The view's height for a plot `plotHeight` tall (from its top inset to its baseline).
    public static func height(plot plotHeight: CGFloat, lane: Bool) -> CGFloat { plotHeight + 6 + labelBand + (lane ? laneBand : 0) }

    // The plot. The lane's top is `laneGap` below `bottom`; `foot` is where the labels start.
    private var width: CGFloat { size.width }
    /// Room over the plot for the names of renewals partway through.
    private var top: CGFloat { extras?.ticks.isEmpty == false ? 14 : 6 }
    private var foot: CGFloat { size.height - (labels ? Self.labelBand : 2) }
    private var bottom: CGFloat { foot - (lane ? Self.laneBand : 0) }
    private var hours: Double { max(chart.hours, 1) }
    private var line: Color { extras == nil ? tone.text : p.ink }

    private func x(_ hour: Double) -> CGFloat { hour / hours * width }
    private func y(_ remaining: Double) -> CGFloat { top + (1 - remaining) * (bottom - top) }

    public var body: some View {
        let axis = axis, runs = runs, strong = extras == nil
        let now = runs.last?.last ?? .zero, end = CGPoint(x(min(max(chart.endT, chart.nowT), chart.hours)), y(max(0, chart.endRemaining)))

        ZStack(alignment: .topLeading) {
            // Grid: a baseline and the axis lines, which run on through the lane.
            Path { path in
                path.addPath(Path((0, bottom), (width, bottom)))
                for x in axis.lines.map(x) {
                    path.addPath(Path((x, top), (x, bottom)))
                    if lane { path.addPath(Path((x, bottom + Self.laneGap - 2), (x, foot))) }
                }
            }
            .stroke(p.chartGrid, lineWidth: 1)
            if labels { axisLabels(axis.labels) }
            if let from = chart.evenFrom { Path((x(from), top), (width, bottom)).stroke(p.chartDash, 1, dash: [3, 4]) }
            ticks

            // Area under the whole history, then the line.
            Path { path in
                for run in runs { Self.smooth(run, &path, joined: true) }
                path.addLine(to: CGPoint(now.x, bottom))
                path.addLine(to: CGPoint(runs[0][0].x, bottom))
                path.closeSubpath()
            }
            .fill(LinearGradient(stops: [.init(color: line.opacity(strong ? 0.30 : 0.14), location: 0),
                                         .init(color: line.opacity(strong ? 0.07 : 0.04), location: 0.75), .init(color: line.opacity(0), location: 1)],
                                 startPoint: UnitPoint(x: 0, y: top / size.height), endPoint: UnitPoint(x: 0, y: bottom / size.height)))
            Path((now.x, now.y), (now.x, bottom)).stroke(line.opacity(0.45), 1, dash: [2, 3])
            ghosts(now, end)
            Path { for run in runs { Self.smooth(run, &$0) } }
                .stroke(line, 2, round: true)
                .shadow(color: strong ? tone.glow : .clear, radius: 3)
                .widgetAccentable()

            // Resets step straight up; sleep gaps where usage moved are dotted.
            joins(runs, refills: true).stroke(line.opacity(0.7), 1.3, round: true)
            joins(runs, refills: false).stroke(line.opacity(0.85), 2, round: true, dash: [0.1, 4.4])
            projection(now, end)

            Circle().fill(line.opacity(0.22)).square(16).position(now)
            Circle().fill(line).overlay(Circle().stroke(p.cardSolid, lineWidth: 2)).square(8).position(now)
            if nowChip { chip(now, runs[runs.count - 1]) }
        }
    }

    /// The dots ahead of now, and what they end on: the warning, or what's left at the renewal.
    @ViewBuilder
    private func projection(_ now: CGPoint, _ end: CGPoint) -> some View {
        Path([now, end]).stroke((extras != nil && chart.runsOut ? p.rose : line).opacity(0.85), 2, round: true, dash: [0.1, 4.4])
        if !chart.runsOut {
            Circle().fill(p.cardSolid).overlay(Circle().stroke(line, lineWidth: 1.6)).square(6).position(x: min(end.x, width - 3.5), y: end.y)
            if let label = extras?.endLabel {
                // "11% renews unused": under the end point, or over the line when the axis is too close.
                let room = CGFloat(label.count) * 5.5, left = max(now.x, width - room - 4)
                let over = left < now.x + 12 || end.x <= now.x ? now.y - 5 : now.y + (end.y - now.y) * (left - now.x) / (end.x - now.x)
                Text(label).set(9.5, .semibold, p.ink).fixedSize().frame(width: room, alignment: .trailing)
                    .position(x: width - room / 2, y: end.y + 18 > bottom ? max(top + 6, over - 10) : end.y + 13)
            }
        } else if let extras {
            let x = min(end.x, width - 4)
            Path.cross(x, end.y, 3.2).stroke(p.rose, 1.6, round: true)
            if let label = extras.endLabel {
                // Past the ×, or before now when there's no room there.
                let room = CGFloat(label.count) * 5.4, fits = x + 10 + room <= width
                Text(label).set(9.5, .semibold, p.rose).fixedSize().frame(width: room, alignment: fits ? .leading : .trailing)
                    .position(x: (fits ? x + 10 : max(0, min(now.x, x) - 10 - room)) + room / 2, y: bottom - 8)
            }
        } else {
            let x = min(end.x, width - 7)
            Circle().fill(p.rose.opacity(0.18)).square(18).position(x: x, y: end.y - 3)
            WarningGlyph(p.rose, ink: p.cardSolid, size: 13).position(x: x, y: end.y - 5)
        }
    }

    // MARK: Extras

    /// Renewals partway through, marked across the plot and named over it.
    private var ticks: some View {
        Each((extras?.ticks ?? []).filter { $0.t > 0 && $0.t < hours }) { _, tick in
            let x = x(tick.t), half = CGFloat(tick.label.count) * 2.95
            Path((x, top), (x, foot)).stroke(p.ink(0.34), 1, dash: [1, 3])
            Path((x, foot + 1), (x + 3.4, foot + 5.4), (x - 3.4, foot + 5.4), closed: true).fill(p.ink(0.55))
            Text(tick.label).tracking(0.5).set(8, .bold, p.ink(0.6)).fixedSize().position(x: min(max(x, half), width - half), y: top - 8)
        }
    }

    /// The other limits' lines, thin and quiet, each named at its end.
    private func ghosts(_ now: CGPoint, _ end: CGPoint) -> some View {
        Each(extras?.ghosts ?? []) { _, ghost in
            let points = curve(past(ghost.points.map { WidgetPoint(t: $0.t, u: $0.used) }))
            if let last = points.last {
                Path { Self.smooth(points, &$0) }.stroke(p.ink(0.45), 1.35, round: true)
                Circle().fill(p.ink(0.62)).square(4.4).position(last)
                Text(ghost.label).set(9, .semibold, p.ink(0.66)).fixedSize()
                    .position(ghostLabel(last, width: CGFloat(ghost.label.count) * 5.2, lead: now, leadEnd: end))
            }
        }
    }

    /// Right of now when there's room, level with the line's end, or above or below it when the
    /// lead's dot or projection is in the way.
    private func ghostLabel(_ end: CGPoint, width w: CGFloat, lead: CGPoint, leadEnd: CGPoint) -> CGPoint {
        let right = end.x + 10 + w <= width
        let x = right ? end.x + 10 + w / 2 : max(end.x - 10 - w / 2, w / 2)
        func clear(_ y: CGFloat) -> Bool {
            let box = CGRect(x - w / 2 - 2, y - 7, w + 4, 14)
            return !box.insetBy(dx: -6, dy: -5).contains(lead)
                // Where the NOW chip usually sits, over the dot.
                && !(nowChip && box.intersects(CGRect(lead.x - 13, lead.y - 22, 26, 12)))
                && !(right && (0...24).contains { i in
                    let k = CGFloat(i) / 24
                    return box.contains(CGPoint(lead.x + (leadEnd.x - lead.x) * k, lead.y + (leadEnd.y - lead.y) * k))
                })
        }
        let nudges: [CGFloat] = end.y <= lead.y ? [0, -8, -14, -20, -26, 10] : [0, 9, 15, 21, -10]
        let ys = nudges.map { end.y + $0 }.filter { $0 > 5 && $0 < bottom - 5 }
        return CGPoint(x, ys.first(where: clear) ?? ys.first ?? end.y)
    }

    // MARK: Runs

    private func past(_ points: [WidgetPoint]) -> [WidgetPoint] { points.filter { $0.t >= 0 && $0.t <= chart.nowT + 0.01 } }

    /// Where `points` go: no two closer than a 56th of the window, the last always kept.
    private func curve(_ points: [WidgetPoint]) -> [CGPoint] {
        var kept: [WidgetPoint] = []
        for (i, p) in points.enumerated() where i == points.count - 1 || kept.last.map({ p.t - $0.t >= chart.hours / 56 }) ?? true { kept.append(p) }
        return kept.map { CGPoint(x($0.t), y(1 - $0.u)) }
    }

    /// History split into runs at resets and at sleep gaps, in view coordinates; at least one, ending now.
    private var runs: [[CGPoint]] {
        let points = past(chart.points), now = CGPoint(x(chart.nowT), y(points.last.map { 1 - $0.u } ?? chart.endRemaining))
        var split: [[WidgetPoint]] = []
        for p in points {
            if let last = split.last?.last, p.refill != true, p.t - last.t <= min(2.0, chart.hours / 6) || abs(p.u - last.u) < 0.005 {
                split[split.count - 1].append(p)
            } else {
                split.append([p])
            }
        }
        var runs = split.isEmpty ? [[CGPoint(0, top), now]] : split.map(curve)
        if let last = runs.last?.last, abs(last.x - now.x) > 0.5 { runs[runs.count - 1].append(now) }
        return runs
    }

    /// The straight lines between runs: up where a limit was refilled, else level or down over a gap.
    private func joins(_ runs: [[CGPoint]], refills: Bool) -> Path {
        zip(runs, runs.dropFirst()).reduce(into: Path()) { path, pair in
            let a = pair.0[pair.0.count - 1], b = pair.1[0]
            if (b.y < a.y - 1) == refills { path.addPath(Path([a, b])) }
        }
    }

    /// Catmull-Rom smoothing to cubic Béziers, `joined` to the current subpath by a straight line.
    private static func smooth(_ pts: [CGPoint], _ path: inout Path, joined: Bool = false) {
        if joined, !path.isEmpty { path.addLine(to: pts[0]) } else { path.move(to: pts[0]) }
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
    private func chip(_ now: CGPoint, _ run: [CGPoint]) -> some View {
        let diving = run.last { $0.x < now.x - 10 }.map { $0.y < now.y - 6 } ?? false, above = now.y - 20 > 0 && !diving
        return Text("NOW").tracking(0.7).set(7, .heavy, line)
            .frame(width: 26, height: 12)
            .background(Capsule().fill(p.cardSolid.opacity(0.85)))
            .plate(Capsule(), line.opacity(0.16), edge: line.opacity(0.4), width: 0.6)
            .position(above ? CGPoint(min(max(now.x, 14), width - 14), now.y - 16) : CGPoint(max(now.x - 20, 14), min(now.y + 14, bottom - 7)))
    }

    // MARK: Axis

    private typealias Label = (t: Double, text: String, current: Bool)

    private func axisLabels(_ labels: [Label]) -> some View {
        // A label that would touch the one before it is dropped (the current one wins), so a short
        // first day doesn't run into the next.
        let placed = labels.reduce(into: [(label: Label, x: CGFloat)]()) { out, l in
            let x = min(max(x(l.t), 14), width - 14), room = CGFloat(l.text.count) * 5.6 + (l.current ? 10 : 0)
            if let last = out.last, x - last.x < (room + CGFloat(last.label.text.count) * 5.6) / 2 + 4 {
                guard l.current else { return }
                out.removeLast()
            }
            out.append((l, x))
        }
        return Each(placed) { _, l in
            let current = l.label.current
            Text(l.label.text).tracking(0.5).set(7.5, current ? .heavy : .semibold, current ? p.ink : p.chartLabel)
                .fixedSize()
                .inset(current ? 5 : 0, current ? 1.5 : 0)
                .plate(Capsule(), current ? p.chartPill : .clear)
                .position(x: l.x, y: foot + Self.labelBand / 2 + 1)
        }
    }

    /// Hour lines every 4 hours for a day-long trail (every hour for 5), day lines for a week,
    /// week lines for a month.
    private var axis: (lines: [Double], labels: [Label]) {
        let calendar = Calendar.current, start = chart.start
        func date(_ h: Double) -> Date { start.addingTimeInterval(h * 3600) }
        func hour(_ d: Date) -> Double { d.timeIntervalSince(start) / 3600 }
        func text(_ h: Double, _ format: Date.FormatStyle) -> String { date(h).formatted(format).uppercased() }
        if hours <= 30 {
            let step: Double = hours <= 12 ? 1 : 4, first = hour(calendar.dateInterval(of: .hour, for: start)?.end ?? start)
            let past = Double(calendar.component(.hour, from: date(first))).truncatingRemainder(dividingBy: step)
            let lines = stride(from: first + (step - past).truncatingRemainder(dividingBy: step), to: hours - 0.4, by: step).filter { $0 > 0.4 }
            return (lines, lines.map { ($0, text($0, .dateTime.hour()), false) })
        }
        let monthly = hours > 240, end = date(hours)
        let midnight = calendar.nextDate(after: start, matching: DateComponents(hour: 0, minute: 0), matchingPolicy: .nextTime)
        let lines = sequence(first: midnight ?? end) { calendar.date(byAdding: .day, value: monthly ? 7 : 1, to: $0) }
            .prefix { $0 < end }.map(hour).filter { $0 > 0.01 }
        let bounds = [0] + lines + [hours]
        return (lines, zip(bounds, bounds.dropFirst()).filter { $1 - $0 >= (monthly ? 72 : 12) }.map { from, to in
            let name = text(from + 0.5, monthly ? .dateTime.month(.abbreviated).day() : .dateTime.weekday(.abbreviated))
            return ((from + to) / 2, name.replacingOccurrences(of: ".", with: ""), chart.nowT >= from && chart.nowT < to)
        })
    }
}
