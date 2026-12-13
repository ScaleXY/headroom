import Foundation

/// The one verdict per provider: badge, S× chip, a primary sentence and a muted one (PLAN §2.2, §3.4).
public struct Verdict: Codable, Sendable, Hashable {
    public var state: PacingState
    /// Badge text: "Plenty available", "Getting tight", or "Limit reached".
    public var title: String
    /// S in words (`NumberFormat.headroom`): "40% spare", "12% short", "6.9× what's needed"; "—" when infinite.
    public var multipleText: String
    public var primary: String
    public var secondary: String

    public init(state: PacingState, title: String, multipleText: String, primary: String, secondary: String) {
        self.state = state
        self.title = title
        self.multipleText = multipleText
        self.primary = primary
        self.secondary = secondary
    }
}

public enum VerdictWriter {
    /// Builds the verdict. Pass `state` to describe a tracker-smoothed state; it defaults to the analysis.
    public static func verdict(
        for a: PacingAnalysis,
        window: LimitWindow,
        now: Date,
        calendar: Calendar,
        locale: Locale,
        state: PacingState? = nil
    ) -> Verdict {
        let state = state ?? a.state
        let period = a.isMonthly ? "month" : "week"
        let chip = multipleText(a.multiple)

        if a.rule == .exhausted {
            return Verdict(
                state: .veryTight,
                title: "Limit reached",
                multipleText: chip,
                primary: (a.isMonthly ? "Monthly" : "Weekly") + " limit reached.",
                secondary: "Back " + TimeFormat.dayAndClock(a.resetsAt, now: now, calendar: calendar, locale: locale) + "."
            )
        }

        let renewDay = reachPhrase(a.resetsAt, now: now, calendar: calendar, locale: locale)

        // A heavy stretch right now runs out well before the 24-hour average says: lead with it,
        // as the glide does, and give the longer view underneath.
        if let runOut = a.recentRunOut {
            let early = a.resetsAt.timeIntervalSince(runOut)
            let longer: String
            if let dayRunOut = a.projectedRunOut, dayRunOut < a.resetsAt {
                longer = "At today's rate it lasts to " + TimeFormat.weekdayOrDay(dayRunOut, now: now, calendar: calendar, locale: locale) + "."
            } else {
                longer = "At today's rate it lasts to \(renewDay)."
            }
            return Verdict(
                state: state,
                title: state.title,
                multipleText: chip,
                primary: "At this rate you run out " + TimeFormat.shortDayTime(runOut, now: now, calendar: calendar, locale: locale) + ", \(TimeFormat.spokenSpan(early)) early.",
                secondary: longer
            )
        }

        switch state {
        case .plenty:
            let primary = "Spend it before it renews " + TimeFormat.relative(a.resetsAt, now: now, calendar: calendar, locale: locale) + "."
            let secondary: String
            if let unused = a.projectedUnusedAtReset {
                secondary = "At today's rate, \(percent(unused)) renews unused."
            } else {
                secondary = "\(percent(a.remaining)) left with \(TimeFormat.spokenSpan(a.timeLeft)) to go."
            }
            return Verdict(state: state, title: state.title, multipleText: chip, primary: primary, secondary: secondary)

        case .onPace:
            return Verdict(
                state: state,
                title: state.title,
                multipleText: chip,
                primary: "Roughly on track for the \(period).",
                secondary: "At this rate it lasts to renewal."
            )

        case .tight:
            // A held state can outlive its numbers: only a run-out that comes before renewal is "early".
            if (a.rule == .projection || a.rawState < .tight), let runOut = a.projectedRunOut, runOut < a.resetsAt,
               let burn = a.burnPerHour, burn > 0 {
                let early = a.resetsAt.timeIntervalSince(runOut)
                let ease = easeOff(required: a.requiredBurnPerHour, current: burn)
                return Verdict(
                    state: state,
                    title: state.title,
                    multipleText: chip,
                    primary: "Runs out " + TimeFormat.weekdayOrDay(runOut, now: now, calendar: calendar, locale: locale) + " at today's rate.",
                    secondary: "\(TimeFormat.spokenSpan(early)) early · ease off ~\(ease)% to reach \(renewDay)."
                )
            }
            let early = a.resetsAt.timeIntervalSince(a.evenRunOut)
            // S is ∞ in the last hour: there's no percent to ease off by.
            guard early > 0, a.multiple.isFinite else {
                return Verdict(
                    state: state,
                    title: state.title,
                    multipleText: chip,
                    primary: "Just off track for the \(period).",
                    secondary: "Ease off a little to reach \(renewDay)."
                )
            }
            let ease = max(5, roundToFive((1 - a.multiple) * 100))
            return Verdict(
                state: state,
                title: state.title,
                multipleText: chip,
                primary: "An even rate runs out " + TimeFormat.shortDayTime(a.evenRunOut, now: now, calendar: calendar, locale: locale) + ", \(TimeFormat.spokenSpan(early)) early.",
                secondary: "Ease off about \(ease)% to reach \(renewDay)."
            )

        case .veryTight:
            let early = a.resetsAt.timeIntervalSince(a.evenRunOut)
            // The state last shown for a reading that has since gone stale: S has recovered past 1,
            // or is ∞ (last hour, renewal passed), and would trap as a percent.
            guard early > 0, a.multiple.isFinite else {
                return Verdict(
                    state: state,
                    title: state.title,
                    multipleText: chip,
                    primary: "Just off track for the \(period).",
                    secondary: "Ease off a little to reach \(renewDay)."
                )
            }
            return Verdict(
                state: state,
                title: state.title,
                multipleText: chip,
                primary: "At an even rate you run out " + TimeFormat.shortDayTime(a.evenRunOut, now: now, calendar: calendar, locale: locale) + ", \(TimeFormat.spokenSpan(early)) early.",
                secondary: "Slow to about \(fractionPhrase(a.multiple)) your usual rate."
            )
        }
    }

