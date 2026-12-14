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
@MainActor
enum RunPageRenderer {
    /// The run as one card. Returns the height.
    @discardableResult
    static func draw(_ card: RunCardModel, style: RunPageStyle, origin: CGPoint, width: CGFloat, theme t: Theme, ctx: CGContext?,
                     out: RenderOutput? = nil) -> CGFloat {
        Canvas.card(origin, width, provider: card.provider, theme: t, ctx: ctx, out: out) { $0.runPage(card, lanes: style == .lanes) }
    }

    /// "5 of 10 tasks": the hero's label without "· 3 running", which the status line already says.
    static func countsOnly(_ label: String) -> String {
        label.components(separatedBy: " · ").filter { !$0.hasSuffix(" running") }.joined(separator: " · ")
    }
}

private extension Canvas {
    func runPage(_ m: RunCardModel, lanes: Bool) {
        let page = m.page
        y += 13
        runHeader(m, lead: false)
        if m.live {
            // What it's asking leads; otherwise one line of what's going on.
            if let q = m.question {
                y += 12
                question(q, m)
            } else if let status = page?.status {
                self.status(status, m)
            }
            if lanes, let page, let model = page.lanes {
                y += 12
                lanesSummary(m, page)
                y += 14
                self.lanes(model, page)
            } else {
                if let hero = m.hero {
                    y += 13
                    self.hero(hero, facts: page?.facts ?? [])
                }
                meter(m)
                if let limit = page?.limit {
                    y += 10
                    self.limit(limit)
                }
            }
            if m.phase == .yourTurn { runButtons(m, verb: "Reply") }
            if let warning = m.warning, page?.limit == nil {
                y += 10
                callout(warning, tint: t.amber)
            }
        } else {
            if let status = page?.status { self.status(status, m) }
            if let facts = page?.facts, !facts.isEmpty {
                // "56m · 598K tokens · ~$3.83".
                if ctx != nil {
                    let parts = facts.map { [Text($0.value, F.tab(12, 650), t.ink.fade(0.9))] + ($0.label == "Tokens" ? [Text(" tokens", F.sf(12,
                        500), t.muted)] : []) }
                    draw(Text(Array(parts.joined(separator: [Text(" · ", F.sf(12, 500), t.muted2)]))), x: x, mid: y + 5 + 8)
                }
                y += 5 + 16
            }
            // Left with work open: how far it got, and both ways forward.
            if m.actions.resume, m.actions.openSession || m.actions.close {
                meter(m)
                runButtons(m, verb: "Resume")
            }
            if let rc = m.receipt {
                let parts = RunCardRenderer.splitParts(rc.time, theme: t)
                if !parts.isEmpty { split(parts, open: rc.open) }
            }
            if let secondary = m.verdict?.secondary {
                let block = TextBlock(secondary, F.sf(12, 500), t.muted, width: w, lineHeight: 16)
                draw(block, x: x, top: y + 9)
                y += 9 + block.height
            }
        }
        if let page { tasks(page, m) }
        y += 12
    }

    // MARK: Status

    /// 11 pt under the header, one line: a glowing dot (live) or the outcome's glyph (finished), the key in the
    /// state's colour, and what it's about.
    func status(_ s: RunStatusModel, _ m: RunCardModel) {
        let mid = y + 11 + 9
        y += 11 + 18
        guard let ctx else { return }
        let tone = t.run(m.tone, glyph: m.glyph)
        if m.live {
            dot(x: x + 0.5, mid: mid, d: 7, tone, glow: m.tone.calm ? nil : 8)
        } else {
            glyph(m.glyph, tone, center: CGPoint(x: x + 5.5, y: mid), size: 11)
        }
        let kx = x + (m.live ? 7 + 8 : 11 + 7)
        let key = Text(s.key, F.sf(12.5, 650), tone)
        key.draw(x: kx, capCenter: mid, in: ctx)
        if let detail = s.detail, !detail.isEmpty {
            let dx = kx + key.width + 5
            Text("· " + detail, F.sf(12.5, 500), t.muted, fit: right - dx).draw(x: dx, capCenter: mid, in: ctx)
        }
    }

    // MARK: Question

