import HeadroomKit
import SwiftUI
import WidgetKit

/// Which accounts the Accounts widget lists.
public enum AccountsFilter: String, CaseIterable, Sendable {
    case all, claude, codex, gemini

    func admits(_ p: WidgetProvider) -> Bool { self == .all || rawValue == p.id.rawValue }
}

// Home Screen and desktop widgets. watchOS has no system families; it uses `Accessory`.
#if !os(watchOS)

/// The widgets: the three desktop ones the Mac shows, and two more for iPhone and iPad.
public enum HeadroomWidgetKind: String, CaseIterable, Sendable {
    /// The Burn-o-meter: twin dials for the 5-hour session and the week.
    case burn
    /// The Pace card: what's left, the meter, the glide and the verdict.
    case pace
    /// The 5-hour session: a countdown ring and the last day's trail.
    case session
    /// Every account at once (iPhone and iPad).
    case accounts
    /// Tokens and cost over a day, a week or a month (iPhone and iPad).
    case activity

    public var kind: String { "com.scalexy.headroom.widget.\(rawValue)" }
    public var title: String { gallery.title }
    public var summary: String { gallery.summary }

    private var gallery: (title: String, summary: String) {
        switch self {
        case .burn: ("Burn-o-meter", "How fast you're spending, against the rate that lasts to the reset.")
        case .pace: ("Headroom", "What's left this week, where it's heading and when it renews.")
        case .session: ("5-Hour Session", "Time to the 5-hour reset, and how the session is going.")
        case .accounts: ("Accounts", "Every account at a glance, the one that needs watching first.")
        case .activity: ("Activity", "Your tokens and what they would have cost at API prices.")
        }
    }

    public var families: [WidgetFamily] {
        #if os(iOS)
        switch self {
        case .pace: [.systemSmall, .systemMedium, .systemLarge, .systemExtraLarge]
        case .burn, .session: [.systemSmall, .systemMedium, .systemLarge]
        case .accounts, .activity: [.systemMedium, .systemLarge, .systemExtraLarge]
        }
        #else
        switch self {
        case .burn, .pace: [.systemSmall, .systemMedium, .systemLarge]
        case .session: [.systemSmall, .systemMedium]
        case .accounts, .activity: [.systemMedium, .systemLarge]
        }
        #endif
    }
}

/// One widget's content for a family. The extension puts it on `WidgetSurface` with
/// `containerBackground`; the preview renderer composes the two itself.
public struct HeadroomWidgetView: View {
    var kind: HeadroomWidgetKind
    var family: WidgetFamily
    var feed: WidgetFeed?
    var now: Date
    /// The account a configured widget shows (`WidgetProvider.key`); nil for the most urgent.
    var account: String?
    var filter: AccountsFilter
    var includeInactive: Bool
    /// The 5-hour widget's Track button (the iPhone passes its Live Activity intent).
    var trackButton: AnyView?

    public init(kind: HeadroomWidgetKind, family: WidgetFamily, feed: WidgetFeed?, now: Date, account: String? = nil,
                filter: AccountsFilter = .all, includeInactive: Bool = false, trackButton: AnyView? = nil) {
        self.kind = kind; self.family = family; self.feed = feed; self.now = now; self.account = account
        self.filter = filter; self.includeInactive = includeInactive; self.trackButton = trackButton
    }

    public var body: some View {
        Group {
            if let feed, let focus = feed.focus(for: kind, account: account), kind == .accounts || focus.hasReading,
               feed.providers.contains(where: \.hasReading) {
                let ctx = WidgetContext(feed: feed, focus: focus, copy: Copy(now: now), family: family)
                switch kind {
                case .burn: BurnWidget(ctx: ctx)
                case .pace where family == .systemExtraLarge: PaceDashboardWidget(ctx: ctx)
                case .pace: PaceWidget(ctx: ctx)
                case .session: SessionWidget(ctx: ctx, trackButton: trackButton)
                case .activity: ActivityWidget(provider: focus, family: family)
                case .accounts: AccountsWidget(ctx: ctx, filter: filter, includeInactive: includeInactive)
                }
            } else {
                EmptyWidget(family: family, title: feed == nil ? "Open Headroom" : "Waiting for a reading…",
                            detail: feed == nil ? "Your limits show here while it runs in the menu bar." : "Your limits show here as soon as they're read.")
            }
        }
        .padding(family == .systemSmall ? 13 : 15)
    }

