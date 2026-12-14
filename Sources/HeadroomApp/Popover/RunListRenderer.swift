import AppKit
import HeadroomKit

/// The Runs tab's one list. The most pressing run is opened in place as the lead card (its
/// question and who asks, what's left on your turn, or what it's doing); with nothing live the
/// lead card is the day's receipt. The rest follow as two-line rows under "Needs you", "Working",
/// and each day with its total. Every row and the lead card open the run's own page (`.openRun`).
///
/// Colour: amber only for time and limits, rose only for a question, pearl (ink) for your turn
/// and settled runs, blue for work moving.
@MainActor
enum RunListRenderer {
    /// The whole list. `showFinished` opens the days' folded short sessions. Returns the height;
    /// the measuring pass (`ctx == nil`) returns the same height as the drawing one.
    @discardableResult
    static func drawPage(_ page: RunsPageModel, showFinished: Bool = false, origin: CGPoint, width: CGFloat, theme t: Theme,
                         ctx: CGContext?, out: RenderOutput? = nil) -> CGFloat {
        if page.isEmpty { return RunCardRenderer.drawEmpty(origin: origin, width: width, theme: t, ctx: ctx, out: out) }
        let c = Canvas(ctx, t, out, x: origin.x, y: origin.y, w: width)
        let lead = page.leadID.flatMap { id in page.live.first { $0.id == id } }
        if let lead {
            // The card's region goes in before its buttons', so the buttons win over the card under them.
            c.y += Canvas.card(origin, width, provider: lead.provider, theme: t, ctx: ctx, out: out,
                               region: HitRegion(rect: .zero, tooltip: tooltip(lead), action: .openRun(lead.id), hover: 14)) { $0.lead(lead) }
        } else if let receipt = page.receipt {
            c.receipt(receipt)
        }
        var first = lead == nil && page.receipt == nil
        func section(_ label: String, color: NSColor? = nil, right: String? = nil, link: (String, HitRegion.Action)? = nil,
                     _ cards: [RunCardModel], fold: (line: String, after: Int, open: Bool)? = nil) {
            c.sectionHeader(label, color: color ?? t.muted2, right: right, link: link, top: first)
            c.runRows(cards, fold: fold)
            first = false
        }
        let rest = page.live.filter { $0.id != lead?.id }
        let needsYou = rest.filter { $0.phase == .asks || $0.phase == .yourTurn }, working = rest.filter { $0.phase == .working }
        if !needsYou.isEmpty {
            section("\(lead == nil ? "" : "ALSO ")\(RunWords.needsYouSection.uppercased()) · \(needsYou.count)",
                    color: needsYou.contains { $0.phase == .asks } ? t.rose : t.muted2, needsYou)
        }
        if !working.isEmpty { section("\(RunWords.workingSection.uppercased()) · \(working.count)", working) }
        for day in page.days {
            // The cap is shared: one "more" link, on the first day that has runs past it.
            let link: (String, HitRegion.Action)? = day.more > 0 ? ("+ \(day.more) more", .moreRecent)
                : page.allRecent && day.id == page.days.last?.id ? ("Show fewer", .moreRecent) : nil
            // A day's settled runs, then its short sessions folded into one line that opens them.
            section(day.title.uppercased(), right: day.summary, link: link, day.cards + (showFinished ? day.short : []),
                    fold: day.shortLine.map { ($0, day.cards.count, showFinished) })
        }
        return c.y - origin.y
    }

    /// What the row says, in words, on hover and to VoiceOver.
    static func tooltip(_ c: RunCardModel) -> String {
        var parts = [c.title, c.line.key.isEmpty ? c.stateText : c.line.key]
        if let detail = c.line.detail { parts.append(detail) }
        if c.phase != .settled, let label = c.hero?.label { parts.append(label) }
        if let caption = c.hero?.sideCaption, c.live { parts.append(caption) }
        if let limit = c.page?.limit { parts.append("pauses \(limit.pause) at the 5-hour limit") }
        if let mac = c.mac { parts.append("on \(mac)") }
        parts.append(c.subtitle)
        return parts.joined(separator: " · ")
    }
}

private extension Theme {
    /// The colour of a key or badge in `tone`: pearl for neutral, the failure colour for a failure.
    func key(_ tone: RunTone, _ m: RunCardModel) -> NSColor {
        tone == .neutral ? ink.fade(0.82) : run(tone, glyph: m.glyph)
    }
}

