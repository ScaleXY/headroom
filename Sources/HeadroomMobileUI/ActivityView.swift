import Charts
import HeadroomKit
import HeadroomSync
import HeadroomWidgetUI
import SwiftUI

/// Tokens by hour for the last day, week or month, and what they would have cost at API prices,
/// as the Mac's Activity tab draws them: a summary across every account first, then a card per
/// account (drag across the bars to price any stretch), then past weeks. Every Mac reporting an
/// account adds up here. Projects never leave the Mac, so there's no project breakdown.
struct ActivityView: View {
    var model: MobileModel
    @SceneStorage("activity.range") private var range = ActivityRange.day
    /// The "Include cached reads" switch.
    @SceneStorage("activity.mode") private var mode = ActivityMode.all
    @Environment(\.palette) private var p

    var body: some View {
        ScrollView {
            Group {
                if let state = EmptyState.current(model) {
                    EmptyStateView(model: model, state: state)
                } else {
                    ActivityTabContent(model: model, range: $range, mode: $mode)
                }
            }
            .readableColumn()
        }
        .background(p.pageBackground)
        .navigationTitle("Activity")
    }
}

/// The Activity tab's stack (also drawn on its own by the preview renderer).
struct ActivityTabContent: View {
    var model: MobileModel
    @Binding var range: ActivityRange
    @Binding var mode: ActivityMode
    /// Bars every card shows selected until some are dragged (the preview renderer's span chip).
    var preselected: Range<Int>?
    @Environment(\.palette) private var p

