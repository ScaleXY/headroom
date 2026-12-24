import Foundation

/// Turns runs into cards with every word resolved, for the Mac popover, the iPhone and the Watch:
/// this Mac's own as it folded them, and the ones other Macs sync. `RunView` words each run.
public struct RunsPresenter: Sendable {
    public var now: Date
    public var calendar: Calendar
    public var locale: Locale
    /// Prices this Mac's runs; nil leaves the cost out.
    public var pricing: PricingEngine?

    /// A synced row's depth, 0 to this; deeper work is rolled into its ancestor.
    public static let maxDepth = 2
    /// Rows and models a run syncs, and how long a title may be: it's a label, anything longer is cut.
    public static let syncedRows = 30
    static let maxModels = 8, maxTitle = 120
    /// Settled runs stay on the tab this long.
    public static let recentWindow: TimeInterval = 86400
    public static let recentCap = 4
    /// Settled runs listed once "+ N more" is opened.
    public static let recentExpandedCap = 24
    /// Past this many counted leaves the map would be hairlines: the three-part bar stands in.
    public static let maxSegments = 48
    /// Work under this makes a settled session that only mirrored its harness's plan, with no
    /// agents, too small to list on its own (the alerts' test for a run worth watching).
    public static let shortWork: TimeInterval = 15 * 60
    /// A turn that ended after this much work says so; a shorter one, or a session that simply
    /// ended, doesn't.
    public static let turnAlertWork: TimeInterval = 10 * 60

    public init(now: Date, calendar: Calendar = Display.calendar, locale: Locale = Display.locale, pricing: PricingEngine? = nil) {
        self.now = now; self.calendar = calendar; self.locale = locale; self.pricing = pricing
    }

    /// "2:10 PM", "2 PM" and "18m" since: times as every run surface writes them.
    func clock(_ d: Date) -> String { TimeFormat.clock(d, calendar: calendar, locale: locale) }
    func shortClock(_ d: Date) -> String { TimeFormat.shortClock(d, calendar: calendar, locale: locale) }
    func since(_ d: Date) -> String { TimeFormat.compact(now.timeIntervalSince(d)) }

    /// "<1m", "48m", "1h 12m", "3h", "2d 4h".
    public static func duration(_ seconds: Double) -> String {
        let s = max(0, seconds), minutes = Int((s / 60).rounded()), hours = minutes / 60
        if s < 60 { return "<1m" }
        if minutes < 60 { return "\(minutes)m" }
        if hours < 24 { return minutes % 60 == 0 ? "\(hours)h" : "\(hours)h \(minutes % 60)m" }
        return hours % 24 == 0 ? "\(hours / 24)d" : "\(hours / 24)d \(hours % 24)h"
    }

    /// Finished, closed or left: it sits with the finished runs and shows a receipt.
    public static func isFinished(_ r: TaskRun) -> Bool { r.isSettled }

    /// A run the agent planned (or that spawned agents) always is; a session's own plan list only
    /// once it has had a quarter of an hour of work.
    public static func worthWatching(_ r: TaskRun) -> Bool {
        !r.mirrored || r.time.working >= shortWork || r.nodes.contains { $0.attempts.count > 0 }
    }

    /// The key of an opened row in `page(_:expanded:opened:allRecent:)`'s `opened`.
    public static func rowKey(run: String, row: String) -> String { run + "\u{1F}" + row }

    // MARK: One run

    /// `showDone` lists the finished tasks on its page too, `sayStart` adds when it started to the
    /// title, and `opened` holds rows showing their details (`rowKey`).
    public func card(_ r: TaskRun, expanded showDone: Bool = false, sayStart: Bool = false, opened: Set<String> = []) -> RunCardModel {
        RunView(self, r).card(showDone: showDone, sayStart: sayStart, opened: opened)
    }

    /// The same card for a synced run. Without names the title is what ran it and the rows are one
    /// line of counts; notes, failure reasons and evidence never sync, so rows say only their
    /// state's plain words.
    public func card(_ d: RunDigest, sayStart: Bool = false) -> RunCardModel { RunView(self, d).card(sayStart: sayStart) }

    /// The run page's parts.
    public func pageModel(_ r: TaskRun, showDone: Bool = false, opened: Set<String> = []) -> RunPageModel {
        RunView(self, r).page(showDone: showDone, opened: opened)
    }

    public func lanes(_ r: TaskRun) -> RunLanesModel? { RunView(self, r).lanes }
    public func stateText(_ r: TaskRun) -> String { RunView(self, r).stateText }
    public func stateText(_ d: RunDigest) -> String { RunView(self, d).stateText }
    public func displayTitle(_ r: TaskRun) -> String { RunView(self, r).title }

