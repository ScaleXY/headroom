import HeadroomKit
import HeadroomWidgetUI
import SwiftUI

/// How the phone's Runs section lists runs. The Mac draws one list (a lead card and two-line
/// rows); the phone keeps its three, picked in its own Settings.
public enum RunsListStyle: Int, CaseIterable, Sendable {
    /// One line per run in fixed columns: state, name, meter, figure, time.
    case ledger
    /// The name and figure, and under them what's happening, with a hairline of progress.
    case twoLine
    /// Each line is its own progress bar, tinted by state; finished runs fold into a tally.
    case fill

    var title: String { words.title }
    var detail: String { words.detail }

    private var words: (title: String, detail: String) {
        switch self {
        case .ledger: ("Ledger", "One line per run, in columns. The densest.")
        case .twoLine: ("Two-line", "Adds what each run is doing, under its name.")
        case .fill: ("Fill rows", "Each line fills as the run gets along.")
        }
    }
}

/// The runs list in the style the phone's Settings picks (Ledger, Two-line, Fill rows): what needs
/// you (a question, or your turn) under its own header, then the runs the agents are working on,
/// then the last day's settled ones. Every line opens the run's own page.
struct RunsListView: View {
    var page: RunsPageModel
    var style: RunsListStyle
    @Binding var showFinished: Bool
    var open: (String) -> Void
    @Environment(\.palette) private var p

    var body: some View {
        let asking = page.live.filter { $0.phase != .working }, others = page.live.filter { $0.phase == .working }
        VStack(alignment: .leading, spacing: 8) {
            if !asking.isEmpty {
                header("NEEDS YOU · \(asking.count)", p.rose)
                live(asking)
            }
            if !others.isEmpty {
                header("WORKING · \(others.count)", p.muted2).padding(.top, asking.isEmpty ? 0 : 6)
                live(others)
            }
            if !page.recent.isEmpty {
                HStack(alignment: .firstTextBaseline) {
                    header("FINISHED TODAY · \(page.recent.count + page.moreRecent)", p.muted2)
                    Spacer()
                    if page.moreRecent > 0 { Text("+ \(page.moreRecent) more").set(.caption, p.muted) }
                }
                .padding(.top, page.live.isEmpty ? 0 : 6)
                switch style {
                case .ledger: live(page.recent)
                case .twoLine: folded(page.recent)
                case .fill: tally(page.recent)
                }
            }
        }
    }

    private func header(_ text: String, _ color: Color) -> some View {
        Text(text).tracking(1).set(.number(11, .bold), color).padding(.horizontal, 6).accessibilityAddTraits(.isHeader)
    }

    private func opens(_ c: RunCardModel, @ViewBuilder _ label: () -> some View) -> some View {
        Button { open(c.id) } label: { label() }.buttonStyle(.plain)
    }

    @ViewBuilder private func live(_ cards: [RunCardModel]) -> some View {
        switch style {
        case .ledger: lines(cards, inset: 42) { RunLedgerRow(card: $0) }
        case .twoLine: lines(cards, inset: 50) { RunTwoLineRow(card: $0) }
        case .fill: VStack(spacing: 5) { ForEach(cards) { c in opens(c) { RunFillRow(card: c) }.accessibilityHint("Opens the run") } }
        }
    }

    /// Lines in one card, a hairline between them.
    private func lines(_ cards: [RunCardModel], inset: CGFloat, @ViewBuilder row: @escaping (RunCardModel) -> some View) -> some View {
        VStack(spacing: 0) {
            ForEach(cards) { c in
                if c.id != cards.first?.id { hairline(inset) }
                opens(c) { row(c).contentShape(Rectangle()) }.accessibilityHint("Opens the run")
            }
        }
        .modifier(GroupCard())
    }

    private func hairline(_ inset: CGFloat) -> some View {
        Rectangle().fill(p.separator).frame(height: 0.5).padding(.leading, inset).padding(.trailing, 10)
    }

