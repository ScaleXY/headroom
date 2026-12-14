import AppKit
import HeadroomKit

extension Theme {
    /// Vermilion: serious, and plainly not the rose that means "needs you".
    var failure: NSColor { hex(0xFF6B4A, 0xC22E14) }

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
}

extension RunTone {
    /// Neither moving nor asking: drawn without a glow.
    var calm: Bool { self == .neutral || self == .quiet }
}

/// The Runs tab's shared pieces: the header, buttons, the task map, task rows and state glyphs.
/// The list (`runList`) and a run's page (`runPage`) are drawn from these.
extension Canvas {
    // MARK: Header

    /// Tile, the name (two lines at most) and where it runs; "↗" to the session and, on the run's own
    /// page, "···" on the right. `lead` is the list's lead card: a larger tile, and no menu.
    func runHeader(_ m: RunCardModel, lead: Bool) {
        let side: CGFloat = lead ? 26 : 24, left = x + side + 10, opens = m.actions.openSession
        var edge = right
        func button(_ icon: String, _ height: CGFloat, _ tip: String, _ action: HitRegion.Action) {
            let r = CGRect(edge - 26, lead ? y : y - 1, 26, 26)
            out?.add(r.insetBy(dx: -2, dy: -2), tooltip: tip, action: action, hover: 9)
            ctx?.box(r, 8, t.chipFill, stroke: t.chipBorder)
            symbol(icon, t.ink.fade(0.72), in: CGRect(r.midX - 7.5, r.midY - height / 2, 15, height))
            edge = r.minX - 4
        }
        if !lead, m.actions.any { button("ellipsis", 4.5, "More", .runMenu(m.id)) }
        if opens {
            button("arrow.up.forward.app", 13.5, !lead ? "Open session" : m.actions.resume ? "Resume the session" : "Open the session",
                   .runButton(m.id, .openSession))
        }
        if edge < right { edge -= opens ? 4 : 8 }
        runTile(m, CGRect(x, lead ? y + 1 : y, side, side))
        let title = TextBlock(m.title, F.sf(14.5, 650), t.ink, width: edge - left, lineHeight: 18, kern: -0.08, lines: 2)
        draw(title, x: left, top: y - 1.5)
        // Under the buttons only when the title took two lines. Its " · " parts drop off the end until it fits
        // (so "updated 8m ago" goes whole rather than as "upda…"), and a single part too long is cut.
        let font = F.sf(11.5, 500), room = (title.height > 18 ? right : edge) - left, parts = m.subtitle.components(separatedBy: " · ")
        let shorter = parts.indices.reversed().map { parts[...$0].joined(separator: " · ") }
        text(Text.first(shorter, font: font, fitting: room), font, t.muted, x: left, mid: y + title.height + 7.5, fit: room)
        y += max(side, title.height + 16)
    }

    /// The provider's tile; a run with no known provider gets its state glyph on a plain tile. `badge`
    /// puts the state as a dot on the tile's corner, as an app badge sits.
    func runTile(_ m: RunCardModel, _ r: CGRect, badge: Bool = false) {
        let tone = t.run(m.tone, glyph: m.glyph)
        guard let p = m.provider else {
            ctx?.fill(rounded(r, r.width * 0.27), t.chipFill)
            return glyph(m.glyph, tone, x: r.midX, mid: r.midY, size: r.width * 0.5)
        }
        tile(p, in: r)
        guard badge else { return }
        let d = (r.width * 0.45).rounded(), dot = CGRect(r.maxX - d * 0.67, r.maxY - d * 0.67, d, d)
        ctx?.fill(oval(dot.insetBy(dx: -1.5, dy: -1.5)), t.cardSolid)
        ctx?.fill(oval(dot), m.tone == .neutral ? t.ink.fade(0.85) : tone, shadow: m.tone.calm ? nil : tone.fade(0.8), blur: 5)
    }

    // MARK: Callout

