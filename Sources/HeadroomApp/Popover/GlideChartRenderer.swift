import AppKit
import HeadroomKit

/// The weekly glide path (PLAN §3.4): remaining allowance over the window, drawn in the
/// mockup's 300×124 coordinate space and scaled to the card width. On the Limits card a lane
/// runs underneath on the same time axis (5-hour sessions, or each day's use), which makes the
/// space 300×172; the day labels move under the lane.
@MainActor
enum GlideChartRenderer {
    /// The week plot's top and baseline, and the lane's, in view-box units.
    static let plot: (top: CGFloat, bottom: CGFloat) = (12, 102), lane: (top: CGFloat, bottom: CGFloat) = (120, 150)

    static func viewBoxHeight(lane: Bool) -> CGFloat { (lane ? self.lane : plot).bottom + 22 }

    static func height(width: CGFloat, lane: Bool = false) -> CGFloat { viewBoxHeight(lane: lane) * width / 300 }

    /// Neutral bars: ink at 34% (26% on light, where ink is darker).
    static func laneBar(_ theme: Theme) -> NSColor { theme.ink.fade(theme.isDark ? 0.34 : 0.26) }
    /// The running session's outline below the warning level.
    static func laneBarStrong(_ theme: Theme) -> NSColor { theme.ink.fade(theme.isDark ? 0.62 : 0.55) }

    /// A bar with rounded top corners.
    static func topRounded(_ b: CGRect, _ radius: CGFloat) -> CGPath {
        let p = CGMutablePath(), r = min(radius, b.width / 2, b.height)
        guard b.height > 0.2, b.width > 0 else { return p }
        p.move(to: CGPoint(x: b.minX, y: b.maxY))
        p.addLine(to: CGPoint(x: b.minX, y: b.minY + r))
        p.addQuadCurve(to: CGPoint(x: b.minX + r, y: b.minY), control: b.origin)
        p.addLine(to: CGPoint(x: b.maxX - r, y: b.minY))
        p.addQuadCurve(to: CGPoint(x: b.maxX, y: b.minY + r), control: CGPoint(x: b.maxX, y: b.minY))
        p.addLine(to: CGPoint(x: b.maxX, y: b.maxY))
        p.closeSubpath()
        return p
    }
}

extension Canvas {
    /// `g`'s chart at the cursor, `inset` from the sides.
    func glide(_ g: GlideModel, lane: LimitsLaneModel? = nil, inset: CGFloat = 0, calendar: Calendar = Display.calendar, locale: Locale = Display.locale) {
        let at = CGPoint(x: x + inset, y: y), width = w - inset * 2
        if let ctx {
            let chart = GlideChart(g: g, lane: lane, t: t, ctx: ctx, calendar: calendar, locale: locale) { [out] r, tip in
                let k = width / 300
                out?.add(CGRect(at.x + r.minX * k, at.y + r.minY * k, r.width * k, r.height * k), tooltip: tip)
            }
            ctx.viewBox(at: at, scale: width / 300, chart.draw)
        }
        y += GlideChartRenderer.height(width: width, lane: lane != nil)
    }
}

/// One chart being drawn, in view-box units.
@MainActor
private struct GlideChart: Painter {
    let g: GlideModel, lane: LimitsLaneModel?
    let t: Theme, ctx: CGContext
    let calendar: Calendar, locale: Locale
    let region: (CGRect, String) -> Void

    private let width: CGFloat = 300, top = GlideChartRenderer.plot.top, bottom = GlideChartRenderer.plot.bottom
    private let laneTop = GlideChartRenderer.lane.top, laneBottom = GlideChartRenderer.lane.bottom
    private var foot: CGFloat { GlideChartRenderer.viewBoxHeight(lane: lane != nil) }
    private var hours: Double { max(g.hours, 1) }
    /// On the Limits card the reservoir carries the state's color; the line is plain ink.
    private var color: NSColor {
        g.neutral ? t.ink : g.brandLine.map { t.isDark ? Brand.of($0).light : Brand.of($0).base } ?? t.pacing(g.state).text
    }
    private var end: (t: Double, remaining: Double) { (min(max(g.projectionEnd.t, g.nowT), hours), max(0, g.projectionEnd.remaining)) }