    /// The finished runs folded into one line that opens them as ledger lines.
    private func folded(_ cards: [RunCardModel]) -> some View {
        let o = RunOutcomes(cards), tail = o.words + (o.cost.map { ["~" + NumberFormat.dollars($0, style: .precise)] } ?? [])
        return VStack(spacing: 0) {
            Button { withAnimation(.snappy) { showFinished.toggle() } } label: {
                HStack(spacing: 8) {
                    RunMarkView(.done, p.ink(0.75), size: 9).square(22).background(Circle().fill(p.ink(0.08)))
                    (Text(cards.count == 1 ? "1 run" : "\(cards.count) runs").set(.subheadline.semibold, p.ink)
                        + Text(tail.map { " · " + $0 }.joined()).set(.footnote.digits, p.muted))
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.down").font(.caption2.bold).foregroundStyle(p.muted2).rotationEffect(.degrees(showFinished ? 180 : 0))
                }
                .padding(.horizontal, 8).frame(minHeight: 44).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(showFinished ? "Shown" : "Hidden")
            if showFinished {
                ForEach(cards) { c in
                    hairline(42)
                    opens(c) { RunLedgerRow(card: c).contentShape(Rectangle()) }
                }
            }
        }
        .modifier(GroupCard())
    }

    /// Settled runs as a tally (done, failures, left with work open, cost) and a chip per run. Closed
    /// runs count with the left ones: closing is neutral and gets no tile of its own.
    private func tally(_ cards: [RunCardModel]) -> some View {
        let o = RunOutcomes(cards), cost = o.cost.map { "~" + NumberFormat.dollars($0, style: .precise) }
        let tiles = [("\(o.done)", "DONE"), ("\(o.failed)", "FAILURES"), ("\(o.left + o.closed)", "LEFT"),
                     (cost ?? "\(cards.count)", cost == nil ? "RUNS" : "COST")]
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 5) {
                Each(tiles) { i, tile in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(tile.0).line(.headline.bold.digits, i == 1 && o.failed > 0 ? p.run(.failed) : p.ink).minimumScaleFactor(0.7)
                        Text(tile.1).tracking(0.8).line(9, .bold, p.muted2).minimumScaleFactor(0.8)
                    }
                    .padding(.horizontal, 10).padding(.vertical, 8)
                    .fullWidth()
                    .plate(12, p.lineFill, edge: p.lineEdge)
                    .accessibilityElement(children: .combine)
                }
            }
            FlowRow(spacing: 5) {
                ForEach(cards) { c in
                    opens(c) {
                        HStack(spacing: 6) {
                            RunMarkView(RunMark(c.glyph), c.glyph == .done ? p.ink(0.7) : p.run(c.hue), size: 9)
                            Text(c.title).line(.footnote.medium, p.ink(0.85))
                        }
                        .padding(.horizontal, 10).frame(minHeight: 30)
                        .plate(9, p.chipFill, edge: p.chipBorder)
                    }
                    .accessibilityLabel(c.spoken)
                    .accessibilityHint("Opens the run")
                }
            }
        }
    }
}

/// The list's card: solid, a hairline edge.
private struct GroupCard: ViewModifier {
    @Environment(\.palette) private var p
    func body(content: Content) -> some View { content.padding(.vertical, 3).padding(.horizontal, 4).plate(18, p.cardSolid, edge: p.groupBorder) }
}

extension Palette {
    /// A line or tile lying on the page itself, and its edge.
    fileprivate var lineFill: Color { .white.opacity(dark ? 0.04 : 0.8) }
    fileprivate var lineEdge: Color { wash(0.07, 0.06) }
}

// MARK: - Rows

