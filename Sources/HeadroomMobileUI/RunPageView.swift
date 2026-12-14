import HeadroomKit
import HeadroomWidgetUI
import SwiftUI

/// A run's own page, opened from the runs list, in the style Settings picks, as the Mac draws it.
///
/// Briefing: one status line (or the question, while it asks), the percent beside its facts, the
/// task meter with a diamond under each must-have, the limit as one amber line, then the open
/// tasks under their parents. Lanes: the same header, then the run as a time chart, a lane per
/// open task, with now, the limit's pause and the forecast finish on one axis. A finished run, or
/// one synced without its tasks' times, reads as a Briefing.
public struct RunPageView: View {
    var card: RunCardModel, style: RunPageStyle
    @Environment(\.palette) private var p
    @ScaledMetric(relativeTo: .largeTitle) private var heroSize: CGFloat = 44

    public init(card: RunCardModel, style: RunPageStyle) { self.card = card; self.style = style }

    public var body: some View {
        let c = card, page = c.page, limit = page?.limit
        VStack(alignment: .leading, spacing: 14) {
            header
            if c.live {
                if let q = c.question { question(q) } else if let status = page?.status { statusLine(status) }
                if style == .lanes, let page, let lanes = page.lanes, !lanes.lanes.isEmpty {
                    if let hero = c.hero { summary(hero, mustHaves: page.facts.first(where: \.mustHave)) }
                    RunLanesChart(lanes: lanes, page: page)
                } else {
                    if let hero = c.hero { briefing(hero, facts: page?.facts ?? []) }
                    // The task map with a caret under each must-have; a plain bar without a map.
                    RunMeter(card: c, height: 11, gap: 3, bar: 8)
                    if let limit { limitLine(limit) }
                }
                if let warning = c.warning, limit == nil {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill").font(.caption)
                        Text(warning).font(.caption.medium).wraps()
                    }
                    .foregroundStyle(p.amber)
                    .padding(.horizontal, 10).padding(.vertical, 7)
                    .fullWidth()
                    .plate(9, p.amber.opacity(p.dark ? 0.10 : 0.09), edge: p.amber.opacity(0.28))
                }
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    if let status = page?.status { statusLine(status) }
                    if let facts = page?.facts, !facts.isEmpty { factsLine(facts) }
                }
                if let time = c.receipt?.time, time.total > 0 { RunTimeSplitView(time: time) }
                if let secondary = c.verdict?.secondary { Text(secondary).set(.footnote, p.muted).wraps() }
            }
            if let page { tasks(page) }
        }
        .padding(16)
        .fullWidth()
        .plate(22, p.cardSolid, edge: c.needsInput ? p.rose.opacity(0.45) : p.groupBorder, width: c.needsInput ? 1 : 0.5)
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 11) {
            RunTile(card: card, size: 30)
            VStack(alignment: .leading, spacing: 2) {
                Text(card.title).set(.headline, p.ink).lineLimit(3).wraps()
                Text(card.subtitle).set(.caption, p.muted).lineLimit(2)
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    /// A glowing dot (live) or the outcome's glyph (finished), the key in the state's colour, and what it's about.
    private func statusLine(_ status: RunStatusModel) -> some View {
        let tone = p.run(card.hue)
        return HStack(alignment: .firstTextBaseline, spacing: 7) {
            Group {
                if card.live {
                    Circle().fill(tone).square(7).shadow(color: card.settled ? .clear : tone, radius: 4)
                } else {
                    RunMarkView(RunMark(card.glyph), tone, size: 11)
                }
            }
            .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 4 }
            (Text(status.key).set(.subheadline.semibold, tone) + Text(status.detail.map { " · " + $0 } ?? "").set(.subheadline, p.muted)).lineLimit(2)
        }
        .accessibilityElement(children: .combine)
    }

    /// What the run is asking, at the top of its card, in the 5-hour panel's grammar: a rose wash, the
    /// asker beside an icon, the question, the answers offered; or where to answer when the Mac
    /// doesn't share the wording.
    private func question(_ q: RunQuestionModel) -> some View {
        let named = !q.asker.isEmpty
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: named ? "exclamationmark" : "laptopcomputer").font(.caption.weight(.heavy)).foregroundStyle(p.rose)
                    .square(22).plate(6.5, p.rose.opacity(0.18))
                Text(named ? q.asker : RunWords.needsInput).line(.subheadline.semibold, p.rose)
            }
            Text(q.text).set(.subheadline.medium, p.ink).lineLimit(8).wraps()
            // Answers are given in the session on the Mac, so they read as text, not buttons.
            if !q.options.isEmpty {
                (Text("Offered: ").set(.footnote, p.muted) + Text(q.options.joined(separator: " · ")).set(.footnote.semibold, p.ink(0.8))).wraps()
            }
            if named { Label("Answer it in the session on your Mac", systemImage: "laptopcomputer").font(.caption).foregroundStyle(p.muted) }
        }
        .padding(12)
        .fullWidth()
        .plate(14, p.rose.opacity(0.10), edge: p.rose.opacity(0.26))
    }

    // MARK: Briefing

    /// The percent with its unit raised and its label under; the facts beside it as a label · value grid.
    private func briefing(_ hero: RunHeroModel, facts: [RunFactModel]) -> some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                figure(hero, heroSize, unit: heroSize * 0.42, tracking: -1.5, spacing: 2).contentTransition(.numericText())
                Text(counts(hero)).set(.footnote.digits, p.muted).lineLimit(2)
            }
            Spacer(minLength: 8)
            if !facts.isEmpty {
                Grid(alignment: .trailing, horizontalSpacing: 8, verticalSpacing: 4) {
                    ForEach(facts, id: \.self) { f in
                        GridRow {
                            Text(f.label).set(.caption, p.muted2)
                            value(f)
                        }
                    }
                }
                .fixedSize()
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func figure(_ hero: RunHeroModel, _ size: CGFloat, unit: CGFloat, tracking: CGFloat, spacing: CGFloat) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: spacing) {
            Text(hero.number).tracking(tracking).set(.number(size, .bold), p.ink)
            Text(hero.unit).set(unit, .semibold, p.ink(0.85))
        }
        .fixedSize()
    }

    /// "5 of 10 tasks": the hero's label without "· 3 running", which the status line already says.
    private func counts(_ hero: RunHeroModel) -> String {
        hero.label.components(separatedBy: " · ").filter { !$0.hasSuffix(" running") }.joined(separator: " · ")
    }

    private func value(_ f: RunFactModel) -> some View {
        HStack(spacing: 5) {
            if f.mustHave { Diamond().fill(p.ink(0.8)).frame(width: 7, height: 9) }
            Text(f.value).set(.footnote.semibold.digits, p.ink)
        }
    }

    /// "Pauses 10:30 AM at the 5-hour limit · resumes 11:20 AM", with the forecast's reasoning under it.
    private func limitLine(_ limit: RunLimitModel) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: "pause.fill").font(.caption2.bold)
                (Text("Pauses \(limit.pause)").font(.footnote.semibold.digits) + Text(" at the 5-hour limit").font(.footnote)
                    + Text(" · resumes \(limit.resume)").set(.footnote.digits, p.amber.opacity(0.7))).wraps()
            }
            .foregroundStyle(p.amber)
            if let note = limit.note { Text(note + ".").set(.caption, p.muted).wraps().padding(.leading, 18) }
        }
        .padding(.horizontal, 11).padding(.vertical, 8)
        .fullWidth()
        .plate(11, p.amber.opacity(p.dark ? 0.09 : 0.08), edge: p.amber.opacity(p.dark ? 0.3 : 0.34))
        .accessibilityElement(children: .combine)
    }

    /// "56m · 598K tokens · ~$3.83".
    private func factsLine(_ facts: [RunFactModel]) -> some View {
        facts.enumerated().reduce(Text("")) { line, fact in
            line + Text(fact.offset > 0 ? " · " : "").foregroundStyle(p.muted2)
                + Text(fact.element.value).fontWeight(.semibold).foregroundStyle(p.ink(0.9))
                + Text(fact.element.label == "Tokens" ? " tokens" : "").foregroundStyle(p.muted)
        }
        .font(.footnote.digits)
    }

    // MARK: Lanes

    /// The percent with its counts beside it, and the must-haves on the right.
    private func summary(_ hero: RunHeroModel, mustHaves: RunFactModel?) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            figure(hero, 28, unit: 14, tracking: -0.8, spacing: 1)
            Text(counts(hero)).line(.footnote.digits, p.muted)
            Spacer(minLength: 4)
            if let mustHaves { value(mustHaves).fixedSize().accessibilityLabel("Must-haves \(mustHaves.value)") }
        }
    }

    // MARK: Tasks

    /// "OPEN TASKS · 4" with how many are done on the right, then each group's title and its rows.
    @ViewBuilder private func tasks(_ page: RunPageModel) -> some View {
        // A run synced without names has no rows to group: its counts line stands in.
        let counts = page.groups.isEmpty ? card.rows.filter { $0.kind == .counts } : []
        if !page.groups.isEmpty || page.doneCount > 0 || !counts.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .firstTextBaseline) {
                    Caps(page.groups.contains { $0.id != "~done" } ? "\(page.groupsTitle) · \(page.openCount)" : card.rowsTitle, 10)
                    Spacer()
                    if page.doneCount > 0 { Text("\(page.doneCount) done").set(.caption.semibold.digits, p.muted) }
                }
                .padding(.bottom, 4)
                ForEach(page.groups) { g in
                    if let title = g.title {
                        Text(title).line(.caption.semibold, g.id == "~done" ? p.muted : p.muted2).padding(.top, 8).padding(.bottom, 1)
                    }
                    ForEach(g.rows) { RunRowView(row: $0) }
                }
                ForEach(counts) { RunRowView(row: $0) }
                if page.moreOpen > 0 { Text("and \(page.moreOpen) more").set(.footnote, p.muted).padding(.leading, 17).padding(.top, 4) }
            }
        }
    }
}