    private func X(_ t: Double) -> CGFloat { t / hours * width }
    private func Y(_ remaining: Double) -> CGFloat { top + (1 - remaining) * (bottom - top) }
    private func at(_ t: Double, _ remaining: Double) -> CGPoint { CGPoint(x: X(t), y: Y(remaining)) }

    private func rule(_ a: CGPoint, _ b: CGPoint, _ color: NSColor, _ width: CGFloat = 1, dash: [CGFloat]? = nil, cap: CGLineCap = .butt, alpha: CGFloat = 1) {
        ctx.withAlpha(alpha) { ctx.stroke(line(a.x, a.y, b.x, b.y), color, width: width, dash: dash, cap: cap) }
    }

    private func upright(_ x: CGFloat, _ from: CGFloat, _ to: CGFloat, _ color: NSColor, _ width: CGFloat = 1, dash: [CGFloat]? = nil) {
        rule(CGPoint(x: x, y: from), CGPoint(x: x, y: to), color, width, dash: dash)
    }

    private func level(_ y: CGFloat, _ from: CGFloat, _ to: CGFloat, _ color: NSColor, _ width: CGFloat = 1, dash: [CGFloat]? = nil, alpha: CGFloat = 1) {
        rule(CGPoint(x: from, y: y), CGPoint(x: to, y: y), color, width, dash: dash, alpha: alpha)
    }

    /// A stretch nothing was measured on: a gap, or what's ahead.
    private func dotted(_ a: CGPoint, _ b: CGPoint, _ color: NSColor) { rule(a, b, color, 2, dash: [0.1, 4.4], cap: .round, alpha: 0.85) }

    /// The small rose × over a session that hit the limit, and where the week runs out.
    private func limitCross(_ x: CGFloat, _ y: CGFloat, _ size: CGFloat = 2.4) {
        ctx.stroke(cross(CGPoint(x: x, y: y), size), t.rose, width: 1.5, cap: .round)
    }

    private func warning(_ center: CGPoint, halo: CGFloat, in rect: CGRect) {
        ctx.fill(circle(center, halo), t.rose.fade(0.18))
        Glyph.warning(in: rect, fill: t.rose, ink: t.cardSolid, ctx: ctx)
    }

    /// `text` from `x` over an outline in the card's color that keeps it clear of the lines.
    private func outlined(_ text: Text, x: CGFloat, baseline: CGFloat) {
        let outline = NSMutableAttributedString(attributedString: text.string)
        outline.addAttributes([.strokeColor: t.cardSolid, .strokeWidth: 3 / text.font.pointSize * 100, .foregroundColor: t.cardSolid],
                              range: NSRange(location: 0, length: outline.length))
        ctx.draw(CTLineCreateWithAttributedString(outline), x: x, baseline: baseline)
        draw(text, x: x, baseline: baseline)
    }

    /// How much of the line from `a` to `b` runs through `box`, in points (or `steps` of it).
    private func crossing(_ box: CGRect, _ a: CGPoint, _ b: CGPoint, steps: Int? = nil) -> Int {
        let n = steps ?? max(1, Int(hypot(b.x - a.x, b.y - a.y)))
        return (0...n).count { box.contains(CGPoint(x: a.x + (b.x - a.x) * CGFloat($0) / CGFloat(n), y: a.y + (b.y - a.y) * CGFloat($0) / CGFloat(n))) }
    }

    /// The first spot nothing crosses, or the least crowded one.
    private func clearest(_ spots: [CGRect], _ clashes: (CGRect) -> Int) -> CGRect? { zip(spots, spots.map(clashes)).min { $0.1 < $1.1 }?.0 }

