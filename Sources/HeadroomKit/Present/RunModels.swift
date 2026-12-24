import Foundation

// MARK: - Models

/// What a run, row or glyph means, for the renderer to colour: blue for work moving, ink (pearl)
/// for settled and for your turn, amber only for time and limits (quiet, paused at a limit), rose
/// only for a question (`.alert` with a failure glyph is the failure colour instead).
public enum RunTone: Sendable, Hashable {
    case progress, neutral, warn, alert, quiet
}

public enum RunGlyph: Sendable, Hashable {
    case planned, running, stale, needsInput, waiting, parked, stopped, done, partial, failed, skipped
    /// The agent ended its turn: the person moves next.
    case yourTurn
    /// Settled with work open.
    case left
    /// "and N more".
    case more
}

/// One block of a run's task map: a counted leaf, as wide as its share of the run. Drawn in a row,
/// they replace the single bar, so a reader sees closed tasks, part-way tasks and untouched ones.
public struct RunSegment: Sendable, Hashable {
    /// The leaf's share of the run (the widths sum to 1 across a card's segments).
    public var weight: Double
    /// How far along the leaf is, 0…1 (1 when closed done).
    public var fill: Double
    public var tone: RunTone
    /// A must-have: drawn with a tick beneath it.
    public var critical = false
    public var title: String?
    /// The leaf failed: drawn in the failure treatment, never as "needs you" (`tone` is `.alert`
    /// for a failed must-have and for a question alike).
    public var failed = false
}

/// What a run is waiting on a person to answer, shown at the top of its card.
public struct RunQuestionModel: Sendable, Hashable {
    /// "Switch the queries over is asking", or "The agent is asking".
    public var asker: String
    public var text: String
    public var options: [String] = []
}

/// A finished run's receipt: how long, how much, how it went, and where the time went.
public struct RunReceiptModel: Sendable, Hashable {
    /// "1h 23m": time worked, which is what a run's time means on every surface but its page.
    public var duration: String
    /// "128h": first event to last, which the run page shows beside where the time went.
    public var open: String?
    /// "296K"
    public var tokens: String
    /// "about $4.10", when the models are priced.
    public var cost: String?
    /// "4 of 5", and "tasks · 1 optional failed".
    public var tasks: String
    public var tasksNote: String
    /// Working, waiting on you, waiting on a limit, idle: seconds each, for a split bar.
    public var time: TaskTimeSplit
    /// "Plan grew by 2 tasks after it started · 1 retry".
    public var footnote: String?
}

extension TaskTimeSplit {
    /// Where the time went, in words, long and short: only the parts worth a mark. Working is quiet, since a finished run
    /// isn't progress.
    public var parts: [(word: String, said: String, seconds: Double, tone: RunTone)] {
        let all: [(String, String, Double, RunTone)] = [("Working", "working", working, .neutral), ("On you", "waiting on you", waitingInput, .alert),
                                                        ("Limit", "on a limit", waitingLimit, .warn), ("Idle", "idle", idle, .quiet)]
        return all.filter { $0.2 >= 30 }
    }
}

/// What a person can do with a run from its card. The Mac acts on these; the phone shows none.
public struct RunActionSet: Sendable, Hashable {
    /// Bring the app hosting the session forward (the run knows its host or folder).
    public var openSession: Bool = false
    /// Copy a command that resumes the session in a terminal.
    public var copyResume: Bool = false
    public var hide: Bool = false
    /// Close a run that isn't finished (`run.abandon` on disk).
    public var close: Bool = false
    /// The session's work is open and the person moves next (your turn, left): opening the
    /// session is resuming it, and says so.
    public var resume: Bool = false

    public static let none = RunActionSet()
    public var any: Bool { openSession || copyResume || hide || close }
}

/// One task's line, or a synced run's one line of counts.
public struct RunRowModel: Sendable, Hashable, Identifiable {
    public enum Kind: Sendable, Hashable {
        case task
        /// A run synced without names: its work counted by state, in one line.
        case counts
    }

    public var id: String
    public var kind: Kind = .task
    public var glyph: RunGlyph
    public var tone: RunTone
    /// Levels to indent; a page groups its rows under their parents' names instead, so 0.
    public var depth: Int = 0
    public var title: String
    /// "critical" or "optional".
    public var marker: String?
    /// "2/4": declared steps, or finished/total of the work a synced row stands for.
    public var steps: String?
    public var tokens: String?
    /// The note that matters for the state: the wait note, the failure, the last note.
    public var detail: String?
    public var detailTone: RunTone = .quiet
    /// Doesn't count toward the run (skipped, cancelled, a failed optional, a helper agent).
    public var quiet: Bool = false
    /// The row opened: labelled lines ("Evidence", "Failed because", "Took") shown beneath it.
    /// Nil while closed; empty when there's nothing more to say.
    public var details: [RunDetailLine]?
    /// Has more to show when opened (a full note, evidence, failure, time, agents).
    public var opens: Bool = false
}