    // MARK: The card's verdict

    /// The verdict for a whole reading: what the lead means, and what the other limits change about it.
    /// `forecast` is the 5-hour session's, when there is one.
    public static func verdict(for stack: LimitStack, forecast: SessionForecast? = nil, now: Date, calendar: Calendar, locale: Locale) -> Verdict {
        let lead = stack.lead, a = lead.analysis
        let period = a.isMonthly ? "month" : "week"
        let when: (Date) -> String = { TimeFormat.shortDayTime($0, now: now, calendar: calendar, locale: locale) }

        // The week is out: nothing else helps until it renews.
        if !lead.isScoped, lead.isOut {
            guard stack.broadCoversAll else {
                let other = stack.scoped.first { !$0.isOut }
                return Verdict(state: .veryTight, title: "Out for the \(period)", multipleText: "",
                               primary: "Gemini models are out until \(when(a.resetsAt)).",
                               secondary: other.map { "\(subject($0, in: stack)) still has \(percent($0.left)) left." } ?? "")
            }
            let waiting = stack.scoped.filter { !$0.isOut }.max { ($0.window.isActive ? 1 : 0, -$0.left) < ($1.window.isActive ? 1 : 0, -$1.left) }
            return Verdict(state: .veryTight, title: "Out for the \(period)", multipleText: "",
                           primary: "Everything is paused until \(when(a.resetsAt)).",
                           secondary: waiting.map { "\(name($0)) had \(percent($0.left)) left; it waits for the \(period)." } ?? "")
        }

        if let s = stack.session, s.level == .blocked {
            return Verdict(state: .veryTight, title: "Paused", multipleText: "",
                           primary: s.resetsAt.map { "Back at \(TimeFormat.clock($0, calendar: calendar, locale: locale))." } ?? "Paused until the session resets.",
                           secondary: untouched(stack))
        }

        if lead.isScoped { return scopedVerdict(stack, now: now, calendar: calendar, locale: locale) }

        var v = verdict(for: a, window: lead.window, now: now, calendar: calendar, locale: locale, state: lead.state)
        let roomy = stack.scoped.filter { !$0.isOut && $0.state <= .onPace && $0.left > lead.left }.min { $0.left < $1.left }
        if lead.state == .veryTight, a.recentRunOut == nil, stack.scopesDrawFromWeek, let roomy {
            v.primary = "\(percent(lead.left)) of the \(period) left with \(roughSpan(a.timeLeft)) to go."
            v.secondary = "\(name(roomy)) has \(percent(roomy.left)) left, but it draws from the \(period) too."
        }
        if let s = stack.session, s.level == .rose || (s.level == .amber && forecast?.runsOutAt != nil) {
            v.secondary = "The 5-hour session is the one to watch right now."
            if let out = forecast?.runsOutAt {
                v.secondary = "The 5-hour session is the one to watch: at this rate it runs out around \(TimeFormat.clock(out, calendar: calendar, locale: locale))."
            }
        } else if lead.state <= .onPace, a.recentRunOut == nil {
            if let out = stack.scoped.first(where: { $0.isOut && $0.role == .quiet && $0.hasRenewal }) {
                v.secondary = "\(name(out)) is out until \(when(out.analysis.resetsAt)), and you're on other models."
            } else if let soon = stack.renewalTicks.first(where: { $0.isScoped && $0.left <= nearlyUsed }) {
                let back = TimeFormat.relative(soon.analysis.resetsAt, now: now, calendar: calendar, locale: locale)
                v.secondary = soon.isOut ? "\(name(soon)) is out, but it renews \(back)."
                    : "\(name(soon)) is nearly used, but it renews \(back)\(soon.runsOutAt == nil ? ", before it runs out at this rate" : "")."
            }
        }
        return v
    }