    /// What it's asking, in a rose wash: who asks, the question, the answers offered as plain text
    /// (they're given in the session), and the buttons that go there.
    func question(_ q: RunQuestionModel, _ m: RunCardModel) {
        let pad: CGFloat = 11, inner = w - pad * 2
        let text = TextBlock(q.text, F.sf(13.5, 500), t.ink, width: inner, lineHeight: 18.5, kern: -0.05)
        let offered = offered(q, width: inner)
        let buttons = RunCardRenderer.answerButtons(m)
        let headTop = y + 10
        let textTop = headTop + 16 + 6
        var bottom = textTop + text.height
        let offeredTop = bottom + 6
        if let offered { bottom = offeredTop + offered.height }
        let buttonsTop = bottom + 11
        if !buttons.isEmpty { bottom = buttonsTop + 26 }
        let rect = CGRect(x: x, y: y, width: w, height: bottom + pad - y)
        y += rect.height
        if let ctx {
            let shape = rounded(rect, 13)
            ctx.fillLinear(shape, [rgb(0xEE3459).fade(t.isDark ? 0.16 : 0.11), rgb(0xEE3459).fade(t.isDark ? 0.06 : 0.035)],
                           from: CGPoint(x: rect.minX, y: rect.minY), to: CGPoint(x: rect.maxX, y: rect.maxY))
            ctx.innerStroke(shape, rgb(0xFF6982).fade(t.isDark ? 0.32 : 0.42), width: 0.75)
            glyph(.needsInput, t.rose, center: CGPoint(x: x + pad + 6, y: headTop + 8), size: 12)
            // Another Mac's question without its wording names nobody (and an empty line can't be drawn).
            Text(q.asker.isEmpty ? RunWords.needsInput : q.asker, F.sf(12, 650), t.rose, fit: inner - 20).draw(x: x + pad + 18,
                capCenter: headTop + 8, in: ctx)
            text.draw(x: x + pad, top: textTop, in: ctx)
            offered?.draw(x: x + pad, top: offeredTop, in: ctx)
        }
        pills(buttons, run: m.id, x: x + pad, top: buttonsTop)
    }

    // MARK: Hero

    /// The percent at 40pt with its unit raised and its label under; the facts beside it on the
    /// right as a label · value grid.
    func hero(_ h: RunHeroModel, facts: [RunFactModel]) {
        let numH: CGFloat = 34, labelGap: CGFloat = 7, labelH: CGFloat = 14, factH: CGFloat = 16.5
        let top = y
        y += max(numH + labelGap + labelH, CGFloat(facts.count) * factH)
        guard let ctx else { return }
        let numFont = F.tab(40, 700), unitFont = F.sf(17, 650)
        let num = Text(h.number, numFont, t.ink, kern: -1.8)
        let numBase = baseline(top: top, font: numFont, lineHeight: numH)
        num.draw(x: x - 1, baseline: numBase, in: ctx)
        Text(h.unit, unitFont, t.ink.fade(0.85)).draw(x: x - 1 + num.width + 3, baseline: numBase - numFont.capHeight + 2 + unitFont.capHeight, in: ctx)
        // Facts: values right-aligned, labels right-aligned before the widest value.
        let labelFont = F.sf(11, 500)
        let values = facts.map { Text($0.value, F.tab(11.5, 650), t.ink) }
        let valueW = zip(facts, values).map { $1.width + ($0.mustHave ? 12 : 0) }.max() ?? 0
        let labelsW = facts.map { Text($0.label, labelFont, t.muted2).width }.max() ?? 0
        var fy = top + max(0, (numH + labelGap + labelH - CGFloat(facts.count) * factH) / 2)
        for (f, v) in zip(facts, values) {
            let mid = fy + factH / 2
            v.draw(x: right, capCenter: mid, align: .right, in: ctx)
            if f.mustHave { diamond(center: CGPoint(x: right - v.width - 7, y: mid), size: 8, t.ink.fade(0.8)) }
            Text(f.label, labelFont, t.muted2).draw(x: right - valueW - 8, capCenter: mid, align: .right, in: ctx)
            fy += factH
        }
        let labelRoom = w - (facts.isEmpty ? 0 : valueW + 8 + labelsW + 14)
        Text(RunPageRenderer.countsOnly(h.label), F.tab(11.5, 500), t.muted, fit: max(labelRoom, 60))
            .draw(x: x, capCenter: top + numH + labelGap + labelH / 2, in: ctx)
    }

