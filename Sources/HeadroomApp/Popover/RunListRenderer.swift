import AppKit
import HeadroomKit

/// The Runs tab's one list. The most pressing run is opened in place as the lead card (its
/// question and who asks, what's left on your turn, or what it's doing); with nothing live the
/// lead card is the day's receipt. The rest follow as two-line rows under "Needs you", "Working",
/// and each day with its total. Every row and the lead card open the run's own page (`.openRun`).
///
/// Colour: amber only for time and limits, rose only for a question, pearl (ink) for your turn
/// and settled runs, blue for work moving.
extension Canvas {
    /// The whole list. `showFinished` opens the days' folded short sessions.
    func runList(_ page: RunsPageModel, showFinished: Bool = false) {
        guard !page.isEmpty else { return noRuns() }
        let top = y, lead = page.live.first { $0.id == page.leadID }
        func section(_ title: String, _ cards: [RunCardModel], color: NSColor? = nil, total: String? = nil, link: String? = nil, fold: String? = nil,
                     short: [RunCardModel] = []) {
            sectionHeader(title.uppercased(), color ?? t.muted2, total: total, link: link, height: y == top ? 22 : 32)
            card(nil, inset: 4) {
                y += 4
                let top = y
                for m in cards { runRow(m, first: y == top) }
                if let fold { foldRow(fold, open: showFinished, first: y == top) }
                for m in short { runRow(m, first: y == top) }
                y += 4
            }
        }
        if let lead { leadCard(lead) } else if let receipt = page.receipt { self.receipt(receipt) }
        let rest = page.live.filter { $0.id != lead?.id }
        let needsYou = rest.filter { $0.phase == .asks || $0.phase == .yourTurn }, working = rest.filter { $0.phase == .working }
        if !needsYou.isEmpty {
            section("\(lead == nil ? "" : "ALSO ")\(RunWords.needsYouSection) · \(needsYou.count)", needsYou,
                    color: needsYou.contains { $0.phase == .asks } ? t.rose : nil)
        }
        if !working.isEmpty { section("\(RunWords.workingSection) · \(working.count)", working) }
        for day in page.days {
            // The cap is shared: one "more" link, on the first day that has runs past it.
            let fewer = page.allRecent && day.id == page.days.last?.id ? "Show fewer" : nil
            // A day's settled runs, then its short sessions folded into one line that opens them.
            section(day.title, day.cards, total: day.summary, link: day.more > 0 ? "+ \(day.more) more" : fewer, fold: day.shortLine,
                    short: showFinished ? day.short : [])
        }
    }

    /// Nothing tracked yet: what makes a run appear, and one button to set it up.
    private func noRuns() {
        card(nil) {
            y += 16
            glyph(.planned, t.muted, x: x + 9, mid: y + 9, size: 16)
            inset(34) {
                text(RunsPageModel.emptyTitle, F.sf(14, 650), x: x, mid: y + 9, kern: -0.07)
                y += 24
                paragraph(TextBlock(RunsPageModel.emptyBody, F.sf(12, 450), t.muted, width: w, lineHeight: 16))
                y += 12
                pill(RunsPageModel.emptyAction, .azure, x: x, .connectAgents)
            }
            y += 44
        }
    }

    // MARK: Sections

    /// "TODAY" in the charts' caps; on the right the day's total, and a link after it.
    private func sectionHeader(_ label: String, _ color: NSColor, total: String?, link: String?, height: CGFloat) {
        let mid = take(height).maxY - 11, caps = Text(label, F.tab(9.5, 700), color, kern: 0.95)
        draw(caps, x: x + 6, mid: mid)
        var edge = right - 6
        if let link {
            let link = Text(link, F.sf(11.5, 600), t.ink.fade(0.72))
            out?.add(CGRect(edge - link.width - 7, mid - 10, link.width + 14, 20), action: .moreRecent, hover: 7)
            trailing(link, &edge, mid: mid, gap: 10)
        }
        text(total, F.tab(11.5, 550), t.muted, x: edge, mid: mid, .right, fit: edge - x - caps.width - 18)
    }

