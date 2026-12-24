import Foundation
import Testing
@testable import HeadroomKit

@Suite struct GlideLineTests {
    let now = Date(timeIntervalSince1970: 1_792_500_000)
    var utc: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    func glide(_ points: [GlideModel.Point], hours: Double = 48) -> GlideModel {
        GlideModel(hours: hours, windowStart: utc.startOfDay(for: now), nowT: hours, points: points, projectionEnd: .init(t: hours, remaining: 0.4), state: .onPace)
    }

    /// Clocks that disagree can put a session's start after now: its line still starts at the chart's edge.
    @Test func aSessionThatStartsAfterNowIsDrawnFromTheEdge() throws {
        let window = LimitWindow(id: LimitWindow.sessionID(), kind: .session, used: 0.3, resetsAt: now + 5.5 * 3600)
        let session = try #require(SessionForecast(window: window, now: now))
        let points = try #require(Presenter(now: now, calendar: utc).sessionModule(session, weekLeft: nil).glide).points
        #expect(points.first?.t == 0)
        #expect(points.allSatisfy { $0.t >= 0 })
    }

    /// The first of several readings at one moment is where the day started from.
    @Test func aDayStartsFromItsFirstReading() {
        let lane = Presenter(now: now, calendar: utc).dailyLane(glide([.init(t: 0, used: 0.2), .init(t: 0, used: 0.5), .init(t: 24, used: 0.6), .init(t: 48, used: 0.6)]))
        #expect(abs((lane.days.first?.used ?? 0) - 0.4) < 1e-9)
    }

    @Test func theLineBreaksAtResetsAndWhereUseMovedOverAGap() {
        let points: [GlideModel.Point] = [.init(t: 0, used: 0), .init(t: 1, used: 0.1), .init(t: 9, used: 0.1), .init(t: 20, used: 0.4), .init(t: 21, used: 0, refill: true)]
        #expect(points.runs(hours: 48).map { $0.map(\.t) } == [[0, 1, 9], [20], [21]])
    }

    @Test func gridLinesFallOnLocalHoursAndMidnights() {
        let start = utc.startOfDay(for: now) + 9.5 * 3600
        #expect(GlideGrid.lines(from: start, hours: 5, calendar: utc, margin: 0.4) == [0.5, 1.5, 2.5, 3.5, 4.5])
        #expect(GlideGrid.lines(from: start, hours: 24, calendar: utc, margin: 0.4) == [2.5, 6.5, 10.5, 14.5, 18.5, 22.5])
        #expect(GlideGrid.lines(from: start, hours: 72, calendar: utc, margin: 0.4) == [14.5, 38.5, 62.5])
    }
}
