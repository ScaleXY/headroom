import Foundation
import Testing
@testable import HeadroomKit

@Suite("Session and urgency")
struct PacingUrgencyTests {
    let now = PT.date(2026, 10, 20, 10, 2)

    @Test func sessionLevels() {
        PT.each([0.74: .normal, 0.75: .amber, 0.89: .amber, 0.90: .rose, 0.99: .rose, 1.0: .blocked]) { SessionLevel(used: $0) }
    }

    @Test func sessionStatus() throws {
        let w = LimitWindow(id: "session", kind: .session, used: 0.84, resetsAt: now.addingTimeInterval(48 * 60))
        let s = try #require(SessionForecast(window: w, now: now))
        #expect(s.level == .amber)
        #expect(abs(s.left - 0.16) < 1e-9)
        #expect(abs(s.timeLeft - 48 * 60) < 0.001)
        #expect(s.title == "5-hour session getting tight")
        #expect(SessionForecast(window: PT.weekly(used: 0.1, resetsAt: now), now: now) == nil)
        // A session whose reset has passed reads as fresh.
        let stale = LimitWindow(id: "session", kind: .session, used: 1, resetsAt: now.addingTimeInterval(-60))
        #expect(SessionForecast(window: stale, now: now)?.level == .normal)
    }

    func session(_ used: Double) -> SessionForecast {
        SessionForecast(level: SessionLevel(used: used), used: used, resetsAt: now.addingTimeInterval(3600), now: now)
    }

    @Test func headlineOrder() {
        let inAnHour = now.addingTimeInterval(3600)
        let cases: [(UrgencyInput, ProviderHeadline)] = [
            (.init(provider: .claude, pacing: .plenty, session: session(1.0), weeklyExhausted: true), .blocked(reason: .session, until: inAnHour)),
            (.init(provider: .claude, pacing: .veryTight, session: session(0.95), weeklyExhausted: true, weeklyResetsAt: now), .blocked(reason: .weekly, until: now)),
            (.init(provider: .claude, pacing: .onPace, session: session(0.2), blockedCaps: [LimitWindow(id: "fable", kind: .modelWeekly, label: "Fable", used: 1, resetsAt: nil)]),
             .blocked(reason: .modelCap("Fable"), until: nil)),
            (.init(provider: .codex, pacing: .onPace, majorOutage: "Codex major outage"), .blocked(reason: .outage("Codex major outage"), until: nil)),
            (.init(provider: .codex, pacing: .plenty, session: session(0.92)), .session(level: .rose, resetsAt: inAnHour)),
            (.init(provider: .codex, pacing: .tight, session: session(0.5)), .weekly(.tight)),
        ]
        for (input, headline) in cases { #expect(UrgencyResolver.headline(input) == headline) }
    }

    @Test func mostUrgent() {
        func claude(_ pacing: PacingState, _ used: Double? = nil) -> UrgencyInput { .init(provider: .claude, pacing: pacing, session: used.map(session)) }
        func codex(_ pacing: PacingState, _ used: Double? = nil, hourglass: Bool = false) -> UrgencyInput {
            .init(provider: .codex, pacing: pacing, hourglass: hourglass, session: used.map(session))
        }
        let cases: [(String, [UrgencyInput], Provider?)] = [
            ("a session warning beats pacing", [claude(.veryTight, 0.3), codex(.plenty, 0.8)], .codex),
            ("blocked beats a warning", [claude(.plenty, 1.0), codex(.plenty, 0.8)], .claude),
            ("the tightest pacing", [claude(.tight), codex(.veryTight)], .codex),
            ("a tie is Claude's", [claude(.onPace), codex(.onPace)], .claude),
            ("about to waste allowance", [claude(.onPace), codex(.plenty, hourglass: true)], .codex),
            ("closest to its session limit", [codex(.plenty, 0.8), claude(.plenty, 0.9)], .claude),
            ("nobody", [], nil),
        ]
        for (why, inputs, provider) in cases { #expect(UrgencyResolver.mostUrgent(inputs) == provider, "\(why)") }
    }
}
