import Foundation

/// Presentation models: everything a card draws, already formatted. Built by `Presenter`
/// from live state or by `DemoScenarios` from fixtures, so every UI state is reachable.

public struct Freshness {
    public enum Status { case fresh, stale, error }
    public var text: String
    public var status: Status
    /// Hover text (the fault reason when red).
    public var tooltip: String?
}

/// The 5-hour session in words: where it stands and where it's heading. From the warning level up it's the card's
/// banner; the detailed panel adds the forecast, and its own five cells and graph (Settings → Pace card).
@dynamicMemberLookup
public struct SessionModuleModel {
    /// The numbers: `level`, `used`, `outlook`…
    var session: SessionForecast
    public var subtitle: String
    public var countdown: String
    public var caption: String
    public var forecast: String
    public var startLabel: String?
    public var endLabel: String?
    /// The slim timeline stands in when both are off.
    public var meter: MeterModel? = nil
    public var glide: GlideModel? = nil

    public subscript<T>(dynamicMember fact: KeyPath<SessionForecast, T>) -> T { session[keyPath: fact] }
}

public struct HeroModel {
    public var percentLeft: Int
    /// "left this week", "left this week · all models" or "Fable left this week", and its shorter forms, best first,
    /// each as one or two lines. The reservoir draws the first that fits, so a name is never cut short with an ellipsis.
    public var captions: [[String]]
    /// The model whose own limit this is ("Fable"); nil for the week or month.
    public var scope: String?
    public var renewCaption: String
    /// The reservoir's renewal tag: "3 days", "20 hours", "45 min". Nil when the renewal is unknown (no tag).
    public var renewIn: String?
    /// The tag's second line: "Fri 2 PM", "tomorrow 6 AM", "today 4 PM".
    public var renewAt: String?
    /// "54% of this week's allowance left · renews Fri 2:00 PM"
    public var tooltip: String?

    public var label: String { captions[0].joined(separator: " ") }
}

public struct MeterModel {
    public var state: PacingState
    public var cells: Int
    /// Even-pace caret position along the track (τ), nil to hide.
    public var caret: Double?
    /// 1 normally, 0.5 for faults, 0.4 when blocked.
    public var opacity = 1.0

    public init(state: PacingState, cells: Int, caret: Double? = nil, opacity: Double = 1) {
        (self.state, self.cells, self.caret, self.opacity) = (state, cells, caret, opacity)
    }
}

public struct GlideModel {
    public struct Point {
        public var t: Double
        public var used: Double
        /// Starts again after a reset: the line steps straight up to here instead of joining the last point.
        public var refill = false
    }
    public struct End {
        public var t: Double
        public var remaining: Double
    }
    /// Window length in hours (168 for a week).
    public var hours: Double
    /// Local window start, for day boundaries and labels.
    public var windowStart: Date
    public var nowT: Double
    /// Used fraction history (t in hours since start). Gaps longer than 2 h are drawn dotted.
    public var points: [Point]
    /// Projection end: hour and remaining fraction there.
    public var projectionEnd: End
    /// When the projection runs out before renewal.
    public var runsOut = false
    public var endLabel: String?
    public var state: PacingState
    /// Override line color (history view uses the brand color).
    public var brandLine: Provider? = nil
    /// Where the even-pace diagonal starts (it always ends at `hours`); nil hides it.
    public var evenPaceFrom: Double? = 0
    /// Other limits that renew with this one, as thin lines up to now.
    public var ghosts: [Ghost] = []
    /// Limits that renew partway through this window, marked on the axis.
    public var ticks: [Tick] = []
    /// Drawn in the card's ink rather than its state's color (the Limits card, whose reservoir
    /// already carries the color).
    public var neutral = false

    public struct Ghost {
        public var points: [Point]
        /// "Fable 70%".
        public var label: String
    }

    public struct Tick {
        public var t: Double
        /// "FABLE RENEWS 5 PM".
        public var label: String
    }
}

public struct CalloutModel {
    /// `limitOut`: the model in use has used up its limit; other models still work.
    public enum Kind { case limitOut, earlyReset }
    public var kind: Kind
    public var text: String
}

public struct DetailRowModel {
    public enum Icon: Equatable {
        case ring(used: Double, level: SessionLevel)
        case hourglass
        case coin(Provider)
    }
    public var icon: Icon
    public var label: String
    public var value: String
    public var suffix: String?
    public var highlight: Bool = false
    public var tooltip: String? = nil
}

/// One live agent run's share (0…1) of what its provider is spending right now.
public struct RunSpend: Sendable {
    public var title: String
    public var share: Double

    public init(title: String, share: Double) {
        self.title = title
        self.share = share
    }
}