    func draw() {
        axis()
        // Even pace diagonal (the week's glide; the session trail goes without).
        if let from = g.evenPaceFrom { rule(at(from, 1), at(hours, 0), t.chartDash, dash: [3, 4]) }
        renewals()
        let (runs, now) = history()
        let ghosts = ghostLines()
        // A run that never moves (a reset straight into a gap) would draw as a lone dot.
        for run in runs where run.points.contains(where: { $0 != run.points[0] }) {
            let path = smoothPath(run.points)
            ctx.withAlpha(g.neutral ? 0.3 : 0.55) {
                ctx.setShadow(offset: .zero, blur: 5.2, color: color.cgColor)
                ctx.stroke(path, color, width: 4, cap: .round, join: .round)
            }
            ctx.stroke(path, color, width: 2.1, cap: .round, join: .round)
        }
        // A reset refills the headroom: a straight step up. The other gaps are dotted.
        for refill in [true, false] {
            for (before, run) in zip(runs, runs.dropFirst()) where run.refill == refill {
                let a = before.points[before.points.count - 1], b = run.points[0]
                if refill { rule(a, b, color, 1.4, cap: .round, alpha: 0.7) } else { dotted(a, b, color) }
            }
        }
        let recent = runs[runs.count - 1].points, label = projection(from: now, line: recent)
        // The lane underneath, and now running on through it.
        if let lane {
            level(laneBottom, 0, width, t.chartGrid, 1.2)
            if lane.kind == .sessions { sessions(lane, now: now.x) } else { days(lane.days) }
            upright(now.x, bottom, laneBottom, t.chartDash, 0.8, dash: [1.5, 2.5])
        }
        ctx.fill(circle(now, 8), color.fade(0.22))
        ctx.fill(circle(now, 3.8), color)
        ctx.stroke(circle(now, 3.8), t.cardSolid, width: 2)
        let chip = nowChip(now, line: recent, ghosts: ghosts, avoid: label)
        ghostLabels(ghosts.compactMap(\.last), now: now, avoid: [chip, label].filter { !$0.isNull })
        onTrack(avoid: label)
    }

    // MARK: The axis

    /// The grid and its labels: local midnights, or Mondays apart on a long (monthly) window, or the hours of a session.
    private func axis() {
        let hourly = hours <= 30, weekly = hours > 240, step: Double = hours <= 12 ? 1 : 4
        func hour(_ d: Date) -> Double { d.timeIntervalSince(g.windowStart) / 3600 }
        var next = calendar.nextDate(after: g.windowStart, matching: DateComponents(hour: 0, minute: 0), matchingPolicy: .nextTime)
        if hourly {
            // From the first full hour after the start; every 4 hours, land on local hours that divide evenly: 12, 4, 8…
            let first = calendar.dateInterval(of: .hour, for: g.windowStart)?.end ?? g.windowStart
            let past = Double(calendar.component(.hour, from: first)).truncatingRemainder(dividingBy: step)
            next = first + (past == 0 ? 0 : step - past) * 3600
        }
        var bounds: [Double] = [0]
        while let date = next, hour(date) < hours - (hourly ? 0.01 : 0) {
            if hour(date) > 0.01 { bounds.append(hour(date)) }
            next = hourly ? date + step * 3600 : calendar.date(byAdding: .day, value: weekly ? 7 : 1, to: date)
        }
        bounds.append(hours)

        level(Y(1), 0, width, t.chartGrid)
        level(Y(0), 0, width, t.chartGrid, 1.2)
        for x in bounds.dropFirst().dropLast().map(X) {
            upright(x, top, bottom, t.chartGrid)
            // Day lines run on through the lane.
            if lane != nil { upright(x, laneTop - 2, laneBottom, t.chartGrid) }
        }
        /// A date in a localized template, in capitals: "EEE" a weekday, "j" an hour ("9 AM", or "09" on a 24-hour clock),
        /// "MMMd" a day of the month.
        func name(_ template: String, _ hour: Double) -> String {
            Formatters.template(template, calendar: calendar, locale: locale).string(from: g.windowStart.addingTimeInterval(hour * 3600)).uppercased()
        }
        // Days are named in their middle, today in a pill; hours at their line. The one it runs out in turns rose.
        for (from, to) in zip(bounds, bounds.dropFirst()) where hourly ? from > 0 : to - from >= (weekly ? 72 : 12) {
            let warn = g.runsOut && !g.neutral && end.t >= from && end.t < to, current = !hourly && g.nowT >= from && g.nowT < to
            let label = Text(hourly ? name("j", from) : weekly ? name("MMMd", from) : name("EEE", from + 0.5).replacingOccurrences(of: ".", with: ""),
                             F.sf(8.5, current || warn ? 750 : 600), warn ? t.rose : current ? t.ink : t.chartLabel, kern: hourly ? 0.5 : 0.7)
            let x = X(hourly ? from : (from + to) / 2), half = label.width / 2
            if hourly, x - half <= 0 || x + half >= width { continue }
            let pill = weekly ? half + 7 : 15
            if current { ctx.fill(rounded(CGRect(x - pill, foot - 15, pill * 2, 14), 7), t.chartPill) }
            draw(label, x: x + (hourly ? 0.25 : 0.35), baseline: foot - 5, align: .center)
        }
    }