    // MARK: Rows

    /// The next `height` of a list card, under a hairline from the text to near its end.
    private func line(_ height: CGFloat, first: Bool) -> CGRect {
        if !first { ctx?.fill(CGRect(x + 40, y, w - 48, 0.5), t.separator) }
        return take(height)
    }

    /// The line a day's short sessions fold into.
    private func foldRow(_ text: String, open: Bool, first: Bool) {
        let r = line(38, first: first)
        ctx?.fill(circle(CGPoint(x: x + 19, y: r.midY), 9), t.ink.fade(0.07))
        glyph(.more, t.muted, x: x + 19, mid: r.midY, size: 10)
        self.text(text, F.tab(12, 550), t.muted, x: x + 40, mid: r.midY, fit: w - 70)
        chevron(open ? .up : .down, x: right - 14, mid: r.midY, t.muted2)
        out?.add(r, tooltip: open ? "Fold the short sessions" : "Short sessions that only kept a plan list: show them", action: .toggleFinished, hover: 10)
    }

    /// A two-line row that opens its run's page: the name (two lines before it's cut) and the figure, then the state's
    /// key and what's going on, with the time on the right.
    private func runRow(_ m: RunCardModel, first: Bool) {
        let settled = m.phase == .settled, calm = m.tone.calm, tone = t.run(m.tone, glyph: m.glyph), left = x + 40, icon = x + 19
        let figure = m.line.figure.map { Text($0, F.tab(13, 650), settled ? t.ink.fade(0.85) : m.tone == .warn ? t.amber : t.ink) }
        let end = right - 10 - (figure.map { $0.width + 10 } ?? 0), marked = m.mac.map { !m.title.contains($0) } ?? false
        let title = TextBlock(m.title, F.sf(13, settled ? 550 : 600), settled ? t.ink.fade(0.88) : t.ink, width: max(end - left - (marked ? 20 : 0), 60),
                              lineHeight: 16.5, kern: -0.05, lines: 2)
        let r = line(title.height + 36, first: first), mid = r.minY + 17.25, second = r.maxY - 16.5
        out?.add(r, tooltip: m.tooltip, action: .openRun(m.id), hover: 10)
        guard let ctx else { return }
        if !settled {
            runTile(m, CGRect(icon - 10, mid - 10, 20, 20), badge: true)
        } else {
            // The state as a glyph in a tinted disc; a quiet run's is a moon.
            ctx.fill(circle(CGPoint(x: icon, y: mid), 9), (calm ? t.ink : tone).fade(calm ? 0.08 : 0.15))
            if m.glyph == .stale {
                let moon = CGMutablePath()
                moon.addEllipse(in: CGRect(icon - 4.5, mid - 4.5, 9, 9))
                moon.addEllipse(in: CGRect(icon - 1, mid - 7, 8.5, 8.5))
                ctx.fill(moon, tone, rule: .evenOdd)
            } else {
                glyph(m.glyph, calm ? t.ink.fade(0.72) : tone, x: icon, mid: mid, size: 10)
            }
        }
        draw(title, x: left, top: r.minY + 7.5)
        if marked {
            // The mark sits after a one-line title, else at the right.
            let after = title.height > 17.5 ? end - 16 : left + Text(m.title, F.sf(13, 600), t.ink, kern: -0.05).width + 6
            symbol("desktopcomputer", t.muted, in: CGRect(after, mid - 5.5, 14, 11), weight: .medium)
        }
        var edge = right - 10
        if let figure { draw(figure, x: edge, mid: mid, align: .right) }
        trailing(m.line.time.map { Text($0, F.tab(11.5, 550), t.muted) }, &edge, mid: second, gap: 10)
        // The key in its colour: pearl for neutral, the failure colour for a failure.
        let key = Text(m.line.key, F.tab(11.5, 650), m.line.keyTone == .neutral ? t.ink.fade(0.82) : t.run(m.line.keyTone, glyph: m.glyph), fit: edge - left)
        draw(key, x: left, mid: second)
        let room = edge - left - key.width - 7
        if room > 24 { text(m.line.detail, F.tab(11.5, 500), t.muted, x: left + key.width + 7, mid: second, fit: room) }
    }