    /// The run's name where nothing sits under it (a dialog, an alert, Recent runs): its title,
    /// else what ran it and where ("Claude Code run · acme/storefront").
    public func label(_ r: TaskRun) -> String {
        r.bestTitle ?? ([RunView.untitled(r.harness)] + RunView.place(repo: r.repo, project: r.project, branch: nil)).joined(separator: " · ")
    }

    /// "42%" for a declared run, "7/9" agents otherwise: the compact figure for the watch and
    /// the Live Activity.
    public func shortFigure(_ d: RunDigest) -> String { RunView(self, d).figure }

    /// The line under a compact title: the Mac it runs on.
    public func source(_ d: RunDigest) -> String { d.mac }

    /// The indicator for the most pressing run that's running or waiting; nil when none is.
    public func menuBar(_ runs: [TaskRun]) -> RunsMenuBarModel? {
        let live = runs.filter { ($0.state == .running || $0.state == .waiting) && !$0.hidden && !$0.abandoned && $0.isActive(now: now) }
        guard let r = live.first else { return nil }
        let v = RunView(self, r), asking = live.filter(\.needsInput).count
        let quiet = r.state == .running && r.stale, quietFor = since(r.updatedAt)
        let figure = v.percent.map { "\($0)% done." } ?? "\(v.counts.finished) of \(v.counts.total) agents finished."
        var spoken = "\(v.title): " + (quiet ? RunWords.quiet(quietFor) + "." : figure)
        if live.count > 1 { spoken += " " + RunWords.spokenLive(live.count) }
        if asking > 0 { spoken += " " + RunWords.spokenNeedInput(asking) }
        return RunsMenuBarModel(fraction: v.fraction, text: asking > 1 ? RunWords.needYou(asking) : quiet ? RunWords.quietShort(quietFor) : v.figure,
                                needsInput: asking > 0, spoken: spoken, liveCount: live.count, needsInputCount: asking, quiet: quiet && asking < 2)
    }

    // MARK: The list

    /// This Mac's `runs` and the `remote` ones its other Macs synced, as one page. Live runs are
    /// ordered by who moves next, then most pressing, across both, with the runs of a Mac gone
    /// quiet after every run still heard from; settled runs are newest first across both and share
    /// the days and their totals. Hidden runs never show, and a run of this Mac's waiting on you
    /// stays however long it has waited; everything else drops out after a day. `expanded` holds
    /// runs listing their finished tasks, `opened` rows showing their details (`rowKey`), and
    /// `allRecent` lists every settled run of the last day.
    public func page(_ runs: [TaskRun], remote: [RunDigest] = [], expanded: Set<String> = [], opened: Set<String> = [],
                     allRecent: Bool = false) -> RunsPageModel {
        let mine = runs.filter { !$0.hidden && (isRecent($0.updatedAt) || (!$0.isSettled && $0.needsInput)) }.map { RunView(self, $0) }
        let all = mine + remote.filter { isRecent($0.updatedAt) }.map { RunView(self, $0) }
        let live = all.filter { $0.phase != .settled }.sorted { a, b in
            if a.away != b.away { return b.away }
            return (a.phase, a.r.attention, b.r.updatedAt, a.r.id) < (b.phase, b.r.attention, a.r.updatedAt, b.r.id)
        }
        let settled = newest(all.filter { $0.phase == .settled }), today = calendar.startOfDay(for: now)
        let days = [("today", RunWords.today, settled.filter { $0.r.updatedAt >= today }),
                    ("yesterday", RunWords.yesterday, settled.filter { $0.r.updatedAt < today })]
            .filter { !$0.2.isEmpty }
            .map { id, title, all in
                (id: id, title: title, all: all, short: all.filter(\.short),
                 long: all.filter { !$0.short }.prefix(allRecent ? Self.recentExpandedCap : Self.recentCap))
            }
        let cards = make(live + days.flatMap { $0.long + $0.short }, expanded: expanded, opened: opened)

        var page = RunsPageModel()
        page.live = live.map(cards)
        page.leadID = page.live.first?.id
        page.days = days.map { d in
            let outcomes = RunOutcomes(d.all), worked = d.all.reduce(0) { $0 + $1.worked }
            return RunDaySection(id: d.id, title: d.title, summary: total(RunWords.runs(d.all.count), worked: worked, cost: outcomes.cost),
                                 cards: d.long.map(cards), more: d.all.count - d.short.count - d.long.count, short: d.short.map(cards),
                                 shortLine: d.short.isEmpty ? nil
                                     : total(RunWords.shortSessions(d.short.count), worked: d.short.reduce(0) { $0 + $1.worked },
                                                                          cost: RunOutcomes(d.short).cost),
                                 runs: d.all.count, worked: worked, cost: outcomes.cost, outcomes: outcomes)
        }
        page.recent = page.days.flatMap(\.cards)
        page.moreRecent = settled.count - page.recent.count
        page.allRecent = allRecent && settled.count - days.reduce(0) { $0 + $1.short.count } > Self.recentCap
        if live.isEmpty, let day = days.first, day.id == "today" { page.receipt = receipt(page.days[0], runs: day.all) }
        return page
    }