/// "What's spending it": the 5-hour window's current spend as a split bar, each live run by name
/// and then the rest. Shown only while a run spends the provider.
public struct SpendSplitModel {
    public struct Slice {
        public var label: String
        /// 0…1; the slices add up to 1.
        public var share: Double
        /// "62%"; the slices' percents add up to 100.
        public var percent = ""
        /// Everything that isn't a tracked run.
        public var isOther = false
    }
    public let title = "What's spending it"
    public var slices: [Slice]
}

/// One limit that isn't in the lead: a small reservoir of its own, with its name and one line.
public struct SiblingModel: Sendable, Identifiable {
    public enum Kind: Sendable { case session, broad, scoped }
    /// The window's id.
    public var id: String
    public var kind: Kind
    /// "5-hour", "This week", "This month", "Fable".
    public var name: String
    /// "5h", "Week", "Month", "Fable".
    public var shortName: String
    public var percentLeft: Int
    /// The line under the name, best first; the first that fits is drawn.
    public var lines: [String] = []
    /// One more fact, when the tile has the whole row to itself.
    public var note: String?
    /// The model is in use: a small dot by its name.
    public var inUse: Bool = false
    /// Set when the limit itself is getting tight, very tight or out (and matters now).
    public var warning: PacingState?
    /// For a model you're not using: the number, muted, and nothing more.
    public var quiet: Bool = false
    /// Waits for the week, which is used up.
    public var moot: Bool = false
}

public struct FaultBannerModel {
    public var message: String
    public var detail: String?
}

public struct PaceCardModel {
    public var provider: Provider
    public var plan: String?
    public var freshness: Freshness
    public var sessionModule: SessionModuleModel?
    public var hero: HeroModel?
    public var meter: MeterModel?
    public var glide: GlideModel?
    public var verdict: Verdict?
    public var callout: CalloutModel?
    public var rows: [DetailRowModel] = []
    public var fault: FaultBannerModel?
    /// Settings can hide the week's meter and graph; the models stay for sharing and the menu bar.
    public var showsMeter = true
    public var showsGlide = true
    /// What's spending the 5-hour window, while a live run spends this provider.
    public var spending: SpendSplitModel? = nil
    /// The lane under the week glide: 5-hour sessions, or each day's use without a 5-hour window.
    /// Nil when Settings hides it or there's no glide.
    public var lane: LimitsLaneModel? = nil
    /// The keys row above the chart (empty without a glide).
    public var keys: [LimitsKey] = []
    /// Every other limit on the plan, in a fixed order: the 5-hour session, the week, model limits.
    public var siblings: [SiblingModel] = []
    /// "No weekly limit on other models.", on a plan that has none.
    public var gapNote: String? = nil

    /// The session's banner, from the warning level up.
    public var session: SessionModuleModel? { sessionModule.flatMap { $0.level >= .amber ? $0 : nil } }
}

// MARK: - Activity

public enum ActivityRange: Int, CaseIterable { case day, week, month
    public var label: String { ["24H", "7D", "30D"][rawValue] }
}

/// The "Include cached reads" switch: `.all` when on, `.newOnly` when off. Raw values are persisted.
public enum ActivityMode: Int { case all, newOnly
    public var includesCachedReads: Bool { self == .all }
}

public enum BreakdownKind: Int, CaseIterable { case model, project, tokenClass
    public var title: String { ["By model", "By project", "By token class"][rawValue] }
}

public struct ActivityBar {
    public var start: Date
    public var end: Date
    public var tokens: TokenCounts
    public var micros: Int64
}

public struct BreakdownRow {
    public var name: String
    public var micros: Int64
    public var share: Double
}

public struct ActivityCardModel {
    public var provider: Provider
    public var bars: [ActivityBar]
    /// Selected bar index range [lower, upper).
    public var selection: Range<Int>
    public var axisLabels: [(index: Int, text: String)]
    public var spanLabel: String
    public var spanLong: String
    public var totals: TokenCounts
    public var micros: Int64
    public var breakdown: [BreakdownKind: [BreakdownRow]]
    public var footnote: String? = nil
}

extension ActivityCardModel {
    /// Part of the range is selected (not the whole of it): the header shows the span chip with its ×.
    public var isSubRange: Bool { !bars.isEmpty && selection.count < bars.count }
    /// Tokens over the whole range, whatever is selected.
    public var rangeTokens: TokenCounts { bars.reduce(TokenCounts.zero) { $0 + $1.tokens } }
    /// API value over the whole range, whatever is selected.
    public var rangeMicros: Int64 { bars.reduce(Int64(0)) { $0 + $1.micros } }

    /// The tokens the card's header counts: everything, or only new tokens with cached reads off.
    func shownTokens(_ mode: ActivityMode) -> Int64 { mode.includesCachedReads ? totals.total : totals.fresh }
    /// "12.4M tokens", or "310K new tokens".
    public func tokensText(_ mode: ActivityMode) -> String {
        NumberFormat.tokens(shownTokens(mode)) + (mode.includesCachedReads ? " tokens" : " new tokens")
    }

