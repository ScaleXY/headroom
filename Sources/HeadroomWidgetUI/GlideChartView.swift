import HeadroomKit
import SwiftUI

/// The Limits card's glide graph: headroom over time, the dotted projection from now, the on-track
/// diagonal and the time axis. For the 5-hour session it is the last day's trail of dips and refills.
/// With `lane`, it leaves a band under the plot for a lane drawn on the same time axis (the phone's
/// Limits card draws its 5-hour sessions or each day's use there): the day lines run on through it
/// and the labels move under it.
public struct GlideChartView: View {
    public var chart: WidgetChart
    public var tone: Tone
    /// Draws the NOW chip next to the dot.
    public var nowChip = true
    public var labels = true
    /// Reserves the lane band (`laneGap` + `laneHeight`) between the plot and the labels.
    public var lane = false
    /// The Limits card's extras: other limits' lines, renewals partway through, and the ink line.
    public var extras: Extras?
    @Environment(\.colorScheme) private var scheme

    public struct Extras {
        public struct Ghost {
            public var points: [WidgetPoint]
            public var label: String
            public init(points: [WidgetPoint], label: String) { self.points = points; self.label = label }
        }
        public var ghosts: [Ghost]
        public var ticks: [(t: Double, label: String)]
        /// "runs out today 8:31 PM", beside the × where the projection reaches zero.
        public var endLabel: String?

        public init(ghosts: [Ghost] = [], ticks: [(t: Double, label: String)] = [], endLabel: String? = nil) {
            self.ghosts = ghosts; self.ticks = ticks; self.endLabel = endLabel
        }
    }

    /// Room over the plot for the names of renewals partway through.
    private var topInset: CGFloat { extras?.ticks.isEmpty == false ? 14 : 6 }

    public static let labelBand: CGFloat = 14
    /// Space between the plot's baseline and the lane's top, and the lane's height.
    public static let laneGap: CGFloat = 16, laneHeight: CGFloat = 30
    static var laneBand: CGFloat { laneGap + laneHeight }

    /// The plot's baseline (remaining 0) in a view `height` tall; the lane's top is `laneGap` below it.
    public static func plotBottom(height: CGFloat, labels: Bool = true, lane: Bool = false) -> CGFloat {
        height - (labels ? labelBand : 2) - (lane ? laneBand : 0)
    }

    /// The view's height for a plot `plotHeight` tall (from its top inset to its baseline).
    public static func height(plot plotHeight: CGFloat, labels: Bool = true, lane: Bool = false) -> CGFloat {
        plotHeight + 6 + (labels ? labelBand : 2) + (lane ? laneBand : 0)
    }

    public var body: some View {
        GeometryReader { g in
            content(size: g.size)
        }
    }

    private struct Frame {
        var W: CGFloat, top: CGFloat, bot: CGFloat, hours: Double
        func X(_ h: Double) -> CGFloat { CGFloat(h / hours) * W }
        func Y(_ remaining: Double) -> CGFloat { top + CGFloat(1 - remaining) * (bot - top) }
    }

