import Foundation
import HeadroomKit

/// Sample feeds: the widget gallery's preview and every state the review renders cover.
public enum WidgetSamples {
    public enum Scenario: String, CaseIterable, Sendable {
        /// A busy afternoon: the session in the redline, the week a little fast.
        case busy
        /// Cruising: both well under the lasting pace.
        case calm
        /// The 5-hour session used up, waiting for its reset.
        case blocked
        /// Nothing running right now.
        case idle
        /// Claude and Codex side by side.
        case both

        /// Each account: the week's share left with its recent and average burn (as multiples of the
        /// rate that lasts), then the session's share used, its burn and the hours it has run.
        fileprivate var accounts: [(week: (left: Double, burn: Double, average: Double), session: (used: Double, burn: Double, hours: Double))] {
            switch self {
            case .busy: [((0.62, 1.3, 0.8), (0.84, 2.2, 3.2))]
            case .calm: [((0.82, 0.55, 0.45), (0.31, 0.6, 2.1))]
            case .blocked: [((0.41, 1.7, 1.1), (1, 0, 4.1))]
            case .idle: [((0.74, 0, 0.6), (0, 0, 0))]
            case .both: [((0.82, 0.7, 0.5), (0.46, 0.9, 1.8)), ((0.27, 1.9, 1.2), (0.58, 1.1, 2.6))]
            }
        }
    }

    public static func feed(_ scenario: Scenario, now: Date = Date()) -> WidgetFeed {
        WidgetFeed(generatedAt: now, providers: zip([Provider.claude, .codex], scenario.accounts).map { provider, a in
            let session = session(now: now, used: a.session.used, burn: a.session.burn, elapsed: a.session.hours)
            // Tokens in the working hours, next to none at night.
            let hourly = (0..<24).map { h -> Int64 in
                guard works(now.addingTimeInterval(Double(h - 23) * 3600)) else { return h % 3 == 0 ? 40_000 : 0 }
                return Int64(900_000 + 1_400_000 * abs(sin(Double(h) * 1.7)))
            }
            let tokens = hourly.reduce(0, +)
            return WidgetProvider(id: provider, plan: provider == .claude ? "MAX" : "PRO", readingAt: now,
                                  week: week(now: now, left: a.week.left, burn: a.week.burn, average: a.week.average), session: session,
                                  hourlyTokens: hourly, tokens24h: tokens, cost24hUSD: Double(tokens) / 1_000_000 * 1.9, weekCostUSD: 214.6,
                                  blockedUntil: scenario == .blocked ? session.resetsAt : nil)
        })
    }

    private static func works(_ date: Date) -> Bool { (9...23).contains(Calendar.current.component(.hour, from: date)) }

    /// A believable week: busy days, quiet nights.
    private static func week(now: Date, left: Double, burn: Double, average: Double) -> WidgetWeek {
        let cal = Calendar.current
        // The week renews at the next 6 AM, five days from now: two and a bit days in.
        let resetsAt = (cal.nextDate(after: now, matching: DateComponents(hour: 6, minute: 0), matchingPolicy: .nextTime) ?? now).addingTimeInterval(4 * 86400)
        let start = resetsAt.addingTimeInterval(-7 * 86400), hoursLeft = resetsAt.timeIntervalSince(now) / 3600
        let nowT = now.timeIntervalSince(start) / 3600, lasting = left / hoursLeft, perHour = burn * lasting, multiple = left / (hoursLeft / 168)
        let state: PacingState = multiple >= 1.35 ? .plenty : multiple >= 0.95 ? .onPace : multiple >= 0.75 ? .tight : .veryTight

        // Usage piles up in the working hours.
        var sum = 0.0
        let raw = stride(from: 0, through: nowT, by: 0.5).map { t in
            sum += works(start.addingTimeInterval(t * 3600)) ? 1 + 0.6 * sin(t * 0.9) * sin(t * 0.37) : 0.05
            return (t, sum)
        }
        let points = raw.map { WidgetPoint(t: $0.0, u: $0.1 / max(sum, 0.001) * (1 - left)) }
        let runsOut = burn >= 1, lasts = left / max(perHour, 0.0001)
        let verdict = runsOut
            ? "At this rate you run out \(TimeFormat.shortDayTime(now.addingTimeInterval(lasts * 3600), now: now, calendar: cal, locale: .current)), ahead of the renewal."
            : "On track to renew with room to spare. Spend it before it renews \(TimeFormat.weekdayShort(resetsAt, calendar: cal, locale: .current))."
        return WidgetWeek(
            caption: "left this week", left: left, state: state, multiple: (multiple * 10).rounded() / 10,
            cells: max(1, Int((left * 5).rounded())), caret: hoursLeft / 168, resetsAt: resetsAt, hourglass: state == .plenty && hoursLeft < 48,
            verdictTitle: state.title, verdict: verdict,
            burn: WidgetBurn(perHour: perHour, averagePerHour: average * lasting, lastingPerHour: lasting),
            chart: WidgetChart(start: start, hours: 168, nowT: nowT, points: BurnGauge.thin(points, limit: 160), endT: runsOut ? nowT + lasts : 168,
                               endRemaining: runsOut ? 0 : max(0, left - average * lasting * hoursLeft), runsOut: runsOut, evenFrom: 0))
    }