/// state · name · meter · figure · time · ›; a finished run: state · name · n of m · took · cost · ›.
private struct RunLedgerRow: View {
    var card: RunCardModel
    @Environment(\.palette) private var p
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .footnote) private var meterWidth: CGFloat = 34
    @ScaledMetric(relativeTo: .footnote) private var figureWidth: CGFloat = 38
    @ScaledMetric(relativeTo: .footnote) private var timeWidth: CGFloat = 52

    var body: some View {
        let c = card, tone = p.run(c.hue)
        HStack(spacing: 8) {
            // The state as a glyph in a tinted disc; a quiet run's is a moon.
            ZStack {
                Circle().fill((c.glyph == .done ? p.ink : tone).opacity(c.settled ? 0.08 : 0.15))
                if c.glyph == .stale {
                    Image(systemName: "moon.fill").font(.system(size: 9, weight: .semibold)).foregroundStyle(tone)
                } else {
                    RunMarkView(RunMark(c.glyph), c.glyph == .done ? p.ink(0.75) : tone)
                }
            }
            .square(24)
            Text(c.title).line(c.live ? .subheadline.semibold : .subheadline.medium, p.ink(c.live ? 1 : 0.85)).layoutPriority(1)
            Spacer(minLength: 4)
            if c.live {
                // Large text needs the room for the name more than the meter.
                if typeSize <= .large { RunMeter(card: c, height: 5, gap: 1, carets: false).frame(width: meterWidth) }
                RunFigure(card: c, size: 15).frame(minWidth: figureWidth, alignment: .trailing)
                RunStateWord(card: c).frame(minWidth: typeSize <= .large ? timeWidth : 0, alignment: .trailing)
            } else {
                if let tasks = c.receipt?.tasks { Text(tasks).set(.caption.medium.digits, p.muted2).fixedSize() }
                if let took = c.receipt?.duration ?? c.hero?.side { Text(took).set(.caption.medium.digits, p.muted).fixedSize() }
                Text(c.receipt?.cost.map { $0.replacingOccurrences(of: "about ", with: "~") } ?? "").set(.footnote.semibold.digits, p.ink(0.85))
                    .fixedSize().frame(minWidth: 40, alignment: .trailing)
            }
            RunOpens()
        }
        .padding(.horizontal, 8).frame(minHeight: 44)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(c.spoken)
    }
}

/// The name and figure, then the state's key and what's happening, over a hairline of progress.
private struct RunTwoLineRow: View {
    var card: RunCardModel
    @Environment(\.palette) private var p

    var body: some View {
        let c = card, tone = p.run(c.hue), color = c.settled ? p.azure : tone, share = c.hero?.fraction.unit ?? 0
        HStack(alignment: .center, spacing: 10) {
            RunTile(card: c, size: 26)
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(c.title).line(.subheadline.semibold, p.ink)
                    Spacer(minLength: 4)
                    RunFigure(card: c, size: 16)
                }
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(c.needsInput ? "Asks" : c.page?.status.key ?? c.stateText).line(.caption.semibold.digits, c.settled ? p.ink(0.75) : tone).fixedSize()
                    if let line = c.page?.line, !line.isEmpty { Text(line).line(.caption.digits, p.muted) }
                }
                GeometryReader { g in
                    ZStack(alignment: .leading) {
                        Capsule().fill(p.meterTrack)
                        if share > 0 { Capsule().fill(color).frame(width: max(g.size.width * share, 3)).shadow(color: color.opacity(0.6), radius: 3) }
                    }
                }
                .frame(height: 3).padding(.top, 3)
            }
            RunOpens()
        }
        .padding(.horizontal, 8).padding(.vertical, 9)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(c.spoken)
    }
}

/// A line that fills as the run gets along, tinted by its state.
private struct RunFillRow: View {
    var card: RunCardModel
    @Environment(\.palette) private var p

    var body: some View {
        let c = card, tone = c.settled ? p.azure : p.run(c.hue), share = c.hero?.fraction.unit ?? 0, shape = RoundedRectangle(cornerRadius: 12)
        HStack(spacing: 9) {
            RunTile(card: c, size: 20)
            Text(c.title).line(.subheadline.semibold, p.ink)
            Spacer(minLength: 4)
            if let hero = c.hero { Text(hero.number + hero.unit).set(.caption.semibold.digits, p.muted).fixedSize() }
            RunStateWord(card: c)
            RunOpens()
        }
        .padding(.horizontal, 10).frame(minHeight: 44)
        .background {
            shape.fill(p.lineFill)
                .overlay(alignment: .leading) {
                    GeometryReader { g in
                        if share > 0 {
                            ZStack(alignment: .trailing) {
                                LinearGradient([tone.opacity(p.dark ? 0.07 : 0.05), tone.opacity(p.dark ? 0.26 : 0.18)], from: .leading, to: .trailing)
                                if share < 1 {
                                    let notch = Rectangle().fill(tone.opacity(0.9)).frame(width: 1.5, height: 5)
                                    VStack {
                                        notch
                                        Spacer()
                                        notch
                                    }
                                }
                            }
                            .frame(width: max(g.size.width * share, 10))
                        }
                    }
                }
                .clipShape(shape)
        }
        .overlay(shape.strokeBorder(p.lineEdge, lineWidth: 0.5))
        .contentShape(shape)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(c.spoken)
    }
}

// MARK: - Pieces