    @ViewBuilder
    private func content(size: CGSize) -> some View {
        let p = Palette(scheme)
        let f = Frame(W: size.width, top: topInset, bot: Self.plotBottom(height: size.height, labels: labels, lane: lane), hours: max(chart.hours, 1))
        let axis = Self.axis(chart)
        let runs = self.runs(f)
        // On the Limits card the reservoir carries the state's color; the line is plain ink.
        let line = extras == nil ? tone.text : p.ink
        let ahead = extras != nil && chart.runsOut ? p.rose : line
        let nowPt = runs.last?.last ?? CGPoint(x: f.X(chart.nowT), y: f.Y(1))
        let endPt = CGPoint(x: f.X(min(max(chart.endT, chart.nowT), chart.hours)), y: f.Y(max(0, chart.endRemaining)))

        ZStack(alignment: .topLeading) {
            // Grid: a baseline and the axis lines.
            Path { path in
                path.move(to: CGPoint(x: 0, y: f.Y(0))); path.addLine(to: CGPoint(x: f.W, y: f.Y(0)))
                for b in axis.lines { path.move(to: CGPoint(x: f.X(b), y: f.top)); path.addLine(to: CGPoint(x: f.X(b), y: f.bot)) }
                // Day lines run on through the lane.
                if lane {
                    for b in axis.lines {
                        path.move(to: CGPoint(x: f.X(b), y: f.bot + Self.laneGap - 2)); path.addLine(to: CGPoint(x: f.X(b), y: f.bot + Self.laneBand))
                    }
                }
            }
            .stroke(p.chartGrid, lineWidth: 1)

            if labels { axisLabels(axis, f, p) }

            if let from = chart.evenFrom {
                Path { path in path.move(to: CGPoint(x: f.X(from), y: f.Y(1))); path.addLine(to: CGPoint(x: f.W, y: f.Y(0))) }
                    .stroke(p.chartDash, style: StrokeStyle(lineWidth: 1, dash: [3, 4]))
            }

            if let extras { ticks(extras, f, p) }

            // Area under the whole history, then the line.
            Path { path in
                for run in runs { Self.appendSmooth(run, to: &path) }
                path.addLine(to: CGPoint(x: nowPt.x, y: f.Y(0)))
                path.addLine(to: CGPoint(x: runs.first?.first?.x ?? 0, y: f.Y(0)))
                path.closeSubpath()
            }
            .fill(LinearGradient(stops: [.init(color: line.opacity(extras == nil ? 0.30 : 0.14), location: 0), .init(color: line.opacity(extras == nil ? 0.07 : 0.04), location: 0.75),
                                         .init(color: line.opacity(0), location: 1)], startPoint: UnitPoint(x: 0, y: f.top / size.height),
                                 endPoint: UnitPoint(x: 0, y: f.bot / size.height)))

            Path { path in path.move(to: CGPoint(x: nowPt.x, y: nowPt.y)); path.addLine(to: CGPoint(x: nowPt.x, y: f.Y(0))) }
                .stroke(line.opacity(0.45), style: StrokeStyle(lineWidth: 1, dash: [2, 3]))

            if let extras { ghosts(extras, nowPt: nowPt, endPt: endPt, f, p) }

            Path { path in for run in runs { var sub = Path(); Self.appendSmooth(run, to: &sub); path.addPath(sub) } }
                .stroke(line, style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                .shadow(color: extras == nil ? tone.glow : .clear, radius: 3)
                .widgetAccentable()

            // Resets step straight up; sleep gaps where usage moved are dotted.
            Path { path in
                for (a, b, refill) in joins(runs) where refill { path.move(to: a); path.addLine(to: b) }
            }
            .stroke(line.opacity(0.7), style: StrokeStyle(lineWidth: 1.3, lineCap: .round))
            Path { path in
                for (a, b, refill) in joins(runs) where !refill { path.move(to: a); path.addLine(to: b) }
            }
            .stroke(line.opacity(0.85), style: StrokeStyle(lineWidth: 2, lineCap: .round, dash: [0.1, 4.4]))

            // Projection.
            Path { path in path.move(to: nowPt); path.addLine(to: endPt) }
                .stroke(ahead.opacity(0.85), style: StrokeStyle(lineWidth: 2, lineCap: .round, dash: [0.1, 4.4]))
            if let extras, chart.runsOut {
                let at = CGPoint(x: min(endPt.x, f.W - 4), y: endPt.y)
                Path { path in
                    path.move(to: CGPoint(x: at.x - 3.2, y: at.y - 3.2)); path.addLine(to: CGPoint(x: at.x + 3.2, y: at.y + 3.2))
                    path.move(to: CGPoint(x: at.x + 3.2, y: at.y - 3.2)); path.addLine(to: CGPoint(x: at.x - 3.2, y: at.y + 3.2))
                }
                .stroke(p.rose, style: StrokeStyle(lineWidth: 1.6, lineCap: .round))
                if let label = extras.endLabel {
                    // Past the ×, or before now when there's no room there.
                    let width = CGFloat(label.count) * 5.4
                    let x = at.x + 10 + width <= f.W ? at.x + 10 : max(0, min(nowPt.x, at.x) - 10 - width)
                    Text(label).font(.system(size: 9.5, weight: .semibold)).foregroundStyle(p.rose).fixedSize()
                        .frame(width: width, alignment: at.x + 10 + width <= f.W ? .leading : .trailing)
                        .position(x: x + width / 2, y: f.bot - 8)
                }
            } else if chart.runsOut {
                Circle().fill(p.rose.opacity(0.18)).frame(width: 18, height: 18).position(x: min(endPt.x, f.W - 7), y: endPt.y - 3)
                WarningGlyph(fill: p.rose, ink: p.cardSolid, size: 13).position(x: min(endPt.x, f.W - 7), y: endPt.y - 5)
            } else {
                Circle().fill(p.cardSolid).overlay(Circle().stroke(line, lineWidth: 1.6)).frame(width: 6, height: 6)
                    .position(x: min(endPt.x, f.W - 3.5), y: endPt.y)
                if let label = extras?.endLabel {
                    // "11% renews unused": under the end point, or over the line when the axis is too close.
                    let width = CGFloat(label.count) * 5.5
                    let left = max(nowPt.x, f.W - width - 4)
                    let lineTop = left < nowPt.x + 12 || endPt.x <= nowPt.x ? nowPt.y - 5 : nowPt.y + (endPt.y - nowPt.y) * (left - nowPt.x) / (endPt.x - nowPt.x)
                    Text(label).font(.system(size: 9.5, weight: .semibold)).foregroundStyle(p.ink).fixedSize().frame(width: width, alignment: .trailing)
                        .position(x: f.W - width / 2, y: endPt.y + 18 > f.bot ? max(f.top + 6, lineTop - 10) : endPt.y + 13)
                }
            }

            // Now.
            Circle().fill(line.opacity(0.22)).frame(width: 16, height: 16).position(nowPt)
            Circle().fill(line).overlay(Circle().stroke(p.cardSolid, lineWidth: 2)).frame(width: 8, height: 8).position(nowPt)
            if nowChip { chip(nowPt: nowPt, runs: runs, f: f, p: p) }
        }
    }

    // MARK: Extras

    @ViewBuilder
    private func ticks(_ extras: Extras, _ f: Frame, _ p: Palette) -> some View {
        let shown = extras.ticks.filter { $0.t > 0 && $0.t < f.hours }
        let foot = f.bot + (lane ? Self.laneBand : 0)
        ForEach(shown.indices, id: \.self) { i in
            let x = f.X(shown[i].t)
            Path { path in path.move(to: CGPoint(x: x, y: f.top)); path.addLine(to: CGPoint(x: x, y: foot)) }
                .stroke(p.ink.opacity(0.34), style: StrokeStyle(lineWidth: 1, dash: [1, 3]))
            Path { path in
                path.move(to: CGPoint(x: x, y: foot + 1)); path.addLine(to: CGPoint(x: x + 3.4, y: foot + 5.4))
                path.addLine(to: CGPoint(x: x - 3.4, y: foot + 5.4)); path.closeSubpath()
            }
            .fill(p.ink.opacity(0.55))
            let half = CGFloat(shown[i].label.count) * 2.95
            Text(shown[i].label).font(.system(size: 8, weight: .bold)).tracking(0.5).foregroundStyle(p.ink.opacity(0.6)).fixedSize()
                .position(x: min(max(x, half), f.W - half), y: f.top - 8)
        }
    }

    /// The other limits' lines, thin and quiet, each named at its end.
    @ViewBuilder
    private func ghosts(_ extras: Extras, nowPt: CGPoint, endPt: CGPoint, _ f: Frame, _ p: Palette) -> some View {
        ForEach(extras.ghosts.indices, id: \.self) { i in
            let g = extras.ghosts[i]
            let pts = Self.decimate(g.points.filter { $0.t >= 0 && $0.t <= chart.nowT + 0.01 }, step: chart.hours / 56).map { CGPoint(x: f.X($0.t), y: f.Y(1 - $0.u)) }
            if let end = pts.last {
                Path { path in Self.appendSmooth(pts, to: &path) }
                    .stroke(p.ink.opacity(0.45), style: StrokeStyle(lineWidth: 1.35, lineCap: .round, lineJoin: .round))
                Circle().fill(p.ink.opacity(0.62)).frame(width: 4.4, height: 4.4).position(end)
                let w = CGFloat(g.label.count) * 5.2
                Text(g.label).font(.system(size: 9, weight: .semibold)).foregroundStyle(p.ink.opacity(0.66)).fixedSize()
                    .position(ghostLabel(end: end, width: w, lead: nowPt, leadEnd: endPt, f: f))
            }
        }
    }

    /// Right of now when there's room, level with the line's end, or above or below it when the
    /// lead's dot or projection is in the way.
    private func ghostLabel(end: CGPoint, width w: CGFloat, lead: CGPoint, leadEnd: CGPoint, f: Frame) -> CGPoint {
        let right = end.x + 10 + w <= f.W
        let x = right ? end.x + 10 + w / 2 : max(end.x - 10 - w / 2, w / 2)
        func hits(_ y: CGFloat) -> Bool {
            let box = CGRect(x: x - w / 2 - 2, y: y - 7, width: w + 4, height: 14)
            if box.insetBy(dx: -6, dy: -5).contains(lead) { return true }
            // Where the NOW chip usually sits, over the dot.
            if nowChip, box.intersects(CGRect(x: lead.x - 13, y: lead.y - 22, width: 26, height: 12)) { return true }
            guard right else { return false }
            return (0...24).contains { i in
                let k = CGFloat(i) / 24
                return box.contains(CGPoint(x: lead.x + (leadEnd.x - lead.x) * k, y: lead.y + (leadEnd.y - lead.y) * k))
            }
        }
        let nudges: [CGFloat] = end.y <= lead.y ? [0, -8, -14, -20, -26, 10] : [0, 9, 15, 21, -10]
        let ys = nudges.map { end.y + $0 }.filter { $0 > 5 && $0 < f.bot - 5 }
        return CGPoint(x: x, y: ys.first { !hits($0) } ?? ys.first ?? end.y)
    }

    // MARK: Runs

    /// History split into runs at resets and at sleep gaps, in view coordinates.
    private func runs(_ f: Frame) -> [[CGPoint]] {
        let pts = chart.points.filter { $0.t >= 0 && $0.t <= chart.nowT + 0.01 }
        var out: [[WidgetPoint]] = []
        for pt in pts {
            if let last = out.last?.last, pt.refill != true,
               pt.t - last.t <= min(2.0, chart.hours / 6) || abs(pt.u - last.u) < 0.005 {
                out[out.count - 1].append(pt)
            } else {
                out.append([pt])
            }
        }
        var runs = out.map { run in Self.decimate(run, step: chart.hours / 56).map { CGPoint(x: f.X($0.t), y: f.Y(1 - $0.u)) } }
        let nowUsed = pts.last?.u ?? (1 - chart.endRemaining)
        let now = CGPoint(x: f.X(chart.nowT), y: f.Y(1 - nowUsed))
        if runs.isEmpty { runs = [[CGPoint(x: 0, y: f.Y(1)), now]] }
        if let l = runs.last?.last, abs(l.x - now.x) > 0.5 { runs[runs.count - 1].append(now) }
        return runs
    }

    private func joins(_ runs: [[CGPoint]]) -> [(CGPoint, CGPoint, Bool)] {
        runs.indices.dropFirst().compactMap { i in
            guard let a = runs[i - 1].last, let b = runs[i].first else { return nil }
            return (a, b, b.y < a.y - 1)
        }
    }

    private static func decimate(_ pts: [WidgetPoint], step: Double) -> [WidgetPoint] {
        guard pts.count > 2 else { return pts }
        var out = [pts[0]]
        for p in pts.dropFirst().dropLast() where p.t - out[out.count - 1].t >= step { out.append(p) }
        out.append(pts[pts.count - 1])
        return out
    }

    /// Catmull-Rom smoothing to cubic Béziers, joined to the current subpath by a straight line.
    public static func appendSmooth(_ pts: [CGPoint], to p: inout Path) {
        guard let first = pts.first else { return }
        if p.isEmpty { p.move(to: first) } else { p.addLine(to: first) }
        guard pts.count > 1 else { return }
        for i in 0..<(pts.count - 1) {
            let p0 = i > 0 ? pts[i - 1] : pts[i], p1 = pts[i], p2 = pts[i + 1]
            let p3 = i + 2 < pts.count ? pts[i + 2] : p2
            p.addCurve(to: p2, control1: CGPoint(x: p1.x + (p2.x - p0.x) / 6, y: p1.y + (p2.y - p0.y) / 6),
                       control2: CGPoint(x: p2.x - (p3.x - p1.x) / 6, y: p2.y - (p3.y - p1.y) / 6))
        }
    }

    // MARK: Chip

    /// Above the dot unless the line dives in from above; then down and to the left.
    @ViewBuilder
    private func chip(nowPt: CGPoint, runs: [[CGPoint]], f: Frame, p: Palette) -> some View {
        let w: CGFloat = 26, h: CGFloat = 12
        let line = extras == nil ? tone.text : p.ink
        let before = runs.last?.last(where: { $0.x < nowPt.x - 10 })
        let diving = before.map { $0.y < nowPt.y - 6 } ?? false
        let above = nowPt.y - 20 > 0 && !diving
        let x = above ? min(max(nowPt.x, w / 2 + 1), f.W - w / 2 - 1) : max(nowPt.x - w / 2 - 7, w / 2 + 1)
        let y = above ? nowPt.y - 16 : min(nowPt.y + 14, f.bot - h / 2 - 1)
        Text("NOW")
            .font(.system(size: 7, weight: .heavy)).tracking(0.7)
            .foregroundStyle(line)
            .frame(width: w, height: h)
            .background(Capsule().fill(p.cardSolid.opacity(0.85)))
            .background(Capsule().fill(line.opacity(0.16)))
            .overlay(Capsule().strokeBorder(line.opacity(0.4), lineWidth: 0.6))
            .position(x: x, y: y)
    }

    // MARK: Axis

    public struct Axis {
        public var lines: [Double]
        public var labels: [(t: Double, text: String, current: Bool)]

        public init(lines: [Double], labels: [(t: Double, text: String, current: Bool)]) {
            self.lines = lines
            self.labels = labels
        }
    }

    @ViewBuilder
    private func axisLabels(_ axis: Axis, _ f: Frame, _ p: Palette) -> some View {
        // A label that would touch the one before it is dropped (the current one wins), so a short
        // first day doesn't run into the next.
        let placed = axis.labels.reduce(into: [(t: Double, text: String, current: Bool, x: CGFloat)]()) { out, l in
            let x = min(max(f.X(l.t), 14), f.W - 14)
            let width = CGFloat(l.text.count) * 5.6 + (l.current ? 10 : 0)
            if let last = out.last, x - last.x < (width + CGFloat(last.text.count) * 5.6) / 2 + 4 {
                if l.current { out[out.count - 1] = (l.t, l.text, l.current, x) }
                return
            }
            out.append((l.t, l.text, l.current, x))
        }
        ForEach(placed.indices, id: \.self) { i in
            let l = placed[i]
            let x = l.x
            Text(l.text)
                .font(.system(size: 7.5, weight: l.current ? .heavy : .semibold)).tracking(0.5)
                .foregroundStyle(l.current ? p.ink : p.chartLabel)
                .fixedSize()
                .padding(.horizontal, l.current ? 5 : 0).padding(.vertical, l.current ? 1.5 : 0)
                .background(Capsule().fill(l.current ? p.chartPill : .clear))
                .position(x: min(max(x, 14), f.W - 14), y: f.bot + (lane ? Self.laneBand : 0) + Self.labelBand / 2 + 1)
        }
    }

    nonisolated(unsafe) private static var formatters: [String: DateFormatter] = [:]
    private static let formatterLock = NSLock()

    /// A formatter for the template, made once. A formatter takes the locale, time zone and calendar
    /// current when it is made, so those are part of the key and a change of any of them makes a new
    /// one. So is the 12- or 24-hour choice in System Settings, which the locale's identifier leaves out.
    private static func formatter(_ template: String) -> DateFormatter {
        let locale = Locale.current
        let key = [template, locale.identifier, "\(locale.hourCycle)", TimeZone.current.identifier, "\(Calendar.current.identifier)"].joined(separator: "|")
        formatterLock.lock()
        defer { formatterLock.unlock() }
        if let f = formatters[key] { return f }
        let f = DateFormatter()
        f.setLocalizedDateFormatFromTemplate(template)
        formatters[key] = f
        return f
    }

    /// Hour lines every 4 hours for a day-long trail (every hour for 5), day lines for a week.
    public static func axis(_ c: WidgetChart, calendar: Calendar = .current) -> Axis {
        let hours = max(c.hours, 1)
        var lines: [Double] = []
        var labels: [(Double, String, Bool)] = []
        if hours <= 30 {
            let step: Double = hours <= 12 ? 1 : 4
            var h = (calendar.dateInterval(of: .hour, for: c.start)?.end ?? c.start).timeIntervalSince(c.start) / 3600
            if step > 1 {
                let hour = Double(calendar.component(.hour, from: c.start.addingTimeInterval(h * 3600)))
                h += (step - hour.truncatingRemainder(dividingBy: step)).truncatingRemainder(dividingBy: step)
            }
            let f = formatter("j")
            while h < hours - 0.01 {
                if h > 0.4, h < hours - 0.4 {
                    lines.append(h)
                    labels.append((h, f.string(from: c.start.addingTimeInterval(h * 3600)).uppercased(), false))
                }
                h += step
            }
        } else {
            let f = formatter(hours > 240 ? "MMMd" : "EEE")
            var bounds: [Double] = [0]
            if var d = calendar.nextDate(after: c.start, matching: DateComponents(hour: 0, minute: 0), matchingPolicy: .nextTime) {
                while true {
                    let h = d.timeIntervalSince(c.start) / 3600
                    if h >= hours { break }
                    if h > 0.01 { bounds.append(h); lines.append(h) }
                    guard let next = calendar.date(byAdding: .day, value: hours > 240 ? 7 : 1, to: d) else { break }
                    d = next
                }
            }
            bounds.append(hours)
            for i in 0..<(bounds.count - 1) where bounds[i + 1] - bounds[i] >= (hours > 240 ? 72 : 12) {
                let mid = (bounds[i] + bounds[i + 1]) / 2
                let current = c.nowT >= bounds[i] && c.nowT < bounds[i + 1]
                let text = f.string(from: c.start.addingTimeInterval((bounds[i] + 0.5) * 3600)).uppercased().replacingOccurrences(of: ".", with: "")
                labels.append((mid, text, current))
            }
        }
        return Axis(lines: lines, labels: labels.map { (t: $0.0, text: $0.1, current: $0.2) })
    }

    public init(chart: WidgetChart, tone: Tone, nowChip: Bool = true, labels: Bool = true, lane: Bool = false, extras: Extras? = nil) {
        self.extras = extras
        self.chart = chart
        self.tone = tone
        self.nowChip = nowChip
        self.labels = labels
        self.lane = lane
    }
}