    /// Limits that renew partway through: a dotted line down to the axis, named at the top.
    private func renewals() {
        for tick in g.ticks where tick.t > 0 && tick.t < hours {
            let x = X(tick.t), foot = lane == nil ? bottom : laneBottom
            upright(x, top, foot, t.ink.fade(0.34), dash: [1, 3])
            ctx.fill(polyline([(x, foot + 1.5), (x + 3.4, foot + 6.1), (x - 3.4, foot + 6.1)], closed: true), t.ink.fade(0.55))
            let label = Text(tick.label, F.sf(8, 700), t.ink.fade(0.6), kern: 0.6)
            draw(label, x: min(max(x - label.width / 2, 0), width - label.width), baseline: top - 4.5)
        }
    }

    // MARK: The lines

    private func shown(_ points: [GlideModel.Point]) -> [GlideModel.Point] {
        points.filter { $0.t >= 0 && $0.t <= g.nowT + 0.01 }.sorted { $0.t < $1.t }
    }

    /// Where `points` go, at most one per 56th of the window (plus the last), so the curve stays smooth.
    private func curve(_ points: [GlideModel.Point]) -> [CGPoint] {
        var kept: [GlideModel.Point] = []
        for (i, p) in points.enumerated() where i == points.count - 1 || kept.last.map({ p.t - $0.t >= hours / 56 }) ?? true { kept.append(p) }
        return kept.map { at($0.t, 1 - $0.used) }
    }

    /// The lead's history up to now as runs, split at resets (`refill` starts one) and at gaps over 2 hours, and the area
    /// under them.
    private func history() -> (runs: [(points: [CGPoint], refill: Bool)], now: CGPoint) {
        let points = shown(g.points), now = at(g.nowT, points.last.map { 1 - $0.used } ?? end.remaining)
        var parts: [(points: [GlideModel.Point], refill: Bool)] = []
        for p in points {
            // A gap (Mac asleep or off) is only dotted when usage moved across it; flat, nothing happened.
            if let last = parts.last?.points.last, !p.refill, p.t - last.t <= min(2.0, hours / 6) || abs(p.used - last.used) < 0.005 {
                parts[parts.count - 1].points.append(p)
            } else {
                parts.append(([p], p.refill))
            }
        }
        var runs = parts.map { (points: curve($0.points), refill: $0.refill) }
        if runs.isEmpty { runs = [([CGPoint(x: 0, y: Y(1)), now], false)] }
        if let last = runs[runs.count - 1].points.last, abs(last.x - now.x) > 0.5 { runs[runs.count - 1].points.append(now) }

        // One outline, the runs joined by their gaps and steps.
        let area = CGMutablePath()
        for run in runs { smoothPath(run.points, onto: area) }
        area.addLine(to: CGPoint(x: now.x, y: bottom))
        area.addLine(to: CGPoint(x: runs[0].points[0].x, y: bottom))
        area.closeSubpath()
        ctx.fillLinear(area, [color.fade(g.neutral ? t.isDark ? 0.16 : 0.12 : 0.30), color.fade(g.neutral ? 0.04 : 0.06), color.fade(0)],
                       from: CGPoint(x: 0, y: top), to: CGPoint(x: 0, y: bottom), locations: [0, 0.75, 1])
        upright(now.x, now.y, bottom, color.fade(0.45), dash: [2, 3])
        return (runs, now)
    }