    /// The surface for this widget: the focus provider's top-edge light and, when the widget shows a
    /// pacing state, that state's glow from the top-right corner.
    public static func surface(kind: HeadroomWidgetKind, feed: WidgetFeed?, account: String? = nil) -> WidgetSurface {
        let focus = feed?.focus(for: kind, account: account)
        let accent: PacingState? = switch kind {
        case .burn: [focus?.session?.burn.ratio, focus?.week?.burn.ratio].compactMap { $0 }.max().map(BurnGauge.state)
        case .pace: focus?.week?.state
        case .session: focus?.session?.state
        case .accounts, .activity: nil
        }
        return WidgetSurface(provider: focus?.id, accent: accent)
    }
}

extension WidgetFeed {
    /// The provider a one-provider widget shows: whichever needs watching most for what that widget draws.
    public func focus(for kind: HeadroomWidgetKind) -> WidgetProvider? {
        // Activity charts token logs, which Gemini doesn't have.
        let shown = kind == .activity ? providers.filter(\.id.hasActivity) : providers
        func need(_ p: WidgetProvider) -> Double {
            switch kind {
            case .burn:
                let ratio = [p.session.flatMap { $0.isIdle ? nil : $0.burn.ratio }, p.week?.burn.ratio].compactMap { $0 }.max() ?? 0
                return ratio.isFinite ? ratio : 1000
            case .session: return p.session.map { $0.isIdle ? 0 : 1 + Double($0.level.rawValue) * 2 + $0.used } ?? -1
            case .pace, .accounts, .activity:
                return p.blockedUntil != nil ? 100 : p.week.map { Double($0.state.rawValue) * 2 + (1 - $0.left) } ?? -1
            }
        }
        return shown.filter(\.hasReading).sorted { need($0) > need($1) }.first ?? shown.first
    }

    /// The configured account (`WidgetProvider.key`), unless this widget can't draw it; else `focus(for:)`.
    public func focus(for kind: HeadroomWidgetKind, account key: String?) -> WidgetProvider? {
        if let chosen = key.flatMap(account), kind != .activity || chosen.id.hasActivity { return chosen }
        return focus(for: kind)
    }
}

/// What every widget is drawn from.
struct WidgetContext {
    var feed: WidgetFeed
    var focus: WidgetProvider
    var copy: Copy
    var family: WidgetFamily

    var stale: Bool { copy.isStale(feed.generatedAt) }
    var limits: [LimitLine] { focus.otherLimits(copy) }
    func at(_ family: WidgetFamily) -> WidgetContext { var c = self; c.family = family; return c }
}

// MARK: - Shared pieces

/// "Updated 2h ago" with an amber dot, when the app hasn't written for a while.
struct StaleNote: View {
    var ctx: WidgetContext, spacing: CGFloat = 4
    @Environment(\.palette) private var p

    var body: some View {
        if ctx.stale {
            HStack(spacing: spacing) {
                Dot(p.stale, 4)
                Text(ctx.copy.ago(ctx.feed.generatedAt)).set(8.5, .semibold, p.muted2)
            }
        }
    }
}

/// The tile, the provider's name and its plan, then whatever belongs at the far end.
struct ProviderHeader<Note: View>: View {
    var provider: WidgetProvider, tile: CGFloat
    @ViewBuilder var note: Note
    @Environment(\.palette) private var p

    var body: some View {
        HStack(spacing: 6) {
            BrandTile(provider.id, tile)
            Text(provider.id.displayName).line(tile * 0.78, .semibold, p.ink)
            PlanPill(provider.id, provider.plan)
            Spacer(minLength: 4)
            note
        }
    }
}

/// A dot and a line in the color of what they say.
struct Status: View {
    var text: String, color: Color, dot: Color? = nil, size: CGFloat, least: CGFloat = 0.8

    var body: some View {
        HStack(spacing: 4) {
            Dot(dot ?? color, 4.5)
            Text(text).line(size, .semibold, color).minimumScaleFactor(least)
        }
    }
}

/// "82%" with a smaller percent sign, as the Pace card sets it.
struct Hero: View {
    var left: Double, size: CGFloat
    /// Colors the number once the limit is getting tight, as the reservoir's is.
    var state: PacingState?
    @Environment(\.palette) private var p

