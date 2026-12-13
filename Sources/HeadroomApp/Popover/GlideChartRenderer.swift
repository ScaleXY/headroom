import AppKit
import HeadroomKit
import HeadroomPresent

/// The weekly glide path (PLAN §3.4): remaining allowance over the window, drawn in the
/// mockup's 300×124 coordinate space and scaled to the card width. On the Limits card a lane
/// runs underneath on the same time axis (5-hour sessions, or each day's use), which makes the
/// space 300×172; the day labels move under the lane.
@MainActor
enum GlideChartRenderer {
    static let vbW: CGFloat = 300, vbH: CGFloat = 124
    /// The week plot's baseline, and the lane's top and bottom, in view-box units.
    static let plotBottom: CGFloat = vbH - 22, laneTop: CGFloat = plotBottom + 18, laneBottom: CGFloat = laneTop + 30

    static func viewBoxHeight(lane: Bool) -> CGFloat { lane ? laneBottom + 22 : vbH }

    static func height(width: CGFloat, lane: Bool = false) -> CGFloat { viewBoxHeight(lane: lane) * width / vbW }

    static func draw(_ g: GlideModel, lane: LimitsLaneModel? = nil, rect: CGRect, theme: Theme, ctx: CGContext, out: RenderOutput? = nil,
                     calendar: Calendar = Display.calendar, locale: Locale = Display.locale) {
        let k = rect.width / vbW
        ctx.saveGState()
        ctx.translateBy(x: rect.minX, y: rect.minY)
        ctx.scaleBy(x: k, y: k)
        render(g, lane: lane, theme: theme, ctx: ctx, calendar: calendar, locale: locale) { r, tip in
            out?.add(CGRect(x: rect.minX + r.minX * k, y: rect.minY + r.minY * k, width: r.width * k, height: r.height * k), tooltip: tip)
        }
        ctx.restoreGState()
    }