    /// The other limits, thin and quiet, up to now.
    private func ghostLines() -> [[CGPoint]] {
        g.ghosts.map { curve(shown($0.points)) }.filter { !$0.isEmpty }.map { line in
            ctx.stroke(smoothPath(line), t.ink.fade(0.45), width: 1.35, cap: .round, join: .round)
            ctx.fill(circle(line[line.count - 1], 2.2), t.ink.fade(0.62))
            return line
        }
    }

    /// From now to the reset, or to where it runs out. Returns where its label went (null without one).
    private func projection(from now: CGPoint, line: [CGPoint]) -> CGRect {
        let end = at(end.t, end.remaining), font = F.sf(9.5, 650)
        dotted(now, end, g.neutral && g.runsOut ? t.rose : color)
        if g.runsOut, !g.neutral {
            warning(end, halo: 9, in: CGRect(end.x - 7, end.y - 12, 14, 14))
            return .null
        }
        if g.runsOut {
            limitCross(min(end.x, width - 4), end.y, 3.1)
            guard let label = g.endLabel.map({ Text($0, font, t.rose) }) else { return .null }
            // Past the ×, where nothing is drawn yet; before now when there's no room there.
            // The line can dive through the label's height just before now: end before that.
            let clear = line.first { $0.y > bottom - 16 }.map { $0.x - 6 } ?? now.x
            let x = end.x + 9 + label.width <= width ? end.x + 9 : max(0, min(now.x, end.x, clear) - 10 - label.width)
            outlined(label, x: x, baseline: bottom - 4)
            return CGRect(x, bottom - 14, label.width, 14)
        }
        let dot = circle(CGPoint(x: end.x - 1.5, y: end.y), 3)
        ctx.fill(dot, t.cardSolid)
        ctx.stroke(dot, color, width: 1.6)
        guard let label = g.endLabel.map({ Text($0, font, color) }) else { return .null }
        // Under the end point, unless that runs into the axis labels: then over the line.
        let left = max(now.x, width - label.width - 4)
        let lineTop = left < now.x + 12 ? now.y - 5 : end.x > now.x ? now.y + (end.y - now.y) * (left - now.x) / (end.x - now.x) : end.y
        let baseline = end.y + 16 <= bottom + 4 ? end.y + 16 : g.neutral ? max(top + 9, lineTop - 6) : end.y - 9
        outlined(label, x: width - label.width, baseline: baseline)
        return CGRect(width - label.width, baseline - 12, label.width, 16)
    }

