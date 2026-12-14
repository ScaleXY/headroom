import HeadroomKit
import HeadroomWidgetUI
import SwiftUI

/// The keys Settings and the runs list share; the Mac uses the same names for its own.
enum RunStyleKeys {
    static let list = "runsListStyle"
    static let page = "runPageStyle"
}

/// How the phone's Runs section lists runs. The Mac draws one list (a lead card and two-line
/// rows); the phone keeps its three, picked in its own Settings.
public enum RunsListStyle: Int, CaseIterable, Sendable {
    /// One line per run in fixed columns: state, name, meter, figure, time.
    case ledger
    /// The name and figure, and under them what's happening, with a hairline of progress.
    case twoLine
    /// Each line is its own progress bar, tinted by state; finished runs fold into a tally.
    case fill

    var words: (title: String, detail: String) {
        switch self {
        case .ledger: ("Ledger", "One line per run, in columns. The densest.")
        case .twoLine: ("Two-line", "Adds what each run is doing, under its name.")
        case .fill: ("Fill rows", "Each line fills as the run gets along.")
        }
    }
}

/// Agent runs from every Mac, at the top of Now, in the list style picked here or in Settings: what
/// needs you (a question, or your turn) under its own header, then the runs the agents are working
/// on, then the last day's settled ones. A line opens the run's own page. It's there only while
/// some Mac syncs a run.
struct RunsSection: View {
    var page: RunsPageModel
    /// What an opened run's page follows.
    var model: MobileModel
    /// The preview renderer's style, without the menu that changes it.
    var pinned: RunsListStyle?
    @State var showFinished = false
    @State private var openRun: String?
    @AppStorage(RunStyleKeys.list) private var picked = RunsListStyle.ledger
    @Environment(\.palette) private var p

    private var style: RunsListStyle { pinned ?? picked }

    var body: some View {
        let asking = page.live.filter { $0.phase != .working }, others = page.live.filter { $0.phase == .working }, recent = page.recent
        Group {
            if !page.isEmpty {
                Column(10) {
                    Line(10) {
                        Text("Agent runs").set(.headline, p.ink).accessibilityAddTraits(.isHeader)
                        Spacer()
                        if pinned == nil { menu }
                    }
                    .padding(.horizontal, 4)
                    Column(8) {
                        if !asking.isEmpty {
                            header("NEEDS YOU · \(asking.count)", p.rose)
                            list(asking)
                        }
                        if !others.isEmpty {
                            header("WORKING · \(others.count)", p.muted2).padding(.top, asking.isEmpty ? 0 : 6)
                            list(others)
                        }
                        if !recent.isEmpty {
                            Line {
                                header("FINISHED TODAY · \(recent.count + page.moreRecent)", p.muted2)
                                Spacer()
                                if page.moreRecent > 0 { Text("+ \(page.moreRecent) more").set(.caption, p.muted) }
                            }
                            .padding(.top, page.live.isEmpty ? 0 : 6)
                            if style == .fill { tally(recent) } else { list(recent, folds: style == .twoLine) }
                        }
                    }
                }
            }
        }
        .navigationDestination(item: $openRun) { RunPageScreen(model: model, id: $0) }
    }

    private var menu: some View {
        Menu {
            Picker("List style", selection: Binding(get: { picked }, set: { s in withAnimation(.snappy) { picked = s } })) {
                ForEach(RunsListStyle.allCases, id: \.self) { Text($0.words.title).tag($0) }
            }
        } label: {
            Icon("list.bullet.below.rectangle", .footnote.semibold, p.muted).frame(width: 32, height: 28).plate(8, p.chipFill)
        }
        .accessibilityLabel("List style, \(style.words.title)")
    }

    private func header(_ text: String, _ color: Color) -> some View {
        Text(text).tracking(1).set(.number(11, .bold), color).padding(.horizontal, 6).accessibilityAddTraits(.isHeader)
    }

    private func opens(_ c: RunCardModel, @ViewBuilder _ label: () -> some View) -> some View {
        Button { openRun = c.id } label: { label() }.buttonStyle(.plain)
    }

