import AppKit
import HeadroomKit

extension Theme {
    /// Vermilion: serious, and plainly not the rose that means "needs you".
    var failure: NSColor { isDark ? rgb(0xFF6B4A) : rgb(0xC22E14) }

    /// A run tone's colour; `.alert` on a failure (`.failed`, `.partial`) is the failure colour, not
    /// rose: rose is only ever a question.
    func run(_ tone: RunTone, glyph: RunGlyph? = nil) -> NSColor {
        switch tone {
        case .progress: azure
        case .neutral: ink
        case .warn: amber
        case .alert: glyph == .failed || glyph == .partial ? failure : rose
        case .quiet: muted
        }
    }

    /// The meter colours a task cell or bar is lit in.
    func cell(_ tone: RunTone) -> PacingColors { pacing(tone == .alert ? .veryTight : tone == .warn ? .tight : .plenty) }
}

/// The Runs tab's shared pieces: the empty state, the task map, buttons, task rows and state glyphs.
/// The list (`RunListRenderer`) and a run's page (`RunPageRenderer`) are drawn from these.
@MainActor
enum RunCardRenderer {
    /// A task row, the note line under it, and the indent per level.
    static let rowHeight: CGFloat = 23, detailHeight: CGFloat = 14, indent: CGFloat = 16
    /// The header's "↗" and "···" buttons.
    static let buttonSize: CGFloat = 26

    /// Nothing tracked yet: what makes a run appear, and one button to set it up.
    static func drawEmpty(origin: CGPoint, width: CGFloat, theme: Theme, ctx: CGContext?, out: RenderOutput?) -> CGFloat {
        Canvas.card(origin, width, provider: nil, theme: theme, ctx: ctx, out: out) { c in
            let t = c.t, tx = c.x + 34, top = c.y + 16
            let body = TextBlock(RunsPageModel.emptyBody, F.sf(12, 450), t.muted, width: c.w - 34, lineHeight: 16)
            c.glyph(.planned, t.muted, center: CGPoint(x: c.x + 9, y: top + 9), size: 16)
            c.text(RunsPageModel.emptyTitle, F.sf(14, 650), t.ink, kern: -0.07, x: tx, mid: top + 9)
            c.draw(body, x: tx, top: top + 18 + 6)
            let button = pillRect(RunsPageModel.emptyAction, x: tx, top: top + 18 + 6 + body.height + 12)
            c.out?.add(button, action: .connectAgents)
            c.pill(RunsPageModel.emptyAction, button)
            c.y = button.minY + 28 + 16
        }
    }

    /// `pearl`: ink filled, the primary way forward on a calm run (your turn, left).
    enum PillStyle { case azure, rose, plain, pearl }

    /// A way forward on a run: where it goes, and what it says on hover.
    typealias Button = (label: String, kind: HitRegion.RunButton, style: PillStyle, tip: String)

    static func pillRect(_ label: String, x: CGFloat, top: CGFloat) -> CGRect {
        CGRect(x: x, y: top, width: Text(label, F.sf(12, 650), .black).width + 26, height: 26)
    }

    /// A run's ways forward. A question's (no `verb`): to the session where it's answered, and a resume command.
    /// Your turn's and a left run's: back to the session ("Reply" on your turn, "Resume" once it has ended), close,
    /// and the resume command.
    static func buttons(_ m: RunCardModel, verb: String? = nil) -> [Button] {
        let app = m.provider?.toolName ?? "session"
        let open: Button = verb.map { ("\($0) in \(app) \u{2197}", .openSession, .pearl, "Opens the session to pick it up") }
            ?? ("Answer in \(app) \u{2197}", .openSession, .rose, "Opens the session, where the question is answered")
        let close: Button = (RunWords.close, .close, .plain, "Closes the run: its open tasks are set aside")
        return (m.actions.openSession ? [open] : []) + (verb != nil && m.actions.close ? [close] : [])
            + (m.actions.copyResume ? [("Copy resume", .copyResume, .plain, "Copies a command that resumes the session")] : [])
    }

