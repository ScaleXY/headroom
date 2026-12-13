import HeadroomKit
import HeadroomPresent
import HeadroomSync
import HeadroomWidgetUI
import SwiftUI

/// The Watch app: one page per account, most urgent first. Each page leads with rings, the limit
/// in use outside and the next two within it, then the session's countdown, the verdict and the
/// graph. When a
/// Mac syncs agent runs they get a page of their own: first when one needs an answer, else last.
public struct WatchRootView: View {
    var model: WatchModel

    public init(model: WatchModel) { self.model = model }

    public var body: some View {
        NavigationStack {
            let runs = model.reader.runs
            let runsFirst = runs.contains(where: \.needsInput)
            if model.accounts.isEmpty && runs.isEmpty {
                WatchEmptyView(waiting: model.reader.loaded)
            } else {
                TabView {
                    if runsFirst { WatchRunsPage(runs: runs, now: model.now) }
                    ForEach(model.accounts, id: \.key) { p in
                        WatchAccountPage(provider: p, feed: model.feed, now: model.now)
                    }
                    if !runs.isEmpty, !runsFirst { WatchRunsPage(runs: runs, now: model.now) }
                }
                #if os(watchOS)
                .tabViewStyle(.verticalPage)
                #endif
            }
        }
        .environment(\.colorScheme, .dark)
    }
}

struct WatchAccountPage: View {
    var provider: WidgetProvider
    var feed: WidgetFeed
    var now: Date
    #if os(watchOS)
    @Environment(\.isLuminanceReduced) private var dimmed
    #else
    private let dimmed = false
    #endif

    var body: some View { ScrollView { content } }

    /// The page without its scroll view, for the PNG renderer.
    var content: some View {
        let p = Palette(.dark), copy = Copy(now: now)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                MarkShape(provider: provider.id).fill(p.providerTone(provider.id)).frame(width: 14, height: 14)
                Text(provider.shortLabel ?? provider.id.displayName).font(.headline).lineLimit(1)
                Spacer()
                if let plan = provider.plan { Text(plan).font(.system(size: 10, weight: .bold)).foregroundStyle(.secondary) }
            }
            if let w = provider.week { WatchRings(provider: provider, week: w, copy: copy) }
            if let s = provider.session, let resetsAt = s.resetsAt, resetsAt > now, !s.isIdle {
                HStack(spacing: 10) {
                    ZStack {
                        Ring(fraction: s.left, tone: p.session(s), width: 5)
                        VStack(spacing: 0) {
                            if dimmed {
                                Text(TimeFormat.countdown(resetsAt.timeIntervalSince(now))).font(.system(size: 12, weight: .semibold).monospacedDigit())
                            } else {
                                Countdown(now: now, to: resetsAt).font(.system(size: 12, weight: .semibold).monospacedDigit())
                            }
                            Text("5H").font(.system(size: 9, weight: .bold)).foregroundStyle(.secondary)
                        }
                        .lineLimit(1).minimumScaleFactor(0.6).multilineTextAlignment(.center).frame(width: 44)
                    }
                    .frame(width: 62, height: 62)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(copy.percent(s.left)) left").font(.headline.weight(.semibold).monospacedDigit())
                        Text(copy.session(s)).font(.caption2).foregroundStyle(s.outlook == .runsOut ? p.session(s).text : .secondary).lineLimit(2)
                    }
                }
            } else if provider.session != nil {
                Label("5-hour session ready", systemImage: "checkmark.circle").font(.footnote).foregroundStyle(.secondary)
            }
            if let w = provider.week {
                VStack(alignment: .leading, spacing: 4) {
                    Text("\(w.verdictTitle.isEmpty ? w.state.word : w.verdictTitle) · \(copy.renews(w.resetsAt))").font(.caption2).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if !w.verdict.isEmpty { Text(w.verdict).font(.caption2).fixedSize(horizontal: false, vertical: true) }
                    if let chart = w.chart, !dimmed {
                        GlideChartView(chart: chart, tone: p.tone(w.state), nowChip: false, labels: false).frame(height: 54)
                    }
                    ForEach(provider.otherLimits(copy).filter { !$0.isSession }) { LimitBar(line: $0).padding(.top, 3) }
                }
            }
            if let recent = provider.recentSessions, !recent.isEmpty {
                HStack(alignment: .bottom, spacing: 3) {
                    ForEach(recent, id: \.resetsAt) { r in
                        RoundedRectangle(cornerRadius: 1.5).fill(p.laneSession(peak: r.peak, hit: r.hitLimit)).frame(width: 7, height: max(2, 22 * r.peak))
                    }
                }
                .frame(height: 24, alignment: .bottom)
            }
            Text((now.timeIntervalSince(feed.generatedAt) < 60 ? "Updated just now" : "Updated \(copy.ago(feed.generatedAt))") + (provider.sourceDevice.map { " · \($0)" } ?? ""))
                .font(.system(size: 10)).foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 4)
    }
}