/// One row under a card: a task, or a summary line ("and 3 more", "4 finished", the counts).
private struct RunRowView: View {
    var row: RunRowModel
    @Environment(\.palette) private var p
    @ScaledMetric(relativeTo: .footnote) private var indent: CGFloat = 16

    var body: some View {
        let summary = row.kind != .task
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            RunMarkView(RunMark(row.glyph), summary ? p.muted2 : row.glyph == .done ? p.muted : p.run(RunHue(row.tone, glyph: row.glyph)))
                .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 4 }
            VStack(alignment: .leading, spacing: 1) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(row.title).set(summary ? .footnote : .footnote.semibold, summary || row.quiet ? p.muted : p.ink).lineLimit(summary ? 2 : 1)
                    if let marker = row.marker {
                        let critical = marker == "critical"
                        Text(marker.uppercased()).tracking(0.5).set(8, .bold, critical ? p.ink(0.8) : p.muted)
                            .padding(.horizontal, 5).padding(.vertical, 2)
                            .plate(4, (critical ? p.ink : p.muted).opacity(0.12))
                            .fixedSize()
                    }
                }
                if let detail = row.detail { Text(detail).set(.caption, p.run(RunHue(row.detailTone, glyph: row.glyph))).lineLimit(2) }
            }
            Spacer(minLength: 6)
            if let steps = row.steps { Text(steps).set(.caption.semibold.digits, p.ink(row.quiet ? 0.45 : 0.7)).fixedSize() }
        }
        .padding(.leading, CGFloat(row.depth) * indent)
        .padding(.vertical, 5)
    }
}

