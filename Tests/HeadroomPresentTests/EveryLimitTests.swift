import Foundation
import Testing
import HeadroomKit
@testable import HeadroomPresent

/// Which limit leads the card, what the others say, and the words that go with it.
@MainActor @Suite struct EveryLimitTests {
    static var calendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        c.locale = Locale(identifier: "en_US")
        return c
    }
    let now = Demo.now
    var presenter: Presenter { Presenter(now: now, calendar: Self.calendar, locale: Locale(identifier: "en_US")) }

    func input(_ name: String) throws -> PaceInput {
        try #require(Demo.everyLimitScenarios(now: now).first { $0.name.hasSuffix(name) }?.inputs.first)
    }
    func card(_ name: String) throws -> PaceCardModel { presenter.paceCard(try input(name)) }
    func names(_ c: PaceCardModel) -> [String] { c.siblings.map(\.name) }

    // MARK: Who leads

    @Test func theWeekLeadsWhileTheModelIsRoomyOrIdle() throws {
        let c = try card("calm")
        #expect(c.hero?.percentLeft == 61)
        #expect(names(c) == ["5-hour", "Fable"])
        #expect(c.siblings[1].quiet && c.siblings[1].warning == nil)
        #expect(c.verdict?.title == "On track")
    }

    @Test func aModelInUseAndTighterTakesTheLead() throws {
        let c = try card("fable-leads")
        #expect(c.hero?.percentLeft == 12)
        #expect(c.hero?.captions.first == ["Fable left this week"])
        #expect(names(c) == ["5-hour", "This week"])
        #expect(c.verdict?.title == "Very tight · Fable")
        #expect(c.verdict?.primary.hasPrefix("Fable runs out first, around") == true)
        #expect(c.verdict?.secondary == "Your week is fine: 61% left for other models.")
    }

    @Test func aModelThatIsOutLeadsOnlyWhileInUse() throws {
        let used = try card("fable-out")
        #expect(used.hero?.percentLeft == 0)
        #expect(used.verdict?.title == "Fable is out")
        #expect(used.callout?.kind == .limitOut)
        let idle = try card("fable-out-quiet")
        #expect(idle.hero?.percentLeft == 61 && idle.callout == nil)
        #expect(idle.siblings.last?.percentLeft == 0 && idle.siblings.last?.warning == nil)
        #expect(idle.verdict?.secondary.contains("you're on other models") == true)
    }

    @Test func theSessionNeverLeads() throws {
        for name in ["session-rose", "session-hit"] {
            let c = try card(name)
            #expect(c.hero?.percentLeft == 61)
            #expect(c.session != nil && c.siblings.first?.kind == .session)
        }
        #expect(try card("session-hit").verdict?.title == "Paused")
    }

    @Test func everythingWaitsForAWeekThatIsOut() throws {
        let c = try card("week-out")
        #expect(c.hero?.percentLeft == 0 && c.siblings.allSatisfy(\.moot))
        #expect(c.verdict?.title == "Out for the week")
        #expect(c.glide?.ghosts.isEmpty == true)
    }

    @Test func withoutAWeekTheModelLeadsInUseOrNot() throws {
        for name in ["team-session", "team-quiet"] {
            let c = try card(name)
            #expect(c.hero?.captions.first == ["Fable left this week"])
            #expect(c.gapNote == "No weekly limit on other models.")
        }
    }

    // MARK: The chart

    @Test func limitsShareAnAxisOnlyWhenTheyRenewTogether() throws {
        let together = try #require(try card("fable-leads").glide)
        #expect(together.ghosts.map(\.label) == ["Week 61%"] && together.ticks.isEmpty)
        let apart = try #require(try card("renewals-differ").glide)
        #expect(apart.ghosts.isEmpty)
        #expect(apart.ticks.count == 1 && apart.ticks[0].t == 87)
        #expect(apart.ticks[0].label.hasPrefix("FABLE RENEWS "))
    }

    // MARK: The same lead everywhere

    @Test func theMenuBarAndWidgetsShowTheCardsNumber() throws {
        for s in Demo.everyLimitScenarios(now: now) {
            for input in s.inputs {
                var p = presenter
                p.options.showPercent = true
                let left = try #require(p.paceCard(input).hero?.percentLeft)
                let bar = try #require(p.menuBar(input)?.model)
                let feed = WidgetFeedBuilder(now: now).provider(input, presenter: p, outage: nil)
                #expect(bar.percent == "\(left)%", "\(s.name)")
                #expect(bar.scope == feed.week?.scope, "\(s.name)")
                #expect(Int(((feed.week?.left ?? -1) * 100).rounded()) == left, "\(s.name)")
                #expect(feed.limits?.count == p.paceCard(input).siblings.filter { $0.kind != .session }.count, "\(s.name)")
            }
        }
        #expect(presenter.menuBar(try input("fable-leads"))?.model.scope == "Fable")
        // Other models still work: nothing is paused.
        #expect(presenter.menuBar(try input("fable-out"))?.model.blockedCountdown == nil)
    }
}