    /// The parts of the run's time worth a mark: working in the pacing azure's quiet cousin
    /// (graphite, since a finished run isn't progress), waiting on you in rose, on a limit in
    /// amber, idle faint.
    static func splitParts(_ s: TaskTimeSplit, theme t: Theme) -> [(label: String, seconds: Double, color: NSColor)] {
        guard s.total >= 60 else { return [] }
        let all: [(label: String, seconds: Double, color: NSColor)] = [
            ("working", s.working, t.ink.fade(t.isDark ? 0.62 : 0.55)), ("waiting on you", s.waitingInput, t.rose),
            ("on a limit", s.waitingLimit, t.amber), ("idle", s.idle, t.faint),
        ]
        return all.filter { $0.seconds >= 30 }
    }

    /// Each segment's cell on `track`: 3 pt inside it, as wide as its share.
    static func cells(_ segs: [RunSegment], track: CGRect) -> [CGRect] {
        let gap: CGFloat = segs.count > 20 ? 2 : 3
        var x = track.minX + 3
        return shareWidths(segs.map(\.weight), avail: track.width - 6, gap: gap, minimum: 5).map { width in
            defer { x += width + gap }
            return CGRect(x: x, y: track.minY + 3, width: width, height: track.height - 6)
        }
    }
}

extension Canvas {
    // MARK: Header

    /// Tile, the name (two lines at most) and where it runs; "↗" to the session and, on the run's own
    /// page, "···" on the right. `lead` is the list's lead card: a larger tile, and no menu.
    func runHeader(_ m: RunCardModel, lead: Bool) {
        let size = RunCardRenderer.buttonSize, tile: CGFloat = lead ? 26 : 24
        var edge = right
        var buttons: [(CGRect, String)] = []
        func button(_ symbol: String, _ tooltip: String, _ action: HitRegion.Action, gap: CGFloat) {
            let r = CGRect(x: edge - size, y: lead ? y : y - 1, width: size, height: size)
            out?.add(r.insetBy(dx: -2, dy: -2), tooltip: tooltip, action: action, hover: 9)
            buttons.append((r, symbol))
            edge = r.minX - gap
        }
        if !lead, m.actions.any { button("ellipsis", "More", .runMenu(m.id), gap: 4) }
        if m.actions.openSession {
            button("arrow.up.forward.app", !lead ? "Open session" : m.actions.resume ? "Resume the session" : "Open the session",
                   .runButton(m.id, .openSession), gap: 0)
        }
        if !buttons.isEmpty { edge -= 8 }
        let tx = x + tile + 10
        let title = TextBlock(m.title, F.sf(14.5, 650), t.ink, width: edge - tx, lineHeight: 18, kern: -0.08, lines: 2)
        defer { y += max(tile, title.height + 2 + 14) }
        guard let ctx else { return }
        // Under the buttons only when the title took two lines. Its " · " parts drop off the end until it fits
        // (so "updated 8m ago" goes whole rather than as "upda…"), and a single part too long is cut.
        let subWidth = (title.height > 18 ? right : edge) - tx
        var parts = m.subtitle.components(separatedBy: " · ")
        while parts.count > 1, Text(parts.joined(separator: " · "), F.sf(11.5, 500), t.muted).width > subWidth { parts.removeLast() }
        runTile(m, CGRect(x: x, y: lead ? y + 1 : y, width: tile, height: tile))
        title.draw(x: tx, top: y - 1.5, in: ctx)
        draw(Text(parts.joined(separator: " · "), F.sf(11.5, 500), t.muted, fit: subWidth), x: tx, mid: y + title.height + 2 + 5.5)
        for (r, symbol) in buttons {
            ctx.box(r, 8, t.chipFill, stroke: t.chipBorder)
            let s: CGFloat = symbol == "ellipsis" ? 4.5 : 13.5
            CanvasControlView.drawSymbol(symbol, in: CGRect(x: r.midX - 7.5, y: r.midY - s / 2, width: 15, height: s), color: t.ink.fade(0.72),
                                         weight: .semibold, ctx: ctx)
        }
    }