/// Where a run's time went: working, waiting on you, waiting on a limit, idle.
private struct RunTimeSplitView: View {
    var time: TaskTimeSplit
    @Environment(\.palette) private var p

    var body: some View {
        let parts = [("working", time.working, p.ink(0.72)), ("waiting on you", time.waitingInput, p.rose), ("on a limit", time.waitingLimit, p.amber),
                     ("idle", time.idle, p.muted2)].filter { $0.1 >= 30 }
        VStack(alignment: .leading, spacing: 6) {
            GeometryReader { g in
                HStack(spacing: 2) {
                    Each(parts) { _, part in
                        RoundedRectangle(cornerRadius: 2).fill(part.2)
                            .frame(width: max(3, (g.size.width - CGFloat(parts.count - 1) * 2) * part.1 / max(time.total, 1)))
                    }
                }
            }
            .frame(height: 6)
            FlowRow(spacing: 10) {
                Each(parts) { _, part in
                    HStack(spacing: 4) {
                        Circle().fill(part.2).square(6)
                        Text("\(part.0) \(RunsPresenter.duration(part.1))").set(.caption2.digits, p.muted)
                    }
                }
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// The must-have mark.
private struct Diamond: Shape {
    func path(in r: CGRect) -> Path { Path((r.midX, r.minY), (r.maxX, r.midY), (r.midX, r.maxY), (r.minX, r.midY), closed: true) }
}

// MARK: - Lanes

/// The chart: times along the top with now as a playhead; a lane per open task with its mark,
/// title and where it stands, over a track its bars sit on; the limit's pause as a hatched band;
/// the forecast finish as a dashed line; then what the chart says in words.
private struct RunLanesChart: View {
    var lanes: RunLanesModel, page: RunPageModel
    @Environment(\.palette) private var p
    private let laneHeight: CGFloat = 38, headerHeight: CGFloat = 20, gap: CGFloat = 6, trackHeight: CGFloat = 6

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ZStack(alignment: .topLeading) {
                backdrop
                VStack(alignment: .leading, spacing: 0) {
                    Canvas(renderer: ticks).frame(height: headerHeight)
                    Color.clear.frame(height: gap)
                    ForEach(lanes.lanes) { lane($0).frame(height: laneHeight) }
                }
            }
            .frame(height: headerHeight + gap + CGFloat(lanes.lanes.count) * laneHeight)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(spoken)
            legend
            if lanes.moreLanes > 0 { Text("+ \(lanes.moreLanes) more task\(lanes.moreLanes == 1 ? "" : "s") in the list below").set(.footnote, p.muted) }
        }
    }

    /// Under the lanes: the wash ahead of now, the pause band, the hours, the finish and now. The
    /// labels' plates step the lines around them.
    private var backdrop: some View {
        Canvas { ctx, size in
            let top = headerHeight + 1, bottom = size.height - 4, now = lanes.now.unit * size.width
            func upright(_ x: CGFloat) -> Path { Path((x, top), (x, bottom)) }
            if now < size.width - 2 {
                ctx.fill(Path(roundedRect: CGRect(now, top, size.width - now, bottom - top), cornerRadius: 4), p.ink(0.03, 0.022))
            }
            if let pause = lanes.pause {
                let from = pause.lowerBound.unit * size.width, band = CGRect(from, top, max(pause.upperBound.unit * size.width - from, 2), bottom - top)
                ctx.fill(Path(band), p.amber.opacity(p.dark ? 0.07 : 0.08))
                ctx.hatch(Path(band), band, p.amber.opacity(p.dark ? 0.16 : 0.2), step: 5)
                for x in [band.minX, band.maxX] { ctx.stroke(upright(x), p.amber.opacity(0.55), dash: [3, 3]) }
            }
            for x in lanes.ticks.filter({ $0.kind == .plain }).map({ $0.at.unit * size.width }) where x > 4 && x < size.width - 4 {
                ctx.stroke(upright(x), p.ink(0.08, 0.07))
            }
            if let finish = lanes.finish { ctx.stroke(upright(finish.unit * size.width), p.ink(0.45, 0.35), dash: [2.5, 2.5]) }
            if p.dark { ctx.addFilter(.shadow(color: .white.opacity(0.4), radius: 2.5)) }
            ctx.stroke(Path((now, top - 1), (now, bottom)), p.ink(0.9), 1.5, round: true)
        }
    }

    /// The axis along the top: now as a filled tag, then the limit, the finish, the start and the
    /// hours where they fit.
    private func ticks(_ ctx: inout GraphicsContext, _ size: CGSize) {
        let mid = size.height / 2
        var taken: [ClosedRange<CGFloat>] = [], said: Set<String> = []
        for kind in [RunLanesModel.Tick.Kind.now, .limit, .finish, .start, .plain] {
            for t in lanes.ticks where t.kind == kind && !(kind == .plain && said.contains(t.label)) {
                let x = t.at.unit * size.width
                if kind == .now {
                    let label = ctx.resolve(Text("NOW").tracking(0.7).set(9.5, .heavy, p.cardSolid)), w = label.measure(in: size).width + 11
                    let tag = CGRect(min(max(x - w / 2, 0), size.width - w), mid - 8, w, 16)
                    ctx.fill(Path(roundedRect: tag, cornerRadius: 8), p.ink(0.92))
                    ctx.draw(label, at: CGPoint(tag.midX, tag.midY))
                    taken.append((tag.minX - 4)...(tag.maxX + 4))
                    continue
                }
                let hour = kind == .plain || kind == .start, color = kind == .limit ? p.amber : hour ? p.muted2 : p.ink(0.85)
                let label = ctx.resolve(Text(t.label).set(.number(10, hour ? .semibold : .bold), color)), w = label.measure(in: size).width
                let tries = kind == .start ? [0] : (hour ? [x - w / 2] : [x - w / 2, x - 1, x - w + 1]).map { min(max($0, 0), size.width - w) }
                guard let left = tries.first(where: { l in !taken.contains { $0.overlaps((l - 3)...(l + w + 3)) } }) else { continue }
                taken.append((left - 3)...(left + w + 3))
                said.insert(t.label)
                ctx.draw(label, at: CGPoint(left, mid), anchor: .leading)
            }
        }
    }

    private func lane(_ lane: RunLanesModel.Lane) -> some View {
        let status = switch lane.statusTone {
        case .neutral: p.ink(0.72)
        case .quiet: p.muted2
        default: p.run(RunHue(lane.statusTone, glyph: lane.glyph))
        }
        return VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                plated {
                    RunMarkView(RunMark(lane.glyph), lane.isFinished && lane.glyph == .done ? p.muted : p.run(RunHue(lane.tone, glyph: lane.glyph))).frame(width: 11)
                    Text(lane.title).line(lane.isFinished ? .caption.medium : .caption.semibold, lane.isFinished || lane.glyph == .planned ? p.muted : p.ink)
                    if lane.mustHave { Diamond().fill(p.ink(0.8)).frame(width: 6, height: 8) }
                    if let meta = lane.meta { Text(meta).line(.caption2.digits, p.muted2).fixedSize() }
                }
                Spacer(minLength: 6)
                if let words = lane.status { plated { Text(words).line(.caption.semibold.digits, status).fixedSize() } }
            }
            Canvas { ctx, size in bars(lane, &ctx, size.width) }.frame(height: trackHeight + 8, alignment: .top)
        }
        .padding(.top, 2)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    /// A lane's label on a plate of the card's colour, so the lines under the chart step around it.
    private func plated(@ViewBuilder _ label: () -> some View) -> some View {
        HStack(spacing: 6) { label() }.padding(.horizontal, 3).padding(.vertical, 1).plate(4, p.cardSolid).padding(.horizontal, -3).padding(.vertical, -1)
    }

    /// The lane's track and bars, with now drawn again over them.
    private func bars(_ lane: RunLanesModel.Lane, _ ctx: inout GraphicsContext, _ width: CGFloat) {
        let h = trackHeight, failure = p.run(.failed)
        func box(_ a: Double, _ b: Double) -> CGRect { CGRect(a.unit * width, 0, max((b.unit - a.unit) * width, h), h) }
        func pill(_ r: CGRect) -> Path { Path(roundedRect: r, cornerRadius: r.height / 2) }
        func failed(_ r: CGRect, _ fill: Double, _ lines: Double) {
            ctx.fill(pill(r), failure.opacity(fill))
            ctx.hatch(pill(r), r, failure.opacity(lines), step: 3)
        }
        ctx.fill(pill(CGRect(0, 0, width, h)), p.ink(0.07, 0.055))
        if lane.isFinished {
            // One band where any finished task ran, a dot where each one ended, failures hatched.
            for span in RunLanesModel.merged(lane.bars) { ctx.fill(pill(box(span.lowerBound, span.upperBound)), p.ink(0.26, 0.18)) }
            for b in lane.bars where b.kind == .failed { failed(box(b.start, b.end), 0.3, 0.85) }
            // A dot per task only while they can be told apart.
            for b in lane.bars where lane.bars.count <= RunLanesModel.dotCap {
                let x = max(b.end.unit * width - h / 2, b.start.unit * width + h / 2)
                ctx.fill(Path(ellipseIn: CGRect(x - 2, h / 2 - 2, 4, 4)), b.kind == .failed ? failure : p.ink(0.7, 0.55))
            }
        } else {
            for b in lane.bars {
                let r = box(b.start, b.end), inner = pill(r.insetBy(dx: 0.5, dy: 0.5))
                func shade(_ state: PacingState) {
                    let t = p.tone(state)
                    ctx.fill(pill(r), with: .linearGradient(Gradient(colors: [t.bottom, t.top]), startPoint: CGPoint(r.minX, r.midY), endPoint: CGPoint(r.maxX, r.midY)))
                }
                switch b.kind {
                case .done: ctx.fill(pill(r), p.ink(0.42, 0.3))
                case .running: shade(.plenty)
                case .asking: shade(.veryTight)
                case .held: shade(.tight)
                case .failed: failed(r, 0.35, 0.9)
                case .forecast:
                    ctx.fill(pill(r), p.azure.opacity(p.dark ? 0.16 : 0.12))
                    ctx.stroke(inner, p.azure.opacity(0.75))
                case .planned:
                    ctx.fill(pill(r), p.cardSolid.opacity(0.7))
                    ctx.stroke(inner, p.ink(0.4), dash: [2.5, 2])
                }
            }
        }
        let now = lanes.now.unit * width
        ctx.stroke(Path((now, -3), (now, h + 3)), p.ink(0.9), 1.5, round: true)
    }

    private var legend: some View {
        FlowRow(spacing: 14, lineSpacing: 4) {
            if let limit = page.limit {
                HStack(spacing: 5) {
                    Image(systemName: "pause.fill").font(.system(size: 9, weight: .bold))
                    Text("Pauses \(limit.pause)–\(limit.resume) at the 5-hour limit").font(.caption.semibold.digits)
                }
                .foregroundStyle(p.amber)
            }
            if let done = fact("Done") { said("Done ", done) } else if let working = fact("Working") { said("", working, " working") }
            if let tokens = fact("Tokens") { said("", tokens, " tokens") }
        }
    }

    private func fact(_ label: String) -> String? { page.facts.first { $0.label == label }?.value }

    private func said(_ before: String, _ value: String, _ after: String = "") -> some View {
        (Text(before).foregroundStyle(p.muted) + Text(value).fontWeight(.semibold).foregroundStyle(p.ink) + Text(after).foregroundStyle(p.muted)).font(.caption.digits)
    }

    private var spoken: String {
        let pause = page.limit.map { ["pauses \($0.pause) to \($0.resume) at the 5-hour limit"] } ?? []
        return "Timeline: " + (lanes.lanes.map { [$0.title, $0.meta, $0.status].compactMap { $0 }.joined(separator: ", ") } + pause).joined(separator: "; ")
    }
}