    var body: some View {
        let warm = state.flatMap { $0 >= .tight ? p.tone($0).text : nil }
        HStack(alignment: .firstTextBaseline, spacing: 1) {
            Text("\(Int((max(0, left) * 100).rounded()))").tracking(-size * 0.035).set(.number(size), warm ?? p.ink).widgetAccentable()
            Text("%").set(size * 0.42, .semibold, warm?.opacity(0.85) ?? p.muted).baselineOffset(size * 0.33)
        }
    }
}

extension WidgetWeek {
    @MainActor func meter(_ height: CGFloat, dim: Bool) -> some View { CellMeter(state, cells: cells, caret: caret, height: height, dim: dim) }
}

/// "renews in 2d 4h", azure with the hourglass when it's time to spend what's left.
struct RenewLine: View {
    var week: WidgetWeek, copy: Copy
    @Environment(\.palette) private var p

    var body: some View {
        HStack(spacing: 4) {
            if week.hourglass { Hourglass(p.azure, 9) }
            Text(copy.renews(week.resetsAt)).line(9.5, .semibold, week.hourglass ? p.azure : p.muted2)
        }
    }
}

/// The limits that aren't the big number, side by side.
struct LimitRow: View {
    var lines: ArraySlice<LimitLine>, compact = false, dim: Bool
    var body: some View { HStack(spacing: 14) { ForEach(lines) { LimitBar($0, compact: compact, dim: dim) } } }
}

/// The ring of what's left of the session, with the live countdown to its reset inside.
struct CountdownRing: View {
    var session: WidgetSession, copy: Copy, width: CGFloat
    @Environment(\.palette) private var p

    var body: some View {
        let t = p.tone(session.state)
        GeometryReader { g in
            let d = min(g.size.width, g.size.height), small = max(6.5, d * 0.065)
            ZStack {
                Ring(session.left, t, width: width)
                VStack(spacing: d * 0.015) {
                    if let r = session.resetsAt, r > copy.now {
                        Text(timerInterval: copy.now...r, countsDown: true).line(.number(d * 0.165), session.level >= .amber ? t.text : p.ink)
                            .multilineTextAlignment(.center).minimumScaleFactor(0.6).widgetAccentable()
                            .frame(width: d * 0.74)
                        Caps(session.outlook == .blocked ? "until back" : "to reset", small)
                        Text("\(session.left.percent) left").set(.number(d * 0.085), p.muted).padding(.top, d * 0.02)
                    } else {
                        Text("Ready").set(d * 0.17, .semibold, p.ink)
                        Caps("No session", small)
                    }
                }
            }
            .square(d)
            .frame(width: g.size.width, height: g.size.height)
        }
    }
}

/// Nothing to draw yet, or nothing this plan has.
struct EmptyWidget: View {
    var family: WidgetFamily, title: String, detail: String? = nil
    @Environment(\.palette) private var p

    var body: some View {
        let small = family == .systemSmall
        VStack(spacing: small ? 8 : 10) {
            HeadroomMarkView(small ? 38 : 46)
            VStack(spacing: 3) {
                Text(title).set(small ? 12 : 13, .semibold, p.ink)
                if let detail { Text(detail).set(small ? 9.5 : 10.5, p.muted).lineLimit(3) }
            }
            .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Burn-o-meter

struct BurnWidget: View {
    var ctx: WidgetContext
    @Environment(\.palette) private var p

    var body: some View {
        let session = ctx.focus.session.map { BurnReading($0) }, week = ctx.focus.week.map { BurnReading($0) }
        if ctx.family == .systemSmall {
            // The busier of the two: the session while one runs, else the week.
            if let r = session.flatMap({ $0.idle ? nil : $0 }) ?? week ?? session { small(r) }
        } else {
            let large = ctx.family == .systemLarge
            VStack(spacing: large ? 8 : 6) {
                ProviderHeader(provider: ctx.focus, tile: large ? 18 : 15) {
                    if ctx.stale { StaleNote(ctx: ctx) } else { Caps("Burn-o-meter") }
                }
                HStack(spacing: large ? 12 : 10) {
                    column(session, large)
                    Rectangle().fill(p.separator).frame(width: 1).padding(.vertical, large ? 12 : 8)
                    column(week, large)
                }
                .frame(maxHeight: .infinity)
                if large {
                    TokensPanel(provider: ctx.focus, now: p.tone(ctx.focus.week?.state ?? .plenty).text).wraps()
                    if let verdict = ctx.focus.week?.verdict, !verdict.isEmpty {
                        Text(verdict).set(10.5, p.muted).lineLimit(2).wraps().fullWidth()
                    }
                }
            }
        }
    }

    private func small(_ r: BurnReading) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 5) {
                BrandTile(ctx.focus.id, 14)
                Caps("Burn", 8.5, p.muted)
                Spacer(minLength: 2)
                if ctx.stale {
                    StaleNote(ctx: ctx)
                } else {
                    // "5-HOUR" / "WEEK" in a quiet pill.
                    Caps(r.label, 7.5, p.muted).padding(.horizontal, 5).padding(.vertical, 2).plate(Capsule(), p.chipFill, edge: p.chipBorder)
                }
            }
            dial(r, caption: safe(r)).padding(.top, 6).frame(maxHeight: .infinity)
            status(r, size: 9.5)
        }
    }

