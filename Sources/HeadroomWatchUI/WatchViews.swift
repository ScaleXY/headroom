import HeadroomKit
import HeadroomSync
import HeadroomWidgetUI
import SwiftUI

/// The Watch is always dark.
private let p = Palette(.dark)

/// The Watch app: one page per account, most urgent first. Each page leads with rings, the limit
/// in use outside and the next two within it, then the session's countdown, the verdict and the
/// graph. When a
/// Mac syncs agent runs they get a page of their own: first when one needs an answer, else last.
public struct WatchRootView: View {
    var model: WatchModel

    public init(model: WatchModel) { self.model = model }

    public var body: some View {
        NavigationStack {
            let runs = model.reader.runs, runsFirst = runs.contains(where: \.needsInput)
            let runsPage = ScrollView { WatchRunsList(runs: runs, now: model.reader.now) }
            if model.accounts.isEmpty && runs.isEmpty {
                VStack(spacing: 8) {
                    HeadroomMarkView(36)
                    Text(model.reader.loaded ? "Waiting for your Mac" : "Reading from iCloud…").font(.headline)
                    Text("Turn on sync in Headroom on your Mac, under Settings → iPhone & Watch.").font(.caption2).foregroundStyle(.secondary)
                }
                .multilineTextAlignment(.center)
            } else {
                TabView {
                    if runsFirst { runsPage }
                    ForEach(model.accounts, id: \.key) { a in ScrollView { WatchAccountPage(provider: a, feed: model.feed, now: model.reader.now) } }
                    if !runs.isEmpty, !runsFirst { runsPage }
                }
                #if os(watchOS)
                .tabViewStyle(.verticalPage)
                #endif
            }
        }
        .environment(\.colorScheme, .dark)
    }
}

/// An account's page, without the scroll view it sits in (as the PNG renderer draws it).
public struct WatchAccountPage: View {
    var provider: WidgetProvider, feed: WidgetFeed, now: Date
    #if os(watchOS)
    @Environment(\.isLuminanceReduced) private var dimmed
    #else
    private let dimmed = false
    #endif

    public init(provider: WidgetProvider, feed: WidgetFeed, now: Date) { self.provider = provider; self.feed = feed; self.now = now }

    public var body: some View {
        let copy = Copy(now: now), others = provider.otherLimits(copy)
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                provider.id.mark.fill(p.providerTone(provider.id)).square(14)
                Text(provider.name).font(.headline).lineLimit(1)
                Spacer()
                if let plan = provider.plan { Text(plan).font(.system(size: 10, weight: .bold)).foregroundStyle(.secondary) }
            }
            if let w = provider.week { rings(w, others.prefix(2)) }
            if let s = provider.session, let resetsAt = s.resetsAt, resetsAt > now, !s.isIdle {
                let tone = p.tone(s.state)
                HStack(spacing: 10) {
                    ZStack {
                        Ring(s.left, tone, width: 5)
                        VStack(spacing: 0) {
                            Group {
                                if dimmed { Text(TimeFormat.countdown(resetsAt.timeIntervalSince(now))) } else { Countdown(now: now, to: resetsAt) }
                            }
                            .font(.number(12))
                            Text("5H").font(.system(size: 9, weight: .bold)).foregroundStyle(.secondary)
                        }
                        .lineLimit(1).minimumScaleFactor(0.6).multilineTextAlignment(.center).frame(width: 44)
                    }
                    .square(62)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(s.left.percent) left").font(.headline.semibold.digits)
                        Text(copy.session(s)).font(.caption2).foregroundStyle(s.outlook == .runsOut ? tone.text : .secondary).lineLimit(2)
                    }
                }
            } else if provider.session != nil {
                Label("5-hour session ready", systemImage: "checkmark.circle").font(.footnote).foregroundStyle(.secondary)
            }
            if let w = provider.week {
                VStack(alignment: .leading, spacing: 4) {
                    Text("\(w.verdictTitle.isEmpty ? w.state.word : w.verdictTitle) · \(copy.renews(w.resetsAt))").font(.caption2).foregroundStyle(.secondary).wraps()
                    if !w.verdict.isEmpty { Text(w.verdict).font(.caption2).wraps() }
                    if let chart = w.chart, !dimmed { GlideChartView(chart: chart, tone: p.tone(w.state), nowChip: false, labels: false).frame(height: 54) }
                    ForEach(others.filter { !$0.isSession }) { LimitBar($0).padding(.top, 3) }
                }
            }
            if let recent = provider.recentSessions, !recent.isEmpty {
                HStack(alignment: .bottom, spacing: 3) {
                    HistoryBars(recent.map { ($0.peak, p.laneSession(peak: $0.peak, hit: $0.hitLimit)) }, width: 7, height: 22, radius: 1.5, least: 2)
                }
                .frame(height: 24, alignment: .bottom)
            }
            Text((now.timeIntervalSince(feed.generatedAt) < 60 ? "Updated just now" : "Updated \(copy.ago(feed.generatedAt))") + (provider.sourceDevice.map { " · \($0)" } ?? ""))
                .font(.system(size: 10)).foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 4)
    }

    /// What's left of the limit in use as the outer ring, with the next two inside it: the state's
    /// color for the one in use, gray for the rest until they're getting tight themselves.
    private func rings(_ week: WidgetWeek, _ others: ArraySlice<LimitLine>) -> some View {
        let rings = [(week.left, p.tone(week.state).text)] + others.map { ($0.left, $0.warning.map { p.tone($0).text } ?? Color(white: 0.78)) }
        let names = [week.shortName] + others.map { $0.short == "Week" ? "week" : $0.short }
        return VStack(spacing: 5) {
            ZStack {
                Each(rings) { i, ring in
                    ZStack {
                        Circle().stroke(ring.1.opacity(0.2), lineWidth: 9)
                        Circle().trim(from: 0, to: ring.0.unit).stroke(ring.1, 9, round: true).rotationEffect(.degrees(-90)).opacity(ring.0 > 0 ? 1 : 0)
                    }
                    .padding(4.5 + CGFloat(i) * 11.5)
                }
                Text(week.left.percent).font(.number(20, .bold)).minimumScaleFactor(0.6).lineLimit(1).frame(width: 52)
            }
            .square(124)
            Text(names.joined(separator: " · ")).font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(week.left.percent) \(week.shortCaption)" + others.map { ". \($0.name), \($0.left.percent) left" }.joined())
    }
}