    // MARK: Meter

    /// 12 pt under what's above: the task map with a diamond under each must-have; a plain bar without a map.
    func meter(_ m: RunCardModel) {
        let track = CGRect(x: x, y: y + 12, width: w, height: m.segments.isEmpty ? 8 : 16)
        taskMap(m, track)
        y = track.maxY
        guard m.segments.contains(where: \.critical) else { return }
        if ctx != nil {
            for (s, cx) in zip(m.segments, RunCardRenderer.centers(m.segments, track: track)) where s.critical {
                let done = s.fill >= 1 && !s.failed
                diamond(center: CGPoint(x: cx, y: y + 4 + 4), size: 7.5, done ? t.ink.fade(0.82) : t.muted2, filled: done)
            }
        }
        y += 4 + 8
    }

    // MARK: Limit

    /// "Pauses 10:30 AM at the 5-hour limit · resumes 11:20 AM" in one amber line; the forecast's
    /// reasoning as its tooltip.
    func limit(_ l: RunLimitModel) {
        let rect = CGRect(x: x, y: y, width: w, height: 30)
        y += 30
        out?.add(rect, tooltip: l.note.map { $0 + "." } ?? "Forecast to pause at the 5-hour limit before it finishes.")
        guard let ctx else { return }
        ctx.box(rect, 10, t.amber.fade(t.isDark ? 0.09 : 0.08), stroke: t.amber.fade(t.isDark ? 0.30 : 0.34))
        Glyph.pause(in: CGRect(x: x + 11, y: rect.midY - 5, width: 9, height: 10), color: t.amber, ctx: ctx)
        let tx = x + 11 + 9 + 8, room = right - 10 - tx
        // Narrower cards say less about which limit.
        let pauses = Text("Pauses \(l.pause)", F.tab(12, 650), t.amber), resumes = Text(" · resumes \(l.resume)", F.tab(12, 500), t.amber.fade(0.68))
        let line = [" at the 5-hour limit", " at the limit"].map { Text([pauses, Text($0, F.sf(12, 500), t.amber), resumes]) }.first { $0.width <= room }
        (line ?? Text([pauses, resumes])).draw(x: tx, capCenter: rect.midY, in: ctx)
    }

    // MARK: Finished

    /// 12 pt under what's above, where the time went: in words, each part with a dot in its colour and on the
    /// right how long the run was open (the one place time open is shown); then as a 4pt bar, the split in
    /// words as its tooltip.
    func split(_ parts: [(label: String, seconds: Double, color: NSColor)], open: String?) {
        let mid = y + 12 + 7.5, bar = CGRect(x: x, y: y + 12 + 15 + 6, width: w, height: 4)
        y = bar.maxY
        out?.add(bar.insetBy(dx: 0, dy: -5), tooltip: parts.map { "\($0.label) \(RunsPresenter.duration($0.seconds))" }.joined(separator: " · "))
        guard let ctx else { return }
        var edge = right
        if let open {
            let o = Text("\(open) open", F.tab(11, 550), t.muted)
            o.draw(x: edge, capCenter: mid, align: .right, in: ctx)
            edge -= o.width + 12
        }
        var px = x
        for p in parts {
            let word = p.label == "waiting on you" ? "On you" : p.label == "on a limit" ? "Limit" : p.label.prefix(1).uppercased() + p.label.dropFirst()
            let label = Text([Text(word + " ", F.sf(11, 600), t.ink.fade(0.8)), Text(RunsPresenter.duration(p.seconds), F.tab(11, 500), t.muted)])
            guard px + 10 + label.width <= edge else { break }
            dot(x: px, mid: mid, d: 6, p.color)
            label.draw(x: px + 10, capCenter: mid, in: ctx)
            px += 10 + label.width + 12
        }
        let total = parts.reduce(0) { $0 + $1.seconds }
        ctx.clipped(to: rounded(bar, 2)) {
            let avail = w - 2 * CGFloat(parts.count - 1)
            var bx = x
            for p in parts {
                let bw = max(3, avail * CGFloat(p.seconds / total))
                ctx.fill(CGRect(x: bx, y: bar.minY, width: bw, height: 4), p.color)
                bx += bw + 2
            }
        }
    }

    // MARK: Tasks