    var body: some View {
        let now = model.reader.now, presenter = ActivityPresenter(now: now, calendar: .current, locale: .current), heading = presenter.rangeTitle(range)
        // Claude before Codex, as the summary's split reads.
        let accounts = model.orderedAccounts.enumerated().sorted { ($0.element.provider, $0.offset) < ($1.element.provider, $1.offset) }.map(\.element)
        // Gemini has limits but no token logs: it keeps Past weeks, not Activity.
        let priced = accounts.filter(\.provider.hasActivity)
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(heading.title).set(.headline, p.ink)
                    if !heading.since.isEmpty { Text(heading.since).set(.caption, p.muted) }
                }
                Spacer(minLength: 0)
                rangeControl
            }
            if !priced.isEmpty {
                SummaryCard(summary: summary(priced, presenter), includeCached: Binding { mode.includesCachedReads } set: { mode = $0 ? .all : .newOnly })
            }
            ForEach(priced) { account in
                ActivityCard(account: account, title: title(account, in: accounts), range: range, mode: mode, presenter: presenter, preselected: preselected)
            }
            PastWeeks(accounts: accounts, now: now) { title($0, in: accounts) }.padding(.top, 8)
        }
    }

    /// The provider's name, or the account's short label when two accounts share a provider.
    private func title(_ a: MergedAccount, in all: [MergedAccount]) -> String {
        all.filter { $0.provider == a.provider }.count > 1 ? a.shortLabel : a.provider.displayName
    }

    /// The whole range across every account, one slice per provider.
    private func summary(_ accounts: [MergedAccount], _ presenter: ActivityPresenter) -> ActivitySummaryModel {
        presenter.summary(Set(accounts.map(\.provider)).sorted().map { p in
            presenter.card(p, aggregates: accounts.filter { $0.provider == p }.flatMap(\.aggregates), range: range, selection: nil)
        }, range: range, mode: mode)
    }

    /// 24H · 7D · 30D, as the Mac's control row draws it.
    private var rangeControl: some View {
        HStack(spacing: 2) {
            ForEach(ActivityRange.allCases, id: \.self) { r in
                let on = r == range
                Button { range = r } label: {
                    Text(r.label).set((on ? Font.footnote.bold : .footnote.semibold).digits, on ? p.ink : p.muted)
                        .frame(width: 46, height: 28)
                        .background {
                            if on {
                                RoundedRectangle(cornerRadius: 7).fill(Color.white.opacity(p.dark ? 0.12 : 1))
                                    .shadow(color: .black.opacity(p.dark ? 0 : 0.08), radius: 1.5, y: 1)
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .padding(2)
        .plate(9, p.wash(0.06, 0.06))
    }
}

// MARK: - Summary

/// The API value of the range across every account, the "Include cached reads" switch and the
/// split between Claude and Codex in 20 meter cells (redesign §5).
private struct SummaryCard: View {
    var summary: ActivitySummaryModel
    @Binding var includeCached: Bool
    @Environment(\.palette) private var p

    var body: some View {
        let money = NumberFormat.dollars(micros: summary.micros, style: .precise)
        // "$218.19" → "$218" and a smaller ".19"; amounts without cents ("$12.3K") stay whole.
        let cents = money.wholeMatch(of: /.*(\.\d\d)/)?.1 ?? ""
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center) {
                Text(summary.eyebrow.uppercased()).tracking(1.1).line(10, .semibold, p.muted).minimumScaleFactor(0.8)
                Spacer(minLength: 8)
                Toggle("Include cached reads", isOn: $includeCached).toggleStyle(InkSwitchStyle())
            }
            HStack(alignment: .lastTextBaseline) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("\(Text(money.dropLast(cents.count)).tracking(-1.8).set(.number(40, .bold), p.ink))\(Text(cents).set(.number(20), p.ink(0.55)))")
                        .lineLimit(1).minimumScaleFactor(0.6)
                    Text("what this would cost at API rates").line(.footnote.medium, p.muted).minimumScaleFactor(0.8)
                }
                Spacer(minLength: 8)
                VStack(alignment: .trailing, spacing: 2) {
                    Text(NumberFormat.tokens(summary.tokens)).set(.number(18, .bold), p.ink)
                    Text(summary.tokensCaption).line(.caption.medium, p.muted)
                }
            }
            .padding(.top, 10)
            if summary.showsSplit, let first = summary.slices.first, let last = summary.slices.last {
                let n = ActivitySummaryModel.splitCells, k = summary.leadingCells(n)
                HStack(spacing: 2) {
                    ForEach(0..<n, id: \.self) { i in
                        let left = i == 0 ? 5 : 2.5, right = i == n - 1 ? 5 : 2.5
                        UnevenRoundedRectangle(topLeadingRadius: left, bottomLeadingRadius: left, bottomTrailingRadius: right, topTrailingRadius: right)
                            .fill(p.providerTone(i < k ? first.provider : last.provider, 0.92))
                    }
                }
                .frame(height: 10)
                .padding(.top, 13)
                .accessibilityHidden(true)
                HStack {
                    legend(first)
                    Spacer(minLength: 6)
                    legend(last)
                }
                .padding(.top, 8)
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 14)
        .signatureCard(nil)
    }

    private func legend(_ slice: ActivitySummaryModel.Slice) -> some View {
        HStack(spacing: 6) {
            RoundedRectangle(cornerRadius: 2).fill(p.providerTone(slice.provider, 0.92)).square(7)
            BrandTile(slice.provider, 16)
            let cost = "\(slice.provider.displayName) \(NumberFormat.dollars(micros: slice.micros, style: .precise))"
            Text("\(Text(cost).foregroundStyle(p.ink))\(Text(" " + slice.share.percent).foregroundStyle(p.ink(0.55)))")
                .font(.caption.semibold.digits).lineLimit(1).minimumScaleFactor(0.8)
        }
        .accessibilityElement(children: .combine)
    }
}

/// A switch drawn in Headroom ink when on (not iOS green), with its label before it.
private struct InkSwitchStyle: ToggleStyle {
    @Environment(\.palette) private var p

    func makeBody(configuration: Configuration) -> some View {
        let on = configuration.isOn
        Button { withAnimation(.easeOut(duration: 0.15)) { configuration.isOn.toggle() } } label: {
            HStack(spacing: 7) {
                configuration.label.font(.caption.semibold).foregroundStyle(p.muted).lineLimit(1)
                ZStack(alignment: on ? .trailing : .leading) {
                    Capsule().fill(on ? p.tone(.onPace).text : p.wash(0.16, 0.14))
                    Circle().fill(on && p.dark ? Color(red: 0.075, green: 0.078, blue: 0.094) : .white)
                        .shadow(color: .black.opacity(on ? 0.2 : 0.3), radius: 1, y: 1)
                        .padding(2)
                }
                .frame(width: 34, height: 20)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityRepresentation { Toggle(isOn: configuration.$isOn) { configuration.label } }
    }
}

// MARK: - One account

private struct ActivityCard: View {
    var account: MergedAccount, title: String
    var range: ActivityRange, mode: ActivityMode, presenter: ActivityPresenter
    var preselected: Range<Int>?
    @State private var selected: ClosedRange<Date>?
    @Environment(\.palette) private var p

    var body: some View {
        let card = card, parts = card.composition(mode)
        VStack(alignment: .leading, spacing: 12) {
            header(card)
            chart(card)
            VStack(alignment: .leading, spacing: 8) {
                CompositionBar(parts: parts.filter { $0.tokens > 0 }, tone: tone)
                HStack(alignment: .top, spacing: 6) {
                    Each(parts.prefix(3)) { _, part in
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 5) {
                                RoundedRectangle(cornerRadius: 2).fill(tone(part)).square(7)
                                Text(part.label).line(.caption2.medium, p.muted)
                            }
                            HStack(alignment: .firstTextBaseline, spacing: 3) {
                                Text(NumberFormat.tokens(part.tokens)).set(.number(15, .bold), p.ink)
                                Text(NumberFormat.percent(part.share)).set(.caption2.medium.digits, p.ink(0.5))
                            }
                            .lineLimit(1).minimumScaleFactor(0.8)
                        }
                        .fullWidth()
                        .accessibilityElement(children: .combine)
                    }
                }
            }
            if let rows = card.breakdown[.model], !rows.isEmpty {
                Rectangle().fill(p.separator).frame(height: 0.5)
                VStack(spacing: 8) {
                    HStack {
                        Text("By model").set(.caption.semibold, p.muted)
                        Spacer()
                        Text("incl. cached reads").set(.caption.medium, p.muted2)
                    }
                    ForEach(rows.prefix(6), id: \.name) { row in
                        HStack(spacing: 8) {
                            Text(row.name).line(.footnote.medium, p.ink).frame(width: 96, alignment: .leading)
                            GeometryReader { g in
                                ZStack(alignment: .leading) {
                                    Capsule().fill(p.barTrack)
                                    Capsule().fill(p.providerTone(account.provider, ProviderTone.modelBar)).frame(width: max(2, g.size.width * row.share.unit))
                                }
                            }
                            .frame(height: 5)
                            Text(NumberFormat.dollars(micros: row.micros, style: .precise)).set(.footnote.semibold.digits, p.ink)
                                .frame(minWidth: 58, alignment: .trailing)
                            Text(row.share.percent).set(.caption.medium.digits, p.ink(0.5)).frame(width: 32, alignment: .trailing)
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
            }
            if let note = card.footnote { Text(note).set(.caption, p.muted2) }
        }
        .padding(16)
        .signatureCard(account.provider)
        .onChange(of: range) { selected = nil }
    }

    /// The range, or the bars a drag covers.
    private var card: ActivityCardModel {
        let card = { presenter.card(account.provider, aggregates: account.aggregates, range: range, selection: $0) }
        guard let selected else { return card(preselected) }
        let bars = card(nil).bars, hit = bars.indices.filter { bars[$0].end > selected.lowerBound && bars[$0].start < selected.upperBound }
        return card(hit.first.map { $0..<($0 + hit.count) })
    }

    private func tone(_ part: TokenPart) -> Color { p.providerTone(account.provider, part.kind.toneStrength) }

    private func header(_ card: ActivityCardModel) -> some View {
        HStack(alignment: .top, spacing: 9) {
            BrandTile(account.provider, 26)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).line(15, .semibold, p.ink)
                HStack(spacing: 6) {
                    Text(NumberFormat.tokens(card.shownTokens(mode)) + (mode.includesCachedReads ? " tokens" : " new tokens")).line(.caption.medium.digits, p.muted)
                    if card.isSubRange {
                        Button { selected = nil } label: {
                            HStack(spacing: 5) {
                                Text(card.spanLabel).line(.caption2.semibold.digits, p.ink)
                                Image(systemName: "xmark").font(.system(size: 8, weight: .bold)).foregroundStyle(p.ink(0.6))
                            }
                            .padding(.horizontal, 7).padding(.vertical, 3)
                            .plate(6, p.wash(0.08, 0.05))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("\(card.spanLong). Show the whole range")
                    }
                }
            }
            Spacer(minLength: 6)
            VStack(alignment: .trailing, spacing: 2) {
                Text(NumberFormat.dollars(micros: card.micros, style: .precise)).tracking(-0.4).set(.number(19, .bold), p.ink)
                Text("at API rates").set(.caption2.medium, p.muted)
            }
        }
    }

    /// One class of tokens in one bar.
    private struct Block: Identifiable {
        var id: Int, start: Date, end: Date, tokens: Range<Int64>, color: Color
    }

    /// Each bar's parts stacked bottom up (output, then new input, then cached reads or cache
    /// writes on top), the bar inset a little from its bin's edges.
    private func blocks(_ card: ActivityCardModel) -> [Block] {
        var out: [Block] = []
        for (i, bar) in card.bars.enumerated() {
            let inset = bar.end.timeIntervalSince(bar.start) * 0.16, opacity = card.selection.contains(i) ? 1 : 0.42
            var low: Int64 = 0
            for part in TokenPart.parts(bar.tokens, mode: mode).reversed() where part.tokens > 0 {
                out.append(Block(id: out.count, start: bar.start + inset, end: bar.end - inset, tokens: low..<(low + part.tokens), color: tone(part).opacity(opacity)))
                low += part.tokens
            }
        }
        return out
    }

    private func chart(_ card: ActivityCardModel) -> some View {
        let bars = card.bars
        // A label too near the right edge would be cut short by the token axis.
        let ticks = card.axisLabels.filter { $0.index < bars.count - bars.count / 12 }
        return Chart(blocks(card)) { b in
            RectangleMark(xStart: .value("Start", b.start), xEnd: .value("End", b.end),
                          yStart: .value("Tokens", b.tokens.lowerBound), yEnd: .value("Tokens", b.tokens.upperBound))
                .foregroundStyle(b.color)
        }
        .chartXScale(domain: (bars.first?.start ?? presenter.now)...(bars.last?.end ?? presenter.now))
        .chartXSelection(range: $selected)
        .chartYAxis {
            AxisMarks(position: .trailing, values: .automatic(desiredCount: 3)) { v in
                AxisGridLine().foregroundStyle(p.chartGrid)
                AxisValueLabel { if let n = v.as(Int64.self) { Text(NumberFormat.tokens(n)).foregroundStyle(p.chartLabel) } }
            }
        }
        .chartXAxis {
            AxisMarks(values: ticks.map { bars[$0.index].start }) { v in
                AxisValueLabel(anchor: .topLeading) { Text(ticks[v.index].text).foregroundStyle(p.chartLabel) }
            }
        }
        .frame(height: 160)
        .accessibilityLabel("\(account.provider.displayName) tokens, \(card.spanLong)")
    }
}

/// One 6 pt bar split into the card's classes of tokens, in the tone ramp.
private struct CompositionBar: View {
    var parts: [TokenPart], tone: (TokenPart) -> Color
    @Environment(\.palette) private var p

    var body: some View {
        GeometryReader { g in
            let widths = widths(g.size.width - CGFloat(max(parts.count - 1, 0)) * 2)
            HStack(spacing: 2) { Each(parts) { i, part in Rectangle().fill(tone(part)).frame(width: widths[i]) } }
                .frame(width: g.size.width, alignment: .leading)
                .background(p.barTrack)
                .clipShape(Capsule())
        }
        .frame(height: 6)
        .accessibilityHidden(true)
    }

    /// Widths sharing `room` points: each part gets at least 4, taken from the widest.
    private func widths(_ room: Double) -> [Double] {
        var widths = parts.map { max(4, $0.share * room) }
        let excess = widths.reduce(0, +) - room
        if excess > 0, let big = widths.indices.max(by: { widths[$0] < widths[$1] }) { widths[big] = max(0, widths[big] - excess) }
        return widths
    }
}