    // MARK: Lead card

    /// The most pressing run, opened in place. Clicking it opens its page; its buttons act.
    private func leadCard(_ m: RunCardModel) {
        // The card's region goes in before its buttons', so the buttons win over the card under them.
        card(m.provider, region: HitRegion(rect: .zero, tooltip: m.tooltip, action: .openRun(m.id), hover: 14)) {
            y += 13
            runHeader(m, lead: true)
            y += 11
            if let lead = m.lead { badge(lead, glyph: m.glyph) }
            if let q = m.question {
                // Behind a rose rule: who asks, the question and the answers offered, then the buttons that go to the session.
                y += 10
                let top = y
                inset(12) {
                    if !q.asker.isEmpty { text(q.asker, F.sf(11.5, 600), t.rose, x: x, mid: take(17).minY + 7, fit: w) }
                    question(q, lines: 5, gap: 5)
                }
                ctx?.fill(rounded(CGRect(x, top + 1, 2.5, y - top - 2), 1.25), t.rose)
                runButtons(m, gap: 11)
            }
            if let lead = m.lead, !lead.rows.isEmpty {
                y += 10
                // "WHAT'S LEFT · 3" and up to three of the open tasks, yours first and marked.
                if let title = lead.rowsTitle { text(title.uppercased(), F.tab(9.5, 700), t.muted2, x: x, mid: take(16).minY + 6, kern: 0.9) }
                for row in lead.rows { taskRow(row, run: m.id) }
            }
            leadMeter(m, compact: m.phase == .asks)
            if m.phase == .yourTurn { runButtons(m) }
            if let lead = m.lead, let note = lead.note {
                y += 10
                // One line under the meter: what it's doing, or the limit's pause in amber with its glyph.
                let warn = lead.noteTone == .warn
                if warn { pause(t.amber, in: CGRect(x, y + 3.5, 8, 9)) }
                inset(warn ? 16 : 0) {
                    paragraph(TextBlock(note, F.sf(12, warn ? 600 : 500), warn ? t.amber : t.muted, width: w, lineHeight: 16, lines: 2))
                }
            }
            y += 14
        }
    }

    /// The state as a pill: a dot and the key in a wash of the state's colour (pearl for your turn),
    /// then how long it's been.
    private func badge(_ lead: RunLeadModel, glyph: RunGlyph) {
        let neutral = lead.tone == .neutral, color = neutral ? t.ink : t.run(lead.tone, glyph: glyph)
        let label = Text(lead.badge, F.sf(12, 650), color), r = take(22).part(width: label.width + 31), dark = t.isDark
        ctx?.box(r, 11, color.fade(neutral ? (dark ? 0.10 : 0.07) : dark ? 0.15 : 0.11), stroke: color.fade(neutral ? (dark ? 0.16 : 0.12) : 0.3), 0.75)
        dot(x: r.minX + 8, mid: r.midY, d: 7, color, glow: lead.tone.calm ? nil : 6)
        draw(label, x: r.minX + 21, mid: r.midY)
        text(lead.since, F.tab(11.5, 500), t.muted, x: r.maxX + 8, mid: r.midY, fit: right - r.maxX - 8)
    }

