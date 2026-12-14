import AppKit
import HeadroomKit

/// A run's own page, opened from the Runs list, in the style Settings picks.
///
/// Briefing: one status line (or the question, while it asks), the percent beside its facts, the
/// task meter with a diamond under each must-have, the limit as one amber line, then the open tasks
/// under their parents. Lanes: the same header and question, then the run as a time chart, a lane
/// per open task, with now, the limit's pause and the forecast finish on one axis, then the tasks.
/// A finished run always reads as a Briefing: its outcome, what it took, where the time went, and
/// what didn't finish.
extension Canvas {
    func runPage(_ m: RunCardModel, style: RunPageStyle) {
        card(m.provider) {
            y += 13
            runHeader(m, lead: false)
            guard let page = m.page else { return }
            // What it's asking leads; otherwise one line of what's going on.
            if let q = m.question { question(q, m) } else { status(page.status, m) }
            if !m.live {
                finished(m, page)
            } else {
                if style == .lanes, let lanes = page.lanes {
                    lanesSummary(m, page)
                    self.lanes(lanes)
                    legend(lanes, page)
                } else {
                    if let hero = m.hero { self.hero(hero, facts: page.facts) }
                    meter(m)
                    if let limit = page.limit { self.limit(limit) }
                }
                if m.phase == .yourTurn { runButtons(m) }
                if let warning = m.warning {
                    y += 10
                    callout(warning, tint: t.amber)
                }
            }
            tasks(page, m)
            y += 12
        }
    }

    /// What it took; for one left with work open, how far it got and both ways forward; where the time went.
    private func finished(_ m: RunCardModel, _ page: RunPageModel) {
        if !page.facts.isEmpty {
            // "56m · 598K tokens · ~$3.83".
            let word = F.sf(12, 500)
            let parts = page.facts.map { [Text($0.value, F.tab(12, 650), t.ink.fade(0.9)), Text($0.label == "Tokens" ? " tokens" : "", word, t.muted)] }
            draw(Text(Array(parts.joined(separator: [Text(" · ", word, t.muted2)]))), x: x, mid: take(16, gap: 5).midY)
        }
        if m.actions.resume, m.actions.openSession || m.actions.close {
            meter(m)
            runButtons(m)
        }
        if let receipt = m.receipt { split(receipt.time, open: receipt.open) }
        if let secondary = m.verdict?.secondary {
            y += 9
            paragraph(TextBlock(secondary, F.sf(12, 500), t.muted, width: w, lineHeight: 16))
        }
    }

    // MARK: Status

    /// 11 pt under the header, one line: a glowing dot (live) or the outcome's glyph (finished), the key in the
    /// state's colour, and what it's about.
    private func status(_ s: RunStatusModel, _ m: RunCardModel) {
        let mid = take(18, gap: 11).midY, tone = t.run(m.tone, glyph: m.glyph), left = x + (m.live ? 15 : 18)
        if m.live {
            dot(x: x + 0.5, mid: mid, d: 7, tone, glow: m.tone.calm ? nil : 8)
        } else {
            glyph(m.glyph, tone, x: x + 5.5, mid: mid, size: 11)
        }
        let key = Text(s.key, F.sf(12.5, 650), tone), next = left + key.width + 5
        draw(key, x: left, mid: mid)
        if let detail = s.detail, !detail.isEmpty { text("· " + detail, F.sf(12.5, 500), t.muted, x: next, mid: mid, fit: right - next) }
    }

    // MARK: Question

    /// 12 pt under the header, what it's asking, in a rose wash: who asks, the question, the answers offered, and the
    /// buttons that go to the session.
    private func question(_ q: RunQuestionModel, _ m: RunCardModel) {
        y += 12
        backed(inset: 11, by: { r in
            let shape = rounded(r, 13), wash = rgb(0xEE3459)
            ctx?.fillLinear(shape, [wash.fade(t.isDark ? 0.16 : 0.11), wash.fade(t.isDark ? 0.06 : 0.035)], from: r.origin, to: CGPoint(x: r.maxX, y: r.maxY))
            ctx?.innerStroke(shape, rgb(0xFF6982).fade(t.isDark ? 0.32 : 0.42), width: 0.75)
        }) {
            let mid = take(16, gap: 10).midY
            glyph(.needsInput, t.rose, x: x + 6, mid: mid, size: 12)
            // Another Mac's question without its wording names nobody (and an empty line can't be drawn).
            text(q.asker.isEmpty ? RunWords.needsInput : q.asker, F.sf(12, 650), t.rose, x: x + 18, mid: mid, fit: w - 20)
            y += 6
            question(q, gap: 6)
            runButtons(m, gap: 11)
            y += 11
        }
    }