private extension Canvas {
    // MARK: Sections

    /// "TODAY" in the charts' caps; on the right the day's total, and a link after it.
    func sectionHeader(_ label: String, color: NSColor, right total: String?, link: (String, HitRegion.Action)?, top: Bool) {
        let h: CGFloat = top ? 22 : 32
        let mid = y + h - 11
        y += h
        let caps = Text(label, F.tab(9.5, 700), color, kern: 0.95)
        draw(caps, x: x + 6, mid: mid)
        var r = right - 6
        if let (text, action) = link {
            let l = Text(text, F.sf(11.5, 600), t.ink.fade(0.72))
            draw(l, x: r, mid: mid, align: .right)
            out?.add(CGRect(x: r - l.width - 7, y: mid - 10, width: l.width + 14, height: 20), action: action, hover: 7)
            r -= l.width + 10
        }
        if let total, ctx != nil { draw(Text(total, F.tab(11.5, 550), t.muted, fit: r - (x + 6 + caps.width + 12)), x: r, mid: mid, align: .right) }
    }

    // MARK: Rows

    static let titleLine: CGFloat = 16.5, rowPadTop: CGFloat = 9, secondLine: CGFloat = 15
    static let tileX: CGFloat = 19, textX: CGFloat = 40

    /// One list card of uniform two-line rows, each opening its run's page: the name (two lines before it's cut)
    /// and the figure, then the state's key and what's going on, with the time on the right. `fold`, after that
    /// many rows, is the line a day's short sessions fold into; the rows past it are those sessions, opened.
    func runRows(_ cards: [RunCardModel], fold: (line: String, after: Int, open: Bool)?) {
        let titles = cards.map { m -> (title: TextBlock, figure: Text?) in
            let figure = m.line.figure.map { Text($0, F.tab(13, 650), m.phase == .settled ? t.ink.fade(0.85) : m.tone == .warn ? t.amber : t.ink) }
            let marked = m.mac.map { !m.title.contains($0) } ?? false
            let room = w - 8 - Self.textX - 10 - (figure.map { $0.width + 10 } ?? 0) - (marked ? 20 : 0)
            return (TextBlock(m.title, F.sf(13, m.phase == .settled ? 550 : 600), m.phase == .settled ? t.ink.fade(0.88) : t.ink,
                              width: max(room, 60), lineHeight: Self.titleLine, kern: -0.05, lines: 2), figure)
        }
        var heights = titles.map { Self.rowPadTop + $0.title.height + 3 + Self.secondLine + 9 }
        if let fold { heights.insert(38, at: fold.after) }
        let h = 4 * 2 + heights.reduce(0, +)
        if let ctx { CardChrome.draw(CGRect(x: x, y: y, width: w, height: h), provider: nil, theme: t, ctx: ctx) }
        var top = y + 4
        y += h
        for (i, rh) in heights.enumerated() {
            let r = CGRect(x: x + 4, y: top, width: w - 4 * 2, height: rh)
            top += rh
            // The hairline between two lines, from the text to near the line's end.
            if i > 0 { ctx?.fill(CGRect(x: r.minX + Self.textX, y: r.minY, width: r.width - Self.textX - 8, height: 0.5), t.separator) }
            if let fold, i == fold.after {
                let disc = CGRect(x: r.minX + Self.tileX - 9, y: r.midY - 9, width: 18, height: 18)
                ctx?.fill(oval(disc), t.ink.fade(0.07))
                glyph(.more, t.muted, center: CGPoint(x: disc.midX, y: disc.midY), size: 10)
                if ctx != nil { draw(Text(fold.line, F.tab(12, 550), t.muted, fit: r.width - Self.textX - 30), x: r.minX + Self.textX, mid: r.midY) }
                chevron(up: fold.open, center: CGPoint(x: r.maxX - 14, y: r.midY), t.muted2)
                out?.add(r, tooltip: fold.open ? "Fold the short sessions" : "Short sessions that only kept a plan list: show them",
                         action: .toggleFinished, hover: 10)
            } else {
                let j = fold.map { i > $0.after ? i - 1 : i } ?? i
                runRow(cards[j], title: titles[j].title, figure: titles[j].figure, r)
                out?.add(r, tooltip: RunListRenderer.tooltip(cards[j]), action: .openRun(cards[j].id), hover: 10)
            }
        }
    }

