import Foundation

/// One point of a window's glide history: how much was used at a moment.
public struct UsageSample: Codable, Sendable, Hashable {
    public var time: Date
    public var used: Double

    public init(time: Date, used: Double) {
        self.time = time
        self.used = used
    }
}

/// Which rule decided the state, so the verdict sentence can explain it.
enum PacingRule {
    /// The sustainable multiple S decided it.
    case sustainable
    /// The last-24h projection escalated it to Getting tight.
    case projection
    /// The window is fully used.
    case exhausted
}

/// The pacing picture for one window at one moment (PLAN §2.1): what was read and how fast it's
/// burning, with everything else worked out from those.
@dynamicMemberLookup
public struct PacingAnalysis: Sendable {
    public var window: LimitWindow
    var now: Date
    var policy: PacingPolicy
    /// The tracker-smoothed state, when there is one to show instead of this moment's.
    var held: PacingState?
    /// Last-24h burn rate in used-fraction per hour. Nil with under an hour of history.
    public var burnPerHour: Double?
    /// Burn over the last couple of hours (`PacingPolicy.recentLookback`). Nil without enough recent history.
    var recentBurnPerHour: Double?

    /// The window's own facts: `isScoped`, `isActive`, `isMonthly`, `shortLabel`…
    public subscript<T>(dynamicMember fact: KeyPath<LimitWindow, T>) -> T { window[keyPath: fact] }

    public var remaining: Double { window.remaining }
    public var duration: TimeInterval { window.effectiveDuration }
    public var resetsAt: Date { window.resetsAt ?? now + duration }
    var windowStart: Date { resetsAt - duration }
    var timeLeft: TimeInterval { max(0, resetsAt.timeIntervalSince(now)) }
    /// t: elapsed fraction of the window, 0…1.
    var elapsed: Double { min(max(now.timeIntervalSince(windowStart) / duration, 0), 1) }
    /// τ: remaining time fraction, 0…1. Also where even pace would put the meter, as a share of its track.
    var timeFraction: Double { 1 - elapsed }
    /// S = remaining ÷ τ. `.infinity` in the last hour while anything remains.
    public var multiple: Double { timeLeft < policy.lastHour ? (remaining > 0 ? .infinity : 0) : remaining / timeFraction }
    /// Lit meter cells.
    public var cells: Int { PacingEngine.cells(remaining: remaining) }
    public var isOut: Bool { window.used >= 1 }

    /// State from S alone.
    var rawState: PacingState { isOut ? .veryTight : policy.classify(multiple: multiple, remaining: remaining) }
    /// The projection runs out far enough before renewal to warn about.
    private var projectionFires: Bool {
        !isOut && projectedRunOut.map { $0 < resetsAt - policy.projectionMargin(timeLeft: timeLeft) } ?? false
    }
    /// State after the projection escalation (never lower than `rawState`).
    private var freshState: PacingState { projectionFires ? max(rawState, .tight) : rawState }
    public var state: PacingState { held ?? freshState }
    /// The projection's sentence wins whenever it fired and S alone did not already say "very tight".
    var rule: PacingRule { isOut ? .exhausted : projectionFires && rawState <= .tight ? .projection : .sustainable }
    /// Plenty available with renewal under 48 h: "use it before it resets".
    public var hourglass: Bool { freshState == .plenty && timeLeft < policy.hourglassHorizon }

    /// When the allowance runs out at the last-24h burn rate. Nil when the burn is zero or unknown.
    public var projectedRunOut: Date? {
        burnPerHour.flatMap { remaining <= 0 ? now : $0 > 0 ? now + remaining / $0 * 3600 : nil }
    }
    /// When the allowance runs out at the recent burn, if that's before renewal and the recent burn
    /// is well above the 24-hour one: a heavy stretch the average hasn't caught up with yet.
    var recentRunOut: Date? {
        guard let recent = recentBurnPerHour, recent > 0, remaining > 0, recent > (burnPerHour ?? 0) * policy.recentFactor else { return nil }
        let out = now + remaining / recent * 3600
        return out < resetsAt ? out : nil
    }
    /// When it runs out at the rate the chart projects, if that's before it renews: a heavy stretch
    /// right now ends where it ends, not where the 24-hour average does.
    var runsOutAt: Date? { isOut ? nil : recentRunOut ?? projectedRunOut.flatMap { $0 < resetsAt ? $0 : nil } }
    /// Fraction left at renewal at the last-24h burn rate (0 when it runs out first).
    public var projectedUnusedAtReset: Double? { burnPerHour.map { max(0, remaining - $0 * timeLeft / 3600) } }
    /// When the allowance runs out at exactly even pace (1/W per hour).
    var evenRunOut: Date { now + max(0, remaining) * duration }

    /// Plenty 0 … Very tight 3, used up 4.
    public var rank: Int { isOut ? 4 : state.rawValue }
    /// A limit the provider gives no renewal for (nothing used on it yet) has nothing to say about time.
    var hasRenewal: Bool { window.resetsAt != nil }
}

public enum PacingEngine {
    /// Lit cells for a remaining fraction (PLAN §2.4): round(r·5), at least 1 while anything remains.
    public static func cells(remaining r: Double) -> Int {
        r > 0 ? min(5, max(1, Int((r * 5).rounded()))) : 0
    }

    public static func analyze(window: LimitWindow, samples: [UsageSample], now: Date, policy: PacingPolicy = .standard) -> PacingAnalysis {
        var a = PacingAnalysis(window: window, now: now, policy: policy)
        a.burnPerHour = burnRate(samples: samples, currentUsed: window.used, windowStart: a.windowStart, now: now,
                                 lookback: policy.projectionLookback, minHistory: policy.projectionMinHistory)
        a.recentBurnPerHour = burnRate(samples: samples, currentUsed: window.used, windowStart: a.windowStart, now: now,
                                       lookback: policy.recentLookback, minHistory: policy.recentMinHistory)
        return a
    }

    /// Used-fraction per hour over the last `lookback` (or since the window began, if later). History before
    /// Headroom was installed is never invented: with under `minHistory` of it, nil.
    static func burnRate(samples: [UsageSample], currentUsed: Double, windowStart: Date, now: Date, lookback: TimeInterval = 24 * 3600,
                         minHistory: TimeInterval = 3600) -> Double? {
        let from = now - lookback
        var base = UsageSample(time: windowStart, used: 0)
        if windowStart < from {
            let inWindow = samples.filter { $0.time >= windowStart && $0.time <= now }.sorted { $0.time < $1.time }
            guard let first = inWindow.first else { return nil }
            base = inWindow.last { $0.time <= from } ?? first
            if base.time < from {
                // Interpolate the used fraction at the lookback start.
                if let after = inWindow.first(where: { $0.time > from }) {
                    base.used += (after.used - base.used) * (from.timeIntervalSince(base.time) / after.time.timeIntervalSince(base.time))
                }
                base.time = from
            }
        }
        let span = now.timeIntervalSince(base.time)
        return span >= minHistory ? max(0, currentUsed - base.used) / (span / 3600) : nil
    }
}