    @ViewBuilder
    private func column(_ r: BurnReading?, _ large: Bool) -> some View {
        VStack(spacing: r == nil ? 6 : 4) {
            if let r {
                dial(r, caption: r.label).frame(maxHeight: .infinity)
                status(r, size: large ? 10 : 9)
                if large, let safe = safe(r) { Text(safe.prefix(1).uppercased() + safe.dropFirst()).line(9, p.muted2) }
            } else {
                SpeedDial(ratio: nil, value: "—", caption: "No limit", dim: true)
                Text("Not tracked on this plan").set(9, p.muted2)
            }
        }
        .fullWidth(.center)
    }

    private func dial(_ r: BurnReading, caption: String?) -> some View {
        let readout = SpeedDial.readout(perHour: r.idle ? 0 : r.burn.perHour, ratio: r.ratio)
        return SpeedDial(ratio: r.ratio, average: r.idle ? nil : r.burn.averageRatio, value: readout.value, unit: readout.unit,
                         caption: caption, dim: ctx.stale)
    }

    /// "safe to 119%/h": the speed at the dial's 1× mark, the most it can run and still last.
    private func safe(_ r: BurnReading) -> String? {
        guard !r.idle, !r.isOut, let lasting = r.burn.lastingPerHour, lasting > 0, lasting.isFinite else { return nil }
        return "safe to \(SpeedDial.rate(lasting))%/h"
    }

    private func status(_ r: BurnReading, size: CGFloat) -> some View {
        let (text, state) = ctx.copy.burn(r)
        return Status(text: text, color: state.map { $0 == .onPace ? p.ink : p.tone($0).text } ?? p.muted, size: size)
    }
}

/// The odometer, the API-rate cost and the last day hour by hour.
struct TokensPanel: View {
    var provider: WidgetProvider, now: Color
    @Environment(\.palette) private var p

    var body: some View {
        VStack(spacing: 8) {
            HStack(alignment: .bottom) {
                VStack(alignment: .leading, spacing: 5) {
                    Caps("Tokens · last 24 hours", 7.5)
                    Odometer(text: NumberFormat.tokens(provider.tokens24h), height: 24)
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 3) {
                    Text(NumberFormat.dollars(provider.cost24hUSD, style: .precise)).set(.number(17), p.ink)
                    Caps("at API rates", 7.5)
                }
            }
            HourBars(tokens: provider.hourlyTokens, provider: provider.id).frame(height: 24)
            HStack {
                Caps("24h ago", 7)
                Spacer()
                Caps("Now", 7, now)
            }
        }
        .padding(11)
        .plate(12, p.groupFill, edge: p.groupBorder)
    }
}

// MARK: - Pace

struct PaceWidget: View {
    var ctx: WidgetContext
    @Environment(\.palette) private var p

    var body: some View {
        let weekly = ctx.feed.providers.filter { $0.week != nil }
        switch ctx.family {
        case .systemSmall: small
        case .systemLarge: large
        default: if weekly.count > 1 { overview(weekly.prefix(2)) } else { medium }
        }
    }