    private static func render(_ g: GlideModel, lane: LimitsLaneModel?, theme: Theme, ctx: CGContext, calendar: Calendar, locale: Locale,
                               region: (CGRect, String) -> Void) {
        let W = vbW, H = viewBoxHeight(lane: lane != nil), top: CGFloat = 12, bot = plotBottom
        let hours = max(g.hours, 1)
        func X(_ h: Double) -> CGFloat { CGFloat(h / hours) * W }
        func Y(_ r: Double) -> CGFloat { top + CGFloat(1 - r) * (bot - top) }
        // On the Limits card the reservoir carries the state's color; the line is plain ink.
        let col: NSColor = g.neutral ? theme.ink
            : g.brandLine.map { theme.isDark ? Brand.of($0).light : Brand.of($0).base } ?? theme.pacing(g.state).text
        let warnCol = theme.rose

        // The 5-hour session: hour lines, labelled at the line (every 4 hours across a day).
        let hourly = hours <= 30
        let hourStep: Double = hours <= 12 ? 1 : 4
        // Day boundaries at local midnight; weekly boundaries for long (monthly) windows.
        let weekly = hours > 240
        var bounds: [Double] = [0]
        if hourly {
            // From the first full hour after the start.
            var h = (calendar.dateInterval(of: .hour, for: g.windowStart)?.end ?? g.windowStart).timeIntervalSince(g.windowStart) / 3600
            if hourStep > 1 {
                // Land on local hours that divide evenly: 12, 4, 8…
                let hour = Double(calendar.component(.hour, from: g.windowStart.addingTimeInterval(h * 3600)))
                h += (hourStep - hour.truncatingRemainder(dividingBy: hourStep)).truncatingRemainder(dividingBy: hourStep)
            }
            while h < hours - 0.01 {
                if h > 0.01 { bounds.append(h) }
                h += hourStep
            }
        } else if let firstMidnight = calendar.nextDate(after: g.windowStart, matching: DateComponents(hour: 0, minute: 0), matchingPolicy: .nextTime) {
            var d = firstMidnight
            while true {
                let h = d.timeIntervalSince(g.windowStart) / 3600
                if h >= hours { break }
                if h > 0.01 { bounds.append(h) }
                guard let next = calendar.date(byAdding: .day, value: weekly ? 7 : 1, to: d) else { break }
                d = next
            }
        }
        bounds.append(hours)

        // Grid.
        ctx.stroke(line(0, Y(1), W, Y(1)), theme.chartGrid, width: 1)
        ctx.stroke(line(0, Y(0), W, Y(0)), theme.chartGrid, width: 1.2)
        for b in bounds.dropFirst().dropLast() {
            ctx.stroke(line(X(b), top, X(b), bot), theme.chartGrid, width: 1)
            // Day lines run on through the lane.
            if lane != nil { ctx.stroke(line(X(b), laneTop - 2, X(b), laneBottom), theme.chartGrid, width: 1) }
        }

        // Projection end and the run-out day.
        let endT = min(max(g.projectionEnd.t, g.nowT), hours)
        let endR = max(0, g.projectionEnd.remaining)
        var warnDay: Int? = nil
        if g.runsOut, !g.neutral {
            warnDay = bounds.indices.dropLast().first { endT >= bounds[$0] && endT < bounds[$0 + 1] }
        }

        // Day labels; today in a pill. Hour labels sit on their line; the hour it runs out in turns rose.
        let dayFont = F.sf(8.5, 600), dayFontBold = F.sf(8.5, 750)
        for (i, b) in bounds.enumerated() where hourly && i > 0 && i < bounds.count - 1 {
            let x = X(b)
            let warn = warnDay == i
            let label = Text(hourLabel(g.windowStart.addingTimeInterval(b * 3600), calendar: calendar, locale: locale),
                             warn ? dayFontBold : dayFont, warn ? warnCol : theme.chartLabel, kern: 0.5)
            guard x - label.width / 2 > 0, x + label.width / 2 < W else { continue }
            label.draw(x: x + 0.25, baseline: H - 5, align: .center, in: ctx)
        }
        for i in 0..<(bounds.count - 1) where !hourly && bounds[i + 1] - bounds[i] >= (weekly ? 72 : 12) {
            let cx = X((bounds[i] + bounds[i + 1]) / 2)
            let current = g.nowT >= bounds[i] && g.nowT < bounds[i + 1]
            let warn = warnDay == i
            if current && !weekly { ctx.fill(rounded(CGRect(x: cx - 15, y: H - 15, width: 30, height: 14), 7), theme.chartPill) }
            let date = g.windowStart.addingTimeInterval((bounds[i] + 0.5) * 3600)
            let name = weekly ? monthDayLabel(g.windowStart.addingTimeInterval(bounds[i] * 3600), calendar: calendar, locale: locale)
                : weekdayAbbrev(date, calendar: calendar, locale: locale)
            let color = warn ? warnCol : current ? theme.ink : theme.chartLabel
            let label = Text(name, current || warn ? dayFontBold : dayFont, color, kern: 0.7)
            if current && weekly {
                // Widen today's pill to fit a date.
                ctx.fill(rounded(CGRect(x: cx - label.width / 2 - 7, y: H - 15, width: label.width + 14, height: 14), 7), theme.chartPill)
            }
            label.draw(x: cx + 0.35, baseline: H - 5, align: .center, in: ctx)
        }

        // Even pace diagonal (the week's glide; the session trail goes without).
        if let from = g.evenPaceFrom { ctx.stroke(line(X(from), Y(1), W, Y(0)), theme.chartDash, width: 1, dash: [3, 4]) }

        // Limits that renew partway through: a dotted line down to the axis, named at the top.
        for tick in g.ticks where tick.t > 0 && tick.t < hours {
            let x = X(tick.t)
            ctx.stroke(line(x, top, x, lane == nil ? bot : laneBottom), theme.ink.fade(0.34), width: 1, dash: [1, 3])
            let foot = (lane == nil ? bot : laneBottom) + 1.5
            let mark = CGMutablePath()
            mark.move(to: CGPoint(x: x, y: foot)); mark.addLine(to: CGPoint(x: x + 3.4, y: foot + 4.6)); mark.addLine(to: CGPoint(x: x - 3.4, y: foot + 4.6)); mark.closeSubpath()
            ctx.fill(mark, theme.ink.fade(0.55))
            let label = Text(tick.label, F.sf(8, 700), theme.ink.fade(0.6), kern: 0.6)
            let lx = min(max(x - label.width / 2, 0), W - label.width)
            label.draw(x: lx, baseline: top - 4.5, in: ctx)
        }

        // History → runs, split at resets and at gaps > 2 h.
        let pts = g.points.enumerated().filter { $0.element.t >= 0 && $0.element.t <= g.nowT + 0.01 }
            .sorted { ($0.element.t, $0.offset) < ($1.element.t, $1.offset) }.map(\.element)
        // A gap (Mac asleep or off) is only dotted when usage moved across it; flat, nothing happened.
        var rawRuns: [[GlideModel.Point]] = []
        var refills: Set<Int> = [] // runs that step up from the one before
        for p in pts {
            if let last = rawRuns.last?.last, !p.refill, p.t - last.t <= min(2.0, hours / 6) || abs(p.used - last.used) < 0.005 {
                rawRuns[rawRuns.count - 1].append(p)
            } else {
                if p.refill, !rawRuns.isEmpty { refills.insert(rawRuns.count) }
                rawRuns.append([p])
            }
        }
        var runs: [[CGPoint]] = rawRuns.map { run in decimate(run, step: hours / 56).map { CGPoint(x: X($0.t), y: Y(1 - $0.used)) } }
        let nowUsed = pts.last?.used ?? (1 - endR)
        let nx = X(g.nowT), ny = Y(1 - nowUsed)
        if runs.isEmpty { runs = [[CGPoint(x: 0, y: Y(1)), CGPoint(x: nx, y: ny)]] }
        if let l = runs.last?.last, abs(l.x - nx) > 0.5 { runs[runs.count - 1].append(CGPoint(x: nx, y: ny)) }

        var gapSegments: [(CGPoint, CGPoint)] = []
        var steps: [(CGPoint, CGPoint)] = []
        for i in runs.indices.dropFirst() {
            guard let prev = runs[i - 1].last, let first = runs[i].first else { continue }
            if refills.contains(i) { steps.append((prev, first)) } else { gapSegments.append((prev, first)) }
        }
        // Area fill under the whole history: one outline, the runs joined by their gaps and steps.
        let area = CGMutablePath()
        for run in runs { appendSmooth(run, to: area) }
        area.addLine(to: CGPoint(x: nx, y: Y(0)))
        area.addLine(to: CGPoint(x: runs.first?.first?.x ?? 0, y: Y(0)))
        area.closeSubpath()
        ctx.fillLinear(area, g.neutral ? [col.fade(theme.isDark ? 0.16 : 0.12), col.fade(0.04), col.fade(0)] : [col.fade(0.30), col.fade(0.06), col.fade(0)], from: CGPoint(x: 0, y: top), to: CGPoint(x: 0, y: bot), locations: [0, 0.75, 1])

        // Now drop line.
        ctx.stroke(line(nx, ny, nx, Y(0)), col.fade(0.45), width: 1, dash: [2, 3])

        // The other limits, thin and quiet, up to now.
        var ghostLines: [[CGPoint]] = []
        for ghost in g.ghosts {
            let pts = decimate(ghost.points.filter { $0.t >= 0 && $0.t <= g.nowT + 0.01 }.sorted { $0.t < $1.t }, step: hours / 56)
                .map { CGPoint(x: X($0.t), y: Y(1 - $0.used)) }
            guard let last = pts.last else { continue }
            ghostLines.append(pts)
            ctx.stroke(smoothPath(pts), theme.ink.fade(0.45), width: 1.35, cap: .round, join: .round)
            let end = CGMutablePath(); end.addEllipse(in: CGRect(x: last.x - 2.2, y: last.y - 2.2, width: 4.4, height: 4.4))
            ctx.fill(end, theme.ink.fade(0.62))
        }

        // Line with glow; gaps dotted.
        // A run that never moves (a reset straight into a gap) would draw as a lone dot.
        for run in runs where run.contains(where: { $0 != run[0] }) {
            let s = smoothPath(run)
            ctx.withState {
                ctx.setAlpha(g.neutral ? 0.3 : 0.55)
                ctx.glowStroke(s, color: col, width: 4, blur: 5.2)
            }
            ctx.stroke(s, col, width: 2.1, cap: .round, join: .round)
        }
        // A reset refills the headroom: a straight step up.
        for (a, b) in steps {
            ctx.withState { ctx.setAlpha(0.7); ctx.stroke(line(a.x, a.y, b.x, b.y), col, width: 1.4, cap: .round) }
        }
        for (a, b) in gapSegments {
            ctx.withState { ctx.setAlpha(0.85); ctx.stroke(line(a.x, a.y, b.x, b.y), col, width: 2, dash: [0.1, 4.4], cap: .round) }
        }

        // Projection.
        let ex = X(endT), ey = Y(endR)
        let ahead = g.neutral && g.runsOut ? warnCol : col
        ctx.withState { ctx.setAlpha(0.85); ctx.stroke(line(nx, ny, ex, ey), ahead, width: 2, dash: [0.1, 4.4], cap: .round) }
        var endRect = CGRect.null
        if g.runsOut, g.neutral {
            limitCross(at: CGPoint(x: min(ex, W - 4), y: ey), size: 3.1, theme: theme, ctx: ctx)
            if let label = g.endLabel {
                // Past the ×, where nothing is drawn yet; before now when there's no room there.
                let font = F.sf(9.5, 650), width = Text(label, font, warnCol).width
                // The line can dive through the label's height just before now: end before that.
                let clear = (runs.last ?? []).first { $0.y > bot - 16 }.map { $0.x - 6 } ?? nx
                let x = ex + 9 + width <= W ? ex + 9 : max(0, min(nx, ex, clear) - 10 - width)
                drawOutlined(NSAttributedString(string: label, attributes: [.font: font, .foregroundColor: warnCol]),
                             center: CGPoint(x: x + width / 2, y: bot - 4), outline: theme.cardSolid, ctx: ctx)
                endRect = CGRect(x: x, y: bot - 14, width: width, height: 14)
            }
        } else if g.runsOut {
            let halo = CGMutablePath(); halo.addEllipse(in: CGRect(x: ex - 9, y: ey - 9, width: 18, height: 18))
            ctx.fill(halo, warnCol.fade(0.18))
            Glyph.warning(in: CGRect(x: ex - 7, y: ey - 12, width: 14, height: 14), fill: warnCol, ink: theme.cardSolid, ctx: ctx)
        } else {
            let end = CGMutablePath(); end.addEllipse(in: CGRect(x: ex - 1.5 - 3, y: ey - 3, width: 6, height: 6))
            ctx.fill(end, theme.cardSolid)
            ctx.stroke(end, col, width: 1.6)
            if let label = g.endLabel {
                // Under the end point, unless that runs into the axis labels: then over the line.
                let text = Text(label, F.sf(9.5, 650), col)
                let left = max(nx, W - text.width - 4)
                let lineTop = left < nx + 12 ? ny - 5 : ex > nx ? ny + (ey - ny) * (left - nx) / (ex - nx) : ey
                let baseline = ey + 16 > bot + 4 ? (g.neutral ? max(top + 9, lineTop - 6) : ey - 9) : ey + 16
                let str = NSAttributedString(string: label, attributes: [.font: F.sf(9.5, 650), .foregroundColor: col])
                drawOutlined(str, center: CGPoint(x: W - text.width / 2, y: baseline), outline: theme.cardSolid, ctx: ctx)
                endRect = CGRect(x: W - text.width, y: baseline - 12, width: text.width, height: 16)
            }
        }

        // The lane underneath, and now running on through it.
        if let lane {
            drawLane(lane, X: X, nowX: nx, state: col, theme: theme, ctx: ctx, region: region)
            ctx.stroke(line(nx, bot, nx, laneBottom), theme.chartDash, width: 0.8, dash: [1.5, 2.5])
        }

        // Now dot and chip.
        let haloNow = CGMutablePath(); haloNow.addEllipse(in: CGRect(x: nx - 8, y: ny - 8, width: 16, height: 16))
        ctx.fill(haloNow, col.fade(0.22))
        let dot = CGMutablePath(); dot.addEllipse(in: CGRect(x: nx - 3.8, y: ny - 3.8, width: 7.6, height: 7.6))
        ctx.fill(dot, col)
        ctx.stroke(dot, theme.cardSolid, width: 2)
        // The chip sits above the dot unless the line runs through there (a steep dive into now):
        // then it takes the first clear spot around the dot, or the least crowded one.
        let cw: CGFloat = 28, ch: CGFloat = 13
        let chipTop: CGFloat = g.ticks.isEmpty ? 0 : top - 1
        let near = (runs.last ?? []).filter { $0.x >= nx - 2 * cw } + [CGPoint(x: nx, y: ny), CGPoint(x: ex, y: ey)]
        func crossings(_ r: CGRect) -> Int {
            let box = r.insetBy(dx: -2, dy: -2)
            let ghosts = ghostLines.flatMap { pts in Array(zip(pts, pts.dropFirst())).filter { $0.1.x >= nx - 2 * cw } }
            return (Array(zip(near, near.dropFirst())) + ghosts).reduce(box.intersects(endRect) ? 40 : 0) { n, seg in
                let (a, b) = seg
                let steps = max(1, Int(hypot(b.x - a.x, b.y - a.y)))
                return n + (0...steps).filter { i in
                    let f = CGFloat(i) / CGFloat(steps)
                    return box.contains(CGPoint(x: a.x + (b.x - a.x) * f, y: a.y + (b.y - a.y) * f))
                }.count
            }
        }
        let spots = [(0, -23), (1, -21), (-1, 8), (0, 10), (-1, -21), (1, 8)].map { side, dy -> CGRect in
            let x = side == 0 ? nx - cw / 2 : side > 0 ? nx + 6 : nx - 6 - cw
            return CGRect(x: min(max(x, 1), W - cw - 1), y: min(max(ny + CGFloat(dy), chipTop), bot - ch - 2), width: cw, height: ch)
        }
        let chipRect = spots.first { crossings($0) == 0 } ?? spots.min { crossings($0) < crossings($1) }!
        let chip = rounded(chipRect, 6.5)
        ctx.fill(chip, theme.cardSolid.fade(0.85))
        ctx.fill(chip, col.fade(0.16))
        ctx.stroke(chip, col.fade(0.4), width: 0.6)
        Text("NOW", F.sf(7.8, 800), col, kern: 0.8).draw(x: chipRect.midX + 0.4, baseline: chipRect.maxY - 3.6, align: .center, in: ctx)

        // The other limits' names at their ends, clear of the chip and the lead's own line.
        if !g.ghosts.isEmpty { drawGhostLabels(g, ends: ghostLines.compactMap(\.last), lead: CGPoint(x: nx, y: ny), avoid: [chipRect, endRect], width: W, bottom: bot, theme: theme, ctx: ctx) }

        // ON TRACK label in the emptier half, outlined in the card color. The Limits card goes without.
        guard !g.neutral, let from = g.evenPaceFrom, X(hours) - X(from) > 120 else { return }
        let span = hours - from, nowIn = g.nowT - from
        let evenAt = from + (nowIn > span * 0.6 ? nowIn * 0.75 : nowIn + (span - nowIn) * 0.6)
        let evenY = Y(1 - (evenAt - from) / span)
        // Leave it out when it would sit on the end label; the dashed line reads on its own.
        guard !CGRect(x: X(evenAt) - 30, y: evenY - 14, width: 60, height: 16).intersects(endRect) else { return }
        let ly = evenY - 6
        let label = NSMutableAttributedString(string: "ON TRACK", attributes: [.font: F.sf(8.5, 650), .kern: 0.6, .foregroundColor: theme.chartLabel])
        drawOutlined(label, center: CGPoint(x: X(evenAt), y: ly), outline: theme.cardSolid, ctx: ctx)
    }