    // MARK: Hero, meter and limit

    /// 13 pt under the status, the percent at 40pt with its unit raised and its label under; the facts beside it on the
    /// right as a label · value grid.
    private func hero(_ h: RunHeroModel, facts: [RunFactModel]) {
        let grid = CGFloat(facts.count) * 16.5, r = take(max(55, grid), gap: 13)
        heroNumber(h, 40, unit: 17, kern: -1.8, x: x - 1, baseline: baseline(top: r.minY, font: F.tab(40, 700), lineHeight: 34), gap: 3, lift: 2)
        // Values right-aligned, labels right-aligned before the widest value.
        let values = facts.map { Text($0.value, F.tab(11.5, 650), t.ink) }, labels = facts.map { Text($0.label, F.sf(11, 500), t.muted2) }
        let column = right - (zip(facts, values).map { $1.width + ($0.mustHave ? 12 : 0) }.max() ?? 0) - 8
        var mid = r.minY + max(0, (55 - grid) / 2) + 8.25
        for (f, (value, label)) in zip(facts, zip(values, labels)) {
            draw(value, x: right, mid: mid, align: .right)
            if f.mustHave { diamond(x: right - value.width - 7, mid: mid) }
            draw(label, x: column, mid: mid, align: .right)
            mid += 16.5
        }
        let room = facts.isEmpty ? w : column - x - (labels.map(\.width).max() ?? 0) - 14
        text(countsOnly(h.label), F.tab(11.5, 500), t.muted, x: x, mid: r.minY + 48, fit: max(room, 60))
    }

    /// "5 of 10 tasks": the hero's label without "· 3 running", which the status line already says.
    private func countsOnly(_ label: String) -> String {
        label.components(separatedBy: " · ").filter { !$0.hasSuffix(" running") }.joined(separator: " · ")
    }

    /// 12 pt under what's above: the task map with a diamond under each must-have; a plain bar without a map.
    private func meter(_ m: RunCardModel) {
        let track = take(m.segments.isEmpty ? 8 : 16, gap: 12)
        taskMap(m, track)
        guard m.segments.contains(where: \.critical) else { return }
        let mid = take(12).minY + 8
        for (s, cell) in zip(m.segments, Self.cells(m.segments, track: track)) where s.critical {
            let done = s.fill >= 1 && !s.failed
            diamond(x: cell.midX, mid: mid, size: 7.5, done ? t.ink.fade(0.82) : t.muted2, filled: done)
        }
    }

    /// "Pauses 10:30 AM at the 5-hour limit · resumes 11:20 AM" in one amber line; the forecast's
    /// reasoning as its tooltip.
    private func limit(_ l: RunLimitModel) {
        let r = take(30, gap: 10), left = x + 28
        out?.add(r, tooltip: l.note.map { $0 + "." } ?? "Forecast to pause at the 5-hour limit before it finishes.")
        ctx?.box(r, 10, t.amber.fade(t.isDark ? 0.09 : 0.08), stroke: t.amber.fade(t.isDark ? 0.30 : 0.34))
        pause(t.amber, in: CGRect(x + 11, r.midY - 5, 9, 10))
        // Narrower cards say less about which limit.
        let lines = [" at the 5-hour limit", " at the limit", ""].map {
            Text([Text("Pauses \(l.pause)", F.tab(12, 650), t.amber), Text($0, F.sf(12, 500), t.amber),
                  Text(" · resumes \(l.resume)", F.tab(12, 500), t.amber.fade(0.68))])
        }
        if let line = lines.first(where: { $0.width <= right - 10 - left }) ?? lines.last { draw(line, x: left, mid: r.midY) }
    }

