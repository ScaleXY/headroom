import Foundation

extension SessionLevel {
    /// Warning level for a 5-hour session's used fraction (PLAN §2.3).
    public init(used: Double, policy: PacingPolicy = .standard) {
        self = used >= policy.sessionBlocked ? .blocked : used >= policy.sessionRose ? .rose : used >= policy.sessionAmber ? .amber : .normal
    }
}

/// The 5-hour session at a glance: the row, the banner and the menu-bar timer all read this.
public struct SessionStatus: Codable, Sendable, Hashable {
    public var level: SessionLevel
    public var used: Double
    public var resetsAt: Date?
    /// Seconds until the session resets, when known.
    public var countdown: TimeInterval?

    public var remaining: Double { max(0, 1 - used) }
    /// The banner (and the menu-bar timer) show from amber up; below that it's a row.
    public var showsBanner: Bool { level >= .amber }

    /// Banner title.
    public var title: String {
        ["5-hour session", "5-hour session getting tight", "5-hour session nearly used", "5-hour limit reached"][level.rawValue]
    }
}

extension SessionStatus {
    /// Nil when there's no session window. A session whose reset time has passed reads as fresh (0%).
    public init?(window: LimitWindow?, now: Date, policy: PacingPolicy = .standard) {
        guard let window, window.kind == .session else { return nil }
        let used = window.resetsAt.map { $0 <= now } == true ? 0 : window.used
        self.init(level: SessionLevel(used: used, policy: policy), used: used, resetsAt: window.resetsAt,
                  countdown: window.resetsAt.map { max(0, $0.timeIntervalSince(now)) })
    }
}
