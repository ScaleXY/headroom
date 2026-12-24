import Foundation
import HeadroomKit

struct SchedulerPolicy: Sendable, Hashable {
    /// Limit reads while the logs showed activity in the last `activityWindow`.
    var activeInterval: TimeInterval = 5 * 60
    var idleInterval: TimeInterval = 15 * 60
    var activityWindow: TimeInterval = 10 * 60
    /// Opening the popover reads any provider whose reading is older than this.
    var popoverStaleness: TimeInterval = 60
    /// A passive Codex reading from an `openai` session this fresh means no spawn is needed.
    var passiveCodexFreshness: TimeInterval = 15 * 60
    var statusInterval: TimeInterval = 15 * 60
    /// Timer leeway as a fraction of the delay, so macOS can coalesce wakeups (10–20%).
    var leewayFraction: Double = 0.15
}

public enum ScheduledAction: Sendable, Hashable {
    case readLimits(Provider)
    case checkStatus(Provider)
}

/// Decides when to read limits and status pages (PLAN §4.2). Pure: every method takes `now`,
/// so tests drive it with a fake clock. The app owns one and arms a single timer at `nextDeadline`.
public struct AdaptiveScheduler: Sendable, Hashable {
    var policy = SchedulerPolicy()
    public var enabled: Set<Provider>
    public var statusChecksEnabled: Bool

    private var isAsleep = false
    private var isLocked = false
    private var lastRead: [Provider: Date] = [:]
    private var retryAt: [Provider: Date] = [:]
    private var lastLogActivity = Date.distantPast
    private var lastPassiveCodex = Date.distantPast
    private var lastStatus: [Provider: Date] = [:]
    private var forcedReads: Set<Provider> = []
    private var forcedStatus: Set<Provider> = []

    private var isPaused: Bool { isAsleep || isLocked }

    public init(enabled: Set<Provider> = Set(Provider.allCases), statusChecksEnabled: Bool = true) {
        self.enabled = enabled
        self.statusChecksEnabled = statusChecksEnabled
    }

    func limitInterval(at now: Date) -> TimeInterval {
        now.timeIntervalSince(lastLogActivity) < policy.activityWindow ? policy.activeInterval : policy.idleInterval
    }

    /// True while a fresh passive reading makes spawning `codex app-server` unnecessary.
    public func codexPassiveIsFresh(at now: Date) -> Bool {
        now.timeIntervalSince(lastPassiveCodex) < policy.passiveCodexFreshness
    }

    func nextLimitRead(for provider: Provider, at now: Date) -> Date? {
        guard enabled.contains(provider), !isPaused else { return nil }
        let timed = retryAt[provider] ?? lastRead[provider]?.addingTimeInterval(limitInterval(at: now))
        let due = forcedReads.contains(provider) ? now : timed ?? now
        guard provider == .codex, codexPassiveIsFresh(at: now) else { return due }
        return max(due, lastPassiveCodex.addingTimeInterval(policy.passiveCodexFreshness))
    }

    func nextStatusCheck(for provider: Provider, at now: Date) -> Date? {
        guard statusChecksEnabled, enabled.contains(provider), !isPaused, StatusPage.url(for: provider) != nil else { return nil }
        return forcedStatus.contains(provider) ? now : lastStatus[provider]?.addingTimeInterval(policy.statusInterval) ?? now
    }

    private func upcoming(at now: Date) -> [(action: ScheduledAction, date: Date)] {
        Provider.allCases.flatMap { p in
            [nextLimitRead(for: p, at: now).map { (.readLimits(p), $0) }, nextStatusCheck(for: p, at: now).map { (.checkStatus(p), $0) }]
        }.compactMap(\.self)
    }

    public func nextDeadline(at now: Date) -> Date? { upcoming(at: now).map(\.date).min() }

    /// Everything due at `now`.
    public func due(at now: Date) -> [ScheduledAction] { upcoming(at: now).filter { $0.date <= now }.map(\.action) }

    /// Timer leeway for a deadline `delay` seconds away.
    public func leeway(forDelay delay: TimeInterval) -> TimeInterval {
        max(delay, 1) * min(max(policy.leewayFraction, 0.10), 0.20)
    }

    // MARK: Events

    /// A limit read finished. `retryAt` comes from the fault machine (nil when healthy).
    public mutating func recordLimitRead(_ provider: Provider, at now: Date, succeeded: Bool, retryAt: Date?) {
        lastRead[provider] = now
        forcedReads.remove(provider)
        self.retryAt[provider] = succeeded ? nil : retryAt
        if !succeeded, StatusPage.url(for: provider) != nil { forcedStatus.insert(provider) }
    }

    public mutating func recordStatusCheck(_ provider: Provider, at now: Date) {
        lastStatus[provider] = now
        forcedStatus.remove(provider)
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
        forcedReads.formUnion(enabled)
    }

    public mutating func screenLocked() { isLocked = true }

    public mutating func screenUnlocked(at now: Date) {
        isLocked = false
        let interval = limitInterval(at: now)
        forceReads(at: now) { $0 >= interval }
    }

    /// Opening the popover reads any provider whose reading is older than a minute.
    public mutating func popoverOpened(at now: Date) {
        let staleness = policy.popoverStaleness
        forceReads(at: now) { $0 > staleness }
    }

    /// Forces a read of each enabled provider whose reading's age is `due`.
    private mutating func forceReads(at now: Date, where due: (TimeInterval) -> Bool) {
        forcedReads.formUnion(enabled.filter { due(now.timeIntervalSince(lastRead[$0] ?? .distantPast)) })
    }

    /// The network came back: retry providers whose fault waits on the path.
    public mutating func pathSatisfied(retrying providers: Set<Provider>) {
        forcedReads.formUnion(providers.intersection(enabled))
    }

    /// An explicit refresh (the CLI's `--refresh` or the refresh button).
    public mutating func refreshNow(_ providers: Set<Provider>? = nil) {
        forcedReads.formUnion((providers ?? enabled).intersection(enabled))
    }
}