    func runRow(_ m: RunCardModel, title: TextBlock, figure: Text?, _ r: CGRect) {
        guard let ctx else { return }
        let firstMid = r.minY + Self.rowPadTop + Self.titleLine / 2
        let second = r.minY + Self.rowPadTop + title.height + 3 + Self.secondLine / 2
        let icon = CGPoint(x: r.minX + Self.tileX, y: firstMid), tone = t.run(m.tone, glyph: m.glyph)
        if m.phase != .settled {
            runTile(m, CGRect(x: icon.x - 10, y: icon.y - 10, width: 20, height: 20), badge: true)
        } else {
            // The state as a glyph in a tinted disc; a quiet run's is a moon.
            ctx.fill(circle(icon, 9), (m.tone.calm ? t.ink : tone).fade(m.tone.calm ? 0.08 : 0.15))
            if m.glyph == .stale {
                let moon = CGMutablePath()
                moon.addEllipse(in: CGRect(x: icon.x - 4.5, y: icon.y - 4.5, width: 9, height: 9))
                moon.addEllipse(in: CGRect(x: icon.x - 1, y: icon.y - 7, width: 8.5, height: 8.5))
                ctx.withState {
                    ctx.addPath(moon)
                    ctx.setFillColor(tone.cgColor)
                    ctx.fillPath(using: .evenOdd)
                }
            } else {
                glyph(m.glyph, m.tone.calm ? t.ink.fade(0.72) : tone, center: icon, size: 10)
            }
        }
        let tx = r.minX + Self.textX, edge = r.maxX - 10
        title.draw(x: tx, top: r.minY + Self.rowPadTop - 1.5, in: ctx)
        if let mac = m.mac, !m.title.contains(mac) {
            // The last line's end, roughly: the mark sits after a one-line title, else at the right.
            let lastW = title.height > Self.titleLine + 1 ? 0 : Text(m.title, F.sf(13, 600), t.ink, kern: -0.05).width
            let mx = lastW > 0 ? tx + lastW + 6 : edge - (figure.map { $0.width + 10 } ?? 0) - 16
            CanvasControlView.drawSymbol("desktopcomputer", in: CGRect(x: mx, y: firstMid - 5.5, width: 14, height: 11), color: t.muted, weight: .medium, ctx: ctx)
        }
        figure?.draw(x: edge, capCenter: firstMid, align: .right, in: ctx)
        // The second line: the key in its colour, what's going on, the time on the right.
        var room = edge
        if let time = m.line.time {
            let tt = Text(time, F.tab(11.5, 550), t.muted)
            tt.draw(x: edge, capCenter: second, align: .right, in: ctx)
            room -= tt.width + 10
        }
        let key = Text(m.line.key, F.tab(11.5, 650), t.key(m.line.keyTone, m), fit: room - tx)
        key.draw(x: tx, capCenter: second, in: ctx)
        if let detail = m.line.detail, !detail.isEmpty, room - tx - key.width - 7 > 24 {
            Text(detail, F.tab(11.5, 500), t.muted, fit: room - tx - key.width - 7).draw(x: tx + key.width + 7, capCenter: second, in: ctx)
        }
    }

    // MARK: Lead card

    /// The most pressing run, opened in place. Clicking it opens its page; its buttons act.
    func lead(_ m: RunCardModel) {
        y += 14 - 1
        runHeader(m, lead: true)
        y += 11
        badge(m)
        switch m.phase {
        case .asks:
            if let q = m.question {
                y += 10
                leadQuestion(q, m)
            }
            leadMeter(m, compact: true)
        case .yourTurn:
            if let lead = m.lead, !lead.rows.isEmpty {
                y += 10
                // "WHAT'S LEFT · 3" and up to three of the open tasks, yours first and marked.
                if let title = lead.rowsTitle {
                    text(title.uppercased(), F.tab(9.5, 700), t.muted2, kern: 0.9, x: x, mid: y + 6)
                    y += 16
                }
                lead.rows.forEach { taskRow($0) }
            }
            leadMeter(m, compact: false)
            runButtons(m, verb: "Reply")
        case .working, .settled:
            leadMeter(m, compact: false)
            if let note = m.lead?.note {
                y += 10
                // One line under the meter: what it's doing, or the limit's pause in amber with its glyph.
                let warn = m.lead?.noteTone == .warn
                let block = TextBlock(note, F.sf(12, warn ? 600 : 500), warn ? t.amber : t.muted, width: w - (warn ? 16 : 0), lineHeight: 16, lines: 2)
                if let ctx, warn { Glyph.pause(in: CGRect(x: x, y: y + 3.5, width: 8, height: 9), color: t.amber, ctx: ctx) }
                draw(block, x: x + (warn ? 16 : 0), top: y)
                y += block.height
            }
        }
        y += 14
    }