    /// A warning in Pace's callout grammar: a tile in `tint` with the warning glyph (or a spark) and the sentence.
    func callout(_ text: String, tint: NSColor, spark: Bool = false) {
        let block = TextBlock(text, F.sf(12.5, 500), t.ink.fade(0.92), width: w - 54, lineHeight: 16)
        let r = take(max(38, block.height + 16)), icon = r.icon(10, 22)
        ctx?.box(r, 12, tint.fade(t.isDark ? 0.10 : 0.08), stroke: tint.fade(t.isDark ? 0.26 : 0.30))
        ctx?.fill(rounded(icon, 6.5), tint.fade(0.18))
        if spark {
            glyph(.spark, tint, in: icon.insetBy(dx: 6, dy: 6))
        } else if let ctx {
            Glyph.warning(in: icon.insetBy(dx: 4.5, dy: 4.5), fill: tint, ink: t.cardSolid, ctx: ctx)
        }
        draw(block, x: icon.maxX + 10, top: r.midY - block.height / 2)
    }

    // MARK: Buttons

    /// Azure is the popover's primary, as in the update banner; rose acts on a question; pearl (ink filled) is the
    /// way forward on a calm run (your turn, left).
    enum PillStyle { case azure, rose, pearl, plain }

    /// A compact button at `x`, 26 pt tall. Returns where it ends; nil, with nothing drawn, when that's past the column.
    @discardableResult
    func pill(_ label: String, _ style: PillStyle, x: CGFloat, tip: String? = nil, _ action: HitRegion.Action) -> CGFloat? {
        let ink = style == .plain ? t.ink : style == .pearl ? t.hex(0x1C1C1E, 0xFFFFFF) : .white
        let label = Text(label, F.sf(12, 650), ink), r = CGRect(x, y, label.width + 26, 26), shape = rounded(r, 13), azure = t.pacing(.plenty)
        guard r.maxX <= right else { return nil }
        out?.add(r, tooltip: tip, action: action, hover: tip == nil ? nil : 13)
        func lit(_ top: NSColor, _ bottom: NSColor, _ glow: NSColor) {
            ctx?.fill(shape, bottom, shadow: glow.fade(0.45), blur: 8, dy: 2)
            ctx?.fillVertical(shape, top, bottom)
            ctx?.topLight(shape, r, white(0.35))
        }
        switch style {
        case .azure: lit(azure.top, azure.bottom, azure.glow)
        case .rose: lit(t.hex(0xFF7F95, 0xE23A5C), t.hex(0xE8445F, 0xC81C40), t.rose)
        case .pearl: ctx?.fill(shape, t.hex(0xF4F4F6, 0x1C1C1E), shadow: black(t.isDark ? 0.4 : 0.12), blur: 4, dy: 1)
        case .plain: ctx?.box(r, 13, white(t.isDark ? 0.08 : 0.85), stroke: t.tint(0.10, 0.08), 0.75)
        }
        draw(label, x: r.midX, mid: r.midY, align: .center)
        return r.maxX
    }

    /// A run's ways forward in a row, `gap` under what's above. A question's: to the session where it's answered, and a
    /// resume command. Your turn's and a left run's: back to the session ("Reply" on your turn, "Resume" once it has
    /// ended), close, and the resume command. What doesn't fit stays on the run's page and its menu.
    func runButtons(_ m: RunCardModel, gap: CGFloat = 12) {
        let verb = [RunPhase.yourTurn: "Reply", .settled: "Resume"][m.phase], app = m.provider?.toolName ?? "session"
        let buttons: [(shown: Bool, label: String, style: PillStyle, kind: HitRegion.RunButton, tip: String)] = [
            (m.actions.openSession, "\(verb ?? "Answer") in \(app) \u{2197}", verb == nil ? .rose : .pearl, .openSession,
             verb == nil ? "Opens the session, where the question is answered" : "Opens the session to pick it up"),
            (m.actions.close && verb != nil, RunWords.close, .plain, .close, "Closes the run: its open tasks are set aside"),
            (m.actions.copyResume, "Copy resume", .plain, .copyResume, "Copies a command that resumes the session"),
        ].filter(\.shown)
        guard !buttons.isEmpty else { return }
        y += gap
        var left = x
        for b in buttons {
            guard let end = pill(b.label, b.style, x: left, tip: b.tip, .runButton(m.id, b.kind)) else { break }
            left = end + 8
        }
        y += 26
    }