    private var small: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                BrandTile(ctx.focus.id, 16)
                PlanPill(ctx.focus.id, ctx.focus.plan)
                Spacer(minLength: 2)
                StaleNote(ctx: ctx)
            }
            Spacer(minLength: 4)
            if let w = ctx.focus.week {
                let others = ctx.limits.prefix(2)
                Hero(left: w.left, size: others.count > 1 ? 37 : 40, state: w.state)
                ShortCaption(week: w).padding(.top, 1)
                if others.isEmpty {
                    w.meter(11, dim: ctx.stale).padding(.top, 9)
                } else {
                    VStack(spacing: 5) { ForEach(others) { LimitBar($0, compact: true, dim: ctx.stale) } }.padding(.top, 7)
                }
                if others.count < 2 { RenewLine(week: w, copy: ctx.copy).padding(.top, others.isEmpty ? 3 : 6) }
            } else if let s = ctx.focus.session {
                Hero(left: s.left, size: 40)
                Text("left this session").set(10, p.muted)
            }
        }
    }

    private var medium: some View {
        VStack(alignment: .leading, spacing: 8) {
            ProviderHeader(provider: ctx.focus, tile: 15) {
                HStack(spacing: 8) {
                    StaleNote(ctx: ctx)
                    if let w = ctx.focus.week { StateChip(w.state, w.verdictTitle) }
                }
            }
            if let w = ctx.focus.week {
                HStack(alignment: .bottom, spacing: 16) {
                    VStack(alignment: .leading, spacing: 0) {
                        Spacer(minLength: 0)
                        Hero(left: w.left, size: 38, state: w.state)
                        ShortCaption(week: w)
                        w.meter(10, dim: ctx.stale).padding(.top, 8)
                        RenewLine(week: w, copy: ctx.copy).padding(.top, 3)
                    }
                    .frame(width: 118)
                    let others = ctx.limits
                    if !others.isEmpty {
                        VStack(spacing: 9) { ForEach(others.prefix(3)) { LimitBar($0, dim: ctx.stale) } }
                    } else if let chart = w.chart {
                        GlideChartView(chart: chart, tone: p.tone(w.state), nowChip: false)
                    }
                }
            }
        }
    }

    /// Both providers, one row each.
    private func overview(_ rows: ArraySlice<WidgetProvider>) -> some View {
        VStack(spacing: 0) {
            Each(rows) { i, provider in
                if i > 0 { Rectangle().fill(p.separator).frame(height: 1).padding(.vertical, 2) }
                OverviewRow(provider: provider, copy: ctx.copy, dim: ctx.stale).frame(maxHeight: .infinity)
            }
        }
    }

    private var large: some View {
        VStack(alignment: .leading, spacing: 0) {
            ProviderHeader(provider: ctx.focus, tile: 18) { StaleNote(ctx: ctx) }
            if let w = ctx.focus.week {
                HStack(alignment: .lastTextBaseline) {
                    VStack(alignment: .leading, spacing: 1) {
                        Hero(left: w.left, size: 44, state: w.state)
                        Text(w.caption).line(10.5, p.muted)
                    }
                    Spacer()
                    VStack(alignment: .trailing, spacing: 1) {
                        HStack(spacing: 4) {
                            if w.hourglass { Hourglass(p.azure, 17) }
                            Text(TimeFormat.compact(max(0, w.resetsAt.timeIntervalSince(ctx.copy.now)))).set(.number(26), p.ink)
                        }
                        Text(TimeFormat.renewalCaption(w.resetsAt, now: ctx.copy.now, calendar: ctx.copy.calendar, locale: ctx.copy.locale))
                            .line(10.5, p.muted)
                    }
                }
                .padding(.top, 10)
                w.meter(13, dim: ctx.stale).padding(.top, 10)
                if let chart = w.chart {
                    GlideChartView(chart: chart, tone: p.tone(w.state)).frame(maxHeight: .infinity).padding(.top, 8)
                }
                HStack {
                    StateChip(w.state, w.verdictTitle)
                    Spacer()
                    if let m = w.multiple { Text(NumberFormat.headroom(m)).set(.number(10), p.muted) }
                }
                .padding(.top, 8)
                Text(w.verdict).set(11, p.ink).lineLimit(2).padding(.top, 5)
            }
            if let s = ctx.focus.session { SessionRow(session: s, copy: ctx.copy).padding(.top, 10) }
            let rest = ctx.limits.filter { !$0.isSession }.prefix(2)
            if !rest.isEmpty { LimitRow(lines: rest, compact: rest.count > 1, dim: ctx.stale).padding(.top, 9) }
        }
    }
}