    // MARK: Finished

    /// 12 pt under what's above, where the time went: in words, each part with a dot in its colour and on the
    /// right how long the run was open (the one place time open is shown); then as a 4pt bar, the split in
    /// words as its tooltip. Working is the pacing azure's quiet cousin (graphite, since a finished run isn't
    /// progress), waiting on you rose, on a limit amber, idle faint; only the parts worth a mark.
    private func split(_ s: TaskTimeSplit, open: String?) {
        let all: [(word: String, said: String, seconds: Double, color: NSColor)] = [
            ("Working", "working", s.working, t.ink.fade(t.isDark ? 0.62 : 0.55)), ("On you", "waiting on you", s.waitingInput, t.rose),
            ("Limit", "on a limit", s.waitingLimit, t.amber), ("Idle", "idle", s.idle, t.faint),
        ]
        let parts = all.filter { $0.seconds >= 30 }
        guard s.total >= 60, !parts.isEmpty else { return }
        let mid = take(15, gap: 12).midY, bar = take(4, gap: 6)
        out?.add(bar.insetBy(dx: 0, dy: -5), tooltip: parts.map { "\($0.said) \(RunsPresenter.duration($0.seconds))" }.joined(separator: " · "))
        var edge = right, left = x
        trailing(open.map { Text("\($0) open", F.tab(11, 550), t.muted) }, &edge, mid: mid, gap: 12)
        for p in parts {
            let label = Text([Text(p.word + " ", F.sf(11, 600), t.ink.fade(0.8)), Text(RunsPresenter.duration(p.seconds), F.tab(11, 500), t.muted)])
            guard left + 10 + label.width <= edge else { break }
            dot(x: left, mid: mid, d: 6, p.color)
            draw(label, x: left + 10, mid: mid)
            left += 22 + label.width
        }
        let total = parts.reduce(0) { $0 + $1.seconds }, avail = w - 2 * CGFloat(parts.count - 1)
        ctx?.clipped(to: rounded(bar, 2)) {
            var left: CGFloat = 0
            for p in parts {
                let width = max(3, avail * CGFloat(p.seconds / total))
                ctx?.fill(bar.part(left, width: width), p.color)
                left += width + 2
            }
        }
    }

    // MARK: Tasks

    /// "OPEN TASKS · 4" with "4 done ▾" on the right, then each group's title and its rows.
    private func tasks(_ page: RunPageModel, _ m: RunCardModel) {
        guard !page.groups.isEmpty || page.doneCount > 0 else { return }
        let mid = take(16, gap: 14).midY, font = F.tab(11, 600)
        let title = page.groups.contains { $0.id != "~done" } ? "\(page.groupsTitle) · \(page.openCount)" : m.rowsTitle
        text(title.uppercased(), F.sf(9.5, 700), t.muted2, x: x, mid: mid, kern: 0.9)
        if page.doneCount > 0, !page.listsDone {
            // Another Mac's run counts its finished tasks without listing them: nothing to open.
            text("\(page.doneCount) done", font, t.muted, x: right, mid: mid, .right)
        } else if page.doneCount > 0 {
            let label = Text(page.showDone ? "Hide done" : "\(page.doneCount) done", font, t.muted), left = right - 15 - label.width
            out?.add(CGRect(left - 7, mid - 11, label.width + 26, 22), tooltip: page.showDone ? "Hide the finished ones" : "Show the finished ones",
                     action: .toggleRun(m.id), hover: 7)
            draw(label, x: left, mid: mid)
            chevron(page.showDone ? .up : .down, x: right - 6, mid: mid, t.muted)
        }
        y += 2
        for group in page.groups {
            if let title = group.title {
                text(title, F.sf(11, 600), group.id == "~done" ? t.muted : t.muted2, x: x, mid: take(17, gap: 3).minY + 8, fit: w)
            }
            for row in group.rows { taskRow(row, run: m.id) }
        }
        if page.moreOpen > 0 { text("and \(page.moreOpen) more", F.sf(11.5, 500), t.muted, x: x + 17, mid: take(20).midY) }
    }