    /// At or under this share left, a limit reads as "nearly used".
    static let nearlyUsed = 0.15

    private static func scopedVerdict(_ stack: LimitStack, now: Date, calendar: Calendar, locale: Locale) -> Verdict {
        let lead = stack.lead, a = lead.analysis
        let who = subject(lead, in: stack), short = lead.window.shortLabel
        let chip = multipleText(a.multiple)
        let onlySession = stack.session == nil ? "Other models have no weekly limit." : "Other models are only held by the 5-hour limit."

        if lead.isOut {
            let until = TimeFormat.shortDayTime(a.resetsAt, now: now, calendar: calendar, locale: locale)
            return Verdict(state: .veryTight, title: "\(short) is out", multipleText: "", primary: "\(who) is used up until \(until).",
                           secondary: stack.broad == nil ? onlySession : "")
        }

        let rest: String
        if let broad = stack.broad {
            let left = percent(broad.left)
            if stack.broadCoversAll {
                let period = broad.window.isMonthly ? "month" : "week"
                rest = broad.state >= .tight ? "Your \(period) is \(broad.state.title.lowercased()) too: \(left) left for other models."
                    : "Your \(period) is fine: \(left) left for other models."
            } else {
                rest = broad.isOut ? "Gemini models are out too." : broad.state >= .tight ? "Gemini models have \(left) of the week left." : "Gemini models are fine: \(left) of the week left."
            }
        } else {
            rest = onlySession
        }

        let primary: String
        if let out = lead.runsOutAt, lead.state == .veryTight || a.recentRunOut != nil {
            let rate = a.recentRunOut != nil ? "at this rate" : "at today's rate"
            // "first" only when the week wouldn't run out sooner.
            let first = stack.broad.map { ($0.runsOutAt ?? .distantFuture) > out } ?? false
            primary = "\(who) runs out\(first ? " first," : "") around \(aroundTime(out, now: now, calendar: calendar, locale: locale)) \(rate)."
        } else {
            switch lead.state {
            case .plenty: primary = "Plenty of \(name(lead)) left for the week."
            case .onPace: primary = "Roughly on track for \(name(lead)) this week."
            case .tight: primary = "\(who) is getting tight at today's rate."
            case .veryTight: primary = "\(percent(lead.left)) of \(name(lead)) left with \(roughSpan(a.timeLeft)) to go."
            }
        }
        let word = lead.state == .plenty ? "Plenty" : lead.state.title
        return Verdict(state: lead.state, title: "\(word) · \(short)", multipleText: chip, primary: primary, secondary: rest)
    }

    /// "Fable", "Claude + GPT".
    static func name(_ e: LimitStack.Entry) -> String { e.window.shortLabel }