/// "Claude + GPT left this week", or "Claude + GPT left" where that's too long.
struct ShortCaption: View {
    var week: WidgetWeek
    @Environment(\.palette) private var p

    var body: some View {
        ViewThatFits(in: .horizontal) {
            Text(week.shortCaption).line(10, p.muted).fixedSize()
            Text(week.scope.map { "\($0) left" } ?? week.shortCaption).line(10, p.muted).minimumScaleFactor(0.85)
        }
    }
}

struct SessionRow: View {
    var session: WidgetSession, copy: Copy
    @Environment(\.palette) private var p

    var body: some View {
        let t = p.tone(session.state)
        HStack(spacing: 9) {
            Ring(session.left, t, width: 3).square(24)
            VStack(alignment: .leading, spacing: 1) {
                Text("5-hour session · " + (session.isIdle ? "ready" : "\(session.left.percent) left")).set(11, .semibold, p.ink)
                Text(copy.session(session)).line(9.5, session.isHot ? t.text : p.muted)
            }
            Spacer()
            if let r = session.resetsAt, r > copy.now {
                VStack(alignment: .trailing, spacing: 0) {
                    Text(TimeFormat.countdown(r.timeIntervalSince(copy.now))).set(.number(15), session.level >= .amber ? t.text : p.ink)
                    Caps("to reset", 7)
                }
            }
        }
        .padding(9)
        .plate(11, p.groupFill, edge: p.groupBorder)
    }
}

/// The Pace card's pieces beside the 5-hour session and the Burn-o-meter, at extra large (iPad).
struct PaceDashboardWidget: View {
    var ctx: WidgetContext
    @Environment(\.palette) private var p