    // MARK: Question

    /// The question in its own words and, `gap` under it, its answers as plain text (they're given in the session).
    func question(_ q: RunQuestionModel, lines: Int? = nil, gap: CGFloat) {
        paragraph(TextBlock(q.text, F.sf(13.5, 500), t.ink, width: w, lineHeight: 18.5, kern: -0.05, lines: lines))
        guard !q.options.isEmpty else { return }
        y += gap
        let offered = [Text("Offered: ", F.sf(11.5, 500), t.muted), Text(q.options.joined(separator: " · "), F.sf(11.5, 600), t.ink.fade(0.78))]
        paragraph(TextBlock(Text(offered).string, width: w, lineHeight: 15.5))
    }

    // MARK: Map

    /// Each segment's cell on `track`: 3 pt inside it, as wide as its share.
    static func cells(_ segs: [RunSegment], track: CGRect) -> [CGRect] {
        let gap: CGFloat = segs.count > 20 ? 2 : 3
        var x = track.minX + 3
        return shareWidths(segs.map(\.weight), avail: track.width - 6, gap: gap, minimum: 5).map { width in
            defer { x += width + gap }
            return CGRect(x, track.minY + 3, width, track.height - 6)
        }
    }

    /// The task map in the meter's own grammar: the recessed track, closed work lit with the azure
    /// glow, work under way filled as far as it has got, untouched cells empty; a cell that needs you
    /// in rose, one that's stuck in amber, a failure hatched in vermilion. One cell per counted task,
    /// as wide as its share. Without task shares, an 8 pt bar stands in.
    func taskMap(_ m: RunCardModel, _ rect: CGRect) {
        guard let ctx else { return }
        let segs = m.segments, n = segs.count, inner: CGFloat = n > 12 ? 2 : 3
        guard n > 0 else {
            let f = m.hero?.fraction ?? 0
            return progressBar(m.bar ?? TaskProgress(done: f, inFlight: 0, estimate: f), CGRect(x, rect.midY - 4, w, 8))
        }
        ctx.track(rounded(rect, 8), t)
        for (i, (s, r)) in zip(segs, Self.cells(segs, track: rect)).enumerated() {
            let shape = rounded(r, left: i == 0 ? 5 : inner, right: i == n - 1 ? 5 : inner), quiet = s.tone == .quiet
            let lit = t.pacing(s.tone == .alert ? .veryTight : s.tone == .warn ? .tight : .plenty)
            let top = quiet ? t.muted.fade(0.7) : lit.top, bottom = quiet ? t.muted.fade(0.5) : lit.bottom
            ctx.fill(shape, t.meterEmpty)
            if s.failed {
                failed(shape, 0.35, 0.85)
            } else if s.fill >= 1 {
                if !quiet { ctx.glow(shape, color: lit.glow, blur: 8, base: bottom) }
                ctx.fillVertical(shape, top, bottom)
                ctx.topLight(shape, r, white(0.5))
            } else if s.fill > 0 {
                // Under way: the cell's colour as a wash, lit as far as it has got.
                ctx.clipped(to: shape) {
                    ctx.fill(r, bottom.fade(t.isDark ? 0.22 : 0.16))
                    ctx.fillVertical(rectangle(r.part(width: max(r.width * s.fill, 3))), top, bottom)
                }
            }
        }
    }

    /// Done solid, in flight a lighter wash of the same blue, not started the empty track.
    private func progressBar(_ p: TaskProgress, _ r: CGRect) {
        let track = rounded(r, r.height / 2), colors = t.pacing(.plenty), share = min(max(p.done, 0), 1), done = r.width * share
        let flight = r.width * min(max(p.inFlight, 0), 1 - share)
        ctx?.fill(track, t.meterTrack)
        if t.isDark { ctx?.innerStroke(track, t.meterTrackBorder, width: 0.5) }
        ctx?.clipped(to: track) {
            if flight > 0 { ctx?.fill(r.part(done, width: flight), colors.bottom.fade(t.isDark ? 0.32 : 0.22)) }
            if done > 0 { ctx?.fillVertical(rounded(r.part(width: max(done, r.height)), r.height / 2), colors.top, colors.bottom) }
        }
    }