/// An account page as the PNG renderer draws it.
public struct WatchAccountPreview: View {
    var provider: WidgetProvider
    var feed: WidgetFeed
    var now: Date

    public init(provider: WidgetProvider, feed: WidgetFeed, now: Date) { self.provider = provider; self.feed = feed; self.now = now }

    public var body: some View { WatchAccountPage(provider: provider, feed: feed, now: now).content }
}

/// What's left of the limit in use as the outer ring, with the next two inside it: the state's
/// color for the one in use, gray for the rest until they're getting tight themselves.
struct WatchRings: View {
    var provider: WidgetProvider
    var week: WidgetWeek
    var copy: Copy

    var body: some View {
        let p = Palette(.dark)
        let others = Array(provider.otherLimits(copy).prefix(2))
        let rings: [(left: Double, color: Color)] = [(week.left, p.tone(week.state).text)]
            + others.map { ($0.left, $0.warning.map { p.tone($0).text } ?? Color(white: 0.78)) }
        VStack(spacing: 5) {
            ZStack {
                ForEach(rings.indices, id: \.self) { i in
                    let r = rings[i]
                    ZStack {
                        Circle().stroke(r.color.opacity(0.2), lineWidth: 9)
                        Circle().trim(from: 0, to: min(max(r.left, 0), 1)).stroke(r.color, style: StrokeStyle(lineWidth: 9, lineCap: .round))
                            .rotationEffect(.degrees(-90)).opacity(r.left > 0 ? 1 : 0)
                    }
                    .padding(4.5 + CGFloat(i) * 11.5)
                }
                Text(copy.percent(week.left)).font(.system(size: 20, weight: .bold).monospacedDigit()).minimumScaleFactor(0.6).lineLimit(1)
                    .frame(width: 52)
            }
            .frame(width: 124, height: 124)
            Text(([week.shortName] + others.map { $0.isSession ? $0.short : $0.short.lowercased() == "week" ? "week" : $0.short }).joined(separator: " · "))
                .font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(copy.percent(week.left)) \(week.shortCaption)" + others.map { ". \($0.name), \(copy.percent($0.left)) left" }.joined())
    }
}

struct WatchEmptyView: View {
    var waiting: Bool

    var body: some View {
        VStack(spacing: 8) {
            HeadroomMarkView(size: 36)
            Text(waiting ? "Waiting for your Mac" : "Reading from iCloud…").font(.headline).multilineTextAlignment(.center)
            Text("Turn on sync in Headroom on your Mac, under Settings → iPhone & Watch.").font(.caption2).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
    }
}

/// Agent runs from every Mac, compact: the title and its Mac, the state, and the percent or
/// the agent counts. Live runs first, then the last day's finished ones.
public struct WatchRunsPage: View {
    var runs: [RunDigest]
    var now: Date