    private static func drawGhostLabels(_ g: GlideModel, ends: [CGPoint], lead: CGPoint, avoid: [CGRect], width W: CGFloat, bottom: CGFloat,
                                        theme: Theme, ctx: CGContext) {
        let font = F.sf(9, 650), color = theme.ink.fade(0.66)
        var taken = avoid.filter { !$0.isNull }
        for (ghost, end) in zip(g.ghosts, ends) {
            let w = Text(ghost.label, font, color).width
            let above = end.y <= lead.y
            // Right of now when there's room, else left of it; level with the end, or nudged away from the lead.
            let nudges: [CGFloat] = above ? [3, -5, -11, -17, 10] : [3, 11, 17, 23, -5]
            let spots = nudges.flatMap { dy -> [CGRect] in
                [end.x + 9, end.x + 20, end.x - 9 - w].filter { $0 >= 0 && $0 + w <= W }.map { CGRect(x: $0, y: end.y + dy - 8, width: w, height: 10) }
            }.filter { $0.minY >= 0 && $0.maxY <= bottom }
            func clashes(_ r: CGRect) -> Int {
                let box = r.insetBy(dx: -2, dy: -1)
                var n = taken.contains { $0.intersects(box) } ? 100 : 0
                if box.insetBy(dx: -7, dy: -6).contains(lead) { n += 20 }
                // The lead's history lies left of now, its projection right of it.
                if r.maxX < end.x { n += 10 }
                let from = lead, to = CGPoint(x: CGFloat(g.projectionEnd.t / max(g.hours, 1)) * W, y: 12 + CGFloat(1 - max(0, g.projectionEnd.remaining)) * (bottom - 12))
                if to.x > from.x { for i in 0...24 where box.contains(CGPoint(x: from.x + (to.x - from.x) * CGFloat(i) / 24, y: from.y + (to.y - from.y) * CGFloat(i) / 24)) { n += 4 } }
                return n
            }
            guard let best = spots.first(where: { clashes($0) == 0 }) ?? spots.min(by: { clashes($0) < clashes($1) }) else { continue }
            taken.append(best)
            drawOutlined(NSAttributedString(string: ghost.label, attributes: [.font: font, .foregroundColor: color]),
                         center: CGPoint(x: best.midX, y: best.maxY - 2), outline: theme.cardSolid, ctx: ctx)
        }
    }