    // MARK: Lanes

    /// 12 pt under the status, the percent at 24pt with its counts beside it, and the must-haves on the right.
    private func lanesSummary(_ m: RunCardModel, _ page: RunPageModel) {
        y += 12
        guard let hero = m.hero else { return }
        let mid = take(24).midY
        let left = heroNumber(hero, 25, unit: 12.5, kern: -0.9, x: x - 0.5, baseline: mid + F.tab(25, 700).capHeight / 2, gap: 2.5, lift: 1) + 9
        var edge = right
        if let must = page.facts.first(where: \.mustHave) {
            trailing(Text(must.value, F.tab(11.5, 650), t.ink), &edge, mid: mid, gap: 7)
            diamond(x: edge, mid: mid)
            edge -= 17
        }
        text(countsOnly(hero.label), F.tab(11.5, 500), t.muted, x: left, mid: mid + 1, fit: edge - left)
    }

    /// The chart, 14 pt under what's above: times along the top with now as a playhead; a lane per open task with its mark,
    /// title and where it stands, over a track its bars sit on; the limit's pause as a hatched band; the forecast finish as
    /// a dashed line.
    private func lanes(_ l: RunLanesModel) {
        let axis = take(18, gap: 14), body = take(CGFloat(l.lanes.count) * 34, gap: 6)
        /// What every line down the chart covers.
        let chart = CGRect(x, axis.maxY + 1, w, body.height + 3)
        guard let ctx else { return }
        let dark = t.isDark
        func at(_ f: Double) -> CGFloat { x + CGFloat(min(max(f, 0), 1)) * w }

        // Each lane's labels, laid out first so lines through the chart can step around them.
        let rows = l.lanes.enumerated().map { i, lane in
            let color = lane.statusTone == .neutral ? t.ink.fade(0.72) : lane.statusTone == .quiet ? t.muted2 : t.run(lane.statusTone, glyph: lane.glyph)
            let status = Text(lane.status ?? "", F.tab(11, 650), color), meta = Text(lane.meta ?? "", F.tab(11, 500), t.muted2)
            let after = (lane.mustHave ? 13 : 0) + (lane.meta == nil ? 0 : meta.width + 7)
            let title = Text(lane.title, F.sf(11.5, lane.isFinished ? 550 : 600), lane.isFinished || lane.glyph == .planned ? t.muted : t.ink,
                             fit: max(w - 16 - after - (lane.status == nil ? 0 : status.width + 10), 40))
            let labels = [(x - 2)...(x + 20 + title.width + after)] + (lane.status == nil ? [] : [(right - status.width - 5)...(right + 2)])
            return (lane: lane, top: body.minY + CGFloat(i) * 34, title: title, meta: meta, status: status, labels: labels)
        }
        /// A line down the chart that steps around the lanes' labels.
        func down(_ x: CGFloat, from top: CGFloat? = nil, _ color: NSColor, width: CGFloat = 1, dash: [CGFloat]? = nil, cap: CGLineCap = .butt) {
            let p = CGMutablePath()
            var y = top ?? chart.minY
            func segment(to end: CGFloat) { if end > y { p.addPath(line(x, y, x, end)) } }
            for row in rows where row.labels.contains(where: { $0.contains(x) }) {
                segment(to: row.top - 3)
                y = max(y, row.top + 12)
            }
            segment(to: chart.maxY)
            ctx.stroke(p, color, width: width, dash: dash, cap: cap)
        }

        // What's still to come: a faint wash right of now.
        let now = at(l.now)
        if now < right - 2 { ctx.fill(rounded(chart.part(now - x), 4), t.ink.fade(dark ? 0.03 : 0.022)) }
        // The pause band, everywhere but under the lanes' labels.
        if let p = l.pause {
            let band = chart.part(at(p.lowerBound) - x, width: max(at(p.upperBound) - at(p.lowerBound), 2)), clip = CGMutablePath()
            clip.addRect(CGRect(x - 4, chart.minY - 2, w + 8, chart.height + 6))
            for row in rows {
                for span in row.labels { clip.addPath(rounded(CGRect(span.lowerBound, row.top - 3, span.upperBound - span.lowerBound, 15), 4)) }
            }
            ctx.withState {
                ctx.addPath(clip)
                ctx.clip(using: .evenOdd)
                ctx.fill(band, t.amber.fade(dark ? 0.07 : 0.08))
                ctx.hatch(rectangle(band), t.amber.fade(dark ? 0.16 : 0.2), spacing: 5)
                for x in [band.minX, band.maxX] { ctx.stroke(line(x, band.minY, x, band.maxY), t.amber.fade(0.55), width: 1, dash: [3, 3]) }
            }
        }
        // Hours, as faint guides, and the forecast finish.
        for x in l.ticks.filter({ $0.kind == .plain }).map({ at($0.at) }) where x > self.x + 4 && x < right - 4 { down(x, t.ink.fade(dark ? 0.08 : 0.07)) }
        if let finish = l.finish { down(at(finish), t.ink.fade(dark ? 0.45 : 0.35), dash: [2.5, 2.5]) }

        for row in rows {
            let lane = row.lane, mid = row.top + 4.5, next = x + 16 + row.title.width
            glyph(lane.glyph, t.run(lane.tone, glyph: lane.glyph), x: x + 5, mid: mid, size: 10)
            draw(row.title, x: x + 16, mid: mid)
            if lane.mustHave { diamond(x: next + 7, mid: mid, size: 7.5) }
            draw(row.meta, x: next + (lane.mustHave ? 20 : 7), mid: mid)
            draw(row.status, x: right, mid: mid, align: .right)
            // The track the bars sit on.
            let track = CGRect(x, row.top + 17, w, 6)
            ctx.fill(rounded(track, 3), t.ink.fade(dark ? 0.07 : 0.055))
            func bar(_ start: Double, _ end: Double) -> CGRect { track.part(at(start) - x, width: max(at(end) - at(start), 6)) }
            if lane.isFinished {
                // One band where any finished task ran, a dot where each one ended, failures hatched.
                for span in RunLanesModel.merged(lane.bars) { ctx.fill(rounded(bar(span.lowerBound, span.upperBound), 3), t.ink.fade(dark ? 0.26 : 0.18)) }
                for b in lane.bars where b.kind == .failed { failed(rounded(bar(b.start, b.end), 3), 0.3, 0.85) }
                // A dot per task only while they can be told apart.
                for b in lane.bars where lane.bars.count <= RunLanesModel.dotCap {
                    let end = CGPoint(x: max(at(b.end) - 3, at(b.start) + 3), y: track.midY)
                    ctx.fill(circle(end, 2), b.kind == .failed ? t.failure : t.ink.fade(dark ? 0.7 : 0.55))
                }
            } else {
                for b in lane.bars { laneBar(b.kind, bar(b.start, b.end)) }
            }
        }

        // Now: a playhead from the axis down through every lane.
        ctx.withState {
            if dark { ctx.setShadow(offset: .zero, blur: 5, color: white(0.4).cgColor) }
            down(now, from: chart.minY - 1, t.ink.fade(0.9), width: 1.5, cap: .round)
        }
        ticks(l.ticks, in: axis)
    }

