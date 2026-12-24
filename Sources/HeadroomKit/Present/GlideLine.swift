import Foundation

// How a glide is drawn, the same on the Mac, in the widgets and on the phone: which readings make its line, where the
// line breaks, and where the grid goes. Each surface puts the hours and shares on its own canvas.

extension [GlideModel.Point] {
    /// The readings up to now, in order.
    public func past(_ now: Double) -> Self { filter { $0.t >= 0 && $0.t <= now + 0.01 }.sorted { $0.t < $1.t } }

    /// At most one per 56th of a window `hours` long (plus the last), so the curve stays smooth.
    public func thinned(hours: Double) -> Self {
        enumerated().reduce(into: []) { kept, next in
            if next.offset == count - 1 || kept.last.map({ next.element.t - $0.t >= hours / 56 }) ?? true { kept.append(next.element) }
        }
    }

    /// The smooth stretches of the line: a new one after a reset (`refill`), and after a gap of over 2 hours, or a sixth of
    /// a short window, when usage moved across it. Flat over a gap (Mac asleep or off), nothing happened.
    public func runs(hours: Double) -> [Self] {
        let runs = reduce(into: [Self]()) { runs, p in
            if let last = runs.last?.last, !p.refill, p.t - last.t <= Swift.min(2, hours / 6) || abs(p.used - last.used) < 0.005 {
                runs[runs.count - 1].append(p)
            } else {
                runs.append([p])
            }
        }
        return runs.map { $0.thinned(hours: hours) }
    }
}

public enum GlideGrid {
    /// A window this long is lined and labeled by the hour, and past the second by the week.
    public static let hourly = 30.0, weekly = 240.0

    /// Hours since `start` where the upright lines go: each full hour, or over a day every fourth, on local hours that divide
    /// evenly (12, 4, 8…); each local midnight; or a midnight every seven days. Hours keep `margin` from both ends.
    public static func lines(from start: Date, hours: Double, calendar: Calendar, margin: Double) -> [Double] {
        if hours <= hourly {
            let step: Double = hours <= 12 ? 1 : 4, first = calendar.dateInterval(of: .hour, for: start)?.end ?? start
            let past = Double(calendar.component(.hour, from: first)).truncatingRemainder(dividingBy: step)
            return stride(from: first.hours(since: start) + (past == 0 ? 0 : step - past), to: hours - margin, by: step).filter { $0 > margin }
        }
        let midnight = calendar.nextDate(after: start, matching: DateComponents(hour: 0, minute: 0), matchingPolicy: .nextTime)
        return sequence(first: midnight ?? .distantFuture) { calendar.date(byAdding: .day, value: hours > weekly ? 7 : 1, to: $0) }
            .lazy.map { $0.hours(since: start) }.prefix { $0 < hours }.filter { $0 > 0.01 }
    }
}