    private static func line(_ x1: CGFloat, _ y1: CGFloat, _ x2: CGFloat, _ y2: CGFloat) -> CGPath {
        let p = CGMutablePath(); p.move(to: CGPoint(x: x1, y: y1)); p.addLine(to: CGPoint(x: x2, y: y2)); return p
    }

    // MARK: The lane

    /// Neutral bars: ink at 34% (26% on light, where ink is darker).
    static func laneBar(_ theme: Theme) -> NSColor { theme.ink.fade(theme.isDark ? 0.34 : 0.26) }
    /// The running session's outline below the warning level.
    static func laneBarStrong(_ theme: Theme) -> NSColor { theme.ink.fade(theme.isDark ? 0.62 : 0.55) }

    /// A 5-hour session's color: neutral, amber from the warning level, rose once it hit the limit.
    static func sessionColor(peak: Double, hit: Bool, warnAt: Double, theme: Theme) -> NSColor {
        hit || peak >= 0.999 ? theme.rose : peak >= warnAt - 1e-9 ? theme.amber : laneBar(theme)
    }

    /// A bar with rounded top corners standing on `y + h`.
    static func topRounded(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ radius: CGFloat) -> CGPath {
        let p = CGMutablePath()
        guard h > 0.2, w > 0 else { return p }
        let r = min(radius, w / 2, h)
        p.move(to: CGPoint(x: x, y: y + h))
        p.addLine(to: CGPoint(x: x, y: y + r))
        p.addQuadCurve(to: CGPoint(x: x + r, y: y), control: CGPoint(x: x, y: y))
        p.addLine(to: CGPoint(x: x + w - r, y: y))
        p.addQuadCurve(to: CGPoint(x: x + w, y: y + r), control: CGPoint(x: x + w, y: y))
        p.addLine(to: CGPoint(x: x + w, y: y + h))
        p.closeSubpath()
        return p
    }