    var body: some View {
        HStack(alignment: .top, spacing: 18) {
            VStack(alignment: .leading, spacing: 8) {
                ProviderHeader(provider: ctx.focus, tile: 16) {
                    if ctx.focus.shortLabel != ctx.focus.id.displayName, let email = ctx.focus.email { Caps(email) }
                }
                if let w = ctx.focus.week {
                    HStack(alignment: .lastTextBaseline) {
                        VStack(alignment: .leading, spacing: 1) {
                            Hero(left: w.left, size: 38, state: w.state)
                            Text(w.shortCaption).line(10, p.muted)
                        }
                        Spacer()
                        RenewLine(week: w, copy: ctx.copy)
                    }
                    w.meter(11, dim: ctx.stale)
                    if let chart = w.chart { GlideChartView(chart: chart, tone: p.tone(w.state)).frame(maxHeight: .infinity) }
                    let rest = ctx.limits.filter { !$0.isSession }.prefix(2)
                    if !rest.isEmpty { LimitRow(lines: rest, dim: ctx.stale) }
                    HStack(spacing: 8) {
                        StateChip(w.state, w.verdictTitle)
                        Text(w.verdict).line(10.5, p.ink)
                    }
                } else {
                    Spacer()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            VStack(spacing: 10) {
                if ctx.focus.session != nil { SessionWidget(ctx: ctx.at(.systemMedium)).frame(maxHeight: .infinity) }
                BurnWidget(ctx: ctx.at(.systemSmall)).frame(maxHeight: .infinity).padding(8).plate(14, p.groupFill)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

// MARK: - 5-hour session

struct SessionWidget: View {
    var ctx: WidgetContext, trackButton: AnyView? = nil
    @Environment(\.palette) private var p

    var body: some View {
        if let s = ctx.focus.session {
            switch ctx.family {
            case .systemSmall: gauge(s)
            case .systemLarge: large(s)
            default: medium(s)
            }
        } else {
            EmptyWidget(family: ctx.family, title: "No 5-hour limit on this plan.")
        }
    }

    /// The ring under the widget's name, over the forecast.
    private func gauge(_ s: WidgetSession) -> some View {
        let small = ctx.family == .systemSmall, tone = p.tone(s.state).text
        return VStack(alignment: small ? .center : .leading, spacing: 0) {
            HStack(spacing: 5) {
                BrandTile(ctx.focus.id, small ? 14 : 15)
                Caps(small ? "5-hour" : "5-hour session", 8.5, p.muted)
                Spacer(minLength: 2)
                if small { StaleNote(ctx: ctx) }
            }
            CountdownRing(session: s, copy: ctx.copy, width: small ? 8.5 : 8).padding(.vertical, small ? 7 : 8).frame(maxHeight: .infinity)
            Status(text: ctx.copy.session(s), color: s.isHot ? tone : p.muted, dot: s.isIdle ? p.muted2 : tone, size: small ? 9.5 : 9, least: 0.75)
        }
    }

    private func medium(_ s: WidgetSession) -> some View {
        HStack(spacing: 14) {
            gauge(s).frame(width: 118)
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Caps(s.isIdle ? "Last 24 hours" : "This session", 7.5)
                    Spacer()
                    StaleNote(ctx: ctx)
                }
                if let chart = s.chart {
                    GlideChartView(chart: chart, tone: p.tone(s.state))
                } else {
                    Spacer()
                    Text("Sessions show here as you use them.").set(10, p.muted2)
                    Spacer()
                }
            }
        }
    }

    /// The countdown ring, the session's graph with its trail, the forecast and the recent sessions.
    private func large(_ s: WidgetSession) -> some View {
        let tone = p.tone(s.state)
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                BrandTile(ctx.focus.id, 16)
                Text(ctx.focus.name).set(12, .semibold, p.ink)
                Caps("5-hour", 8.5, p.muted)
                Spacer()
                StaleNote(ctx: ctx)
                trackButton
            }
            HStack(spacing: 14) {
                CountdownRing(session: s, copy: ctx.copy, width: 9).square(112)
                VStack(alignment: .leading, spacing: 6) {
                    Text(s.isIdle ? "Ready" : "\(s.left.percent) left").set(.number(26), p.ink)
                    CellMeter(s.tone, cells: PacingEngine.cells(remaining: s.left), height: 11)
                    Text(ctx.copy.session(s)).set(11.5, s.isHot ? tone.text : p.muted).lineLimit(2)
                }
            }
            if let chart = s.chart { GlideChartView(chart: chart, tone: tone).frame(maxHeight: .infinity) }
            if let recent = ctx.focus.recentSessions, !recent.isEmpty {
                HStack(alignment: .bottom, spacing: 5) {
                    Caps("Recent", 7.5, p.muted)
                    HistoryBars(recent.map { ($0.peak, p.laneSession(peak: $0.peak, hit: $0.hitLimit)) }, width: 10, height: 24)
                }
                .frame(height: 28, alignment: .bottom)
            }
        }
    }
}

// MARK: - Accounts

/// One row per account, most urgent first: week meter and percent, renewal, and the session ring.
struct AccountsWidget: View {
    var ctx: WidgetContext, filter: AccountsFilter, includeInactive: Bool
    @Environment(\.palette) private var p
    @Environment(\.drawnOffscreen) private var offscreen

    private var rows: ArraySlice<WidgetProvider> {
        ctx.feed.providers
            .filter { $0.hasReading && filter.admits($0) && (includeInactive || $0.isActive != false) }
            .sorted { $0.pressure(sessionWeight: 1) > $1.pressure(sessionWeight: 1) }
            .prefix(ctx.family == .systemMedium ? 3 : ctx.family == .systemLarge ? 6 : 8)
    }

    var body: some View {
        let rows = rows
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                HeadroomMarkView(16)
                Caps("Accounts", 8.5, p.muted)
                Spacer()
                StaleNote(ctx: ctx, spacing: 6)
            }
            .padding(.bottom, 8)
            if rows.isEmpty {
                Spacer()
                Text("No accounts yet").set(12, .semibold, p.muted).fullWidth(.center)
                Spacer()
            } else {
                let half = ctx.family == .systemExtraLarge ? (rows.count + 1) / 2 : rows.count
                HStack(alignment: .top, spacing: 16) {
                    column(rows.prefix(half))
                    if ctx.family == .systemExtraLarge { column(rows.dropFirst(half)) }
                }
                Spacer(minLength: 0)
            }
        }
    }

    private func column(_ list: ArraySlice<WidgetProvider>) -> some View {
        VStack(spacing: ctx.family == .systemMedium ? 6 : 9) {
            ForEach(list, id: \.key) { a in
                let row = VStack(alignment: .leading, spacing: 2) {
                    OverviewRow(provider: a, copy: ctx.copy, dim: ctx.stale)
                    if ctx.family != .systemMedium, let email = a.email {
                        Text(email).line(9.5, p.muted2).privacySensitive().padding(.leading, 36)
                    }
                }
                if offscreen { row } else { Link(destination: URL(string: "headroom://account/\(a.key)")!) { row } }
            }
        }
    }
}