    /// The composition bar and its three-column key, for the selection.
    public func composition(_ mode: ActivityMode) -> [TokenPart] { TokenPart.parts(totals, mode: mode) }
}

/// One class of tokens in an Activity card's composition bar, chart bars and key.
public struct TokenPart: Sendable {
    public enum Kind: Sendable {
        case cachedReads, newInput, cacheWrite, output

        public var label: String {
            switch self {
            case .cachedReads: "Cached reads"
            case .newInput: "New input"
            case .cacheWrite: "Cache write"
            case .output: "Output"
            }
        }

        /// Alpha of the provider tone this class is drawn in (redesign §2 rule 5: 26 / 62 / 100%).
        public var toneStrength: Double {
            switch self {
            case .cachedReads, .cacheWrite: ProviderTone.cachedReads
            case .newInput: ProviderTone.newInput
            case .output: ProviderTone.output
            }
        }
    }

    public var kind: Kind
    public var tokens: Int64
    /// Share of the parts' sum (0 when there are no tokens).
    public var share: Double
    public var label: String { kind.label }

    /// With cached reads: cached reads, new input (cache writes included) and output. Without:
    /// new input, cache write and output. Always three parts, in that order.
    public static func parts(_ t: TokenCounts, mode: ActivityMode) -> [TokenPart] {
        let raw: [(Kind, Int64)] = mode.includesCachedReads
            ? [(.cachedReads, t.cacheRead), (.newInput, t.newInput + t.cacheWrite), (.output, t.output)]
            : [(.newInput, t.newInput), (.cacheWrite, t.cacheWrite), (.output, t.output)]
        let sum = raw.reduce(Int64(0)) { $0 + $1.1 }
        return raw.map { TokenPart(kind: $0.0, tokens: $0.1, share: sum > 0 ? Double($0.1) / Double(sum) : 0) }
    }
}

extension [TokenPart] {
    /// Widths for a composition bar with `room` for its parts: each gets at least 4, taken from the widest.
    public func widths(room: Double) -> [Double] {
        var widths = map { Swift.max(4, $0.share * room) }
        let excess = widths.reduce(0, +) - room
        if excess > 0, let widest = widths.indices.max(by: { widths[$0] < widths[$1] }) { widths[widest] = Swift.max(0, widths[widest] - excess) }
        return widths
    }
}

/// Activity's summary card: the API value of the range across the enabled providers, and the
/// split between them (redesign §5).
public struct ActivitySummaryModel: Equatable, Sendable {
    public struct Slice: Equatable, Sendable {
        public var provider: Provider
        public var micros: Int64
        /// Share of the summary's API value (by tokens when nothing is priced).
        public var share: Double
    }

    /// "API value · last 24 hours" (drawn uppercased).
    public var eyebrow: String
    public var micros: Int64
    /// Every token with cached reads on, new tokens only with it off.
    public var tokens: Int64
    public var includesCachedReads: Bool
    /// Cached reads' share of all tokens, whatever the switch says.
    public var cachedShare: Double
    /// "tokens · 96% cached", or "new tokens" with cached reads off.
    public var tokensCaption: String
    /// One per enabled provider, in the cards' order.
    public var slices: [Slice]

    /// The split and its legend only mean something with two providers.
    public var showsSplit: Bool { slices.count > 1 }

    /// Cells of an `n`-cell split given to the first provider: never all or none while both have a share.
    public func leadingCells(_ n: Int = ActivitySummaryModel.splitCells) -> Int {
        guard let first = slices.first, slices.count > 1 else { return n }
        let k = Int((first.share * Double(n)).rounded())
        let others = slices.dropFirst().contains { $0.share > 0 }
        return first.share > 0 && others ? min(max(k, 1), n - 1) : k
    }

    public static let splitCells = 20
}

// MARK: - Past weeks

public struct WeekColumn {
    public var used: Double
    public var projected: Double? = nil
    public var ranOutHoursEarly: Int? = nil
    public var sessionHits: Int = 0
    public var earlyResets: Int = 0
    public var isCurrent: Bool = false
    public var caption: String

    public var ranOut: Bool { used >= 1 || ranOutHoursEarly != nil }
    /// "NOW" over this week, "−3H" over one that ran out early.
    public var mark: String? { isCurrent ? "NOW" : ranOutHoursEarly.map { "−\($0)H" } }
    /// Lit cells of the week's 8, and how far this week's projection reaches.
    public var cells: Int { ranOut ? 8 : Self.cells(used) }
    public var projectedCells: Int { isCurrent ? max(cells, Self.cells(projected ?? used)) : 0 }
    /// The provider's tone behind the lit cells.
    public var toneStrength: Double { isCurrent ? ProviderTone.pastWeekCurrent : ProviderTone.pastWeek }

