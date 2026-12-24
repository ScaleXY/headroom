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

    /// What the widget gallery says of it.
    public var gallery: (title: String, summary: String) {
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
        let all: [WidgetFamily] = [.systemSmall, .systemMedium, .systemLarge, .systemExtraLarge], sessions = 3
        #else
        let all: [WidgetFamily] = [.systemSmall, .systemMedium, .systemLarge], sessions = 2
        #endif
        return switch self {
        case .pace: all
        case .burn: Array(all.prefix(3))
        case .session: Array(all.prefix(sessions))
        case .accounts, .activity: Array(all.dropFirst())
        }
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
    @Environment(\.palette) private var p
    @Environment(\.drawnOffscreen) private var offscreen

    public init(kind: HeadroomWidgetKind, family: WidgetFamily, feed: WidgetFeed?, now: Date, account: String? = nil,
                filter: AccountsFilter = .all, includeInactive: Bool = false, trackButton: AnyView? = nil) {
        self.kind = kind; self.family = family; self.feed = feed; self.now = now; self.account = account
        self.filter = filter; self.includeInactive = includeInactive; self.trackButton = trackButton
    }

    public var body: some View {
        Group {
            if let feed, let focus = feed.focus(for: kind, account: account), kind == .accounts || focus.hasReading,
               feed.providers.contains(where: \.hasReading) {
                let ctx = WidgetContext(feed: feed, focus: focus, copy: Copy(now: now), family: family, p: p)
                switch kind {
                case .burn: ctx.burn
                case .pace: ctx.pace
                case .session: ctx.session(trackButton)
                case .activity: ctx.activity
                case .accounts: ctx.accounts(filter, includeInactive: includeInactive, linked: !offscreen)
                }
            } else {
                emptyWidget(feed == nil ? "Open Headroom" : "Waiting for a reading…",
                            feed == nil ? "Your limits show here while it runs in the menu bar." : "Your limits show here as soon as they're read.", family, p)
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
    /// The provider a one-provider widget shows: the configured account (`WidgetProvider.key`) unless the widget can't
    /// draw it, else whichever needs watching most for what that widget draws.
    public func focus(for kind: HeadroomWidgetKind, account key: String? = nil) -> WidgetProvider? {
        // Activity charts token logs, which Gemini doesn't have.
        let shown = kind == .activity ? providers.filter(\.id.hasActivity) : providers, read = shown.filter(\.hasReading)
        func need(_ p: WidgetProvider) -> Double {
            switch kind {
            case .burn:
                let ratio = p.burnRatio ?? 0
                return ratio.isFinite ? ratio : 1000
            case .session: return p.session.map { $0.isIdle ? 0 : 1 + Double($0.level.rawValue) * 2 + $0.used } ?? -1
            case .pace, .accounts, .activity:
                return p.blockedUntil != nil ? 100 : p.week.map { Double($0.state.rawValue) * 2 + (1 - $0.left) } ?? -1
            }
        }
        // An account no Mac is signed in to only when there's no other.
        let live = read.filter { $0.isActive != false }
        return shown.first { $0.key == key } ?? (live.isEmpty ? read : live).max { need($0) < need($1) } ?? shown.first
    }
}

/// What every widget is drawn from.
struct WidgetContext {
    var feed: WidgetFeed
    var focus: WidgetProvider
    var copy: Copy
    var family: WidgetFamily
    var p: Palette

    /// When the Macs that read this account were last heard from.
    var heard: Date { feed.heard(focus) }
    var stale: Bool { copy.isStale(heard) }
    var limits: [LimitLine] { focus.otherLimits(copy) }
    var small: Bool { family == .systemSmall }
    var large: Bool { family == .systemLarge }
}

/// Nothing to draw yet, or nothing this plan has.
@MainActor
private func emptyWidget(_ title: String, _ detail: String?, _ family: WidgetFamily, _ p: Palette) -> some View {
    let small = family == .systemSmall
    return VStack(spacing: small ? 8 : 10) {
        HeadroomMark(small ? 38 : 46)
        VStack(spacing: 3) {
            Text(title).set(small ? 12 : 13, .semibold, p.ink)
            if let detail { Text(detail).set(small ? 9.5 : 10.5, p.muted).lineLimit(3) }
        }
        .multilineTextAlignment(.center)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
}

// MARK: - Shared pieces

@MainActor
extension WidgetContext {
    /// "2h ago" with an amber dot, when nothing has been heard for a while.
    @ViewBuilder
    private func staleNote(since date: Date? = nil, spacing: CGFloat = 4) -> some View {
        if case let date = date ?? heard, copy.isStale(date) {
            HStack(spacing: spacing) {
                Dot(p.stale, 4)
                Text(copy.ago(date)).set(8.5, .semibold, p.muted2)
            }
        }
    }

    /// The tile, the provider's name and its plan, then whatever belongs at the far end.
    private func header(_ tile: CGFloat, @ViewBuilder note: () -> some View) -> some View {
        HStack(spacing: 6) {
            p.tile(focus.id, tile)
            Text(focus.id.displayName).line(tile * 0.78, .semibold, p.ink)
            p.pill(focus.id, focus.plan)
            Spacer(minLength: 4)
            note()
        }
    }

    /// A dot and a line in the color of what they say.
    private func status(_ text: String, _ color: Color, dot: Color? = nil, size: CGFloat, least: CGFloat = 0.8) -> some View {
        HStack(spacing: 4) {
            Dot(dot ?? color, 4.5)
            Text(text).line(size, .semibold, color).minimumScaleFactor(least)
        }
    }

    /// "82%" with a smaller percent sign, as the Pace card sets it. `state` colors the number once
    /// the limit is getting tight, as the reservoir's is.
    private func hero(_ left: Double, _ size: CGFloat, _ state: PacingState? = nil) -> some View {
        let warm = state.flatMap { $0 >= .tight ? p.tone($0).text : nil }
        return HStack(alignment: .firstTextBaseline, spacing: 1) {
            Text(left.percent.dropLast()).tracking(-size * 0.035).set(.number(size), warm ?? p.ink).widgetAccentable()
            Text("%").set(size * 0.42, .semibold, warm?.opacity(0.85) ?? p.muted).baselineOffset(size * 0.33)
        }
    }

    private func meter(_ w: WidgetWeek, _ height: CGFloat) -> some View { p.meter(w.state, cells: w.cells, caret: w.caret, height: height, dim: stale) }

    private func graph(_ chart: WidgetChart?, _ state: PacingState) -> some View { chart.map { p.glide($0, p.tone(state)).fullHeight() } }

    /// "renews in 2d 4h", azure with the hourglass when it's time to spend what's left.
    private func renews(_ week: WidgetWeek) -> some View {
        HStack(spacing: 4) {
            if week.hourglass { Hourglass(p.azure, 9) }
            Text(copy.renews(week.resetsAt)).line(9.5, .semibold, week.hourglass ? p.azure : p.muted2)
        }
    }

    /// The small and medium widgets' big number, over the other limits (small) or its meter, and the renewal.
    @ViewBuilder
    private func summary(_ w: WidgetWeek, _ others: ArraySlice<LimitLine> = []) -> some View {
        hero(w.left, !small ? 38 : others.count > 1 ? 37 : 40, w.state)
        // "Claude + GPT left this week", or "Claude + GPT left" where that's too long.
        ViewThatFits(in: .horizontal) {
            Text(w.shortCaption).line(10, p.muted).fixedSize()
            Text(w.scope.map { "\($0) left" } ?? w.shortCaption).line(10, p.muted).minimumScaleFactor(0.85)
        }
        .padding(.top, small ? 1 : 0)
        if others.isEmpty {
            meter(w, small ? 11 : 10).padding(.top, small ? 9 : 8)
        } else {
            VStack(spacing: 5) { ForEach(others) { p.limit($0, compact: true, dim: stale) } }.padding(.top, 7)
        }
        if others.count < 2 { renews(w).padding(.top, others.isEmpty ? 3 : 6) }
    }

    /// The long limits that aren't the big number, side by side.
    @ViewBuilder
    private func otherLimits(compact: Bool, top: CGFloat = 0) -> some View {
        let rest = limits.filter { !$0.isSession }.prefix(2)
        if !rest.isEmpty {
            HStack(spacing: 14) { ForEach(rest) { p.limit($0, compact: compact && rest.count > 1, dim: stale) } }.padding(.top, top)
        }
    }

    /// The ring of what's left of the session, with the live countdown to its reset inside.
    private func countdown(_ session: WidgetSession, width: CGFloat) -> some View {
        let t = p.tone(session.state)
        return GeometryReader { g in
            let d = min(g.size.width, g.size.height), small = max(6.5, d * 0.065)
            ZStack {
                p.ring(session.left, t, width: width)
                VStack(spacing: d * 0.015) {
                    if let r = session.resetsAt, r > copy.now {
                        Text(timerInterval: copy.now...r, countsDown: true).line(.number(d * 0.165), session.level >= .amber ? t.text : p.ink)
                            .multilineTextAlignment(.center).minimumScaleFactor(0.6).widgetAccentable()
                            .frame(width: d * 0.74)
                        p.caps(session.outlook == .blocked ? "until back" : "to reset", small)
                        Text("\(session.left.percent) left").set(.number(d * 0.085), p.muted).padding(.top, d * 0.02)
                    } else {
                        Text("Ready").set(d * 0.17, .semibold, p.ink)
                        p.caps("No session", small)
                    }
                }
            }
            .square(d)
            .frame(width: g.size.width, height: g.size.height)
        }
    }

    /// An account on one line: its week, and the session's ring while one runs.
    private func overview(_ provider: WidgetProvider) -> some View {
        HStack(spacing: 10) {
            p.tile(provider.id, 26)
            Column(2) {
                HStack(spacing: 5) {
                    Text(provider.id.displayName).line(12.5, .semibold, p.ink).layoutPriority(1)
                    p.pill(provider.id, provider.plan)
                }
                if let w = provider.week { Text((w.scope.map { "\($0) · " } ?? "") + copy.renews(w.resetsAt)).line(9.5, p.muted2) }
            }
            Spacer(minLength: 4)
            if let w = provider.week {
                p.meter(w.state, cells: w.cells, height: 10, dim: copy.isStale(feed.heard(provider))).frame(width: 74)
                p.number(w.left.percent, 19).frame(width: 46, alignment: .trailing)
            }
            if let s = provider.session, !s.isIdle { p.ring(s.left, p.tone(s.state), width: 2.6).square(20) }
        }
    }
}

// MARK: - Burn-o-meter

@MainActor
extension WidgetContext {
    @ViewBuilder
    var burn: some View {
        if small {
            busier
        } else {
            VStack(spacing: large ? 8 : 6) {
                header(large ? 18 : 15) { if stale { staleNote() } else { p.caps("Burn-o-meter") } }
                HStack(spacing: large ? 12 : 10) {
                    column(focus.session.map { BurnReading($0) })
                    Rectangle().fill(p.separator).frame(width: 1).padding(.vertical, large ? 12 : 8)
                    column(focus.week.map { BurnReading($0) })
                }
                .fullHeight()
                if large {
                    tokens.wraps()
                    if let verdict = focus.week?.verdict, !verdict.isEmpty { Text(verdict).set(10.5, p.muted).lineLimit(2).wraps().fullWidth() }
                }
            }
        }
    }

    /// The busier of the two: the session while one runs, else the week.
    @ViewBuilder
    private var busier: some View {
        let session = focus.session.map { BurnReading($0) }
        if let r = session.flatMap({ $0.idle ? nil : $0 }) ?? focus.week.map({ BurnReading($0) }) ?? session {
            VStack(spacing: 0) {
                HStack(spacing: 5) {
                    p.tile(focus.id, 14)
                    p.caps("Burn", 8.5, p.muted)
                    Spacer(minLength: 2)
                    // "5-HOUR" / "WEEK" in a quiet pill.
                    if stale { staleNote() } else { p.caps(r.label, 7.5, p.muted).inset(5, 2).plate(Capsule(), p.chipFill, edge: p.chipBorder) }
                }
                dial(r, safe(r)).padding(.top, 6).fullHeight()
                status(r, size: 9.5)
            }
        }
    }

    private func column(_ r: BurnReading?) -> some View {
        VStack(spacing: r == nil ? 6 : 4) {
            if let r {
                dial(r, r.label).fullHeight()
                status(r, size: large ? 10 : 9)
                if large, let safe = safe(r) { Text(safe.prefix(1).uppercased() + safe.dropFirst()).line(9, p.muted2) }
            } else {
                p.speedDial(nil, value: "—", caption: "No limit", dim: true)
                Text("Not tracked on this plan").set(9, p.muted2)
            }
        }
        .fullWidth(.center)
    }

    private func dial(_ r: BurnReading, _ caption: String?) -> some View {
        let readout = SpeedDial.readout(perHour: r.idle ? 0 : r.burn.perHour, ratio: r.ratio)
        return p.speedDial(r.ratio, average: r.idle ? nil : r.burn.averageRatio, value: readout.value, unit: readout.unit, caption: caption, dim: stale)
    }

    /// "safe to 119%/h": the speed at the dial's 1× mark, the most it can run and still last.
    private func safe(_ r: BurnReading) -> String? {
        guard !r.idle, !r.isOut, let lasting = r.burn.lastingPerHour, lasting > 0, lasting.isFinite else { return nil }
        return "safe to \(SpeedDial.rate(lasting))%/h"
    }

    private func status(_ r: BurnReading, size: CGFloat) -> some View {
        let (text, state) = copy.burn(r)
        return status(text, state.map { $0 == .onPace ? p.ink : p.tone($0).text } ?? p.muted, size: size)
    }

    /// The odometer, the API-rate cost and the last day hour by hour.
    private var tokens: some View {
        VStack(spacing: 8) {
            HStack(alignment: .bottom) {
                Column(5) {
                    p.caps("Tokens · last 24 hours", 7.5)
                    p.odometer(NumberFormat.tokens(focus.tokens24h), 24)
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 3) {
                    p.number(NumberFormat.dollars(focus.cost24hUSD, style: .precise), 17)
                    p.caps("at API rates", 7.5)
                }
            }
            p.hourBars(focus.hourlyTokens, focus.id).frame(height: 24)
            HStack {
                p.caps("24h ago", 7)
                Spacer()
                p.caps("Now", 7, p.tone(focus.week?.state ?? .plenty).text)
            }
        }
        .padding(11)
        .plate(12, p.groupFill, edge: p.groupBorder)
    }
}

// MARK: - Pace

@MainActor
extension WidgetContext {
    @ViewBuilder
    var pace: some View {
        let weekly = feed.providers.filter { $0.week != nil }
        switch family {
        case .systemSmall: smallPace
        case .systemLarge: largePace
        case .systemExtraLarge: dashboard
        default:
            if weekly.count > 1 {
                // Both providers, one row each.
                VStack(spacing: 0) {
                    Each(weekly.prefix(2)) { i, provider in
                        if i > 0 { Rectangle().fill(p.separator).frame(height: 1).padding(.vertical, 2) }
                        overview(provider).fullHeight()
                    }
                }
            } else {
                mediumPace
            }
        }
    }

    private var smallPace: some View {
        Column(0) {
            HStack(spacing: 6) {
                p.tile(focus.id, 16)
                p.pill(focus.id, focus.plan)
                Spacer(minLength: 2)
                staleNote()
            }
            Spacer(minLength: 4)
            if let w = focus.week {
                summary(w, limits.prefix(2))
            } else if let s = focus.session {
                hero(s.left, 40)
                Text("left this session").set(10, p.muted)
            }
        }
    }

    private var mediumPace: some View {
        Column(8) {
            header(15) {
                HStack(spacing: 8) {
                    staleNote()
                    if let w = focus.week { p.chip(w.state, w.verdictTitle) }
                }
            }
            if let w = focus.week {
                HStack(alignment: .bottom, spacing: 16) {
                    Column(0) {
                        Spacer(minLength: 0)
                        summary(w)
                    }
                    .frame(width: 118)
                    let others = limits
                    if !others.isEmpty {
                        VStack(spacing: 9) { ForEach(others.prefix(3)) { p.limit($0, dim: stale) } }
                    } else if let chart = w.chart {
                        p.glide(chart, p.tone(w.state), nowChip: false)
                    }
                }
            }
        }
    }

    private var largePace: some View {
        Column(0) {
            header(18) { staleNote() }
            if let w = focus.week {
                HStack(alignment: .lastTextBaseline) {
                    Column(1) {
                        hero(w.left, 44, w.state)
                        Text(w.caption).line(10.5, p.muted)
                    }
                    Spacer()
                    VStack(alignment: .trailing, spacing: 1) {
                        HStack(spacing: 4) {
                            if w.hourglass { Hourglass(p.azure, 17) }
                            p.number(TimeFormat.compact(max(0, w.resetsAt.timeIntervalSince(copy.now))), 26)
                        }
                        Text(TimeFormat.renewalCaption(w.resetsAt, now: copy.now, calendar: copy.calendar, locale: copy.locale)).line(10.5, p.muted)
                    }
                }
                .padding(.top, 10)
                meter(w, 13).padding(.top, 10)
                graph(w.chart, w.state).padding(.top, 8)
                HStack {
                    p.chip(w.state, w.verdictTitle)
                    Spacer()
                    if let m = w.multiple { p.number(NumberFormat.headroom(m), 10, p.muted) }
                }
                .padding(.top, 8)
                Text(w.verdict).set(11, p.ink).lineLimit(2).padding(.top, 5)
            }
            if let s = focus.session { row(s).padding(.top, 10) }
            otherLimits(compact: true, top: 9)
        }
    }

    private func row(_ session: WidgetSession) -> some View {
        let t = p.tone(session.state)
        return HStack(spacing: 9) {
            p.ring(session.left, t, width: 3).square(24)
            Column(1) {
                Text("5-hour session · " + (session.isIdle ? "ready" : "\(session.left.percent) left")).set(11, .semibold, p.ink)
                Text(copy.session(session)).line(9.5, session.isHot ? t.text : p.muted)
            }
            Spacer()
            if let r = session.resetsAt, r > copy.now {
                VStack(alignment: .trailing, spacing: 0) {
                    Text(TimeFormat.countdown(r.timeIntervalSince(copy.now))).set(.number(15), session.level >= .amber ? t.text : p.ink)
                    p.caps("to reset", 7)
                }
            }
        }
        .padding(9)
        .plate(11, p.groupFill, edge: p.groupBorder)
    }

    /// The Pace card's pieces beside the 5-hour session and the Burn-o-meter, at extra large (iPad).
    private var dashboard: some View {
        HStack(alignment: .top, spacing: 18) {
            Column(8) {
                header(16) { if focus.shortLabel != focus.id.displayName, let email = focus.email { p.caps(email) } }
                if let w = focus.week {
                    HStack(alignment: .lastTextBaseline) {
                        Column(1) {
                            hero(w.left, 38, w.state)
                            Text(w.shortCaption).line(10, p.muted)
                        }
                        Spacer()
                        renews(w)
                    }
                    meter(w, 11)
                    graph(w.chart, w.state)
                    otherLimits(compact: false)
                    HStack(spacing: 8) {
                        p.chip(w.state, w.verdictTitle)
                        Text(w.verdict).line(10.5, p.ink)
                    }
                } else {
                    Spacer()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            VStack(spacing: 10) {
                if let s = focus.session { medium(s).fullHeight() }
                busier.fullHeight().padding(8).plate(14, p.groupFill)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

// MARK: - 5-hour session

@MainActor
extension WidgetContext {
    @ViewBuilder
    func session(_ trackButton: AnyView?) -> some View {
        if let s = focus.session {
            switch family {
            case .systemSmall: gauge(s)
            case .systemLarge: large(s, trackButton)
            default: medium(s)
            }
        } else {
            emptyWidget("No 5-hour limit on this plan.", nil, family, p)
        }
    }

    /// The ring under the widget's name, over the forecast.
    private func gauge(_ s: WidgetSession) -> some View {
        let tone = p.tone(s.state).text
        return VStack(alignment: small ? .center : .leading, spacing: 0) {
            HStack(spacing: 5) {
                p.tile(focus.id, small ? 14 : 15)
                p.caps(small ? "5-hour" : "5-hour session", 8.5, p.muted)
                Spacer(minLength: 2)
                if small { staleNote() }
            }
            countdown(s, width: small ? 8.5 : 8).padding(.vertical, small ? 7 : 8).fullHeight()
            status(copy.session(s), s.isHot ? tone : p.muted, dot: s.isIdle ? p.muted2 : tone, size: small ? 9.5 : 9, least: 0.75)
        }
    }

    private func medium(_ s: WidgetSession) -> some View {
        HStack(spacing: 14) {
            gauge(s).frame(width: 118)
            Column(4) {
                HStack {
                    p.caps(s.isIdle ? "Last 24 hours" : "This session", 7.5)
                    Spacer()
                    staleNote()
                }
                if let chart = s.chart {
                    p.glide(chart, p.tone(s.state))
                } else {
                    Spacer()
                    Text("Sessions show here as you use them.").set(10, p.muted2)
                    Spacer()
                }
            }
        }
    }

    /// The countdown ring, the session's graph with its trail, the forecast and the recent sessions.
    private func large(_ s: WidgetSession, _ trackButton: AnyView?) -> some View {
        let tone = p.tone(s.state)
        return Column(10) {
            HStack(spacing: 6) {
                p.tile(focus.id, 16)
                Text(focus.name).set(12, .semibold, p.ink)
                p.caps("5-hour", 8.5, p.muted)
                Spacer()
                staleNote()
                trackButton
            }
            HStack(spacing: 14) {
                countdown(s, width: 9).square(112)
                Column(6) {
                    p.number(s.isIdle ? "Ready" : "\(s.left.percent) left", 26)
                    p.meter(s.tone, cells: PacingEngine.cells(remaining: s.left), height: 11)
                    Text(copy.session(s)).set(11.5, s.isHot ? tone.text : p.muted).lineLimit(2)
                }
            }
            graph(s.chart, s.state)
            if let recent = focus.recentSessions, !recent.isEmpty {
                HStack(alignment: .bottom, spacing: 5) {
                    p.caps("Recent", 7.5, p.muted)
                    HistoryBars(p.sessionBars(recent), width: 10, height: 24)
                }
                .frame(height: 28, alignment: .bottom)
            }
        }
    }
}

// MARK: - Accounts

@MainActor
extension WidgetContext {
    /// One row per account, most urgent first: week meter and percent, renewal, and the session ring.
    func accounts(_ filter: AccountsFilter, includeInactive: Bool, linked: Bool) -> some View {
        let medium = family == .systemMedium, wide = family == .systemExtraLarge
        let rows = feed.providers
            .filter { $0.hasReading && filter.admits($0) && (includeInactive || $0.isActive != false) }
            .sorted { $0.pressure(sessionWeight: 1) > $1.pressure(sessionWeight: 1) }
            .prefix(medium ? 3 : large ? 6 : 8)
        let column = { (list: ArraySlice<WidgetProvider>) in
            VStack(spacing: medium ? 6 : 9) {
                ForEach(list, id: \.key) { a in
                    let row = Column(2) {
                        overview(a)
                        if !medium, let email = a.email { Text(email).line(9.5, p.muted2).privacySensitive().padding(.leading, 36) }
                    }
                    if linked { Link(destination: URL(string: "headroom://account/\(a.key)")!) { row } } else { row }
                }
            }
        }
        return Column(0) {
            HStack(spacing: 6) {
                HeadroomMark(16)
                p.caps("Accounts", 8.5, p.muted)
                Spacer()
                staleNote(since: feed.generatedAt, spacing: 6)
            }
            .padding(.bottom, 8)
            if rows.isEmpty {
                Spacer()
                Text("No accounts yet").set(12, .semibold, p.muted).fullWidth(.center)
                Spacer()
            } else {
                let half = wide ? (rows.count + 1) / 2 : rows.count
                HStack(alignment: .top, spacing: 16) {
                    column(rows.prefix(half))
                    if wide { column(rows.dropFirst(half)) }
                }
                Spacer(minLength: 0)
            }
        }
    }
}

// MARK: - Activity

@MainActor
extension WidgetContext {
    private var series: (tokens: [Int64], caption: String, cost: Double) {
        let days = focus.daily30 ?? []
        switch family {
        case .systemMedium: return (focus.hourlyTokens, "Last 24 hours", focus.cost24hUSD)
        case .systemLarge:
            // 168 hours in four-hour bars: thin enough to read, wide enough to see.
            let hours = focus.hourly7d ?? focus.hourlyTokens
            return (stride(from: 0, to: hours.count, by: 4).map { hours[$0...].prefix(4).reduce(0, +) }, "Last 7 days",
                    focus.daily30 == nil ? focus.cost24hUSD : days.suffix(7).reduce(0) { $0 + $1.costUSD })
        default: return (days.map(\.tokens), "Last 30 days", days.reduce(0) { $0 + $1.costUSD })
        }
    }

    /// Tokens by hour (24 hours, or 7 days) or by day (30 days), with cost at API prices.
    var activity: some View {
        let s = series
        return Column(8) {
            HStack(spacing: 6) {
                p.tile(focus.id, 16)
                Text(focus.name).line(12, .semibold, p.ink)
                Spacer()
                p.caps(s.caption, 8, p.muted)
            }
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                p.number(NumberFormat.tokens(s.tokens.reduce(0, +)), 24)
                Text("tokens").set(11, p.muted)
                Spacer()
                p.number(NumberFormat.dollars(s.cost), 17)
            }
            p.hourBars(s.tokens, focus.id).fullHeight()
            if family != .systemMedium, let models = focus.topModels, !models.isEmpty {
                VStack(spacing: 4) {
                    ForEach(models, id: \.name) { m in
                        HStack {
                            Text(m.name).line(10.5, p.ink)
                            Spacer()
                            Text(NumberFormat.tokens(m.tokens)).set(.number(10.5, .medium), p.muted)
                            p.number(NumberFormat.dollars(m.costUSD), 10.5).frame(width: 64, alignment: .trailing)
                        }
                    }
                }
            }
            if family == .systemExtraLarge, let weeks = focus.pastWeeks, !weeks.isEmpty {
                HStack(alignment: .bottom, spacing: 6) {
                    p.caps("Past weeks", 7.5, p.muted)
                    HistoryBars(weeks.map { ($0.finalUsed, $0.ranOut ? p.rose : p.providerTone(focus.id, ProviderTone.pastWeek)) }, width: 12, height: 26)
                }
                .frame(height: 30, alignment: .bottom)
            }
            if let weekly = focus.planWeeklyUSD, let weekCost = focus.weekCostUSD, large {
                Text("\(NumberFormat.dollars(weekCost)) this week at API prices · plan \(NumberFormat.dollars(weekly))/wk").line(9.5, p.muted2)
            }
        }
    }
}
#endif