/// The card's hero, as Pace has it: a big number with a raised unit and a label under it; on
/// the right a countdown or a duration with its caption.
public struct RunHeroModel: Sendable, Hashable {
    /// "62", or "7" agents.
    public var number: String
    /// "%", or "/9".
    public var unit: String
    /// "5 of 10 tasks · 3 running", "agents finished".
    public var label: String
    /// "~25m" left, "1h 6m" working, "1h 42m" start to finish.
    public var side: String?
    public var sideCaption: String?
    /// The side figure is time left (drawn with the hourglass, as Pace's renewal).
    public var hourglass: Bool = false
    /// How far along, 0…1, for a meter when there's no task map to draw.
    public var fraction: Double = 0

    /// "5 of 10 tasks": the label without "· 3 running", which a page's status line already says.
    public var counts: String { label.components(separatedBy: " · ").filter { !$0.hasSuffix(" running") }.joined(separator: " · ") }
}

/// Under the meter: the state badge with a figure on its right, then a plain sentence and a
/// quieter one, as Pace's verdict.
public struct RunVerdictModel: Sendable, Hashable {
    /// "Working on Rewrite the routes and 2 more."
    public var primary: String?
    /// "Must-haves 2 of 3 · done around 2:40–3:00 PM at this rate."
    public var secondary: String?
}

/// A labelled line in an opened row.
public struct RunDetailLine: Sendable, Hashable {
    public var label: String
    public var value: String
}

public struct RunCardModel: Sendable, Hashable, Identifiable {
    public var id: String
    public var title: String
    /// Project, harness, when it started (when titles clash) and how long ago it moved.
    public var subtitle: String
    public var stateText: String
    public var glyph: RunGlyph
    public var tone: RunTone
    /// Not finished. Finished runs of the last day draw quieter.
    public var live: Bool
    /// The agent declared a plan: percent and bar. Otherwise agent counts.
    public var declared: Bool
    public var needsInput = false
    /// The harness's provider, for the card's brand wash.
    public var provider: Provider?
    /// Done, in flight and not started, for the three-part bar (declared runs only).
    public var bar: TaskProgress?
    /// "42%" for a declared run, "7 of 9 agents finished" for an observed one.
    public var headline: String
    public var warning: String?
    /// The counts line of a run synced without names. Named tasks are in `page`'s groups.
    public var rows: [RunRowModel] = []
    /// The task map that replaces `bar` when there are counted leaves to draw.
    public var segments: [RunSegment] = []
    /// "5 of 11 tasks · 3 running", beside the percent.
    public var counts: String?
    /// What it's asking, while it needs you.
    public var question: RunQuestionModel?
    /// Finished runs only.
    public var receipt: RunReceiptModel?
    public var actions = RunActionSet.none
    /// The hero and verdict, for surfaces drawn in the Pace card's grammar.
    public var hero: RunHeroModel?
    public var verdict: RunVerdictModel?
    /// The rows' header: "Tasks", "Steps" for a session's own plan, "Agents" with nothing declared.
    public var rowsTitle = "Tasks"
    /// The run's own page: status line, facts, limit, grouped tasks and lanes.
    public var page: RunPageModel?
    /// The Mac a run synced from, on another Mac's Runs tab; nil for a run of this Mac's own.
    public var mac: String?
    /// Who moves next: the list's sections and the lead card follow it.
    public var phase = RunPhase.working
    /// The list's two-line row.
    public var line = RunLineModel(key: "")
    /// Seconds worked (the time open when the run has no split).
    public var worked: Double = 0
    /// What the run cost at API rates, in dollars, when priced.
    public var cost: Double?
    /// The headline percent, for a run with a plan.
    public var percent: Int?
    /// When it last moved; for a settled run, when it settled.
    public var updatedAt = Date.distantPast
    /// The lead card's badge and lines, for a run that isn't settled.
    public var lead: RunLeadModel?
}