    /// The small rose × over a session that hit the limit.
    private static func limitCross(at c: CGPoint, size r: CGFloat = 2.4, theme: Theme, ctx: CGContext) {
        let p = CGMutablePath()
        p.move(to: CGPoint(x: c.x - r, y: c.y - r)); p.addLine(to: CGPoint(x: c.x + r, y: c.y + r))
        p.move(to: CGPoint(x: c.x + r, y: c.y - r)); p.addLine(to: CGPoint(x: c.x - r, y: c.y + r))
        ctx.stroke(p, theme.rose, width: 1.5, cap: .round)
    }

    private static func drawLane(_ lane: LimitsLaneModel, X: (Double) -> CGFloat, nowX nx: CGFloat, state: NSColor, theme: Theme, ctx: CGContext,
                                 region: (CGRect, String) -> Void) {
        let LT = laneTop, LB = laneBottom
        ctx.stroke(line(0, LB, vbW, LB), theme.chartGrid, width: 1.2)
        switch lane.kind {
        case .sessions:
            func LY(_ v: Double) -> CGFloat { LB - CGFloat(min(max(v, 0), 1)) * (LB - LT) }
            ctx.withState { ctx.setAlpha(0.45); ctx.stroke(line(0, LY(lane.warnAt), vbW, LY(lane.warnAt)), theme.amber, width: 0.8, dash: [2, 2]) }
            func span(_ s: Double, _ e: Double) -> (CGFloat, CGFloat) {
                let x1 = X(s) + 0.6
                return (x1, max(x1 + 2.6, X(e) - 0.6))
            }
            for s in lane.sessions {
                let (x1, x2) = span(s.start, s.end)
                ctx.fill(topRounded(x1, LY(s.peak), x2 - x1, LB - LY(s.peak), 1.5),
                         sessionColor(peak: s.peak, hit: s.hitLimit, warnAt: lane.warnAt, theme: theme))
                if s.hitLimit { limitCross(at: CGPoint(x: (x1 + x2) / 2, y: LT - 6), theme: theme, ctx: ctx) }
                region(CGRect(x: x1 - 0.6, y: LT - 12, width: x2 - x1 + 1.2, height: LB - LT + 12), s.tooltip)
            }
            if let c = lane.current {
                let (x1, x2) = span(c.start, c.end)
                let color = c.level == .normal ? laneBarStrong(theme)
                    : sessionColor(peak: c.used, hit: c.hitLimit, warnAt: lane.warnAt, theme: theme)
                let track = rounded(CGRect(x: x1, y: LT, width: x2 - x1, height: LB - LT), 2)
                ctx.fill(track, theme.isDark ? white(0.045) : black(0.04))
                ctx.stroke(track, color, width: 0.8, dash: [1.6, 1.4])
                // Where the recent rate takes it by the reset.
                if let p = c.projectedUsed, !c.hitLimit, x2 - 0.4 > nx {
                    ctx.stroke(line(nx, LY(p), x2 - 0.4, LY(p)), color, width: 1.3, dash: [0.1, 2.4], cap: .round)
                }
                let fillW = max(1.5, min(nx, x2) - x1)
                ctx.fill(topRounded(x1, LY(c.used), fillW, LB - LY(c.used), 1.5), color)
                if let out = c.runsOutAt {
                    let wx = X(out), wy = LT - 8
                    let halo = CGMutablePath(); halo.addEllipse(in: CGRect(x: wx - 6, y: wy - 6, width: 12, height: 12))
                    ctx.fill(halo, theme.rose.fade(0.18))
                    Glyph.warning(in: CGRect(x: wx - 5.25, y: wy - 5.5, width: 10.5, height: 10.5), fill: theme.rose, ink: theme.cardSolid, ctx: ctx)
                }
                if c.hitLimit { limitCross(at: CGPoint(x: (x1 + x2) / 2, y: LT - 6), theme: theme, ctx: ctx) }
                region(CGRect(x: x1 - 0.6, y: LT - 12, width: x2 - x1 + 1.2, height: LB - LT + 12), c.tooltip)
            }
        case .daily:
            let mx = max(lane.days.compactMap(\.used).max() ?? 0, (lane.days.map(\.even).max() ?? 0) * 1.5, 0.01)
            func LY(_ v: Double) -> CGFloat { LB - CGFloat(min(max(v / mx, 0), 1)) * (LB - LT) }
            for d in lane.days {
                let x1 = X(d.start) + 3, x2 = X(d.end) - 3, w = x2 - x1
                guard w >= 3 else { continue }
                ctx.stroke(line(x1 - 1, LY(d.even), x2 + 1, LY(d.even)), theme.chartDash, width: 0.9, dash: [2, 2])
                guard let used = d.used else { continue }
                let color = d.isToday ? state.fade(0.85) : d.isHeavy ? theme.amber : laneBar(theme)
                ctx.fill(topRounded(x1, LY(used), w, LB - LY(used), 2), color)
                if w >= 18, let label = d.label {
                    let lc = d.isToday ? state : d.isHeavy ? theme.amber : theme.chartLabel
                    Text(label, F.sf(7.5, 700, tabular: true), lc).draw(x: (x1 + x2) / 2, baseline: LY(used) - 3, align: .center, in: ctx)
                }
                if let tip = d.tooltip { region(CGRect(x: x1 - 3, y: LT - 12, width: w + 6, height: LB - LT + 12), tip) }
            }
        }
    }