    /// The limit as a sentence's subject: "Fable", "The Claude and GPT pool".
    static func subject(_ e: LimitStack.Entry, in stack: LimitStack) -> String {
        guard !stack.broadCoversAll, let label = e.window.label else { return name(e) }
        return "The \(label) pool"
    }

    /// "Week and Fable are untouched.", for a session that's paused.
    private static func untouched(_ stack: LimitStack) -> String {
        let names = (stack.broad.map { [$0] } ?? []).filter { !$0.isOut }.map { $0.window.isMonthly ? "Month" : "Week" }
            + stack.scoped.filter { !$0.isOut }.map(name)
        switch names.count {
        case 0: return ""
        case 1: return (stack.broad?.isOut == false ? "Your \(names[0].lowercased())" : names[0]) + " is untouched."
        case 2, 3: return names.dropLast().joined(separator: ", ") + " and \(names[names.count - 1]) are untouched."
        default: return "Your other limits are untouched."
        }
    }

    /// The hour something happens, said loosely: "8 PM today", "10 AM tomorrow", "Wed 10 AM".
    static func aroundTime(_ date: Date, now: Date, calendar: Calendar, locale: Locale) -> String {
        // To the nearest hour, unless it's too close for that to mean anything.
        var d = date
        if date.timeIntervalSince(now) > 2 * 3600, let hour = calendar.dateInterval(of: .hour, for: date) {
            d = date.timeIntervalSince(hour.start) < 1800 ? hour.start : hour.end
        }
        let time = TimeFormat.shortClock(d, calendar: calendar, locale: locale)
        switch TimeFormat.dayOffset(d, now: now, calendar: calendar) {
        case 0: return time + " today"
        case 1: return time + " tomorrow"
        default: return TimeFormat.shortDayTime(d, now: now, calendar: calendar, locale: locale)
        }
    }

    /// "nearly two days", "just over a day", "about three and a half days", "5 hours".
    static func roughSpan(_ seconds: TimeInterval) -> String {
        let days = seconds / 86400
        guard days >= 0.85 else { return TimeFormat.spokenSpan(seconds) }
        let words = ["", "a day", "two days", "three days", "four days", "five days", "six days", "seven days"]
        let n = Int(days.rounded())
        guard n < words.count else { return "\(n) days" }
        let off = days - Double(n)
        if abs(off) <= 0.04 { return words[n] }
        if off < 0, off >= -0.25 { return "nearly " + words[n] }
        if off > 0, off <= 0.25 { return "just over " + words[n] }
        let whole = Int(days)
        return whole == 1 ? "about a day and a half" : "about \(words[whole].dropLast(" days".count)) and a half days"
    }

    /// S in words: "40% spare", "12% short", "6.9× what's needed"; "—" when infinite.
    public static func multipleText(_ s: Double) -> String {
        NumberFormat.headroom(s)
    }

    /// "half", "a third of", "two-thirds of", "60% of".
    static func fractionPhrase(_ s: Double) -> String {
        let s = max(0, s)
        if abs(s - 0.5) <= 0.05 { return "half" }
        if abs(s - 1.0 / 3.0) <= 0.05 { return "a third of" }
        if abs(s - 2.0 / 3.0) <= 0.05 { return "two-thirds of" }
        return "\(max(5, roundToFive(s * 100)))% of"
    }

    static func easeOff(required: Double, current: Double) -> Int {
        guard current > 0, required.isFinite else { return 0 }
        return max(5, roundToFive((1 - required / current) * 100))
    }

    static func roundToFive(_ x: Double) -> Int {
        Int((x / 5).rounded()) * 5
    }

    static func percent(_ f: Double) -> String {
        "\(Int((max(0, min(1, f)) * 100).rounded()))%"
    }

    /// The renewal day for "to reach Saturday"; "renewal" when it renews today.
    static func reachPhrase(_ date: Date, now: Date, calendar: Calendar, locale: Locale) -> String {
        let offset = TimeFormat.dayOffset(date, now: now, calendar: calendar)
        if offset == 0 { return "renewal" }
        if offset == 1 { return "tomorrow" }
        if offset <= 6 { return TimeFormat.weekdayLong(date, calendar: calendar, locale: locale) }
        return TimeFormat.monthDay(date, calendar: calendar, locale: locale)
    }
}
