import Foundation
import Testing
@testable import HeadroomKit

@Suite("TimeFormat")
struct TimeFormatTests {
    let now = PT.date(2026, 10, 20, 10, 2) // Tuesday
    let hour = 3600.0, day = 86400.0

    /// How a surface showing `now` (or `time`) writes dates.
    func at(_ time: Date? = nil, _ locale: Locale = PT.locale, _ calendar: Calendar = PT.calendar) -> Presenter {
        Presenter(now: time ?? now, calendar: calendar, locale: locale)
    }

    func october(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date { PT.date(2026, 10, day, hour, minute) }

    @Test func compact() {
        PT.each([20: "<1m", 48 * 60: "48m", 20 * hour - 120: "20h", 47 * hour: "47h", 2 * day: "2d", 4 * day + 3 * hour: "4d",
                 47.75 * hour: "2d", // where hours would round to 48, not a day short
                 hour - 10: "1h", -5: "<1m"], TimeFormat.compact)
    }

    @Test func countdown() {
        PT.each([48 * 60: "48m", 72 * 60: "1:12", 90: "2m", 30: "<1m", hour: "1:00"], TimeFormat.countdown)
    }

    @Test func freshness() {
        PT.each([10: "now", 125: "2m", 3 * hour + 5: "3h", 2 * day: "2d"]) { TimeFormat.freshness(since: now.addingTimeInterval(-$0), now: now) }
    }

    @Test func spokenSpan() {
        PT.each([21 * hour: "21 hours", hour: "1 hour", 45 * 60: "45 minutes", 4 * day: "4 days"], TimeFormat.spokenSpan)
    }

    @Test func renewIn() {
        PT.each([76 * hour: "3 days", 166 * hour: "7 days", 36 * hour: "2 days", 30 * hour: "1 day", 24 * hour: "1 day", 20 * hour + 600: "20 hours",
                 hour: "1 hour", 45 * 60: "45 min", 10: "1 min", -5: "1 min"], TimeFormat.renewIn)
    }

    // The tag's second line: the day and a short clock.
    @Test func renewalDate() {
        PT.each([october(23, 14): "Fri 2 PM", october(21, 6): "tomorrow 6 AM", october(20, 16): "today 4 PM", october(23, 14, 30): "Fri 2:30 PM",
                 october(27, 8): "Oct 27 8 AM"]) { at().shortDayTime($0) }
    }

    @Test func clocks() {
        let six = october(21, 6)
        #expect(at().clock(six) == "6:00 AM")
        PT.each([six: "6 AM", october(20, 12, 30): "12:30 PM"]) { at().shortClock($0) }
        #expect(at().weekdayShort(six) == "Wed")
        #expect(at().weekdayLong(six) == "Wednesday")
        #expect(at().monthDay(six) == "Oct 21")
    }

    // On a 24-hour clock the hour alone is a bare number ("renews tomorrow at 06", "Fri 14"): the minutes stay.
    @Test func a24HourClockKeepsItsMinutes() {
        PT.each(["en_GB": "6:00", "en_US@hours=h23": "06:00", "sv_SE": "6:00"]) { at(nil, Locale(identifier: $0)).shortClock(october(21, 6)) }
        PT.each(["en_GB": "tomorrow at 6:00", "en_US@hours=h23": "tomorrow at 06:00", "sv_SE": "tomorrow at 6:00"]) {
            at(nil, Locale(identifier: $0)).relative(october(21, 6))
        }
        let locale = Locale(identifier: "en_GB")
        var british = PT.calendar
        british.locale = locale
        #expect(at(nil, locale, british).shortClock(october(21, 15)) == "15:00")
        #expect(at(nil, locale, british).shortDayTime(october(23, 14)) == "Fri 14:00")
    }

    // A forecast that divided by nearly nothing: no trap in the `Int` conversion.
    @Test func aDurationThatIsNotANumberStillReads() {
        PT.each([.infinity: "36500d", .nan: "<1m", -.infinity: "<1m"], TimeFormat.compact)
        #expect(TimeFormat.countdown(.infinity).hasSuffix(":00"))
        #expect(TimeFormat.spokenSpan(.infinity) == "36500 days")
    }

    @Test func renewalCaption() {
        PT.each([october(21, 6): "renews Wed 6:00 AM", october(24, 13): "renews Sat 1:00 PM", PT.date(2026, 11, 3, 13): "renews Nov 3"]) {
            at().renewalCaption($0)
        }
    }

    @Test func relative() {
        PT.each([october(20, 12, 30): "today at 12:30 PM", october(21, 6): "tomorrow at 6 AM", october(23, 16): "Friday 4 PM", october(30, 16): "Oct 30 at 4 PM"]) {
            at().relative($0)
        }
    }

    @Test func dayOffsetAcrossMidnight() {
        let lateNight = october(20, 23, 50)
        PT.each([october(21, 0, 10): 1, lateNight: 0]) { at(lateNight).dayOffset($0) }
    }
}