    /// A failure's texture: a wash of the failure colour, hatched in it.
    func failed(_ shape: CGPath, _ wash: CGFloat, _ lines: CGFloat) {
        ctx?.fill(shape, t.failure.fade(wash))
        ctx?.hatch(shape, t.failure.fade(lines))
    }

    /// The hero's number from `x` with its unit raised to the number's cap line, `lift` under it. Returns where the unit ends.
    @discardableResult
    func heroNumber(_ h: RunHeroModel, _ size: CGFloat, unit unitSize: CGFloat, kern: CGFloat, x: CGFloat, baseline: CGFloat, gap: CGFloat,
                    lift: CGFloat) -> CGFloat {
        let number = Text(h.number, F.tab(size, 700), t.ink, kern: kern), unit = Text(h.unit, F.sf(unitSize, 650), t.ink.fade(0.85))
        let left = x + number.width + gap
        draw(number, x: x, baseline: baseline)
        draw(unit, x: left, baseline: baseline - F.tab(size, 700).capHeight + lift + F.sf(unitSize, 650).capHeight)
        return left + unit.width
    }

    /// The must-have mark: a small diamond.
    func diamond(x: CGFloat, mid: CGFloat, size s: CGFloat = 8, _ color: NSColor? = nil, filled: Bool = true) {
        let p = polyline([(x, mid - s / 2), (x + s * 0.4, mid), (x, mid + s / 2), (x - s * 0.4, mid)], closed: true), color = color ?? t.ink.fade(0.8)
        if filled { ctx?.fill(p, color) } else { ctx?.stroke(p, color, width: 1.1, join: .round) }
    }

    // MARK: Rows

    /// A task row at the cursor: its mark, title and figures, then its note, or its details in full once
    /// opened. One that opens is a region that toggles them on the page of run `run`.
    func taskRow(_ row: RunRowModel, run: String) {
        let top = y
        rowLine(row, mid: y + 11.5)
        y += 23
        if let details = row.details {
            // The labelled lines stand in for the one-line note.
            y -= 1
            inset(9) {
                backed(inset: 10, by: { ctx?.fill(rounded($0, 9), t.tint(0.045, 0.035)) }) {
                    y += 8
                    for line in details {
                        text(line.label, F.sf(10.5, 650), t.muted, x: x, mid: y + 7.5)
                        paragraph(TextBlock(line.value, F.sf(11.5, 500), t.ink.fade(0.86), width: w - 86, lineHeight: 15), indent: 86)
                        y += 4
                    }
                    y += 4
                }
            }
            y += 5
        } else if let detail = row.detail {
            text(detail, F.sf(11, 500), t.run(row.detailTone, glyph: row.glyph), x: x + 17, mid: y + 1, fit: w - 17)
            y += 14
        }
        if row.opens {
            out?.add(CGRect(x - 7, top, w + 14, y - top + 2), tooltip: row.details == nil ? "Show details" : "Hide details",
                     action: .toggleRow(run, row.id), hover: 8)
        }
        y += 2
    }

    /// The mark and title on the left; on the right the disclosure, then tokens, then steps.
    private func rowLine(_ row: RunRowModel, mid: CGFloat) {
        guard ctx != nil else { return }
        let summary = row.kind != .task, left = x + 17, tone = t.run(row.tone, glyph: row.glyph)
        glyph(row.glyph, summary ? t.muted2 : row.glyph == .done ? t.muted : tone, x: x + 5, mid: mid, size: 10)
        var edge = right
        if row.opens {
            chevron(row.details == nil ? .right : .down, x: edge - 3.5, mid: mid, t.muted2, reach: 3, width: 1.4)
            edge -= 15
        }
        trailing(row.tokens.map { Text($0, F.tab(11, 500), t.muted2) }, &edge, mid: mid, gap: 8)
        trailing(row.steps.map { Text($0, F.tab(11.5, 600), t.ink.fade(row.quiet ? 0.45 : 0.7)) }, &edge, mid: mid, gap: 8)
        let color = row.marker == "critical" ? t.ink.fade(0.8) : t.muted
        let marker = row.marker.map { Text($0.uppercased(), F.sf(8, 700), color, kern: 0.5) }
        let title = Text(row.title, summary ? F.sf(12, 500) : F.sf(12.5, 550), summary || row.quiet ? t.muted : t.ink,
                         fit: edge - left - (marker.map { $0.width + 16 } ?? 0))
        draw(title, x: left, mid: mid)
        if let marker {
            let r = CGRect(left + title.width + 6, mid - 6.5, marker.width + 10, 13)
            ctx?.fill(rounded(r, 4), color.fade(0.12))
            draw(marker, x: r.midX + 0.25, mid: mid, align: .center)
        }
    }