    /// Appends `smoothPath(pts)` to the current subpath of `p`, joined to it by a straight line.
    private static func appendSmooth(_ pts: [CGPoint], to p: CGMutablePath) {
        guard let first = pts.first else { return }
        if p.isEmpty { p.move(to: first) } else { p.addLine(to: first) }
        smoothPath(pts).applyWithBlock { el in
            let e = el.pointee
            switch e.type {
            case .addLineToPoint: p.addLine(to: e.points[0])
            case .addCurveToPoint: p.addCurve(to: e.points[2], control1: e.points[0], control2: e.points[1])
            case .addQuadCurveToPoint: p.addQuadCurve(to: e.points[1], control: e.points[0])
            default: break
            }
        }
    }

    /// Keeps at most one point per `step` hours (plus the last), so the curve stays smooth.
    private static func decimate(_ pts: [GlideModel.Point], step: Double) -> [GlideModel.Point] {
        guard pts.count > 2 else { return pts }
        var out: [GlideModel.Point] = [pts[0]]
        for p in pts.dropFirst().dropLast() where p.t - out[out.count - 1].t >= step {
            out.append(p)
        }
        out.append(pts[pts.count - 1])
        return out
    }

    private static func weekdayAbbrev(_ date: Date, calendar: Calendar, locale: Locale) -> String {
        Formatters.template("EEE", calendar: calendar, locale: locale).string(from: date).uppercased().replacingOccurrences(of: ".", with: "")
    }