    /// The provider's tile; a run with no known provider gets its state glyph on a plain tile. `badge`
    /// puts the state as a dot on the tile's corner, as an app badge sits.
    func runTile(_ m: RunCardModel, _ rect: CGRect, badge: Bool = false) {
        guard let ctx else { return }
        let tone = t.run(m.tone, glyph: m.glyph)
        guard let p = m.provider else {
            ctx.fill(rounded(rect, rect.width * 0.27), t.chipFill)
            return glyph(m.glyph, tone, center: CGPoint(x: rect.midX, y: rect.midY), size: rect.width * 0.5)
        }
        BrandMark.drawTile(p, in: rect, theme: t, ctx: ctx)
        guard badge else { return }
        let d = (rect.width * 0.45).rounded()
        let dot = CGRect(x: rect.maxX - d * 0.67, y: rect.maxY - d * 0.67, width: d, height: d)
        ctx.fill(oval(dot.insetBy(dx: -1.5, dy: -1.5)), t.cardSolid)
        ctx.fill(oval(dot), m.tone == .neutral ? t.ink.fade(0.85) : tone, shadow: m.tone.calm ? nil : tone.fade(0.8), blur: 5)
    }

    // MARK: Callout

    /// A warning in Pace's callout grammar: a tile in `tint` with the warning glyph (or a spark) and the sentence.
    func callout(_ text: String, tint: NSColor, spark: Bool = false) {
        let block = TextBlock(text, F.sf(12.5, 500), t.ink.fade(0.92), width: w - 22 - 22 - 10, lineHeight: 16)
        let rect = CGRect(x: x, y: y, width: w, height: max(38, block.height + 16))
        y += rect.height
        guard let ctx else { return }
        ctx.box(rect, 12, tint.fade(t.isDark ? 0.10 : 0.08), stroke: tint.fade(t.isDark ? 0.26 : 0.30))
        let icon = CGRect(x: rect.minX + 10, y: rect.midY - 11, width: 22, height: 22)
        ctx.fill(rounded(icon, 6.5), tint.fade(0.18))
        if spark {
            Glyph.spark(in: icon.insetBy(dx: 6, dy: 6), color: tint, ctx: ctx)
        } else {
            Glyph.warning(in: icon.insetBy(dx: 4.5, dy: 4.5), fill: tint, ink: t.cardSolid, ctx: ctx)
        }
        block.draw(x: icon.maxX + 10, top: rect.midY - block.height / 2, in: ctx)
    }

    // MARK: Buttons

    /// A compact button: azure (the popover's primary, as in the update banner), rose (act on a
    /// question), pearl or plain.
    func pill(_ label: String, _ r: CGRect, style: RunCardRenderer.PillStyle = .azure) {
        guard let ctx else { return }
        let shape = rounded(r, r.height / 2)
        var ink = NSColor.white
        switch style {
        case .azure, .rose:
            let azure = t.pacing(.plenty)
            let (top, bottom, glow) = style == .azure ? (azure.top, azure.bottom, azure.glow)
                : (t.isDark ? rgb(0xFF7F95) : rgb(0xE23A5C), t.isDark ? rgb(0xE8445F) : rgb(0xC81C40), t.rose)
            ctx.fill(shape, bottom, shadow: glow.fade(0.45), blur: 8, dy: 2)
            ctx.fillVertical(shape, top, bottom)
            ctx.topLight(shape, r, white(0.35))
        case .pearl:
            ctx.fill(shape, t.isDark ? rgb(0xF4F4F6) : rgb(0x1C1C1E), shadow: black(t.isDark ? 0.4 : 0.12), blur: 4, dy: 1)
            if t.isDark { ink = rgb(0x1C1C1E) }
        case .plain:
            ctx.fill(shape, t.isDark ? white(0.08) : white(0.85))
            ctx.innerStroke(shape, t.isDark ? white(0.10) : black(0.08), width: 0.75)
            ink = t.ink
        }
        Text(label, F.sf(12, 650), ink).draw(x: r.midX, capCenter: r.midY, align: .center, in: ctx)
    }