/// The Runs tab: live runs first (who moves next, then most pressing), then the ones that settled
/// in the last day. The Mac draws `leadID`'s card opened in place, or `receipt` with nothing live,
/// and the settled runs by `days`; the phone lists `live` and `recent`.
public struct RunsPageModel: Sendable, Hashable {
    public var live: [RunCardModel] = []
    public var recent: [RunCardModel] = []
    /// The live run opened in place: the first of `live`.
    public var leadID: String?
    /// With nothing live, today's receipt.
    public var receipt: RunDayReceipt?
    /// Settled runs under Today and Yesterday, each with its total.
    public var days: [RunDaySection] = []
    /// Finished runs of the last day past the ones shown.
    public var moreRecent = 0
    /// Every finished run of the last day is listed ("+ N more" was opened).
    public var allRecent = false

    public init() {}

    public var isEmpty: Bool { live.isEmpty && recent.isEmpty }

    public static let emptyTitle = "No runs yet"
    public static let emptyBody = "Runs show up here while an agent works through a plan or spawns subagents. Connect Claude Code or Codex to see their questions, progress and a receipt for each run."
    public static let emptyAction = "Connect your agents"
}

/// The menu bar's run indicator: the most pressing live run's progress, and whether any needs you.
public struct RunsMenuBarModel: Sendable, Hashable {
    public var fraction: Double
    /// "42%", or "7/9" agents for a run with nothing declared.
    public var text: String
    public var needsInput: Bool
    public var spoken: String
    /// Live runs in all, so "46% · 3" can say the figure is one of several.
    public var liveCount: Int = 1
    /// Runs waiting on you ("2 need you").
    public var needsInputCount: Int = 0
    /// The run shown has gone quiet: show that instead of a stale percent.
    public var quiet: Bool = false
}

// MARK: - The run's own page

/// The run's state in one line: a short key in the state's colour, and what it's about.
public struct RunStatusModel: Sendable, Hashable {
    /// "3 running", "Quiet 18m", "Waiting on you", "Paused at the limit", "Done".
    public var key: String
    /// "Refunds, Receipts, Cover checkout end to end", "on Rebuild the search index".
    public var detail: String?
}

/// The run will pause at its provider's 5-hour limit before it finishes.
public struct RunLimitModel: Sendable, Hashable {
    /// "10:30 AM"
    public var pause: String
    /// "11:20 AM"
    public var resume: String
    /// "~11:45 AM"
    public var finish: String?
    /// The full forecast, for a tooltip.
    public var note: String?

    /// What a run's line says of it to a reader who can't see it.
    public var spoken: String { "pauses \(pause) at the 5-hour limit" }
}

/// A label and its figure on the run page: "Done" "~11:45 AM", "Must-haves" "2 of 3".
public struct RunFactModel: Sendable, Hashable {
    public var label: String
    public var value: String
    /// Drawn with the must-have diamond.
    public var mustHave: Bool = false

    /// The words around the figure in a sentence: "Done ~11:45 AM", "44m working", "598K tokens".
    public var around: (before: String, after: String) {
        (label == "Done" ? "Done " : "", ["Working", "Tokens"].contains(label) ? " " + label.lowercased() : "")
    }
}

/// Open tasks under the parent they belong to ("Port the checkout endpoints › Rewrite the routes").
public struct RunGroupModel: Sendable, Hashable, Identifiable {
    public var id: String
    /// Nil for top-level tasks.
    public var title: String?
    public var rows: [RunRowModel]
}

/// The run as a time chart: a lane per open task (and one for the finished ones), bars where
/// work happened, outlines where it's forecast, the limit's pause as a band.
public struct RunLanesModel: Sendable, Hashable {
    public enum BarKind: Sendable, Hashable {
        /// Finished work.
        case done
        /// Work under way, up to now.
        case running
        /// Waiting on you.
        case asking
        /// Running but quiet, or waiting on something.
        case held
        case failed
        /// Forecast: what's left of work under way.
        case forecast
        /// Not started; drawn where the forecast leaves room for it.
        case planned
    }

    public struct Bar: Sendable, Hashable {
        public var kind: BarKind
        /// Fractions 0…1 of the chart's width.
        public var start: Double
        public var end: Double
        public init(kind: BarKind, start: Double, end: Double) { self.kind = kind; self.start = start; self.end = end }
    }

    public struct Lane: Sendable, Hashable, Identifiable {
        public var id: String
        public var title: String
        /// "1/3 · 2 agents", "optional": what the task is, beside its title.
        public var meta: String?
        /// Where it stands, on the right: "~10:14", "Asks you · 4m", "Quiet 18m", "Back 10:48", "Not started", "1 failed".
        public var status: String?
        /// The status's colour; `.neutral` reads as a plain figure.
        public var statusTone: RunTone = .neutral
        public var tone: RunTone
        public var glyph: RunGlyph
        public var mustHave: Bool = false
        public var bars: [Bar]