    private func laneBar(_ kind: RunLanesModel.BarKind, _ r: CGRect) {
        let shape = rounded(r, 3)
        /// Lit left to right in a meter colour, glowing while it's live.
        func lit(_ state: PacingState, glow: Bool = true) {
            let c = t.pacing(state)
            if glow { ctx?.glow(shape, color: c.glow, blur: 6, base: c.bottom) }
            ctx?.fillHorizontal(shape, [c.bottom, c.top])
        }
        func outlined(_ fill: NSColor, _ stroke: NSColor, dash: [CGFloat]? = nil) {
            ctx?.fill(shape, fill)
            ctx?.stroke(rounded(r.insetBy(dx: 0.5, dy: 0.5), 2.5), stroke, width: 1, dash: dash)
        }
        switch kind {
        case .done: ctx?.fill(shape, t.ink.fade(t.isDark ? 0.42 : 0.30))
        case .running: lit(.plenty)
        case .asking: lit(.veryTight)
        case .held: lit(.tight, glow: false)
        case .failed: failed(shape, 0.35, 0.9)
        case .forecast: outlined(t.azure.fade(t.isDark ? 0.16 : 0.12), t.azure.fade(0.75))
        case .planned: outlined(t.cardSolid.fade(0.7), t.ink.fade(0.4), dash: [2.5, 2])
        }
    }