    /// 12 pt under what's above: the percent (or agents finished) with its counts, the time on the right, then
    /// the task map. `compact` keeps it to a line and the map, under a question.
    private func leadMeter(_ m: RunCardModel, compact: Bool) {
        y += 12
        guard let hero = m.hero else { return }
        let font = F.tab(11.5, 500)
        if compact {
            draw(Text([Text(hero.number + hero.unit, F.tab(13, 700), t.ink), Text("  " + hero.label, font, t.muted)]), x: x, mid: y + 8)
            y += 22
        } else {
            let base = baseline(top: y, font: F.tab(32, 700), lineHeight: 30), mid = y + 46
            var edge = right
            heroNumber(hero, 32, unit: 14, kern: -1.4, x: x - 1, baseline: base, gap: 2, lift: 1)
            text(hero.side, F.tab(20, 700), x: right, baseline: base, .right, kern: -0.6)
            trailing(hero.sideCaption.map { Text($0, font, t.muted) }, &edge, mid: mid, gap: 12)
            text(hero.label, font, t.muted, x: x, mid: mid, fit: edge - x)
            y += 59
        }
        taskMap(m, take(12))
    }

    // MARK: The day's receipt

    /// With nothing live: what the day's runs cost, how long the agents worked, a block per run as
    /// wide as its work, and how they ended.
    private func receipt(_ r: RunDayReceipt) {
        card(nil) {
            y += 14
            text(r.title.uppercased(), F.tab(9.5, 700), t.muted2, x: x, mid: y + 6, kern: 0.95)
            y += 24
            // The cost leads when the runs are priced, with the dollar sign raised; else the time worked.
            let font = F.tab(34, 700), signFont = F.sf(16, 650), base = baseline(top: y, font: font, lineHeight: 34), lead = r.cost ?? r.worked
            let priced = lead.hasPrefix("$"), sign = Text(priced ? "$" : "", signFont, t.ink.fade(0.8))
            draw(sign, x: x, baseline: base - font.capHeight + signFont.capHeight)
            text(String(lead.dropFirst(priced ? 1 : 0)), font, x: priced ? x + sign.width + 1 : x, baseline: base, kern: -1.4)
            if r.cost != nil { text(r.worked, F.tab(22, 700), x: right, baseline: base, .right, kern: -0.6) }
            let captions = r.cost == nil ? [r.workedCaption, r.costCaption] : [r.costCaption, r.workedCaption]
            text(captions[0], F.sf(11.5, 500), t.muted, x: x, mid: y + 47)
            text(captions[1], F.sf(11.5, 500), t.muted, x: right, mid: y + 47, .right)
            // A block per run: settled work in pearl, work left open hatched, failures in their colour.
            let track = take(10, gap: 66), dark = t.isDark
            var left: CGFloat = 0
            for (s, width) in zip(r.segments, shareWidths(r.segments.map(\.weight), avail: w, gap: 3, minimum: 6)) {
                let shape = rounded(track.part(left, width: width), 5)
                left += width + 3
                if s.failed {
                    ctx?.fill(shape, t.failure.fade(0.55))
                } else if s.tone == .quiet {
                    ctx?.fill(shape, t.ink.fade(dark ? 0.12 : 0.10))
                    ctx?.hatch(shape, t.ink.fade(dark ? 0.45 : 0.38), spacing: 3.5)
                } else {
                    ctx?.fillVertical(shape, t.ink.fade(dark ? 0.62 : 0.52), t.ink.fade(dark ? 0.48 : 0.40))
                }
            }
            text(r.outcomes, F.tab(12, 550), t.ink.fade(0.8), x: x, mid: y + 17, fit: w)
            y += 38
        }
    }
}

private extension RunCardModel {
    /// What the row says, in words, on hover and to VoiceOver.
    var tooltip: String {
        let parts = [title, line.key.isEmpty ? stateText : line.key, line.detail, phase == .settled ? nil : hero?.label, live ? hero?.sideCaption : nil,
                     page?.limit.map { "pauses \($0.pause) at the 5-hour limit" }, mac.map { "on \($0)" }, subtitle]
        return parts.compactMap(\.self).joined(separator: " · ")
    }
}