// MARK: - Runs

/// Agent runs from every Mac, compact: the title and its Mac, the state, and the percent or
/// the agent counts. Live runs first, then the last day's finished ones. Drawn without the scroll
/// view it sits in.
public struct WatchRunsList: View {
    var runs: [RunDigest], now: Date

    public init(runs: [RunDigest], now: Date) { self.runs = runs; self.now = now }

    public var body: some View {
        let presenter = RunsPresenter(now: now, calendar: .current, locale: .current), page = presenter.page(runs), listed = page.live + page.recent
        VStack(alignment: .leading, spacing: 6) {
            Text("Agent runs").font(.headline)
            // Whatever needs an answer leads, wherever the presenter put it.
            ForEach(listed.filter(\.needsInput) + listed.filter { !$0.needsInput }) { card in
                if let run = runs.first(where: { $0.id == card.id }) {
                    NavigationLink { RunPage(runs: runs, id: card.id, now: now) } label: { row(card, run, presenter) }
                        .buttonStyle(.plain)
                        .accessibilityHint("Opens the run")
                }
            }
        }
        .padding(.horizontal, 4)
    }

    private func row(_ card: RunCardModel, _ run: RunDigest, _ presenter: RunsPresenter) -> some View {
        let hue = RunHue(card.tone, glyph: card.glyph)
        return VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(card.title).font(.footnote.semibold).lineLimit(2).wraps()
                Spacer(minLength: 2)
                Text(card.declared ? card.headline : presenter.shortFigure(run)).set(.footnote.semibold.digits, card.live ? .white : p.muted)
            }
            if card.live {
                if !card.segments.isEmpty {
                    RunTaskMap(card.segments.map { RunMapBlock($0, plain: true) }, height: 4, gap: 1.5)
                } else if card.declared {
                    RunProgressBar(done: run.progress.done, inFlight: run.progress.inFlight, height: 4)
                } else if let hero = card.hero {
                    // Agents counted with no plan: Pace's five cells, as far along as they've got.
                    CellMeter(.plenty, cells: Int((hero.fraction.unit * 5).rounded()), height: 5)
                }
            }
            // The first line of the question, when the Mac shares its wording.
            if card.needsInput, let question = run.question?.text.split(whereSeparator: \.isNewline).first {
                Text(question).set(.caption2, .white).lineLimit(2).wraps()
            }
            HStack(spacing: 5) {
                RunMarkView(.watch(card.glyph), p.run(hue), size: 9)
                Text(card.page?.status.key ?? card.stateText).line(.caption2.medium, hue == .neutral ? p.muted : p.run(hue))
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.system(size: 9, weight: .bold)).foregroundStyle(p.muted2)
            }
        }
        .padding(.vertical, 7).padding(.horizontal, 9)
        .fullWidth()
        .plate(12, card.needsInput ? p.rose.opacity(0.16) : .white.opacity(card.live ? 0.10 : 0.05))
        .accessibilityElement(children: .combine)
    }
}