/// An account on one line: its week, and the session's ring while one runs.
struct OverviewRow: View {
    var provider: WidgetProvider, copy: Copy, dim: Bool
    @Environment(\.palette) private var p

    var body: some View {
        HStack(spacing: 10) {
            BrandTile(provider.id, 26)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Text(provider.id.displayName).line(12.5, .semibold, p.ink).layoutPriority(1)
                    PlanPill(provider.id, provider.plan)
                }
                if let w = provider.week { Text((w.scope.map { "\($0) · " } ?? "") + copy.renews(w.resetsAt)).line(9.5, p.muted2) }
            }
            Spacer(minLength: 4)
            if let w = provider.week {
                CellMeter(w.state, cells: w.cells, height: 10, dim: dim).frame(width: 74)
                Text(w.left.percent).set(.number(19), p.ink).frame(width: 46, alignment: .trailing)
            }
            if let s = provider.session, !s.isIdle { Ring(s.left, p.tone(s.state), width: 2.6).square(20) }
        }
    }
}

// MARK: - Activity

/// Tokens by hour (24 hours, or 7 days) or by day (30 days), with cost at API prices.
struct ActivityWidget: View {
    var provider: WidgetProvider, family: WidgetFamily
    @Environment(\.palette) private var p

    private var series: (tokens: [Int64], caption: String, cost: Double) {
        let days = provider.daily30 ?? []
        switch family {
        case .systemMedium: return (provider.hourlyTokens, "Last 24 hours", provider.cost24hUSD)
        case .systemLarge:
            // 168 hours in four-hour bars: thin enough to read, wide enough to see.
            let hours = provider.hourly7d ?? provider.hourlyTokens
            return (stride(from: 0, to: hours.count, by: 4).map { hours[$0..<min($0 + 4, hours.count)].reduce(0, +) }, "Last 7 days",
                    provider.daily30 == nil ? provider.cost24hUSD : days.suffix(7).reduce(0) { $0 + $1.costUSD })
        default: return (days.map(\.tokens), "Last 30 days", days.reduce(0) { $0 + $1.costUSD })
        }
    }

    var body: some View {
        let s = series
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                BrandTile(provider.id, 16)
                Text(provider.name).line(12, .semibold, p.ink)
                Spacer()
                Caps(s.caption, 8, p.muted)
            }
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(NumberFormat.tokens(s.tokens.reduce(0, +))).set(.number(24), p.ink)
                Text("tokens").set(11, p.muted)
                Spacer()
                Text(NumberFormat.dollars(s.cost)).set(.number(17), p.ink)
            }
            HourBars(tokens: s.tokens, provider: provider.id).frame(maxHeight: .infinity)
            if family != .systemMedium, let models = provider.topModels, !models.isEmpty {
                VStack(spacing: 4) {
                    ForEach(models, id: \.name) { m in
                        HStack {
                            Text(m.name).line(10.5, p.ink)
                            Spacer()
                            Text(NumberFormat.tokens(m.tokens)).set(.number(10.5, .medium), p.muted)
                            Text(NumberFormat.dollars(m.costUSD)).set(.number(10.5), p.ink).frame(width: 64, alignment: .trailing)
                        }
                    }
                }
            }
            if family == .systemExtraLarge, let weeks = provider.pastWeeks, !weeks.isEmpty {
                HStack(alignment: .bottom, spacing: 6) {
                    Caps("Past weeks", 7.5, p.muted)
                    HistoryBars(weeks.map { ($0.finalUsed, $0.ranOut ? p.rose : p.providerTone(provider.id, ProviderTone.pastWeek)) }, width: 12, height: 26)
                }
                .frame(height: 30, alignment: .bottom)
            }
            if let weekly = provider.planWeeklyUSD, let weekCost = provider.weekCostUSD, family == .systemLarge {
                Text("\(NumberFormat.dollars(weekCost)) this week at API prices · plan \(NumberFormat.dollars(weekly))/wk").line(9.5, p.muted2)
            }
        }
    }
}
#endif