    /// The "NOW" chip sits above the dot unless the line runs through there (a steep dive into now):
    /// then it takes the first clear spot around the dot, or the least crowded one.
    private func nowChip(_ now: CGPoint, line: [CGPoint], ghosts: [[CGPoint]], avoid label: CGRect) -> CGRect {
        let size = CGSize(width: 28, height: 13), reach = now.x - 2 * size.width, top = g.ticks.isEmpty ? 0 : self.top - 1
        func segments(_ line: [CGPoint]) -> [(CGPoint, CGPoint)] { Array(zip(line, line.dropFirst())) }
        let near = segments(line.filter { $0.x >= reach } + [now, at(end.t, end.remaining)]) + ghosts.flatMap(segments).filter { $0.1.x >= reach }
        let spots = [(0, -23), (1, -21), (-1, 8), (0, 10), (-1, -21), (1, 8)].map { (side: CGFloat, dy: CGFloat) in
            let x = now.x - size.width / 2 + side * (6 + size.width / 2)
            return CGRect(min(max(x, 1), width - size.width - 1), min(max(now.y + dy, top), bottom - size.height - 2), size.width, size.height)
        }
        let r = clearest(spots) { spot in
            let box = spot.insetBy(dx: -2, dy: -2)
            return near.reduce(box.intersects(label) ? 40 : 0) { $0 + crossing(box, $1.0, $1.1) }
        }!
        let chip = rounded(r, 6.5)
        ctx.fill(chip, t.cardSolid.fade(0.85))
        ctx.fill(chip, color.fade(0.16))
        ctx.stroke(chip, color.fade(0.4), width: 0.6)
        text("NOW", F.sf(7.8, 800), color, x: r.midX + 0.4, baseline: r.maxY - 3.6, .center, kern: 0.8)
        return r
    }

    /// The other limits' names at their ends, clear of the chip and the lead's own line.
    private func ghostLabels(_ ends: [CGPoint], now lead: CGPoint, avoid: [CGRect]) {
        var taken = avoid
        for (ghost, end) in zip(g.ghosts, ends) {
            let label = Text(ghost.label, F.sf(9, 650), t.ink.fade(0.66)), w = label.width
            // Right of now when there's room, else left of it; level with the end, or nudged away from the lead.
            let nudges: [CGFloat] = end.y <= lead.y ? [3, -5, -11, -17, 10] : [3, 11, 17, 23, -5]
            let sides = [end.x + 9, end.x + 20, end.x - 9 - w].filter { $0 >= 0 && $0 + w <= width }
            let spots = nudges.flatMap { dy in sides.map { x in CGRect(x, end.y + dy - 8, w, 10) } }.filter { $0.minY >= 0 && $0.maxY <= bottom }
            let best = clearest(spots) { r in
                let box = r.insetBy(dx: -2, dy: -1), ahead = at(g.projectionEnd.t, self.end.remaining)
                // The lead's history lies left of now, its projection right of it.
                let crossings = ahead.x > lead.x ? 4 * crossing(box, lead, ahead, steps: 24) : 0
                let taken = taken.contains { $0.intersects(box) }, close = box.insetBy(dx: -7, dy: -6).contains(lead)
                return (taken ? 100 : 0) + (close ? 20 : 0) + (r.maxX < end.x ? 10 : 0) + crossings
            }
            guard let best else { continue }
            taken.append(best)
            outlined(label, x: best.minX, baseline: best.maxY - 2)
        }
    }

    /// "ON TRACK" in the emptier half, outlined in the card color. The Limits card goes without.
    private func onTrack(avoid label: CGRect) {
        guard !g.neutral, let from = g.evenPaceFrom, width - X(from) > 120 else { return }
        let span = hours - from, now = g.nowT - from
        let even = now > span * 0.6 ? now * 0.75 : now + (span - now) * 0.6
        let p = at(from + even, 1 - even / span), name = Text("ON TRACK", F.sf(8.5, 650), t.chartLabel, kern: 0.6)
        // Leave it out when it would sit on the end label; the dashed line reads on its own.
        if !CGRect(p.x - 30, p.y - 14, 60, 16).intersects(label) { outlined(name, x: p.x - name.width / 2, baseline: p.y - 6) }
    }

    // MARK: The lane

    /// `value` of the lane's height, as a bar from `x1` to `x2`.
    private func bar(_ x1: CGFloat, _ x2: CGFloat, _ value: Double, _ color: NSColor, radius: CGFloat = 1.5) {
        ctx.fill(GlideChartRenderer.topRounded(CGRect(x1, laneY(value), x2 - x1, laneBottom - laneY(value)), radius), color)
    }