        /// The lane that holds every finished task.
        public var isFinished: Bool { id == "~done" }
    }

    public struct Tick: Sendable, Hashable {
        /// `start`: when the run began, at the left edge. `limit`: the pause's two edges.
        public enum Kind: Sendable, Hashable { case plain, start, now, limit, finish }
        public var label: String
        public var at: Double
        public var kind: Kind = .plain
    }

    public var lanes: [Lane]
    /// Where now sits, 0…1.
    public var now: Double
    /// The limit's pause, as fractions; it may hold now, when the run is paused already.
    public var pause: ClosedRange<Double>?
    /// The forecast finish, when there is one past now.
    public var finish: Double?
    public var ticks: [Tick]
    /// Open lanes past the ones drawn.
    public var moreLanes: Int

    /// "+ 3 more tasks in the list below", when some aren't drawn.
    public var moreText: String? { moreLanes > 0 ? "+ \(RunWords.count(moreLanes, "more task")) in the list below" : nil }

    /// The ticks whose labels fit on an axis `width` wide, each with its left edge: now, then the limit, the finish, the
    /// start and the hours. `label` lays one out and says how wide it is.
    public func axis<Label>(_ width: Double, label: (Tick) -> (Label, width: Double)) -> [(tick: Tick, label: Label, x: Double, width: Double)] {
        var taken: [ClosedRange<Double>] = [], said: Set<String> = []
        return [Tick.Kind.now, .limit, .finish, .start, .plain].flatMap { kind in ticks.filter { $0.kind == kind } }.compactMap { tick in
            // An hour that would repeat a label already on the axis (a span of days) says nothing new.
            if tick.kind == .plain, said.contains(tick.label) { return nil }
            let (label, w) = label(tick), at = tick.at.unit * width, room: Double = tick.kind == .now ? 4 : 3
            // Centred on its line; an important one slides to either side of it before giving way.
            let tries = tick.kind == .start ? [0] : [at - w / 2] + ([.limit, .finish].contains(tick.kind) ? [at - 1, at - w + 1] : [])
            guard let x = tries.map({ min(max($0, 0), width - w) }).first(where: { x in !taken.contains { $0.overlaps((x - 3)...(x + w + 3)) } })
            else { return nil }
            taken.append((x - room)...(x + w + room))
            said.insert(tick.label)
            return (tick, label, x, w)
        }
    }

    /// The finished lane marks where each task ended up to this many tasks; past it, the dots blur.
    public static let dotCap = 24

    /// The bars' spans with overlaps joined: where any of them ran.
    public static func merged(_ bars: [Bar]) -> [ClosedRange<Double>] {
        var out: [ClosedRange<Double>] = []
        for b in bars.sorted(by: { $0.start < $1.start }) {
            if let last = out.last, b.start <= last.upperBound + 0.004 {
                out[out.count - 1] = last.lowerBound...max(last.upperBound, b.end)
            } else {
                out.append(b.start...max(b.end, b.start))
            }
        }
        return out
    }
}

/// What a run's own page needs beyond the card: its status line, facts, limit, grouped tasks and lanes.
public struct RunPageModel: Sendable, Hashable {
    public var status: RunStatusModel
    /// A short second line: the question, the pause, what's running.
    public var line: String?
    public var facts: [RunFactModel] = []
    public var limit: RunLimitModel?
    /// Open tasks while live; what didn't finish once finished. The finished ones follow when `showDone`.
    public var groups: [RunGroupModel] = []
    /// "Open tasks" while live, "Didn't finish" once finished.
    public var groupsTitle: String = "Open tasks"
    public var openCount: Int = 0
    public var doneCount: Int = 0
    public var showDone: Bool = false
    /// Open rows past the cap.
    public var moreOpen: Int = 0
    public var lanes: RunLanesModel?
    /// The finished tasks can be listed (`showDone`). A synced run carries only its open ones, so
    /// it says how many finished without a way to show them.
    public var listsDone: Bool = true
}

// MARK: - The list

/// Where a run stands, by who moves next. The list's sections and the lead card's choice follow it.
public enum RunPhase: Int, Sendable, Hashable, Comparable, CaseIterable {
    /// Waiting on a person's answer.
    case asks
    /// The agent ended its turn with work open: the person moves next.
    case yourTurn
    /// The agent has it: running, quiet, at a limit, or waiting on another task.
    case working
    /// Done, failed, left or closed.
    case settled