    /// "OPEN TASKS · 4" with "4 done ▾" on the right, then each group's title and its rows.
    func tasks(_ page: RunPageModel, _ m: RunCardModel) {
        guard !page.groups.isEmpty || page.doneCount > 0 else { return }
        let headMid = y + 14 + 8
        let open = page.groups.filter { $0.id != "~done" }
        text(open.isEmpty ? m.rowsTitle.uppercased() : "\(page.groupsTitle.uppercased()) · \(page.openCount)", F.sf(9.5, 700), t.muted2, kern: 0.9,
             x: x, mid: headMid)
        if page.doneCount > 0, !page.listsDone {
            // Another Mac's run counts its finished tasks without listing them: nothing to open.
            text("\(page.doneCount) done", F.tab(11, 600), t.muted, x: right, mid: headMid, align: .right)
        } else if page.doneCount > 0 {
            let label = Text(page.showDone ? "Hide done" : "\(page.doneCount) done", F.tab(11, 600), t.muted)
            let lw = label.width + 6 + 8
            out?.add(CGRect(x: right - lw - 8, y: headMid - 11, width: lw + 12, height: 22),
                     tooltip: page.showDone ? "Hide the finished ones" : "Show the finished ones", action: .toggleRun(m.id), hover: 7)
            draw(label, x: right - 4 - 11 - label.width, mid: headMid)
            chevron(up: page.showDone, center: CGPoint(x: right - 4 - 2, y: headMid), t.muted)
        }
        y += 14 + 16 + 2
        for group in page.groups {
            if let title = group.title {
                if ctx != nil { draw(Text(title, F.sf(11, 600), group.id == "~done" ? t.muted : t.muted2, fit: w), x: x, mid: y + 3 + 8) }
                y += 3 + 17
            }
            group.rows.forEach { taskRow($0, run: m.id) }
        }
        if page.moreOpen > 0 {
            text("and \(page.moreOpen) more", F.sf(11.5, 500), t.muted, x: x + 17, mid: y + 10)
            y += 20
        }
    }

    // MARK: Lanes

    /// The percent at 24pt with its counts beside it, and the must-haves on the right.
    func lanesSummary(_ m: RunCardModel, _ page: RunPageModel) {
        guard let hero = m.hero else { return }
        let mid = y + 12
        y += 24
        guard let ctx else { return }
        let numFont = F.tab(25, 700), unitFont = F.sf(12.5, 650)
        let num = Text(hero.number, numFont, t.ink, kern: -0.9)
        let base = mid + numFont.capHeight / 2
        num.draw(x: x - 0.5, baseline: base, in: ctx)
        let unit = Text(hero.unit, unitFont, t.ink.fade(0.85))
        unit.draw(x: x + num.width + 2, baseline: base - numFont.capHeight + unitFont.capHeight + 1, in: ctx)
        var edge = right
        if let must = page.facts.first(where: \.mustHave) {
            let v = Text(must.value, F.tab(11.5, 650), t.ink)
            v.draw(x: edge, capCenter: mid, align: .right, in: ctx)
            diamond(center: CGPoint(x: edge - v.width - 7, y: mid), size: 8, t.ink.fade(0.8))
            edge -= v.width + 14 + 10
        }
        let lx = x + num.width + 2 + unit.width + 9
        Text(RunPageRenderer.countsOnly(hero.label), F.tab(11.5, 500), t.muted, fit: edge - lx).draw(x: lx, capCenter: mid + 1, in: ctx)
    }