    /// "9 AM", or "09" on a 24-hour clock.
    private static func hourLabel(_ date: Date, calendar: Calendar, locale: Locale) -> String {
        Formatters.template("j", calendar: calendar, locale: locale).string(from: date).uppercased()
    }

    private static func monthDayLabel(_ date: Date, calendar: Calendar, locale: Locale) -> String {
        Formatters.template("MMMd", calendar: calendar, locale: locale).string(from: date).uppercased()
    }

    private static func drawOutlined(_ s: NSAttributedString, center: CGPoint, outline: NSColor, ctx: CGContext) {
        guard s.length > 0 else { return }
        let outlined = NSMutableAttributedString(attributedString: s)
        let range = NSRange(location: 0, length: outlined.length)
        let size = (s.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)?.pointSize ?? 8.5
        outlined.addAttributes([.strokeColor: outline, .strokeWidth: 3 / size * 100, .foregroundColor: outline], range: range)
        let w = CTLineGetTypographicBounds(CTLineCreateWithAttributedString(s), nil, nil, nil)
        for str in [outlined as NSAttributedString, s] {
            let line = CTLineCreateWithAttributedString(str)
            ctx.saveGState()
            ctx.textMatrix = .identity
            ctx.translateBy(x: center.x - w / 2, y: center.y)
            ctx.scaleBy(x: 1, y: -1)
            ctx.textPosition = .zero
            CTLineDraw(line, ctx)
            ctx.restoreGState()
        }
    }
}