    /// `buttons` in a row from `x`, each a region on run `id`. Ones that would pass `limit` are left out: what
    /// doesn't fit stays on the run's page and its menu.
    func pills(_ buttons: [RunCardRenderer.Button], run id: String, x: CGFloat, top: CGFloat, limit: CGFloat = .infinity) {
        var bx = x
        for b in buttons {
            let r = RunCardRenderer.pillRect(b.label, x: bx, top: top)
            guard r.maxX <= limit else { break }
            out?.add(r, tooltip: b.tip, action: .runButton(id, b.kind), hover: r.height / 2)
            pill(b.label, r, style: b.style)
            bx = r.maxX + 8
        }
    }

    /// The run's buttons (`RunCardRenderer.buttons`) in a row, `gap` under what's above. Your turn's stop at the card's edge.
    func runButtons(_ m: RunCardModel, verb: String? = nil, gap: CGFloat = 12) {
        let buttons = RunCardRenderer.buttons(m, verb: verb)
        guard !buttons.isEmpty else { return }
        pills(buttons, run: m.id, x: x, top: y + gap, limit: verb == nil ? .infinity : right)
        y += gap + 26
    }

    /// "Offered: A · B": a question's answers as plain text (they're given in the session).
    func offered(_ q: RunQuestionModel, width: CGFloat) -> TextBlock? {
        guard !q.options.isEmpty else { return nil }
        return TextBlock(Text([Text("Offered: ", F.sf(11.5, 500), t.muted), Text(q.options.joined(separator: " · "), F.sf(11.5, 600),
            t.ink.fade(0.78))]).string,
                         width: width, lineHeight: 15.5)
    }

    // MARK: Map

    /// The task map in the meter's own grammar: the recessed track, closed work lit with the azure
    /// glow, work under way filled as far as it has got, untouched cells empty; a cell that needs you
    /// in rose, one that's stuck in amber, a failure hatched in vermilion. One cell per counted task,
    /// as wide as its share. Without task shares, `bar` stands in.
    func taskMap(_ m: RunCardModel, _ rect: CGRect, barInset: CGFloat = 0) {
        guard let ctx else { return }
        let segs = m.segments
        guard !segs.isEmpty else {
            let f = m.hero?.fraction ?? 0
            return progressBar(m.bar ?? TaskProgress(done: f, inFlight: 0, estimate: f), rect.insetBy(dx: 0, dy: barInset))
        }
        ctx.track(rounded(rect, 8), t)
        let n = segs.count, innerR: CGFloat = n > 12 ? 2 : 3
        for (i, (s, r)) in zip(segs, RunCardRenderer.cells(segs, track: rect)).enumerated() {
            let shape = rounded(r, left: i == 0 ? 5 : innerR, right: i == n - 1 ? 5 : innerR)
            ctx.fill(shape, t.meterEmpty)
            let f = CGFloat(min(max(s.fill, 0), 1))
            guard !s.failed else { failed(shape, 0.35, 0.85); continue }
            guard f > 0 else { continue }
            let pc = t.cell(s.tone)
            let (top, bottom) = s.tone == .quiet ? (t.muted.fade(0.7), t.muted.fade(0.5)) : (pc.top, pc.bottom)
            if f >= 1 {
                if s.tone != .quiet { ctx.glow(shape, color: pc.glow, blur: 8, base: bottom) }
                ctx.fillVertical(shape, top, bottom)
                ctx.topLight(shape, r, white(0.5))
            } else {
                // Under way: the cell's colour as a wash, lit as far as it has got.
                ctx.clipped(to: shape) {
                    ctx.fill(r, bottom.fade(t.isDark ? 0.22 : 0.16))
                    ctx.fillVertical(CGPath(rect: CGRect(x: r.minX, y: r.minY, width: max(r.width * f, 3), height: r.height), transform: nil), top, bottom)
                }
            }
        }
    }