    /// The axis along the top: now as a filled tag, then the limit, the finish, the start and the
    /// hours where they fit. Each important one keeps a mark even when its label gives way.
    private func ticks(_ ticks: [RunLanesModel.Tick], in axis: CGRect) {
        let order: [RunLanesModel.Tick.Kind] = [.now, .limit, .finish, .start, .plain]
        var taken: [ClosedRange<CGFloat>] = [], said: Set<String> = []
        for tick in order.flatMap({ kind in ticks.filter { $0.kind == kind } }) {
            let now = tick.kind == .now, plain = tick.kind == .plain, start = tick.kind == .start
            // An hour that would repeat a label already on the axis (a span of days) says nothing new.
            if plain, said.contains(tick.label) { continue }
            let color = now ? t.cardSolid : tick.kind == .limit ? t.amber : tick.kind == .finish ? t.ink.fade(0.85) : t.muted2
            let label = Text(tick.label, now ? F.sf(9, 750) : F.tab(9.5, plain || start ? 600 : 700), color, kern: now ? 0.7 : 0.2)
            let width = label.width + (now ? 10 : 0), room: CGFloat = now ? 4 : 3, at = x + CGFloat(min(max(tick.at, 0), 1)) * w
            // Centred on its line; an important one slides to either side of it before giving way.
            let tries = start ? [x] : plain || now ? [at - width / 2] : [at - width / 2, at - 1, at - width + 1]
            let free = tries.map { min(max($0, x), right - width) }.first { left in !taken.contains { $0.overlaps((left - 3)...(left + width + 3)) } }
            guard let left = free else { continue }
            taken.append((left - room)...(left + width + room))
            said.insert(tick.label)
            if now { ctx?.fill(rounded(CGRect(left, axis.midY - 7.5, width, 15), 7.5), t.ink.fade(0.92)) }
            draw(label, x: left + (now ? 5 : 0), mid: axis.midY)
        }
    }

    /// What the chart says in words, wrapped, and how many lanes it left out.
    private func legend(_ l: RunLanesModel, _ page: RunPageModel) {
        func fact(_ label: String, _ before: String, _ after: String) -> Text? {
            page.facts.first { $0.label == label }.map { fact in
                Text([Text(before, F.sf(11.5, 500), t.muted), Text(fact.value, F.tab(11.5, 650), t.ink), Text(after, F.sf(11.5, 500), t.muted)])
            }
        }
        let limit = page.limit.map { Text("Pauses \($0.pause)–\($0.resume) at the 5-hour limit", F.tab(11.5, 600), t.amber) }
        let items = [limit, fact("Done", "Done ", "") ?? fact("Working", "", " working"), fact("Tokens", "", " tokens")].compactMap(\.self)
        /// The limit's has the pause bars before it.
        func mark(_ i: Int) -> CGFloat { i == 0 && limit != nil ? 15 : 0 }
        let placed = flow(items.enumerated().map { $1.width + mark($0) }, gap: 14, width: w)
        if let last = placed.last {
            let r = take(CGFloat(last.line + 1) * 16, gap: 6)
            for (i, at) in placed.enumerated() {
                let mid = r.minY + CGFloat(at.line) * 16 + 8
                if mark(i) > 0 { pause(t.amber, in: CGRect(x + at.x, mid - 4.5, 8, 9)) }
                draw(items[i], x: x + at.x + mark(i), mid: mid)
            }
        }
        if l.moreLanes > 0 {
            text("+ \(l.moreLanes) more task\(l.moreLanes == 1 ? "" : "s") in the list below", F.sf(11.5, 500), t.muted, x: x, mid: take(18).minY + 10)
        }
    }
}