    public init(runs: [RunDigest], now: Date) { self.runs = runs; self.now = now }

    public var body: some View {
        ScrollView { WatchRunsList(runs: runs, now: now) }
    }
}

/// The page's content (the PNG renderer draws it without the scroll view).
public struct WatchRunsList: View {
    var runs: [RunDigest]
    var now: Date

    public init(runs: [RunDigest], now: Date) { self.runs = runs; self.now = now }

    public var body: some View {
        let presenter = RunsPresenter(now: now, calendar: .current, locale: .current)
        let page = presenter.page(runs)
        // Whatever needs an answer leads, wherever the presenter put it.
        let cards = (page.live + page.recent).enumerated().sorted { ($0.element.needsInput ? 0 : 1, $0.offset) < ($1.element.needsInput ? 0 : 1, $1.offset) }
            .map(\.element)
        VStack(alignment: .leading, spacing: 6) {
            Text("Agent runs").font(.headline)
            ForEach(cards) { card in
                if let run = runs.first(where: { $0.id == card.id }) {
                    NavigationLink {
                        WatchRunPage(runs: runs, id: card.id, now: now)
                    } label: {
                        WatchRunRow(card: card, figure: card.declared ? card.headline : presenter.shortFigure(run),
                                    progress: card.declared ? run.progress : nil,
                                    question: run.question?.text.split(whereSeparator: \.isNewline).first.map(String.init))
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("Opens the run")
                }
            }
        }
        .padding(.horizontal, 4)
    }
}

struct WatchRunRow: View {
    var card: RunCardModel
    var figure: String
    var progress: TaskProgress?
    /// The first line of the question, when the Mac shares its wording.
    var question: String?

    var body: some View {
        let p = Palette(.dark), hue = RunHue.of(card.tone, glyph: card.glyph)
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(card.title).font(.footnote.weight(.semibold)).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 2)
                Text(figure).font(.footnote.weight(.semibold).monospacedDigit()).foregroundStyle(card.live ? .white : p.muted)
            }
            if card.live {
                if !card.segments.isEmpty {
                    RunTaskMap(blocks: card.segments.map { RunMapBlock(weight: $0.weight, fill: $0.fill, hue: RunHue.of($0.tone)) }, height: 4, gap: 1.5)
                } else if let progress {
                    RunProgressBar(done: progress.done, inFlight: progress.inFlight, height: 4)
                } else if let hero = card.hero {
                    // Agents counted with no plan: Pace's five cells, as far along as they've got.
                    CellMeter(state: .plenty, cells: Int((min(max(hero.fraction, 0), 1) * 5).rounded()), height: 5)
                }
            }
            if card.needsInput, let question {
                Text(question).font(.caption2).foregroundStyle(.white).lineLimit(2).fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 5) {
                RunMarkView(RunMark.of(card.glyph), color: p.run(hue), size: 9)
                Text(card.page?.status.key ?? card.stateText).font(.caption2.weight(.medium)).foregroundStyle(hue == .neutral ? p.muted : p.run(hue)).lineLimit(1)
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.system(size: 9, weight: .bold)).foregroundStyle(p.muted2)
            }
        }
        .padding(.vertical, 7).padding(.horizontal, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(card.needsInput ? p.rose.opacity(0.16) : Color.white.opacity(card.live ? 0.10 : 0.05)))
        .accessibilityElement(children: .combine)
    }
}

/// A run's own page on the Watch, as a short Briefing: its status (or the question), the percent
/// and when it's done, the task map, the limit, then the open tasks.
public struct WatchRunPage: View {
    var runs: [RunDigest]
    var id: String
    var now: Date

    public init(runs: [RunDigest], id: String, now: Date) { self.runs = runs; self.id = id; self.now = now }

