import Foundation

/// What a provider is spending right now across every session on this Mac, from the app's own
/// usage logs. The basis for a run's share of the spend, and for turning the 5-hour window's
/// percent into tokens. Counts new tokens (input, cache writes, output), as runs do.
public struct ProviderSpend: Sendable, Hashable {
    /// New tokens an hour over the recent past (the last 45 minutes or so).
    public var tokensPerHour: Double
    /// New tokens spent since the current 5-hour window began, when its start is known.
    public var windowTokens: Int64?

    public init(tokensPerHour: Double, windowTokens: Int64? = nil) {
        self.tokensPerHour = tokensPerHour; self.windowTokens = windowTokens
    }
}

/// Reads a folded run against the allowance it spends: a run whose provider is blocked is
/// waiting on that limit, and a live run gets an outlook: when the 5-hour window runs out under
/// it, when it resets, when the run finishes counting the pause, and its share of the spend.
public enum TaskLimits {
    /// One line telling an agent how much room `provider`'s 5-hour window has left, e.g.
    /// "5-hour window 38% left, resets 3 PM"; nil when unknown. The CLI appends it to its echo.
    public static func roomLine(_ provider: Provider, providers snapshots: [ProviderSnapshot], now: Date,
                                calendar: Calendar = .current, locale: Locale = .current) -> String? {
        guard let s = snapshots.first(where: { $0.id == provider }) else { return nil }
        if let b = block(on: s, now: now), b.by == "session" || b.by == "weekly" {
            return (b.by == "weekly" ? "Weekly limit" : "5-hour window") + " used up" + back(b, now: now, calendar: calendar, locale: locale)
        }
        guard let session = s.session else { return nil }
        let clock = { Presenter(now: now, calendar: calendar, locale: locale).shortClock($0) }
        var line = "5-hour window \(Int((max(0, min(1, session.left)) * 100).rounded()))% left"
        if let reset = session.resetsAt, reset > now { line += ", resets \(clock(reset))" }
        if let out = session.runsOutAt, out > now, out < session.resetsAt ?? .distantFuture { line += "; at this rate it runs out around \(clock(out))" }
        return line
    }

    /// Resolves tracked run harnesses: `claude`, `claude-code`, `anthropic`, `codex` and `openai`.
    public static func provider(named name: String?) -> Provider? {
        guard let n = name?.lowercased() else { return nil }
        if n.hasPrefix("claude") || n == "anthropic" { return .claude }
        return n.hasPrefix("codex") || n == "openai" ? .codex : nil
    }

    /// Fills `warning` and `limitOutlook`, and makes a running or waiting run whose provider is
    /// blocked wait for `limit` (a stopped run stays stopped: nothing is spending). The first
    /// blocked provider wins; otherwise the outlook of the provider whose window runs out first.
    /// `spend` is each provider's current spend on this Mac (`ProviderSpend`), when known.
    public static func adjust(_ run: TaskRun, providers snapshots: [ProviderSnapshot], spend: [Provider: ProviderSpend] = [:], now: Date,
                              calendar: Calendar = .current, locale: Locale = .current) -> TaskRun {
        guard !run.state.isTerminal else { return run }
        // The providers the run spends: its harness's, and each active attempt's.
        let primary = provider(named: run.harness)
        let used = Set([primary] + run.nodes.filter { $0.attempts.active > 0 }.map { provider(named: $0.attempts.last?.provider) })
        let relevant = snapshots.filter { used.contains($0.id) }.sorted { $0.id < $1.id }, live = run.state != .stopped
        var r = run
        if let s = relevant.first(where: { block(on: $0, now: now) != nil }), let b = s.blocked {
            let what = switch b.by {
            case "session": "5-hour limit reached"
            case "weekly": "weekly limit reached"
            case "outage": "is having an outage"
            default: "\(b.detail ?? "model") limit reached"
            }
            r.warning = "\(s.id.displayName) \(what)\(back(b, now: now, calendar: calendar, locale: locale))."
            if live, r.waitReason != .input { r.state = .waiting; r.waitReason = .limit }
            if live { r.limitOutlook = outlook(run, snapshot: s, spend: spend[s.id], now: now) }
            return r
        }
        guard live else { return r }
        let outlooks = relevant.compactMap { outlook(run, snapshot: $0, spend: spend[$0.id], now: now) }
        r.limitOutlook = outlooks.filter { $0.pauseAt != nil }.min { $0.pauseAt! < $1.pauseAt! }
            ?? outlooks.first { $0.provider == primary } ?? outlooks.first
        if let o = r.limitOutlook, let pause = o.pauseAt, let finish = unpausedFinish(run, now: now) {
            // The sentence older surfaces show: the finish here is the one without the pause.
            let clock = { Presenter(now: now, calendar: calendar, locale: locale).shortClock($0) }
            r.warning = "\(o.provider.displayName) 5-hour limit will likely run out first: around \(clock(pause)), finish around \(clock(finish))."
        }
        return r
    }

