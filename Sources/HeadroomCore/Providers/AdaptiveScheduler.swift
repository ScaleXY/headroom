import Foundation
import HeadroomKit

public enum ScheduledAction: Sendable, Hashable {
    case readLimits(Provider)
    case checkStatus(Provider)
}

/// Decides when to read limits and status pages (PLAN §4.2). Pure: every method takes `now`,
/// so tests drive it with a fake clock. The app owns one and arms a single timer at `nextDeadline`.
public struct AdaptiveScheduler: Sendable, Hashable {
    /// A passive Codex reading from an `openai` session this fresh means no spawn is needed.
    private static let passiveCodexFreshness: TimeInterval = 15 * 60
    private static let statusInterval: TimeInterval = 15 * 60

    public var enabled: Set<Provider>
    public var statusChecksEnabled: Bool

    private var isAsleep = false
    private var isLocked = false
    private var lastRead: [Provider: Date] = [:]
    /// When to read next, whatever the cadence says: after a fault, or (the distant past) at once.
    private var retryAt: [Provider: Date] = [:]
    private var lastLogActivity = Date.distantPast
    private var lastPassiveCodex = Date.distantPast
    private var lastStatus: [Provider: Date] = [:]

    private var isPaused: Bool { isAsleep || isLocked }

    public init(enabled: Set<Provider> = Set(Provider.allCases), statusChecksEnabled: Bool = true) {
        self.enabled = enabled
        self.statusChecksEnabled = statusChecksEnabled
    }

    /// Limits are read every 5 minutes while the logs showed activity in the last ten, else every 15.
    func limitInterval(at now: Date) -> TimeInterval {
        now.timeIntervalSince(lastLogActivity) < 10 * 60 ? 5 * 60 : 15 * 60
    }

    /// True while a fresh passive reading makes spawning `codex app-server` unnecessary.
    public func codexPassiveIsFresh(at now: Date) -> Bool {
        now.timeIntervalSince(lastPassiveCodex) < Self.passiveCodexFreshness
    }

    func nextLimitRead(for provider: Provider, at now: Date) -> Date? {
        guard enabled.contains(provider), !isPaused else { return nil }
        let due = retryAt[provider] ?? lastRead[provider]?.addingTimeInterval(limitInterval(at: now)) ?? now
        guard provider == .codex, codexPassiveIsFresh(at: now) else { return due }
        return max(due, lastPassiveCodex.addingTimeInterval(Self.passiveCodexFreshness))
    }

    func nextStatusCheck(for provider: Provider, at now: Date) -> Date? {
        guard statusChecksEnabled, enabled.contains(provider), !isPaused, StatusPage.url(for: provider) != nil else { return nil }
        return lastStatus[provider]?.addingTimeInterval(Self.statusInterval) ?? now
    }

    private func upcoming(at now: Date) -> [(action: ScheduledAction, date: Date)] {
        Provider.allCases.flatMap { p in
            [nextLimitRead(for: p, at: now).map { (.readLimits(p), $0) }, nextStatusCheck(for: p, at: now).map { (.checkStatus(p), $0) }]
        }.compactMap(\.self)
    }

    public func nextDeadline(at now: Date) -> Date? { upcoming(at: now).map(\.date).min() }

    /// Everything due at `now`.
    public func due(at now: Date) -> [ScheduledAction] { upcoming(at: now).filter { $0.date <= now }.map(\.action) }

    /// Timer leeway for a deadline `delay` seconds away, so macOS can coalesce wakeups.
    public func leeway(forDelay delay: TimeInterval) -> TimeInterval { max(delay, 1) * 0.15 }

    // MARK: Events

    /// A limit read finished. `retryAt` comes from the fault machine (nil when healthy).
    public mutating func recordLimitRead(_ provider: Provider, at now: Date, succeeded: Bool, retryAt: Date?) {
        lastRead[provider] = now
        self.retryAt[provider] = succeeded ? nil : retryAt
        if !succeeded { lastStatus[provider] = nil } // checks the status page at once
    }

    public mutating func recordStatusCheck(_ provider: Provider, at now: Date) {
        lastStatus[provider] = now
    }

    public mutating func logActivity(at now: Date) {
        lastLogActivity = now
    }

    /// A Codex log line from an `openai` session carried `rate_limits`.
    public mutating func passiveCodexReading(at time: Date) {
        lastPassiveCodex = max(lastPassiveCodex, time)
    }

    public mutating func sleep() { isAsleep = true }

    /// Waking fires every enabled read at once.
    public mutating func wake(at now: Date) {
        isAsleep = false
        refreshNow()
    }

    public mutating func screenLocked() { isLocked = true }

    public mutating func screenUnlocked(at now: Date) {
        isLocked = false
        refreshNow(enabled.filter { age(of: $0, at: now) >= limitInterval(at: now) })
    }

    /// Opening the popover reads any provider whose reading is older than a minute.
    public mutating func popoverOpened(at now: Date) {
        refreshNow(enabled.filter { age(of: $0, at: now) > 60 })
    }

    private func age(of provider: Provider, at now: Date) -> TimeInterval { now.timeIntervalSince(lastRead[provider] ?? .distantPast) }

    /// Reads these enabled providers (all of them, unless told which) at once: an explicit refresh,
    /// or the event a fault was waiting on.
    public mutating func refreshNow(_ providers: Set<Provider>? = nil) {
        for p in enabled.intersection(providers ?? enabled) { retryAt[p] = .distantPast }
    }
}
