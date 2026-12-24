import HeadroomKit
import SwiftUI
#if canImport(ActivityKit) && os(iOS)
import ActivityKit

/// The session Live Activity: one per account.
public struct SessionActivityAttributes: ActivityAttributes {
    public typealias ContentState = SessionActivityState
    public var accountID: String
    public var provider: Provider
    public var shortLabel: String

    public init(accountID: String, provider: Provider, shortLabel: String) {
        self.accountID = accountID; self.provider = provider; self.shortLabel = shortLabel
    }
}
#endif

/// What the 5-hour session Live Activity shows. Small (well under ActivityKit's 4 KB), and built
/// so the activity stays right between updates: the countdown ticks on its own and the forecast
/// is a fixed time, not a moving duration.
public struct SessionActivityState: Codable, Hashable, Sendable, SessionOutlook {
    public var used: Double
    public var resetsAt: Date
    public var level: SessionLevel
    public var outlook: SessionForecast.Outlook
    var runsOutAt: Date?
    public var leftAtReset: Double?
    var weekLeft: Double?
    var weekState: PacingState?
    public var updatedAt: Date
    var sourceDevice: String?

    /// The state for an account in the feed, or nil when no session is running.
    public static func from(_ p: WidgetProvider, generatedAt: Date) -> SessionActivityState? {
        guard let s = p.session, let resetsAt = s.resetsAt, !s.isIdle else { return nil }
        return SessionActivityState(used: s.used, resetsAt: resetsAt, level: s.level, outlook: s.outlook,
                                    runsOutAt: s.runsOutAt, leftAtReset: s.leftAtReset, weekLeft: p.week?.left, weekState: p.week?.state,
                                    updatedAt: p.readingAt ?? generatedAt, sourceDevice: p.sourceDevice)
    }

    public var left: Double { max(0, 1 - used) }

    /// What the activity ends on: the session is back, from now when it came back ahead of its reset.
    public func over(at now: Date) -> SessionActivityState {
        var s = self
        (s.used, s.level, s.outlook, s.runsOutAt, s.leftAtReset) = (0, .normal, .idle, nil, nil)
        s.resetsAt = min(resetsAt, now)
        return s
    }

    /// The forecast in a line.
    public func forecast(_ copy: Copy) -> String {
        if resetsAt <= copy.now { return "Session's back · 100% available" }
        switch outlook {
        case .blocked: return "Used up · back \(copy.when(resetsAt))"
        case .runsOut:
            guard let runsOutAt else { return "Runs out before the reset" }
            let early = resetsAt.timeIntervalSince(runsOutAt)
            return "Runs out ~\(copy.when(runsOutAt))" + (early >= 60 ? ", \(TimeFormat.countdown(early)) early" : "")
        case .lasts: return "Lasts to the reset"
        case .comfortable: return leftAtReset.map(copy.atReset) ?? "Plenty for this session"
        case .idle: return "Starts with your next prompt"
        }
    }
}

/// The session's Live Activity in each of its places. All of them are dark.
public struct SessionActivityView: View {
    var place: ActivityPlace, provider: Provider, label: String, state: SessionActivityState, now: Date

    public init(_ place: ActivityPlace, provider: Provider, label: String, state: SessionActivityState, now: Date = Date()) {
        self.place = place; self.provider = provider; self.label = label; self.state = state; self.now = now
    }

    @Environment(\.calendar) private var calendar
    @Environment(\.locale) private var locale
    @Environment(\.staticTimers) private var staticTimers
    private let p = Palette(.dark)
    private var copy: Copy { Copy(now: now, calendar: calendar, locale: locale) }
    private var tone: Tone { p.tone(state.state) }
    private var countdown: Countdown { Countdown(now: now, to: state.resetsAt) }
    private var warns: Bool { state.level >= .amber }

    public var body: some View {
        content.environment(\.colorScheme, .dark)
    }

    @ViewBuilder
    private var content: some View {
        switch place {
        case .lockScreen: lockScreen
        case .watch:
            HStack(spacing: 8) {
                ZStack {
                    p.ring(state.left, tone, width: 4)
                    provider.mark.fill(p.providerTone(provider)).square(12)
                }
                .square(36)
                Column(0) {
                    countdown.font(.number(17))
                    Text("\(state.left.percent) left · 5H").set(11, .medium, .secondary)
                }
            }
        case .leading:
            HStack(spacing: 6) {
                p.ring(state.left, tone, width: 3).square(28)
                Text(state.left.percent).font(.number(17))
            }
        case .center: Text(label).font(.fixed(13, .semibold)).lineLimit(1)
        case .trailing: countdown.font(.number(17)).frame(maxWidth: 90, alignment: .trailing)
        case .bottom:
            Column(6) {
                p.meter(state.state, cells: PacingEngine.cells(remaining: state.left), height: 9)
                HStack {
                    Text(state.forecast(copy)).line(12, p.muted)
                    Spacer()
                    week
                }
            }
        case .compactLeading: provider.mark.fill(warns ? tone.text : p.providerTone(provider)).square(16)
        case .compactTrailing:
            countdown.font(.number(14)).foregroundStyle(warns ? tone.text : .white).frame(maxWidth: 64)
        case .minimal: p.ring(state.left, tone, width: 2.5)
        }
    }

    @ViewBuilder
    private var week: some View {
        if let left = state.weekLeft, let pacing = state.weekState { p.number("Week \(left.percent)", 11, p.tone(pacing).text) }
    }

    private var lockScreen: some View {
        let back = state.resetsAt <= now, left = back ? 1 : state.left
        return Column(10) {
            HStack(spacing: 8) {
                p.tile(provider, 22)
                p.heading(label, "5-hour session")
                Spacer()
                VStack(alignment: .trailing, spacing: 0) {
                    if back {
                        Text("Back").set(24, .semibold, p.azure)
                    } else {
                        countdown.font(.number(24)).foregroundStyle(warns ? tone.text : p.ink)
                            .multilineTextAlignment(.trailing).frame(maxWidth: 120, alignment: .trailing)
                    }
                    p.caps(back ? "ready" : "to reset")
                }
            }
            HStack(spacing: 10) {
                p.meter(back ? .plenty : state.state, cells: PacingEngine.cells(remaining: left), height: 11)
                p.number(left.percent, 15).frame(width: 44, alignment: .trailing)
            }
            HStack(spacing: 6) {
                if warns, !back { WarningGlyph(tone.text, ink: p.cardSolid, size: 11) }
                Text(state.forecast(copy)).line(12, state.outlook == .runsOut && !back ? tone.text : p.muted)
                Spacer(minLength: 4)
                week
            }
            // The system keeps the age counting: the activity itself is only redrawn when a sync wakes the app.
            let ago = staticTimers ? Text(copy.ago(state.updatedAt))
                : Text(.currentDate, format: .reference(to: state.updatedAt, allowedFields: [.minute, .hour, .day], maxFieldCount: 1))
            Text("Updated \(ago)\(state.sourceDevice.map { " · \($0)" } ?? "")").set(10, p.muted2)
        }
        .padding(14)
    }
}