    /// The state as a pill: a dot and the key in a wash of the state's colour (pearl for your turn),
    /// then how long it's been.
    func badge(_ m: RunCardModel) {
        guard let lead = m.lead else { return }
        defer { y += 22 }
        guard let ctx else { return }
        let neutral = lead.tone == .neutral
        let color = neutral ? t.ink : t.run(lead.tone, glyph: m.glyph)
        let label = Text(lead.badge, F.sf(12, 650), color)
        let pill = CGRect(x: x, y: y, width: 8 + 7 + 6 + label.width + 10, height: 22)
        ctx.box(pill, 11, color.fade(neutral ? (t.isDark ? 0.10 : 0.07) : (t.isDark ? 0.15 : 0.11)),
                stroke: color.fade(neutral ? (t.isDark ? 0.16 : 0.12) : 0.3), 0.75)
        dot(x: pill.minX + 8, mid: pill.midY, d: 7, color, glow: lead.tone.calm ? nil : 6)
        label.draw(x: pill.minX + 8 + 7 + 6, capCenter: pill.midY, in: ctx)
        if let since = lead.since {
            Text(since, F.tab(11.5, 500), t.muted, fit: right - pill.maxX - 8).draw(x: pill.maxX + 8, capCenter: pill.midY, in: ctx)
        }
    }

    /// The question in its own words behind a rose rule, the answers offered, and the buttons
    /// that go to the session.
    func leadQuestion(_ q: RunQuestionModel, _ m: RunCardModel) {
        let tx = x + 12, top = y
        if !q.asker.isEmpty {
            if ctx != nil { draw(Text(q.asker, F.sf(11.5, 600), t.rose, fit: w - 12), x: tx, mid: y + 7) }
            y += 17
        }
        let text = TextBlock(q.text, F.sf(13.5, 500), t.ink, width: w - 12, lineHeight: 18.5, kern: -0.05, lines: 5)
        draw(text, x: tx, top: y)
        y += text.height
        if let offered = offered(q, width: w - 12) {
            y += 5 + offered.height
            draw(offered, x: tx, top: y - offered.height)
        }
        ctx?.fill(rounded(CGRect(x: x, y: top + 1, width: 2.5, height: y - top - 2), 1.25), t.rose)
        let buttons = RunCardRenderer.answerButtons(m)
        guard !buttons.isEmpty else { return }
        pills(buttons, run: m.id, x: x, top: y + 11)
        y += 11 + 26
    }

    /// 12 pt under what's above: the percent (or agents finished) with its counts, the time on the right, then
    /// the task map. `compact` keeps it to a line and the map, under a question.
    func leadMeter(_ m: RunCardModel, compact: Bool) {
        y += 12
        guard let hero = m.hero else { return }
        let numH: CGFloat = compact ? 16 : 30
        let mapTop = y + numH + (compact ? 6 : 9 + 14 + 6)
        defer { y += numH + (compact ? 6 : 9) + 14 * (compact ? 0 : 1) + (compact ? 0 : 6) + 12 }
        guard let ctx else { return }
        if compact {
            Text([Text(hero.number + hero.unit, F.tab(13, 700), t.ink), Text("  " + hero.label, F.tab(11.5, 500), t.muted)])
                .draw(x: x, capCenter: y + numH / 2, in: ctx)
        } else {
            let numFont = F.tab(32, 700), unitFont = F.sf(14, 650)
            let num = Text(hero.number, numFont, t.ink, kern: -1.4)
            let base = baseline(top: y, font: numFont, lineHeight: numH)
            num.draw(x: x - 1, baseline: base, in: ctx)
            Text(hero.unit, unitFont, t.ink.fade(0.85)).draw(x: x - 1 + num.width + 2, baseline: base - numFont.capHeight + 1 + unitFont.capHeight, in: ctx)
            if let side = hero.side { Text(side, F.tab(20, 700), t.ink, kern: -0.6).draw(x: right, baseline: base, align: .right, in: ctx) }
            let labelMid = y + numH + 9 + 7
            let caption = hero.sideCaption.map { Text($0, F.tab(11.5, 500), t.muted) }
            caption?.draw(x: right, capCenter: labelMid, align: .right, in: ctx)
            Text(hero.label, F.tab(11.5, 500), t.muted, fit: w - (caption.map { $0.width + 12 } ?? 0)).draw(x: x, capCenter: labelMid, in: ctx)
        }
        taskMap(m, CGRect(x: x, y: mapTop, width: w, height: 12), barInset: 2)
    }