    /// Done solid, in flight a lighter wash of the same blue, not started the empty track.
    func progressBar(_ p: TaskProgress, _ r: CGRect) {
        guard let ctx else { return }
        let track = rounded(r, r.height / 2)
        ctx.fill(track, t.meterTrack)
        if t.isDark { ctx.innerStroke(track, t.meterTrackBorder, width: 0.5) }
        let colors = t.pacing(.plenty)
        let done = r.width * CGFloat(min(max(p.done, 0), 1))
        let flight = r.width * CGFloat(min(max(p.inFlight, 0), 1 - min(max(p.done, 0), 1)))
        ctx.clipped(to: track) {
            if flight > 0 { ctx.fill(CGRect(x: r.minX + done, y: r.minY, width: flight, height: r.height), colors.bottom.fade(t.isDark ? 0.32 : 0.22)) }
            if done > 0 {
                ctx.fillVertical(rounded(CGRect(x: r.minX, y: r.minY, width: max(done, r.height), height: r.height), r.height / 2), colors.top, colors.bottom)
            }
        }
    }

    /// A failure's texture: a wash of the failure colour, hatched in it.
    func failed(_ shape: CGPath, _ wash: CGFloat, _ lines: CGFloat) {
        ctx?.fill(shape, t.failure.fade(wash))
        ctx?.hatch(shape, t.failure.fade(lines))
    }

    /// One line cut with an ellipsis to `fit`, its capitals centered on `mid`.
    func text(_ s: String, _ font: NSFont, _ color: NSColor, x: CGFloat, mid: CGFloat, align: NSTextAlignment = .left, fit: CGFloat) {
        if ctx != nil { draw(Text(s, font, color, fit: fit), x: x, mid: mid, align: align) }
    }

    /// The hero's number from `x` with its unit raised to the number's cap line, `lift` under it. Returns where the unit ends.
    @discardableResult
    func heroNumber(_ h: RunHeroModel, _ size: CGFloat, unit unitSize: CGFloat, kern: CGFloat, x: CGFloat, baseline: CGFloat, gap: CGFloat,
                    lift: CGFloat) -> CGFloat {
        let font = F.tab(size, 700), unitFont = F.sf(unitSize, 650)
        let number = Text(h.number, font, t.ink, kern: kern), unit = Text(h.unit, unitFont, t.ink.fade(0.85))
        draw(number, x: x, baseline: baseline)
        draw(unit, x: x + number.width + gap, baseline: baseline - font.capHeight + lift + unitFont.capHeight)
        return x + number.width + gap + unit.width
    }

    /// The must-have mark: a small diamond.
    func diamond(center c: CGPoint, size s: CGFloat, _ color: NSColor, filled: Bool = true) {
        let p = polyline([(c.x, c.y - s / 2), (c.x + s * 0.4, c.y), (c.x, c.y + s / 2), (c.x - s * 0.4, c.y)], closed: true)
        if filled { ctx?.fill(p, color) } else { ctx?.stroke(p, color, width: 1.1, join: .round) }
    }

    // MARK: Rows