    /// The chart: times along the top with now as a playhead; a lane per open task with its mark,
    /// title and where it stands, over a track its bars sit on; the limit's pause as a hatched
    /// band; the forecast finish as a dashed line; then what the chart says in words.
    func lanes(_ l: RunLanesModel, _ page: RunPageModel) {
        let x = x, w = w, top = y
        let headerH: CGFloat = 18, gap: CGFloat = 6, laneHeight: CGFloat = 34
        let lanesTop = top + headerH + gap
        let lanesH = CGFloat(l.lanes.count) * laneHeight
        let lanesBottom = lanesTop + lanesH - 6
        // Legend items, wrapped.
        let value = F.tab(11.5, 650), word = F.sf(11.5, 500)
        func fact(_ label: String) -> Text? { page.facts.first { $0.label == label }.map { Text($0.value, value, t.ink) } }
        var items: [(text: Text, pause: Bool)] = []
        if let limit = page.limit { items.append((Text("Pauses \(limit.pause)–\(limit.resume) at the 5-hour limit", F.tab(11.5, 600), t.amber), true)) }
        if let done = fact("Done") {
            items.append((Text([Text("Done ", word, t.muted), done]), false))
        } else if let working = fact("Working") {
            items.append((Text([working, Text(" working", word, t.muted)]), false))
        }
        if let tokens = fact("Tokens") { items.append((Text([tokens, Text(" tokens", word, t.muted)]), false)) }
        let placed = flow(items.map { $0.text.width + ($0.pause ? 15 : 0) }, gap: 14, width: w)
        let legendH: CGFloat = items.isEmpty ? 0 : CGFloat(placed[placed.count - 1].line) * 16 + 16
        y += headerH + gap + lanesH + (legendH > 0 ? 6 + legendH : 0) + (l.moreLanes > 0 ? 18 : 0)
        guard let ctx else { return }

        func px(_ f: Double) -> CGFloat { x + CGFloat(min(max(f, 0), 1)) * w }
        let nx = px(l.now)

        // Each lane's labels, laid out first so lines through the chart can step around them.
        let glyphW: CGFloat = 16
        let rows = l.lanes.enumerated().map { i, lane -> (top: CGFloat, status: Text?, title: Text, meta: Text?, spans: [ClosedRange<CGFloat>]) in
            let statusColor: NSColor = lane.statusTone == .neutral ? t.ink.fade(0.72) : lane.statusTone == .quiet ? t.muted2
                : t.run(lane.statusTone, glyph: lane.glyph)
            let status = lane.status.map { Text($0, F.tab(11, 650), statusColor) }
            let meta = lane.meta.map { Text($0, F.tab(11, 500), t.muted2) }
            let metaW = meta.map { $0.width + 7 } ?? 0
            let diamondW: CGFloat = lane.mustHave ? 13 : 0
            let title = Text(lane.title, F.sf(11.5, lane.isFinished ? 550 : 600), lane.isFinished || lane.glyph == .planned ? t.muted : t.ink,
                             fit: max(w - glyphW - metaW - diamondW - (status.map { $0.width + 10 } ?? 0), 40))
            let spans = [(x - 2)...(x + glyphW + title.width + diamondW + metaW + 4)] + (status.map { [(x + w - $0.width - 5)...(x + w + 2)] } ?? [])
            return (lanesTop + CGFloat(i) * laneHeight, status, title, meta, spans)
        }
        /// A vertical line through the chart that steps around the lanes' labels.
        func through(_ lineX: CGFloat, from top: CGFloat, to bottom: CGFloat) -> CGMutablePath {
            let p = CGMutablePath()
            var yy = top
            for row in rows where row.spans.contains(where: { $0.contains(lineX) }) {
                if row.top - 3 > yy { p.addLines(between: [CGPoint(x: lineX, y: yy), CGPoint(x: lineX, y: row.top - 3)]) }
                yy = max(yy, row.top + 12)
            }
            if bottom > yy { p.addLines(between: [CGPoint(x: lineX, y: yy), CGPoint(x: lineX, y: bottom)]) }
            return p
        }

        let chartTop = top + headerH + 1
        // What's still to come: a faint wash right of now.
        if nx < x + w - 2 {
            ctx.fill(rounded(CGRect(x: nx, y: chartTop, width: x + w - nx, height: lanesBottom - chartTop + 4), 4), t.ink.fade(t.isDark ? 0.03 : 0.022))
        }
        // The pause band, everywhere but under the lanes' labels.
        if let p = l.pause {
            ctx.withState {
                let clip = CGMutablePath()
                clip.addRect(CGRect(x: x - 4, y: chartTop - 2, width: w + 8, height: lanesBottom - chartTop + 10))
                for row in rows {
                    for span in row.spans {
                        clip.addPath(rounded(CGRect(x: span.lowerBound, y: row.top - 3, width: span.upperBound - span.lowerBound, height: 15), 4))
                    }
                }
                ctx.addPath(clip)
                ctx.clip(using: .evenOdd)
                let band = CGRect(x: px(p.lowerBound), y: chartTop, width: max(px(p.upperBound) - px(p.lowerBound), 2), height: lanesBottom - chartTop + 4)
                ctx.fill(band, t.amber.fade(t.isDark ? 0.07 : 0.08))
                ctx.hatch(CGPath(rect: band, transform: nil), t.amber.fade(t.isDark ? 0.16 : 0.2), spacing: 5)
                for ex in [band.minX, band.maxX] { ctx.stroke(line(ex, band.minY, ex, band.maxY), t.amber.fade(0.55), width: 1, dash: [3, 3]) }
            }
        }
        // Hours, as faint guides.
        for tick in l.ticks where tick.kind == .plain {
            let gx = px(tick.at)
            guard gx > x + 4, gx < x + w - 4 else { continue }
            ctx.stroke(through(gx, from: chartTop, to: lanesBottom + 4), t.ink.fade(t.isDark ? 0.08 : 0.07), width: 1)
        }
        // The forecast finish.
        if let f = l.finish {
            ctx.stroke(through(px(f), from: chartTop, to: lanesBottom + 4), t.ink.fade(t.isDark ? 0.45 : 0.35), width: 1, dash: [2.5, 2.5])
        }

        // Lanes.
        let trackH: CGFloat = 6
        for (lane, row) in zip(l.lanes, rows) {
            let labelMid = row.top + 4.5
            glyph(lane.glyph, lane.isFinished && lane.glyph == .done ? t.muted : t.run(lane.tone, glyph: lane.glyph), center: CGPoint(x: x + 5,
                y: labelMid), size: 10)
            row.title.draw(x: x + glyphW, capCenter: labelMid, in: ctx)
            var mx = x + glyphW + row.title.width
            if lane.mustHave {
                diamond(center: CGPoint(x: mx + 7, y: labelMid), size: 7.5, t.ink.fade(0.8))
                mx += 13
            }
            row.meta?.draw(x: mx + 7, capCenter: labelMid, in: ctx)
            row.status?.draw(x: x + w, capCenter: labelMid, align: .right, in: ctx)

            // The track the bars sit on.
            let track = CGRect(x: x, y: row.top + 17, width: w, height: trackH)
            ctx.fill(rounded(track, trackH / 2), t.ink.fade(t.isDark ? 0.07 : 0.055))
            func bar(_ start: Double, _ end: Double) -> CGRect {
                CGRect(x: px(start), y: track.minY, width: max(px(end) - px(start), trackH), height: trackH)
            }
            func failed(_ shape: CGPath, _ wash: CGFloat, _ lines: CGFloat) {
                ctx.fill(shape, t.failure.fade(wash))
                ctx.hatch(shape, t.failure.fade(lines))
            }
            if lane.isFinished {
                // One band where any finished task ran, a dot where each one ended, failures hatched.
                for span in RunLanesModel.merged(lane.bars) {
                    ctx.fill(rounded(bar(span.lowerBound, span.upperBound), trackH / 2), t.ink.fade(t.isDark ? 0.26 : 0.18))
                }
                for b in lane.bars where b.kind == .failed { failed(rounded(bar(b.start, b.end), trackH / 2), 0.3, 0.85) }
                // A dot per task only while they can be told apart.
                for b in lane.bars where lane.bars.count <= RunLanesModel.dotCap {
                    let ex = max(px(b.end) - trackH / 2, px(b.start) + trackH / 2)
                    ctx.fill(oval(CGRect(x: ex - 2, y: track.midY - 2, width: 4, height: 4)),
                        b.kind == .failed ? t.failure : t.ink.fade(t.isDark ? 0.7 : 0.55))
                }
                continue
            }
            for b in lane.bars {
                let r = bar(b.start, b.end), shape = rounded(r, trackH / 2)
                /// Lit left to right in a meter colour, glowing while it's live.
                func lit(_ c: PacingColors, glow: Bool = true) {
                    if glow { ctx.glow(shape, color: c.glow, blur: 6, base: c.bottom) }
                    ctx.fillLinear(shape, [c.bottom, c.top], from: CGPoint(x: r.minX, y: r.midY), to: CGPoint(x: r.maxX, y: r.midY))
                }
                func outlined(_ fill: NSColor, _ stroke: NSColor, dash: [CGFloat]? = nil) {
                    ctx.fill(shape, fill)
                    ctx.stroke(rounded(r.insetBy(dx: 0.5, dy: 0.5), trackH / 2 - 0.5), stroke, width: 1, dash: dash)
                }
                switch b.kind {
                case .done: ctx.fill(shape, t.ink.fade(t.isDark ? 0.42 : 0.30))
                case .running: lit(t.pacing(.plenty))
                case .asking: lit(t.pacing(.veryTight))
                case .held: lit(t.pacing(.tight), glow: false)
                case .failed: failed(shape, 0.35, 0.9)
                case .forecast: outlined(t.azure.fade(t.isDark ? 0.16 : 0.12), t.azure.fade(0.75))
                case .planned: outlined(t.cardSolid.fade(0.7), t.ink.fade(0.4), dash: [2.5, 2])
                }
            }
        }

        // Now: a playhead from the axis down through every lane, stepping around labels.
        ctx.withState {
            if t.isDark { ctx.setShadow(offset: .zero, blur: 5, color: white(0.4).cgColor) }
            ctx.stroke(through(nx, from: chartTop - 1, to: lanesBottom + 4), t.ink.fade(0.9), width: 1.5, cap: .round)
        }
        ticks(l.ticks, x: x, w: w, mid: top + headerH / 2)

        // Legend.
        let legendTop = lanesTop + lanesH + (legendH > 0 ? 6 : 0)
        for (item, at) in zip(items, placed) {
            let mid = legendTop + CGFloat(at.line) * 16 + 8
            if item.pause { Glyph.pause(in: CGRect(x: x + at.x, y: mid - 4.5, width: 8, height: 9), color: t.amber, ctx: ctx) }
            item.text.draw(x: x + at.x + (item.pause ? 15 : 0), capCenter: mid, in: ctx)
        }
        if l.moreLanes > 0 {
            Text("+ \(l.moreLanes) more task\(l.moreLanes == 1 ? "" : "s") in the list below", F.sf(11.5, 500), t.muted)
                .draw(x: x, capCenter: legendTop + legendH + 10, in: ctx)
        }
    }