    private func laneY(_ v: Double) -> CGFloat { laneBottom - min(max(v, 0), 1) * (laneBottom - laneTop) }

    private func sessions(_ lane: LimitsLaneModel, now: CGFloat) {
        /// A session's color: neutral, amber from the warning level, rose once it hit the limit.
        func color(_ peak: Double, hit: Bool) -> NSColor {
            hit || peak >= 0.999 ? t.rose : peak >= lane.warnAt - 1e-9 ? t.amber : GlideChartRenderer.laneBar(t)
        }
        func span(_ start: Double, _ end: Double) -> (CGFloat, CGFloat) { (X(start) + 0.6, max(X(start) + 0.6 + 2.6, X(end) - 0.6)) }
        func mark(_ x1: CGFloat, _ x2: CGFloat, hit: Bool, _ tooltip: String) {
            if hit { limitCross((x1 + x2) / 2, laneTop - 6) }
            region(CGRect(x1 - 0.6, laneTop - 12, x2 - x1 + 1.2, laneBottom - laneTop + 12), tooltip)
        }
        level(laneY(lane.warnAt), 0, width, t.amber, 0.8, dash: [2, 2], alpha: 0.45)
        for s in lane.sessions {
            let (x1, x2) = span(s.start, s.end)
            bar(x1, x2, s.peak, color(s.peak, hit: s.hitLimit))
            mark(x1, x2, hit: s.hitLimit, s.tooltip)
        }
        guard let c = lane.current else { return }
        let (x1, x2) = span(c.start, c.end), ink = c.level == .normal ? GlideChartRenderer.laneBarStrong(t) : color(c.used, hit: c.hitLimit)
        let track = rounded(CGRect(x1, laneTop, x2 - x1, laneBottom - laneTop), 2)
        ctx.fill(track, t.tint(0.045, 0.04))
        ctx.stroke(track, ink, width: 0.8, dash: [1.6, 1.4])
        // Where the recent rate takes it by the reset.
        if let p = c.projectedUsed, !c.hitLimit, x2 - 0.4 > now {
            rule(CGPoint(x: now, y: laneY(p)), CGPoint(x: x2 - 0.4, y: laneY(p)), ink, 1.3, dash: [0.1, 2.4], cap: .round)
        }
        bar(x1, max(x1 + 1.5, min(now, x2)), c.used, ink)
        if let x = c.runsOutAt.map(X) { warning(CGPoint(x: x, y: laneTop - 8), halo: 6, in: CGRect(x - 5.25, laneTop - 13.5, 10.5, 10.5)) }
        mark(x1, x2, hit: c.hitLimit, c.tooltip)
    }

    private func days(_ days: [LaneDay]) {
        let most = max(days.compactMap(\.used).max() ?? 0, (days.map(\.even).max() ?? 0) * 1.5, 0.01)
        for d in days {
            let x1 = X(d.start) + 3, x2 = X(d.end) - 3
            guard x2 - x1 >= 3 else { continue }
            level(laneY(d.even / most), x1 - 1, x2 + 1, t.chartDash, 0.9, dash: [2, 2])
            guard let used = d.used else { continue }
            bar(x1, x2, used / most, d.isToday ? color.fade(0.85) : d.isHeavy ? t.amber : GlideChartRenderer.laneBar(t), radius: 2)
            if x2 - x1 >= 18, let label = d.label {
                text(label, F.tab(7.5, 700), d.isToday ? color : d.isHeavy ? t.amber : t.chartLabel, x: (x1 + x2) / 2, baseline: laneY(used / most) - 3, .center)
            }
            if let tip = d.tooltip { region(CGRect(x1 - 3, laneTop - 12, x2 - x1 + 6, laneBottom - laneTop + 12), tip) }
        }
    }
}