    /// What blocks the provider, unless it has lifted.
    static func block(on s: ProviderSnapshot, now: Date) -> BlockedSnapshot? { s.blocked.flatMap { $0.until ?? .distantFuture > now ? $0 : nil } }

    static func back(_ b: BlockedSnapshot, now: Date, calendar: Calendar, locale: Locale) -> String {
        b.until.map { ", back \(Presenter(now: now, calendar: calendar, locale: locale).shortDayTime($0))" } ?? ""
    }

    /// When the run would finish if nothing stopped it: its remaining tokens at its recent rate,
    /// else the fold's forecast.
    static func unpausedFinish(_ run: TaskRun, now: Date) -> Date? {
        if let need = run.tokensToFinish, let rate = run.recentTokensPerHour, rate > 0 {
            return now.addingTimeInterval(max(0, Double(need)) / rate * 3600)
        }
        return run.etaSeconds.map { now.addingTimeInterval(max(0, $0)) }
    }

    /// How a live run sits against one provider's 5-hour window. Nil when nothing is known.
    static func outlook(_ run: TaskRun, snapshot s: ProviderSnapshot, spend: ProviderSpend?, now: Date) -> TaskLimitOutlook? {
        var o = TaskLimitOutlook(provider: s.id)
        if let rate = run.recentTokensPerHour, rate > 0, let spend { o.share = rate / max(spend.tokensPerHour, rate) }
        o.tokensNeeded = run.tokensToFinish.map { max(0, $0) }
        // The window's size in tokens, from what this Mac spent in it against the percent used.
        if let session = s.session, let w = spend?.windowTokens, w > 0, session.used >= 0.05 {
            o.roomTokens = Int64((Double(w) / session.used * max(0, session.left)).rounded())
        }
        o.finishAt = unpausedFinish(run, now: now)
        if let b = block(on: s, now: now) {
            // Already paused: it picks up when the block lifts.
            o.pause(at: now, until: b.until)
        } else {
            // When the window gives out at the provider's current pace, if before it resets.
            func ahead(_ d: Date?) -> Date? { d.flatMap { $0 > now ? $0 : nil } }
            let total = spend?.tokensPerHour ?? 0, reset = ahead(s.session?.resetsAt)
            let out = ahead(s.session?.runsOutAt) ?? o.roomTokens.flatMap { total > 0 ? now.addingTimeInterval(Double($0) / total * 3600) : nil }
            if let out, let finish = o.finishAt, out < min(finish, reset ?? .distantFuture) { o.pause(at: out, until: reset) }
        }
        return o == TaskLimitOutlook(provider: s.id) ? nil : o
    }
}

extension TaskLimitOutlook {
    /// Work stops at `pause` and picks up where it was at `resume`: the finish moves by the gap.
    mutating func pause(at pause: Date, until resume: Date?) {
        pauseAt = pause
        resumeAt = resume
        finishAt = finishAt.flatMap { finish in resume.map { $0.addingTimeInterval(finish.timeIntervalSince(pause)) } }
    }
}