    /// A running session, graphed start to reset; between sessions, two earlier ones (one ran dry)
    /// as the 24-hour trail. The app's feed draws them the same way.
    private static func session(now: Date, used: Double, burn: Double, elapsed: Double) -> WidgetSession {
        guard used > 0 else {
            let start = now.addingTimeInterval(-24 * 3600)
            // Hours before now, the peak, and the hours to it.
            let trail = [(ago: 15.5, peak: 0.62, rise: 3.6), (8.2, 1.0, 3.1)].flatMap { s in
                let at = 24 - s.ago
                return (0...12).map { i in
                    let f = Double(i) / 12
                    return WidgetPoint(t: at + s.rise * f, u: s.peak * (f * f * (3 - 2 * f)))
                } + [WidgetPoint(t: at + 5, u: s.peak), WidgetPoint(t: at + 5, u: 0, refill: true)]
            }
            return WidgetSession(used: 0, resetsAt: nil, startedAt: nil, level: .normal, outlook: .idle, runsOutAt: nil, leftAtReset: nil,
                                 burn: WidgetBurn(perHour: 0, averagePerHour: nil, lastingPerHour: 1),
                                 chart: WidgetChart(start: start, hours: 24, nowT: 24, points: trail, endT: 24, endRemaining: 1, runsOut: false, evenFrom: nil))
        }
        let start = now.addingTimeInterval(-elapsed * 3600), reset = start.addingTimeInterval(5 * 3600)
        let left = 1 - used, hoursLeft = reset.timeIntervalSince(now) / 3600
        let lasting = max(0, left) / max(hoursLeft, 0.01), perHour = burn * lasting, blocked = used >= 1, runsOut = !blocked && burn >= 1
        let runsOutAt = runsOut ? now.addingTimeInterval(left / max(perHour, 0.0001) * 3600) : nil
        let leftAtReset = blocked || runsOut ? nil : max(0, left - perHour * hoursLeft)
        let points = (0...14).map { i in
            let f = Double(i) / 14
            return WidgetPoint(t: elapsed * f, u: used * pow(f, 1.4))
        }
        return WidgetSession(
            used: used, resetsAt: reset, startedAt: start, level: blocked ? .blocked : used >= 0.9 ? .rose : used >= 0.75 ? .amber : .normal,
            outlook: blocked ? .blocked : runsOut ? .runsOut : (leftAtReset ?? 0) >= SessionForecast.comfortableLeft ? .comfortable : .lasts,
            runsOutAt: runsOutAt, leftAtReset: leftAtReset,
            burn: WidgetBurn(perHour: perHour, averagePerHour: used / max(elapsed, 0.1), lastingPerHour: lasting),
            chart: WidgetChart(start: start, hours: 5, nowT: elapsed, points: points, endT: runsOutAt.map { $0.timeIntervalSince(start) / 3600 } ?? 5,
                               endRemaining: runsOut ? 0 : leftAtReset ?? max(0, left), runsOut: runsOut, evenFrom: nil))
    }
}