extension RunCardModel {
    var hue: RunHue { RunHue(tone, glyph: glyph) }
    /// A settled state (done, left, closed) and your turn draw quietly.
    var settled: Bool { tone == .neutral || tone == .quiet }

    /// What VoiceOver reads for a line: its name, state, how far along, and the pause.
    fileprivate var spoken: String {
        [title, stateText, hero.map { "\($0.number)\($0.unit) \($0.label)" }, live ? hero?.sideCaption : nil,
         page?.limit.map { "pauses \($0.pause) at the 5-hour limit" }].compactMap { $0 }.joined(separator: ", ")
    }
}

/// The provider's tile with the state as a dot on its corner, as an app badge sits.
struct RunTile: View {
    var card: RunCardModel, size: CGFloat
    @Environment(\.palette) private var p

    var body: some View {
        let tone = p.run(card.hue), dot = (size * 0.42).rounded()
        if let provider = card.provider {
            BrandTile(provider, size).overlay(alignment: .bottomTrailing) {
                Circle().fill(tone).square(dot)
                    .overlay(Circle().strokeBorder(p.cardSolid, lineWidth: 1.5))
                    .shadow(color: card.settled ? .clear : tone.opacity(0.7), radius: 3)
                    .offset(x: dot * 0.33, y: dot * 0.33)
            }
        } else {
            RunMarkView(RunMark(card.glyph), tone, size: size / 2).square(size).plate(size * 0.27, p.chipFill)
        }
    }
}

/// The task map; a plain bar when the card has one to `bar` height, five cells when there's neither.
struct RunMeter: View {
    var card: RunCardModel, height: CGFloat, gap: CGFloat, carets = true, bar: CGFloat? = nil

    var body: some View {
        if !card.segments.isEmpty {
            RunTaskMap(card.segments.map { RunMapBlock($0) }, height: height, gap: gap, carets: carets)
        } else if let bar, let progress = card.bar {
            RunProgressBar(done: progress.done, inFlight: progress.inFlight, height: bar)
        } else if let hero = card.hero {
            CellMeter(card.tone == .warn ? .tight : .plenty, cells: Int((hero.fraction.unit * 5).rounded()), height: height)
        }
    }
}

/// "62%" or "7/9", in the state's colour when something's wrong.
private struct RunFigure: View {
    var card: RunCardModel, size: CGFloat
    @Environment(\.palette) private var p

    var body: some View {
        if let hero = card.hero {
            HStack(alignment: .firstTextBaseline, spacing: 1) {
                Text(hero.number).font(.number(size, .bold))
                Text(hero.unit).font(.number((size * 0.72).rounded())).opacity(0.7)
            }
            .foregroundStyle(card.tone == .alert || card.tone == .warn ? p.run(card.hue) : p.ink).lineLimit(1).fixedSize()
        }
    }
}

/// "asks" in rose, "quiet 18m" or the pause's clock in amber, "your turn", else the time left or spent.
private struct RunStateWord: View {
    var card: RunCardModel
    @Environment(\.palette) private var p

    var body: some View {
        let c = card, font = Font.caption.semibold.digits
        Group {
            if c.needsInput {
                Text("asks").set(font, p.rose)
            } else if c.glyph == .stale {
                Text(c.page?.status.key.lowercased() ?? "quiet").set(font, p.amber)
            } else if let limit = c.page?.limit {
                HStack(spacing: 3) {
                    Image(systemName: "pause.fill").font(.system(size: 8, weight: .bold))
                    // "10:30 AM" → "10:30": the column has no room for the meridiem.
                    Text(limit.pause.replacingOccurrences(of: " AM", with: "").replacingOccurrences(of: " PM", with: "")).font(font)
                }
                .foregroundStyle(p.amber)
            } else if let flag = c.compactFlag {
                Text(flag).set(font, flag == "waiting" ? p.muted : p.run(c.hue))
            } else if let side = c.hero?.side {
                Text(side).set(.caption.medium.digits, c.hero?.hourglass == true ? p.ink(0.75) : p.muted)
            }
        }
        .lineLimit(1).fixedSize()
    }
}

/// The "›" that says a line opens.
private struct RunOpens: View {
    @Environment(\.palette) private var p
    var body: some View { Image(systemName: "chevron.right").font(.caption2.bold).foregroundStyle(p.muted2).accessibilityHidden(true) }
}