    /// A task row at the cursor: its mark, title and figures, then its note, or its details in full once
    /// opened. On a run's page (`run` is its id) a row that opens is a region that toggles them.
    func taskRow(_ row: RunRowModel, run: String? = nil) {
        let rowHeight = RunCardRenderer.rowHeight, labelWidth: CGFloat = 86
        let ix = x + CGFloat(row.depth) * RunCardRenderer.indent, titleX = ix + 17
        // An opened row's labelled lines stand in for the one-line note.
        let px = titleX - 8, pw = right - px
        let lines = run == nil ? nil : row.details?.map {
            (Text($0.label, F.sf(10.5, 650), t.muted), TextBlock($0.value, F.sf(11.5, 500), t.ink.fade(0.86), width: w - 17 + 8 - 20 - labelWidth,
                lineHeight: 15))
        }
        let panel = lines.map { 8 + $0.reduce(0) { $0 + $1.1.height } + CGFloat(max($0.count - 1, 0)) * 4 + 8 }
        let h = rowHeight + (panel.map { $0 + 4 } ?? (row.detail == nil ? 0 : RunCardRenderer.detailHeight))
        defer { y += h + 2 }
        if let ctx {
            let mid = y + rowHeight / 2
            let summary = row.kind != .task
            glyph(row.glyph, summary ? t.muted2 : row.glyph == .done ? t.muted : t.run(row.tone, glyph: row.glyph), center: CGPoint(x: ix + 5,
                y: mid), size: 10)
            // Right side: the disclosure, then tokens, then steps.
            var edge = right
            if row.opens {
                let c = CGPoint(x: edge - 3.5, y: mid)
                ctx.stroke(lines != nil ? polyline([(c.x - 3, c.y - 1.5), (c.x, c.y + 1.5), (c.x + 3, c.y - 1.5)])
                    : polyline([(c.x - 1.5, c.y - 3), (c.x + 1.5, c.y), (c.x - 1.5, c.y + 3)]), t.muted2, width: 1.4, cap: .round, join: .round)
                edge -= 7 + 8
            }
            for figure in [row.tokens.map { Text($0, F.tab(11, 500), t.muted2) }, row.steps.map { Text($0, F.tab(11.5, 600),
                t.ink.fade(row.quiet ? 0.45 : 0.7)) }] {
                guard let figure else { continue }
                figure.draw(x: edge, capCenter: mid, align: .right, in: ctx)
                edge -= figure.width + 8
            }
            let markerColor = row.marker == "critical" ? t.ink.fade(0.8) : t.muted
            let marker = row.marker.map { Text($0.uppercased(), F.sf(8, 700), markerColor, kern: 0.5) }
            let title = Text(row.title, summary ? F.sf(12, 500) : F.sf(12.5, 550), summary || row.quiet ? t.muted : t.ink,
                             fit: edge - titleX - (marker.map { $0.width + 10 + 6 } ?? 0))
            title.draw(x: titleX, capCenter: mid, in: ctx)
            if let marker {
                let r = CGRect(x: titleX + title.width + 6, y: mid - 6.5, width: marker.width + 10, height: 13)
                ctx.fill(rounded(r, 4), markerColor.fade(0.12))
                marker.draw(x: r.midX + 0.25, capCenter: r.midY, align: .center, in: ctx)
            }
            if let lines, let panel {
                ctx.fill(rounded(CGRect(x: px, y: y + rowHeight - 1, width: pw, height: panel), 9), t.isDark ? white(0.045) : black(0.035))
                var ly = y + rowHeight - 1 + 8
                for (label, value) in lines {
                    label.draw(x: px + 10, capCenter: ly + 7.5, in: ctx)
                    value.draw(x: px + 10 + labelWidth, top: ly, in: ctx)
                    ly += value.height + 4
                }
            } else if let detail = row.detail {
                text(detail, F.sf(11, 500), row.detailTone == .quiet ? t.muted : t.run(row.detailTone, glyph: row.glyph), x: titleX,
                     mid: y + rowHeight + 1, fit: right - titleX)
            }
        }
        if let run, row.opens {
            out?.add(CGRect(x: x - 7, y: y, width: w + 14, height: h + 2), tooltip: row.details == nil ? "Show details" : "Hide details",
                     action: .toggleRow(run, row.id), hover: 8)
        }
    }