    // MARK: The day's receipt

    /// With nothing live: what the day's runs cost, how long the agents worked, a block per run as
    /// wide as its work, and how they ended.
    func receipt(_ r: RunDayReceipt) {
        let pad: CGFloat = 14, h: CGFloat = pad + 12 + 12 + 34 + 6 + 14 + 12 + 10 + 10 + 14 + pad
        defer { self.y += h }
        guard let ctx else { return }
        CardChrome.draw(CGRect(x: x, y: y, width: w, height: h), provider: nil, theme: t, ctx: ctx)
        let x = self.x + pad, w = self.w - pad * 2
        var y = self.y + pad
        Text(r.title.uppercased(), F.tab(9.5, 700), t.muted2, kern: 0.95).draw(x: x, capCenter: y + 6, in: ctx)
        y += 12 + 12
        let bigFont = F.tab(34, 700)
        let base = baseline(top: y, font: bigFont, lineHeight: 34)
        // The cost leads when the runs are priced, with the dollar sign raised; else the time worked.
        let lead = r.cost ?? r.worked
        if lead.hasPrefix("$") {
            let sign = Text("$", F.sf(16, 650), t.ink.fade(0.8))
            sign.draw(x: x, baseline: base - bigFont.capHeight + F.sf(16, 650).capHeight, in: ctx)
            Text(String(lead.dropFirst()), bigFont, t.ink, kern: -1.4).draw(x: x + sign.width + 1, baseline: base, in: ctx)
        } else {
            Text(lead, bigFont, t.ink, kern: -1.4).draw(x: x, baseline: base, in: ctx)
        }
        if r.cost != nil { Text(r.worked, F.tab(22, 700), t.ink, kern: -0.6).draw(x: x + w, baseline: base, align: .right, in: ctx) }
        y += 34 + 6
        Text(r.cost != nil ? r.costCaption : r.workedCaption, F.sf(11.5, 500), t.muted).draw(x: x, capCenter: y + 7, in: ctx)
        Text(r.cost != nil ? r.workedCaption : r.costCaption, F.sf(11.5, 500), t.muted).draw(x: x + w, capCenter: y + 7, align: .right, in: ctx)
        y += 14 + 12
        // A block per run: settled work in pearl, work left open hatched, failures in their colour.
        var bx = x
        for (s, bw) in zip(r.segments, shareWidths(r.segments.map(\.weight), avail: w, gap: 3, minimum: 6)) {
            let shape = rounded(CGRect(x: bx, y: y, width: bw, height: 10), 5)
            bx += bw + 3
            if s.failed {
                ctx.fill(shape, t.failure.fade(0.55))
            } else if s.tone == .quiet {
                ctx.fill(shape, t.ink.fade(t.isDark ? 0.12 : 0.10))
                ctx.hatch(shape, t.ink.fade(t.isDark ? 0.45 : 0.38), spacing: 3.5)
            } else {
                ctx.fillVertical(shape, t.ink.fade(t.isDark ? 0.62 : 0.52), t.ink.fade(t.isDark ? 0.48 : 0.40))
            }
        }
        y += 10 + 10
        Text(r.outcomes, F.tab(12, 550), t.ink.fade(0.8), fit: w).draw(x: x, capCenter: y + 7, in: ctx)
    }
}