    public var body: some View {
        let presenter = RunsPresenter(now: now, calendar: .current, locale: .current)
        let listed = presenter.page(runs)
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

/// The page's content (the PNG renderer draws it without the scroll view).
public struct WatchRunPageContent: View {
    var card: RunCardModel

    public init(card: RunCardModel) { self.card = card }

    public var body: some View {
        let p = Palette(.dark), c = card, hue = RunHue.of(c.tone, glyph: c.glyph), page = c.page
        let tone = c.tone == .quiet ? p.muted : p.run(hue)
        VStack(alignment: .leading, spacing: 7) {
            Text(c.title).font(.headline).lineLimit(3).fixedSize(horizontal: false, vertical: true)
            if let q = c.question {
                VStack(alignment: .leading, spacing: 3) {
                    Text(q.asker.isEmpty ? RunWords.needsInput : q.asker).font(.caption2.weight(.semibold)).foregroundStyle(p.rose)
                    Text(q.text).font(.footnote).lineLimit(6).fixedSize(horizontal: false, vertical: true)
                    if !q.options.isEmpty {
                        Text("Offered: " + q.options.joined(separator: " · ")).font(.caption2).foregroundStyle(.secondary)
                    }
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(p.rose.opacity(0.16)))
            } else if let status = page?.status {
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    if c.live { Circle().fill(tone).frame(width: 6, height: 6) } else { RunMarkView(RunMark.of(c.glyph), color: tone, size: 9) }
                    (Text(status.key).fontWeight(.semibold).foregroundStyle(tone) + Text(status.detail.map { " · " + $0 } ?? "").foregroundStyle(.secondary))
                        .font(.caption2).lineLimit(3)
                }
            }
            if let hero = c.hero {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(hero.number + (hero.unit == "%" ? "%" : "")).font(.title2.weight(.semibold).monospacedDigit())
                    if hero.unit != "%" { Text(hero.unit).font(.footnote.weight(.semibold).monospacedDigit()).foregroundStyle(.secondary) }
                    if let done = page?.facts.first(where: { $0.label == "Done" || $0.label == "Took" }) {
                        Text((done.label == "Done" ? "done " : "") + done.value).font(.caption2.monospacedDigit()).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
            }
            if c.live {
                if !c.segments.isEmpty {
                    RunTaskMap(blocks: c.segments.map { RunMapBlock(weight: $0.weight, fill: $0.fill, hue: $0.failed ? .failed : RunHue.of($0.tone), critical: $0.critical) },
                               height: 6, gap: 1.5)
                } else if let bar = c.bar {
                    RunProgressBar(done: bar.done, inFlight: bar.inFlight, height: 5)
                }
            }
            if let limit = page?.limit {
                Label("Pauses \(limit.pause) · resumes \(limit.resume)", systemImage: "pause.fill").font(.caption2.monospacedDigit()).foregroundStyle(p.amber)
            }
            if let page, !page.groups.isEmpty {
                Text("\(page.groupsTitle.uppercased()) · \(page.openCount)").font(.system(size: 10, weight: .bold)).foregroundStyle(.secondary).padding(.top, 2)
                ForEach(page.groups.flatMap(\.rows).prefix(8)) { row in
                    HStack(alignment: .firstTextBaseline, spacing: 5) {
                        RunMarkView(RunMark.of(row.glyph), color: row.glyph == .done ? p.muted : p.run(RunHue.of(row.tone, glyph: row.glyph)), size: 8)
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

// The drawing enums share their case names with the presenter's (the iPhone maps them case by case).
extension RunMark {
    static func of(_ g: RunGlyph) -> RunMark { RunMark(rawValue: "\(g)") ?? .running }
}

extension RunHue {
    static func of(_ t: RunTone) -> RunHue { RunHue(rawValue: "\(t)") ?? .quiet }
    /// Rose only for needing you: an alert on anything else (a failure) draws as `failed`.
    static func of(_ t: RunTone, glyph: RunGlyph) -> RunHue { t == .alert && glyph != .needsInput ? .failed : of(t) }
}
