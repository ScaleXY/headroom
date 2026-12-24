import Foundation

extension SessionLevel {
    /// Warning level for a 5-hour session's used fraction (PLAN §2.3).
    public init(used: Double, policy: PacingPolicy = .standard) {
        self = used >= policy.sessionBlocked ? .blocked : used >= policy.sessionRose ? .rose : used >= policy.sessionAmber ? .amber : .normal
    }

    /// The color a 5-hour session takes once it warns.
    public var warning: PacingState? { self == .normal ? nil : self == .amber ? .tight : .veryTight }
}

/// A 5-hour session with a forecast: the one worked out here, the feed's, or the one its Live Activity carries.
public protocol SessionOutlook {
    var used: Double { get }
    var level: SessionLevel { get }
    var outlook: SessionForecast.Outlook { get }
    var leftAtReset: Double? { get }
}

extension SessionOutlook {
    public var left: Double { max(0, 1 - used) }

    /// The forecast as a pacing color.
    public var pacingState: PacingState {
        switch outlook {
        case .idle: .plenty
        case .blocked: .veryTight
        case .runsOut: left < 0.15 ? .veryTight : .tight
        case .lasts: left < 0.10 ? .tight : .onPace
        case .comfortable: (leftAtReset ?? left) >= 0.4 ? .plenty : .onPace
        }
    }

    /// What the session is drawn in: the forecast's color until it warns, then amber and rose.
    public var state: PacingState { level.warning ?? pacingState }

    /// The forecast says you'll stop before the reset.
    public var isHot: Bool { outlook == .runsOut || outlook == .blocked }
}

/// The 5-hour session, the counterpart of `PacingAnalysis`: how much is used, how fast it's burning,
/// whether it lasts to its reset, and when it would run out.
public struct SessionForecast: Sendable, SessionOutlook {
    public enum Outlook: String, Codable, Sendable, Hashable {
        /// No session running: nothing used yet, or the last one already reset.
        case idle
        /// At this rate a good share is still left when it resets.
        case comfortable
        /// At this rate it lasts to its reset, with little to spare.
        case lasts
        /// At this rate it runs out before it resets.
        case runsOut
        /// Fully used; waiting for the reset.
        case blocked
    }

    public var level: SessionLevel = .normal
    public var used: Double = 0
    public var resetsAt: Date?
    var duration: TimeInterval = 5 * 3600
    var now: Date
    /// Used fraction per hour: the last 30 minutes when there are samples for it, else the session average.
    var burnPerHour: Double?

    var isActive: Bool { used > 0 && resetsAt.map { $0 > now } == true }
    var startedAt: Date? { isActive ? resetsAt.map { $0 - duration } : nil }
    /// Elapsed fraction of the 5 hours, 0…1.
    public var elapsed: Double { startedAt.map { min(max(now.timeIntervalSince($0), 0), duration) / duration } ?? 0 }
    var timeLeft: TimeInterval { resetsAt.map { max(0, $0.timeIntervalSince(now)) } ?? 0 }
    /// When the session runs out at `burnPerHour`, if that comes before the reset.
    public var runsOutAt: Date? {
        burnPerHour.flatMap { $0 > 0 && left / $0 * 3600 < timeLeft ? now + left / $0 * 3600 : nil }
    }
    /// Fraction left when it resets at `burnPerHour`.
    public var leftAtReset: Double? { burnPerHour.map { max(0, left - $0 * timeLeft / 3600) } }
    /// Fraction used when it resets at `burnPerHour`, until it's blocked.
    public var projectedUsed: Double? { outlook == .blocked ? nil : burnPerHour.map { min(1, used + $0 * timeLeft / 3600) } }
    public var outlook: Outlook {
        !isActive ? .idle : used >= 1 ? .blocked : runsOutAt != nil ? .runsOut
            : (leftAtReset ?? left) >= Self.comfortableLeft ? .comfortable : .lasts
    }

    public var title: String {
        ["5-hour session", "5-hour session getting tight", "5-hour session nearly used", "5-hour limit reached"][level.rawValue]
    }

    /// Share left at the reset above which the outlook reads as comfortable.
    public static let comfortableLeft = 0.25

    /// The recent burn: change over the last 30 minutes when samples cover it, otherwise the
    /// average since the session began. Needs 10 minutes of session to say anything.
    private static func burnRate(samples: [UsageSample], used: Double, start: Date, now: Date) -> Double? {
        let elapsed = now.timeIntervalSince(start), average = used / (elapsed / 3600), recent = now - 1800
        guard elapsed >= 600 else { return nil }
        let before = samples.filter { $0.time >= start && $0.time <= recent }.max { $0.time < $1.time }
        guard let before, recent > start else { return average }
        // A recent burn of zero is real (a pause), but don't let one quiet half hour hide a heavy session.
        return max(max(0, used - before.used) / (now.timeIntervalSince(before.time) / 3600), average * 0.5)
    }
}

extension SessionForecast {
    /// Nil when there's no session window. A session whose reset time has passed reads as fresh (0%).
    public init?(window: LimitWindow?, samples: [UsageSample] = [], now: Date, policy: PacingPolicy = .standard) {
        guard let window, window.kind == .session else { return nil }
        self.init(resetsAt: window.resetsAt, duration: window.effectiveDuration, now: now)
        if resetsAt.map({ $0 > now }) ?? true { used = window.used }
        level = SessionLevel(used: used, policy: policy)
        if let startedAt { burnPerHour = Self.burnRate(samples: samples, used: used, start: startedAt, now: now) }
    }
}