    // MARK: Marks

    enum Pointing { case up, down, right }

    func chevron(_ pointing: Pointing, x: CGFloat, mid: CGFloat, _ color: NSColor, reach: CGFloat = 4, width: CGFloat = 1.5) {
        let points = [(-reach, -reach / 2), (0, reach / 2), (reach, -reach / 2)].map { along, ahead -> (x: CGFloat, y: CGFloat) in
            pointing == .right ? (x + ahead, mid + along) : (x + along, mid + (pointing == .up ? -ahead : ahead))
        }
        ctx?.stroke(polyline(points), color, width: width, cap: .round, join: .round)
    }

    /// A state mark drawn in a `size` box around its center.
    func glyph(_ g: RunGlyph, _ c: NSColor, x: CGFloat, mid: CGFloat, size: CGFloat) {
        guard let ctx else { return }
        let k = size / 10, center = CGPoint(x: x, y: mid)
        func ring(_ r: CGFloat, _ width: CGFloat = 1.3, _ color: NSColor? = nil) { ctx.stroke(circle(center, r * k), color ?? c, width: width * k) }
        func disc(_ r: CGFloat, _ color: NSColor? = nil, dx: CGFloat = 0, dy: CGFloat = 0) {
            ctx.fill(circle(CGPoint(x: x + dx * k, y: mid + dy * k), r * k), color ?? c)
        }
        func path(_ points: [(CGFloat, CGFloat)], _ width: CGFloat = 1.6, _ color: NSColor? = nil, join: CGLineJoin = .miter) {
            ctx.stroke(polyline(points.map { (x + $0 * k, mid + $1 * k) }), color ?? c, width: width * k, cap: .round, join: join)
        }
        switch g {
        case .planned: ring(3.9, 1.3, c.fade(0.8))
        case .running: disc(5, c.fade(0.2)); disc(3)
        case .stale: ring(3.9); disc(1.5)
        // A ring around a dot: the ball is with you.
        case .yourTurn: ring(4.4, 1.1, c.fade(0.85)); disc(2.3)
        case .needsInput: disc(5); path([(0, -2.6), (0, 0.6)], 1.5, .white); disc(0.85, .white, dy: 2.6)
        case .waiting: pause(c, in: CGRect(x - 4 * k, mid - 4.5 * k, 8 * k, 9 * k))
        case .parked, .partial, .left:
            ring(3.9)
            let half = CGMutablePath()
            half.addArc(center: center, radius: 3.9 * k, startAngle: .pi / 2, endAngle: 3 * .pi / 2, clockwise: false)
            half.closeSubpath()
            ctx.fill(half, c)
        case .stopped: ctx.fill(rounded(CGRect(center: center, side: 7 * k), 1.6 * k), c)
        case .done: path([(-3.6, 0.2), (-1.1, 2.7), (3.7, -2.6)], join: .round)
        case .failed: path([(-3, -3), (3, 3)]); path([(3, -3), (-3, 3)])
        case .skipped: ring(3.9, 1.2, c.fade(0.8)); path([(-2.6, 2.6), (2.6, -2.6)], 1.2, c.fade(0.8))
        case .more: for dx in [-3, 0, 3] { disc(0.95, dx: CGFloat(dx)) }
        }
    }
}