    public static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
}

/// A run's row: the name (drawn by the renderer, two lines at most), then the state's key in its
/// colour and what's going on; on the right a figure over a time.
public struct RunLineModel: Sendable, Hashable {
    /// "Asks you", "Your turn · 14m", "3 running", "Quiet 18m", "Done", "Left at 95%".
    public var key: String
    public var keyTone: RunTone = .neutral
    /// "2 open · must-haves done", "Refund webhooks, Receipts", "12 tasks · 1h 26m working".
    public var detail: String?
    /// "62%", "7/9" while live; the cost once settled.
    public var figure: String?
    /// "~1h 50m" left, "44m" worked, or the clock time a settled run settled at.
    public var time: String?
}

/// What the lead card adds to a run's card: a badge with how long it's been, what's left (with
/// work that's yours marked) or what it's doing, and a note when it's paused at a limit.
public struct RunLeadModel: Sendable, Hashable {
    /// "Asks you", "Your turn", "3 running", "Quiet 18m", "Paused at the limit".
    public var badge: String
    public var tone: RunTone
    /// "6m ago", "8m · worked 24m this turn".
    public var since: String?
    /// "What's left" for your turn (yours first), the open tasks under way while working.
    public var rows: [RunRowModel] = []
    /// "What's left · 3", "Doing".
    public var rowsTitle: String?
    /// "Working on Rewrite the routes and 2 more.", or the limit: "Paused at the limit · back 3:30 PM".
    public var note: String?
    public var noteTone: RunTone = .quiet
}

/// The settled runs of one calendar day, with a total that covers every one of them (the ones
/// past the cap and the short sessions too), so the header and the rows always agree.
public struct RunDaySection: Sendable, Hashable, Identifiable {
    public var id: String
    /// "Today", "Yesterday".
    public var title: String
    /// "4 runs · 7h 36m · $45.53": every settled run of the day on the tab.
    public var summary: String
    public var cards: [RunCardModel]
    /// Rows past the ones listed ("+ 2 more").
    public var more: Int = 0
    /// Sessions too small to list one by one, folded into `shortLine`.
    public var short: [RunCardModel] = []
    /// "3 short sessions · 12m · $2.19".
    public var shortLine: String?
    public var runs: Int
    public var worked: Double
    public var cost: Double?
    public var outcomes: RunOutcomes
}

/// With nothing live, the lead card is the day's receipt: what it cost, how long the agents
/// worked, and how the runs ended.
public struct RunDayReceipt: Sendable, Hashable {
    /// "Nothing running · today so far".
    public var title: String
    /// "$45.53", when any run is priced.
    public var cost: String?
    /// "API value across 4 runs", or "4 runs" when nothing is priced.
    public var costCaption: String
    /// "7h 36m"
    public var worked: String
    public var workedCaption: String
    /// "3 done · 1 left at 95%".
    public var outcomes: String
    /// A block per run, as wide as its share of the day's work.
    public var segments: [RunSegment]
}

/// How settled runs ended, and what they cost together.
public struct RunOutcomes: Sendable, Hashable {
    public var done = 0, failed = 0, left = 0, closed = 0
    /// The left run's percent, when exactly one was left.
    public var leftAt: Int?
    /// Summed costs in dollars, when any run is priced.
    public var cost: Double?

    public init(_ cards: [RunCardModel]) {
        for c in cards { add(glyph: c.glyph, percent: c.percent, cost: c.cost) }
    }

    init(_ runs: [RunView]) {
        for v in runs { add(glyph: v.look.0, percent: v.percent, cost: v.cost) }
    }

    private mutating func add(glyph: RunGlyph, percent: Int?, cost: Double?) {
        switch glyph {
        case .failed, .partial: failed += 1
        case .skipped: closed += 1
        case .left, .stopped, .yourTurn: left += 1; leftAt = left == 1 ? percent : nil
        default: done += 1
        }
        if let cost { self.cost = (self.cost ?? 0) + cost }
    }

    /// "3 done", "1 with failures", "1 left at 95%", "1 closed".
    public var words: [String] {
        [done > 0 ? "\(done) done" : nil, failed > 0 ? "\(failed) with failures" : nil,
         left > 0 ? (left == 1 ? "1 " + RunWords.left(at: leftAt).lowercased() : "\(left) left") : nil,
         closed > 0 ? "\(closed) closed" : nil].compactMap { $0 }
    }
}