    // MARK: Pieces

    func chevron(up: Bool, center c: CGPoint, _ color: NSColor) {
        // Flipped: +y is down, so a chevron pointing up has its tips below its point.
        let dy: CGFloat = up ? -2 : 2
        ctx?.stroke(polyline([(c.x - 4, c.y - dy), (c.x, c.y + dy), (c.x + 4, c.y - dy)]), color, width: 1.5, cap: .round, join: .round)
    }

    /// A state mark drawn in a `size` box around `center`.
    func glyph(_ g: RunGlyph, _ c: NSColor, center: CGPoint, size s: CGFloat) {
        guard let ctx else { return }
        let k = s / 10
        func ring(_ r: CGFloat, dx: CGFloat = 0, dy: CGFloat = 0) -> CGPath { circle(CGPoint(x: center.x + dx, y: center.y + dy), r) }
        func path(_ pts: [(CGFloat, CGFloat)]) -> CGPath { polyline(pts.map { (center.x + $0.0 * k, center.y + $0.1 * k) }) }
        switch g {
        case .planned:
            ctx.stroke(ring(3.9 * k), c.fade(0.8), width: 1.3 * k)
        case .running:
            ctx.fill(ring(5 * k), c.fade(0.2))
            ctx.fill(ring(3 * k), c)
        case .stale:
            ctx.stroke(ring(3.9 * k), c, width: 1.3 * k)
            ctx.fill(ring(1.5 * k), c)
        case .yourTurn:
            // A ring around a dot: the ball is with you.
            ctx.stroke(ring(4.4 * k), c.fade(0.85), width: 1.1 * k)
            ctx.fill(ring(2.3 * k), c)
        case .needsInput:
            ctx.fill(ring(5 * k), c)
            ctx.stroke(path([(0, -2.6), (0, 0.6)]), .white, width: 1.5 * k, cap: .round)
            ctx.fill(ring(0.85 * k, dy: 2.6 * k), .white)
        case .waiting:
            Glyph.pause(in: CGRect(x: center.x - 4 * k, y: center.y - 4.5 * k, width: 8 * k, height: 9 * k), color: c, ctx: ctx)
        case .parked, .partial, .left:
            ctx.stroke(ring(3.9 * k), c, width: 1.3 * k)
            let half = CGMutablePath()
            half.addArc(center: center, radius: 3.9 * k, startAngle: .pi / 2, endAngle: 3 * .pi / 2, clockwise: false)
            half.closeSubpath()
            ctx.fill(half, c)
        case .stopped:
            ctx.fill(rounded(CGRect(x: center.x - 3.5 * k, y: center.y - 3.5 * k, width: 7 * k, height: 7 * k), 1.6 * k), c)
        case .done:
            ctx.stroke(path([(-3.6, 0.2), (-1.1, 2.7), (3.7, -2.6)]), c, width: 1.6 * k, cap: .round, join: .round)
        case .failed:
            ctx.stroke(path([(-3, -3), (3, 3)]), c, width: 1.6 * k, cap: .round)
            ctx.stroke(path([(3, -3), (-3, 3)]), c, width: 1.6 * k, cap: .round)
        case .skipped:
            ctx.stroke(ring(3.9 * k), c.fade(0.8), width: 1.2 * k)
            ctx.stroke(path([(-2.6, 2.6), (2.6, -2.6)]), c.fade(0.8), width: 1.2 * k, cap: .round)
        case .more:
            for dx in [-3.0, 0, 3.0] as [CGFloat] { ctx.fill(ring(0.95 * k, dx: dx * k), c) }
        }
    }
}

extension RunTone {
    /// Neither moving nor asking: drawn without a glow.
    var calm: Bool { self == .neutral || self == .quiet }
}