    /// The axis along the top: now as a filled tag, then the limit, the finish, the start and the
    /// hours where they fit. Each important one keeps a mark even when its label gives way.
    func ticks(_ ticks: [RunLanesModel.Tick], x: CGFloat, w: CGFloat, mid: CGFloat) {
        guard let ctx else { return }
        let order: [RunLanesModel.Tick.Kind] = [.now, .limit, .finish, .start, .plain]
        var taken: [ClosedRange<CGFloat>] = []
        var said: Set<String> = []
        for tick in ticks.sorted(by: { order.firstIndex(of: $0.kind)! < order.firstIndex(of: $1.kind)! }) {
            let cx = x + CGFloat(min(max(tick.at, 0), 1)) * w
            if tick.kind == .now {
                let label = Text("NOW", F.sf(9, 750), t.cardSolid, kern: 0.7)
                let tagW = label.width + 10
                let left = min(max(cx - tagW / 2, x), x + w - tagW)
                ctx.fill(rounded(CGRect(x: left, y: mid - 7.5, width: tagW, height: 15), 7.5), t.ink.fade(0.92))
                label.draw(x: left + 5, capCenter: mid, in: ctx)
                taken.append((left - 4)...(left + tagW + 4))
                continue
            }
            let minor = tick.kind == .plain || tick.kind == .start
            let label = Text(tick.label, F.tab(9.5, minor ? 600 : 700), tick.kind == .limit ? t.amber : tick.kind == .finish ? t.ink.fade(0.85) : t.muted2, kern: 0.2)
            // An hour that would repeat a label already on the axis (a span of days) says nothing new.
            guard tick.kind != .plain || !said.contains(tick.label) else { continue }
            // Centred on its line; an important one slides to either side of it before giving way.
            let clamp = { (l: CGFloat) in min(max(l, x), x + w - label.width) }
            let tries = tick.kind == .start ? [x] : tick.kind == .plain ? [clamp(cx - label.width / 2)]
                : [clamp(cx - label.width / 2), clamp(cx - 1), clamp(cx - label.width + 1)]
            guard let left = tries.first(where: { l in !taken.contains { $0.overlaps((l - 3)...(l + label.width + 3)) } }) else { continue }
            taken.append((left - 3)...(left + label.width + 3))
            said.insert(tick.label)
            label.draw(x: left, capCenter: mid, in: ctx)
        }
    }
}