    /// The runs as lines: each on its own (Fill rows), or in one card with a hairline between them.
    /// Finished ones (`folds`) come under a line that opens them, as ledger lines.
    @ViewBuilder private func list(_ cards: [RunCardModel], folds: Bool = false) -> some View {
        if style == .fill {
            VStack(spacing: 5) { ForEach(cards) { c in opens(c) { RunRow(card: c, style: .fill) }.accessibilityHint("Opens the run") } }
        } else {
            VStack(spacing: 0) {
                if folds { fold(cards) }
                if !folds || showFinished {
                    ForEach(cards) { c in
                        if folds || c.id != cards.first?.id { Hairline(p).padding(.leading, folds || style == .ledger ? 42 : 50).padding(.trailing, 10) }
                        opens(c) { RunRow(card: c, style: folds ? .ledger : style) }.accessibilityHint(folds ? "" : "Opens the run")
                    }
                }
            }
            .inset(4, 3)
            .plate(18, p.cardSolid, edge: p.groupBorder)
        }
    }

    private func cost(_ o: RunOutcomes) -> String? { o.cost.map { "~" + NumberFormat.dollars($0, style: .precise) } }

    /// "4 runs · 3 done · 1 left at 95% · ~$4.10", and whether they're shown.
    private func fold(_ cards: [RunCardModel]) -> some View {
        let o = RunOutcomes(cards), tail = o.words + [cost(o)].compactMap { $0 }
        return Button { withAnimation(.snappy) { showFinished.toggle() } } label: {
            HStack(spacing: 8) {
                RunMark.done.drawn(p.ink(0.75), 9).square(22).background(Circle().fill(p.ink(0.08)))
                (Text(RunWords.runs(cards.count)).set(.subheadline.semibold, p.ink) + Text(tail.map { " · " + $0 }.joined()).set(.footnote.digits, p.muted))
                    .lineLimit(1)
                Spacer(minLength: 4)
                Icon("chevron.down", .caption2.bold, p.muted2).rotationEffect(.degrees(showFinished ? 180 : 0))
            }
            .padding(.horizontal, 8).frame(minHeight: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityValue(showFinished ? "Shown" : "Hidden")
    }

    /// Settled runs as a tally (done, failures, left with work open, cost) and a chip per run. Closed
    /// runs count with the left ones: closing is neutral and gets no tile of its own.
    private func tally(_ cards: [RunCardModel]) -> some View {
        let o = RunOutcomes(cards), cost = cost(o)
        let tiles = [("\(o.done)", "DONE"), ("\(o.failed)", "FAILURES"), ("\(o.left + o.closed)", "LEFT"),
                     (cost ?? "\(cards.count)", cost == nil ? "RUNS" : "COST")]
        return Column(6) {
            HStack(spacing: 5) {
                Each(tiles) { i, tile in
                    Column(3) {
                        Text(tile.0).line(.headline.bold.digits, i == 1 && o.failed > 0 ? p.run(.failed) : p.ink).minimumScaleFactor(0.7)
                        Text(tile.1).tracking(0.8).line(9, .bold, p.muted2).minimumScaleFactor(0.8)
                    }
                    .inset(10, 8)
                    .fullWidth()
                    .plate(12, p.lineFill, edge: p.lineEdge)
                    .together()
                }
            }
            FlowRow(spacing: 5) {
                ForEach(cards) { c in
                    opens(c) {
                        HStack(spacing: 6) {
                            RunMark(c.glyph).drawn(c.glyph == .done ? p.ink(0.7) : p.run(c.hue), 9)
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

extension Palette {
    /// A line or tile lying on the page itself, and its edge.
    fileprivate var lineFill: Color { .white.opacity(dark ? 0.04 : 0.8) }
    fileprivate var lineEdge: Color { wash(0.07, 0.06) }
}

/// A run on one line of the list, in any of its styles.
private struct RunRow: View {
    var card: RunCardModel, style: RunsListStyle
    @Environment(\.palette) private var p
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .footnote) private var meterWidth: CGFloat = 34
    @ScaledMetric(relativeTo: .footnote) private var figureWidth: CGFloat = 38
    @ScaledMetric(relativeTo: .footnote) private var timeWidth: CGFloat = 52

    private var tone: Color { p.run(card.hue) }
    /// How far along, in the state's colour; a settled run's is the working blue.
    private var share: Double { card.hero?.fraction.unit ?? 0 }
    private var shareColor: Color { card.settled ? p.azure : tone }

    var body: some View {
        Group {
            switch style {
            case .ledger: ledger.contentShape(Rectangle())
            case .twoLine: twoLine.contentShape(Rectangle())
            case .fill: fill
            }
        }
        .together()
        .accessibilityLabel(card.spoken)
    }

    /// state · name · meter · figure · time · ›; a finished run: state · name · n of m · took · cost · ›.
    private var ledger: some View {
        HStack(spacing: 8) {
            // The state as a glyph in a tinted disc; a quiet run's is a moon.
            ZStack {
                Circle().fill((card.glyph == .done ? p.ink : tone).opacity(card.settled ? 0.08 : 0.15))
                if card.glyph == .stale {
                    Icon("moon.fill", .fixed(9, .semibold), tone)
                } else {
                    RunMark(card.glyph).drawn(card.glyph == .done ? p.ink(0.75) : tone)
                }
            }
            .square(24)
            Text(card.title).line(card.live ? .subheadline.semibold : .subheadline.medium, p.ink(card.live ? 1 : 0.85)).layoutPriority(1)
            Spacer(minLength: 4)
            if card.live {
                // Large text needs the room for the name more than the meter.
                if typeSize <= .large { p.runMeter(card, height: 5, gap: 1, carets: false).frame(width: meterWidth) }
                figure(15).frame(minWidth: figureWidth, alignment: .trailing)
                stateWord.frame(minWidth: typeSize <= .large ? timeWidth : 0, alignment: .trailing)
            } else {
                if let tasks = card.receipt?.tasks { Text(tasks).set(.caption.medium.digits, p.muted2).fixedSize() }
                if let took = card.receipt?.duration ?? card.hero?.side { Text(took).set(.caption.medium.digits, p.muted).fixedSize() }
                Text(card.receipt?.cost.map { $0.replacingOccurrences(of: "about ", with: "~") } ?? "").set(.footnote.semibold.digits, p.ink(0.85))
                    .fixedSize().frame(minWidth: 40, alignment: .trailing)
            }
            opens
        }
        .padding(.horizontal, 8).frame(minHeight: 44)
    }

    /// The name and figure, then the state's key and what's happening, over a hairline of progress.
    private var twoLine: some View {
        HStack(spacing: 10) {
            p.runTile(card, 26)
            Column(3) {
                Line(8) {
                    Text(card.title).line(.subheadline.semibold, p.ink)
                    Spacer(minLength: 4)
                    figure(16)
                }
                Line(6) {
                    Text(card.needsInput ? "Asks" : card.page?.status.key ?? card.stateText).line(.caption.semibold.digits, card.settled ? p.ink(0.75) : tone).fixedSize()
                    if let line = card.page?.line, !line.isEmpty { Text(line).line(.caption.digits, p.muted) }
                }
                p.thinBar(share, shareColor, track: p.meterTrack, least: 3, glow: shareColor.opacity(0.6)).frame(height: 3).padding(.top, 3)
            }
            opens
        }
        .inset(8, 9)
    }

    /// A line that fills as the run gets along, tinted by its state.
    private var fill: some View {
        let tone = shareColor, shape = RoundedRectangle(cornerRadius: 12)
        return HStack(spacing: 9) {
            p.runTile(card, 20)
            Text(card.title).line(.subheadline.semibold, p.ink)
            Spacer(minLength: 4)
            if let hero = card.hero { Text(hero.number + hero.unit).set(.caption.semibold.digits, p.muted).fixedSize() }
            stateWord
            opens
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
    }

    /// "62%" or "7/9", in the state's colour when something's wrong.
    private func figure(_ size: CGFloat) -> some View {
        card.hero.map { hero in
            Line(1) {
                Text(hero.number).font(.number(size, .bold))
                Text(hero.unit).font(.number((size * 0.72).rounded())).opacity(0.7)
            }
            .foregroundStyle(card.tone == .alert || card.tone == .warn ? tone : p.ink).lineLimit(1).fixedSize()
        }
    }

    /// "asks" in rose, "quiet 18m" or the pause's clock in amber, "your turn", else the time left or spent.
    private var stateWord: some View {
        let font = Font.caption.semibold.digits
        return Group {
            if card.needsInput {
                Text("asks").set(font, p.rose)
            } else if card.glyph == .stale {
                Text(card.page?.status.key.lowercased() ?? "quiet").set(font, p.amber)
            } else if let limit = card.page?.limit {
                HStack(spacing: 3) {
                    Image(systemName: "pause.fill").font(.fixed(8, .bold))
                    // "10:30 AM" → "10:30": the column has no room for the meridiem.
                    Text(limit.pause.replacingOccurrences(of: " AM", with: "").replacingOccurrences(of: " PM", with: "")).font(font)
                }
                .foregroundStyle(p.amber)
            } else if let flag = card.compactFlag {
                Text(flag).set(font, flag == "waiting" ? p.muted : tone)
            } else if let side = card.hero?.side {
                Text(side).set(.caption.medium.digits, card.hero?.hourglass == true ? p.ink(0.75) : p.muted)
            }
        }
        .lineLimit(1).fixedSize()
    }

    /// The "›" that says a line opens.
    private var opens: some View { Icon("chevron.right", .caption2.bold, p.muted2).accessibilityHidden(true) }
}

extension RunCardModel {
    /// A settled state (done, left, closed) and your turn draw quietly.
    var settled: Bool { tone == .neutral || tone == .quiet }

    /// What VoiceOver reads for a line: its name, state, how far along, and the pause.
    fileprivate var spoken: String {
        [title, stateText, hero.map { "\($0.number)\($0.unit) \($0.label)" }, live ? hero?.sideCaption : nil,
         page?.limit.map { "pauses \($0.pause) at the 5-hour limit" }].compactMap { $0 }.joined(separator: ", ")
    }
}

extension Palette {
    /// The provider's tile with the state as a dot on its corner, as an app badge sits.
    @MainActor @ViewBuilder
    func runTile(_ card: RunCardModel, _ size: CGFloat) -> some View {
        let tone = run(card.hue), dot = (size * 0.42).rounded()
        if let provider = card.provider {
            tile(provider, size).overlay(alignment: .bottomTrailing) {
                Circle().fill(tone).square(dot)
                    .overlay(Circle().strokeBorder(cardSolid, lineWidth: 1.5))
                    .shadow(color: card.settled ? .clear : tone.opacity(0.7), radius: 3)
                    .offset(x: dot * 0.33, y: dot * 0.33)
            }
        } else {
            RunMark(card.glyph).drawn(tone, size / 2).square(size).plate(size * 0.27, chipFill)
        }
    }

    /// The task map; a plain bar when the card has one to `bar` height, five cells when there's neither.
    @MainActor @ViewBuilder
    func runMeter(_ card: RunCardModel, height: CGFloat, gap: CGFloat, carets: Bool = true, bar: CGFloat? = nil) -> some View {
        if !card.segments.isEmpty {
            taskMap(card.segments.map { RunMapBlock($0) }, height: height, gap: gap, carets: carets)
        } else if let bar, let progress = card.bar {
            self.progress(progress.done, inFlight: progress.inFlight, height: bar)
        } else if let hero = card.hero {
            meter(card.tone == .warn ? .tight : .plenty, cells: Int((hero.fraction.unit * 5).rounded()), height: height)
        }
    }
}
