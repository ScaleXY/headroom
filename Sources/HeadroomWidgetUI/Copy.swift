import Foundation
import HeadroomKit

/// Widget copy, in the popover's voice and with its formatters.
public struct Copy {
    public var now: Date
    public var calendar = Calendar.current
    public var locale = Locale.current

    public init(now: Date) { self.now = now }
    init(now: Date, _ environment: (calendar: Calendar, locale: Locale)) {
        self.now = now; (calendar, locale) = environment
    }

    /// "10:41 AM" today, "Thu 6 PM" later.
    public func when(_ date: Date) -> String {
        isToday(date) ? clock(date) : TimeFormat.shortDayTime(date, now: now, calendar: calendar, locale: locale)
    }

    func clock(_ date: Date) -> String { TimeFormat.shortClock(date, calendar: calendar, locale: locale) }
    func isToday(_ date: Date) -> Bool { TimeFormat.dayOffset(date, now: now, calendar: calendar) == 0 }

    /// What a dial's needle means, in a few words, and the zone it's in. A forecast the reading
    /// carries (the session's, the Pace graph's) is said in its own words, so the widgets agree.
    public func burn(_ r: BurnReading) -> (text: String, state: PacingState?) {
        if r.isOut { return (r.resetsAt.map { "Out · back \(when($0))" } ?? "Out", .veryTight) }
        let idle = "Idle · \(r.left.percent) left"
        if r.idle { return (idle, nil) }
        guard let ratio = r.burn.ratio, let perHour = r.burn.perHour else { return ("Gathering history…", nil) }
        if ratio < 0.02 { return (idle, nil) }
        let text = if let at = r.runsOutAt {
            "Runs out \(when(at))"
        } else if let left = r.leftAtReset {
            atReset(left)
        } else if ratio < 1, let resetsAt = r.resetsAt {
            atReset(r.left - perHour * resetsAt.timeIntervalSince(now) / 3600)
        } else {
            "Runs out \(when(now.addingTimeInterval(r.left / perHour * 3600)))"
        }
        return (text, BurnGauge.state(ratio))
    }

    /// "70% left at the reset", or "Lasts to the reset" when next to nothing would be.
    func atReset(_ left: Double) -> String { left >= 0.005 ? "\(left.percent) left at the reset" : "Lasts to the reset" }

    /// The session's forecast line, as the Pace card says it.
    public func session(_ s: WidgetSession) -> String {
        switch s.outlook {
        case .idle: "Starts with your next prompt"
        case .blocked: s.resetsAt.map { "Back at \(clock($0))" } ?? "Used up"
        case .runsOut: s.runsOutAt.map { "Runs out \(when($0))" } ?? "Runs out before the reset"
        case .lasts: "Lasts to the reset"
        case .comfortable: s.leftAtReset.map(atReset) ?? "Plenty for this session"
        }
    }

    /// "renews in 20h".
    public func renews(_ date: Date) -> String { "renews in " + TimeFormat.compact(max(0, date.timeIntervalSince(now))) }

    public func ago(_ date: Date) -> String {
        let f = TimeFormat.freshness(since: date, now: now)
        return f == "now" ? "just now" : "\(f) ago"
    }

    /// Nothing has come from the Macs for a while.
    func isStale(_ date: Date) -> Bool { now.timeIntervalSince(date) > 20 * 60 }
}

/// One limit as a dial reads it: how fast it's going, and the forecast the session ring and the
/// Pace graph show, so every widget tells the same story.
public struct BurnReading {
    public var label: String
    public var burn: WidgetBurn
    var left: Double
    var resetsAt: Date?
    var idle = false
    var runsOutAt: Date?
    var leftAtReset: Double?

    var isOut: Bool { left <= 0.0005 }
    /// The needle: the burn against the rate that lasts, `.infinity` once nothing is left.
    var ratio: Double? { isOut ? .infinity : idle ? 0 : burn.ratio }

    public init(_ s: WidgetSession) {
        label = "5-hour"; burn = s.burn; left = s.left; resetsAt = s.resetsAt; idle = s.isIdle
        runsOutAt = s.runsOutAt; leftAtReset = s.leftAtReset
    }

    /// `forecast: false` goes by the burn alone, whatever the graph says.
    public init(_ w: WidgetWeek, forecast: Bool = true) {
        label = w.shortName; burn = w.burn; left = w.left; resetsAt = w.resetsAt
        guard forecast, let c = w.chart else { return }
        if c.runsOut { runsOutAt = c.start.addingTimeInterval(c.endT * 3600) } else { leftAtReset = c.endRemaining }
    }
}