extension RunMark {
    /// A run that settled with work open keeps the running dot on the Watch.
    fileprivate static func watch(_ glyph: RunGlyph) -> RunMark { glyph == .left ? .running : RunMark(glyph) }
}

/// A run's own page, pushed from the list.
private struct RunPage: View {
    var runs: [RunDigest], id: String, now: Date

    var body: some View {
        let presenter = RunsPresenter(now: now, calendar: .current, locale: .current), listed = presenter.page(runs)
        let card = (listed.live + listed.recent).first { $0.id == id } ?? runs.first { $0.id == id }.map { presenter.card($0) }
        ScrollView {
            if let card {
                WatchRunPageContent(card: card)
            } else {
                Text("This run isn't synced anymore.").font(.footnote).foregroundStyle(.secondary)
            }
        }
        .navigationTitle(card?.live == false ? "Finished" : "Run")
    }
}

/// A run as a short Briefing: its status (or the question), the percent and when it's done, the
/// task map, the limit, then the open tasks. Drawn without the scroll view it sits in.
public struct WatchRunPageContent: View {
    var card: RunCardModel

    public init(card: RunCardModel) { self.card = card }

    public var body: some View {
        let c = card, tone = p.run(RunHue(c.tone, glyph: c.glyph)), page = c.page
        VStack(alignment: .leading, spacing: 7) {
            Text(c.title).font(.headline).lineLimit(3).wraps()
            if let q = c.question {
                VStack(alignment: .leading, spacing: 3) {
                    Text(q.asker.isEmpty ? RunWords.needsInput : q.asker).set(.caption2.semibold, p.rose)
                    Text(q.text).font(.footnote).lineLimit(6).wraps()
                    if !q.options.isEmpty { Text("Offered: " + q.options.joined(separator: " · ")).font(.caption2).foregroundStyle(.secondary) }
                }
                .padding(8)
                .fullWidth()
                .plate(10, p.rose.opacity(0.16))
            } else if let status = page?.status {
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    if c.live { Circle().fill(tone).square(6) } else { RunMarkView(.watch(c.glyph), tone, size: 9) }
                    (Text(status.key).fontWeight(.semibold).foregroundStyle(tone) + Text(status.detail.map { " · " + $0 } ?? "").foregroundStyle(.secondary))
                        .font(.caption2).lineLimit(3)
                }
            }
            if let hero = c.hero {
                let percent = hero.unit == "%"
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(hero.number + (percent ? "%" : "")).font(.title2.semibold.digits)
                    if !percent { Text(hero.unit).font(.footnote.semibold.digits).foregroundStyle(.secondary) }
                    if let done = page?.facts.first(where: { $0.label == "Done" || $0.label == "Took" }) {
                        Text((done.label == "Done" ? "done " : "") + done.value).font(.caption2.digits).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
            }
            if c.live {
                if !c.segments.isEmpty {
                    RunTaskMap(c.segments.map { RunMapBlock($0) }, height: 6, gap: 1.5)
                } else if let bar = c.bar {
                    RunProgressBar(done: bar.done, inFlight: bar.inFlight, height: 5)
                }
            }
            if let limit = page?.limit {
                Label("Pauses \(limit.pause) · resumes \(limit.resume)", systemImage: "pause.fill").font(.caption2.digits).foregroundStyle(p.amber)
            }
            if let page, !page.groups.isEmpty {
                Text("\(page.groupsTitle.uppercased()) · \(page.openCount)").font(.system(size: 10, weight: .bold)).foregroundStyle(.secondary).padding(.top, 2)
                ForEach(page.groups.flatMap(\.rows).prefix(8)) { row in
                    HStack(alignment: .firstTextBaseline, spacing: 5) {
                        RunMarkView(.watch(row.glyph), row.glyph == .done ? p.muted : p.run(RunHue(row.tone, glyph: row.glyph)), size: 8)
                        Text(row.title).font(.caption2).lineLimit(2)
                    }
                }
                if page.moreOpen > 0 { Text("and \(page.moreOpen) more").font(.caption2).foregroundStyle(.secondary) }
            }
            Text(c.subtitle).font(.system(size: 10)).foregroundStyle(.tertiary).padding(.top, 2)
        }
        .padding(.horizontal, 4)
    }
}