    /// Rounded, and at least one for any real use.
    private static func cells(_ used: Double) -> Int { max(Int((min(max(used, 0), 1) * 8).rounded()), used >= 0.03 ? 1 : 0) }
}

public struct PastWeeksModel {
    public var provider: Provider
    public var weeks: [WeekColumn] = []
    /// Index after which a plan change happened, with the new plan's pill.
    public var planChange: (after: Int, pill: String)?
    public var chips: [(color: ChipDot, text: String)] = []
    public var collecting: Bool { weeks.isEmpty }

    /// `amber`: sessions hit the limit; `muted`: a count of nothing to worry about.
    public enum ChipDot { case rose, azure, spark, amber, muted }

    /// "3 of 13 sessions hit".
    public struct SessionsHit: Equatable {
        public var hit: Int
        public var total: Int
        public var text: String { "\(hit) of \(total) sessions hit" }
        public var chip: (color: ChipDot, text: String) { (hit > 0 ? .amber : .muted, text) }
    }
}

public struct FooterModel {
    public var text: String
    public var status: Freshness.Status

    public init(text: String, status: Freshness.Status) {
        self.text = text
        self.status = status
    }
}

// MARK: - Limits chart: the lane under the week and its keys

/// What runs under the week glide on the Limits card, on the same time axis (hours since the
/// window start, like `GlideModel.Point.t`).
public struct LimitsLaneModel: Sendable {
    public enum Kind: Sendable {
        /// One bar per 5-hour session (the account reports a 5-hour window).
        case sessions
        /// One bar per local day: that day's share of the window (no 5-hour window).
        case daily
    }
    public var kind: Kind
    /// Window length in hours (the glide's `hours`).
    public var hours: Double
    /// Finished sessions that overlap the window, clipped to it, oldest first.
    public var sessions: [LaneSession] = []
    /// The 5-hour session running now, clipped to the window.
    public var current: LaneCurrentSession? = nil
    /// One per local day of the window, in order (daily lane).
    public var days: [LaneDay] = []
    /// Used share where a session warns: the dashed amber line, and amber bars from here.
    public var warnAt: Double = 0.75
    /// The share of the window a full-height day used: the busiest one's, with room over an even day.
    public var dayScale: Double { max(days.compactMap(\.used).max() ?? 0, (days.map(\.even).max() ?? 0) * 1.5, 0.01) }

    /// Sessions this window that hit the limit, the running one included.
    public var limitHits: Int { sessions.filter(\.hitLimit).count + (current?.hitLimit == true ? 1 : 0) }
}

/// One finished 5-hour session in the lane: a bar from its start to its reset, as tall as its peak.
public struct LaneSession: Sendable {
    /// Hours since the window start, clipped to the window.
    public var start: Double
    public var end: Double
    /// Peak used share, 0…1.
    public var peak: Double
    public var hitLimit: Bool
    /// "Tue 9 AM – 2 PM · peaked at 84%".
    public var tooltip: String
}

/// The session running now: an outlined track over its 5 hours, filled to now, with a dotted cap
/// where the recent rate takes it by the reset.
public struct LaneCurrentSession: Sendable {
    /// Hours since the window start, clipped to the window.
    public var start: Double
    /// The reset.
    public var end: Double
    /// Used share now, 0…1.
    public var used: Double
    /// Used share at the reset at the recent rate, when known (nil once blocked).
    public var projectedUsed: Double?
    /// When it runs out at the recent rate, if that comes before the reset (hours since the window start).
    public var runsOutAt: Double?
    public var level: SessionLevel
    public var tooltip: String

    public var hitLimit: Bool { level == .blocked }
}

/// One local day in the daily-use lane.
public struct LaneDay: Sendable {
    /// Hours since the window start; the first and last days are cut at the window's edges.
    public var start: Double
    public var end: Double
    /// Share of the window used that day (the drop in what's left across it), 0…1; nil for days still ahead.
    public var used: Double?
    /// An even day's share: the day's hours ÷ the window's hours.
    public var even: Double
    public var isToday = false
    /// Above 1.5× an even day.
    public var isHeavy: Bool { (used ?? 0) > even * 1.5 }
    /// "14%" over the bar, when there's a bar.
    public var label: String? { used.flatMap { $0 >= 0.005 ? $0.percent : nil } }
    /// "Tuesday · 14% of the week (an even day is 14%)"; nil for days still ahead.
    public var tooltip: String?
}

/// One entry in the keys row above the Limits chart. The first is drawn at full strength, the rest dimmed.
public struct LimitsKey: Sendable {
    /// `line`: the lead. `ghost`: another limit's thin line.
    public enum Mark: Sendable { case line, ghost, bar, cross }
    public var mark: Mark
    public var text: String
}