    /// Synced runs as the phone and the Watch show them: live ones in the order given (most
    /// pressing first), then the last day's settled ones, newest first. A run whose Mac went quiet
    /// stays with the live ones, marked as last seen.
    public func page(_ digests: [RunDigest]) -> RunsPageModel {
        let shown = digests.filter { isRecent($0.updatedAt) }.map { RunView(self, $0) }
        let live = shown.filter { !$0.r.isSettled }, settled = newest(shown.filter(\.r.isSettled)), recent = settled.prefix(Self.recentCap)
        let cards = make(live + recent)
        var page = RunsPageModel()
        page.live = live.map(cards); page.recent = recent.map(cards); page.moreRecent = settled.count - recent.count
        return page
    }

    private func isRecent(_ d: Date) -> Bool { now.timeIntervalSince(d) < Self.recentWindow }
    private func newest(_ runs: [RunView]) -> [RunView] { runs.sorted { ($0.r.updatedAt, $1.r.id) > ($1.r.updatedAt, $0.r.id) } }

    /// Builds the cards of `listed`: runs with the same name say when they started.
    private func make(_ listed: [RunView], expanded: Set<String> = [], opened: Set<String> = []) -> (RunView) -> RunCardModel {
        let names = Dictionary(listed.map { ($0.title, 1) }, uniquingKeysWith: +)
        return { v in v.card(showDone: expanded.contains(v.r.id), sayStart: names[v.title, default: 0] > 1, opened: opened) }
    }

    /// "4 runs · 7h 36m · $45.53".
    private func total(_ what: String, worked: Double, cost: Double?) -> String {
        dotted(what, Self.duration(worked), cost.map { NumberFormat.dollars($0, style: .precise) }) ?? what
    }

    private func receipt(_ s: RunDaySection, runs: [RunView]) -> RunDayReceipt {
        let total = max(s.worked, 1)
        // Oldest first, as the day went.
        let blocks = runs.prefix(Self.maxSegments).reversed().map { v in
            RunSegment(weight: max(v.worked, 1) / total, fill: 1, tone: [.left, .skipped].contains(v.look.0) ? .quiet : .neutral,
                       failed: [.failed, .partial].contains(v.look.0))
        }
        return RunDayReceipt(title: RunWords.nothingRunning, cost: s.cost.map { NumberFormat.dollars($0, style: .precise) },
                             costCaption: (s.cost == nil ? "" : "API value across ") + RunWords.runs(s.runs), worked: Self.duration(s.worked),
                             workedCaption: "of agent work", outcomes: s.outcomes.words.joined(separator: " · "), segments: blocks)
    }

    // MARK: Cost

    /// Share of fresh tokens (`TaskRun.tokens` leaves cache reads out) taken as output when only
    /// the total per model is known; the rest is priced as input. Hence "about".
    static let outputShare = 0.15

    /// The run's tokens at API rates; nil when none of its models has a rate.
    public static func cost(_ tokensByModel: [String: Int64], pricing: PricingEngine) -> Cost? {
        let priced = tokensByModel.filter { $0.value > 0 && pricing.isPriced(model: $0.key) }
        guard !priced.isEmpty else { return nil }
        return priced.reduce(.zero) { sum, m in
            let output = Int64((Double(m.value) * outputShare).rounded())
            return sum + pricing.price(tokens: TokenCounts(newInput: m.value - output, output: output), model: m.key)
        }
    }

    /// Open needs the session's app or folder; a resume command needs Claude Code or Codex and a
    /// session id; anything can be hidden; a run that isn't finished or closed can be closed (a
    /// left one too). Your turn and left runs call opening the session resuming it.
    public static func actions(_ r: TaskRun) -> RunActionSet {
        let resumable = ["claude-code", "claude", "codex"].contains((r.harness ?? "").lowercased()) && UUID(uuidString: r.id) != nil
        return RunActionSet(openSession: !(r.host ?? "").isEmpty || !(r.cwd ?? "").isEmpty, copyResume: resumable, hide: true,
                            close: !r.state.isTerminal && !r.abandoned, resume: r.state == .stopped && !r.abandoned)
    }
}
