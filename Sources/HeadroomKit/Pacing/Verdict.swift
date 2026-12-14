import Foundation

/// The one verdict per provider: badge, S× chip, a primary sentence and a muted one (PLAN §2.2, §3.4).
public struct Verdict: Equatable, Sendable {
    public var state: PacingState
    /// Badge text: "Plenty available", "Getting tight", or "Limit reached".
    public var title: String
    /// S in words (`NumberFormat.headroom`): "40% spare", "12% short", "6.9× what's needed"; "—" when infinite.
    public var multipleText = ""
    public var primary: String
    public var secondary: String

    /// "half", "a third of", "two-thirds of", "60% of".
    static func fractionPhrase(_ s: Double) -> String {
        let named = [(0.5, "half"), (1.0 / 3, "a third of"), (2.0 / 3, "two-thirds of")].first { abs(s - $0.0) <= 0.05 }
        return named?.1 ?? "\(atLeastFive(s))% of"
    }

    /// A share as a percent to the nearest five, never under it.
    fileprivate static func atLeastFive(_ share: Double) -> Int { max(5, Int((share * 100 / 5).rounded()) * 5) }
}

extension LocalTime {
    /// The verdict for one long limit on its own, in the state it's shown in.
    public func verdict(for a: PacingAnalysis) -> Verdict {
        var v = Verdict(state: a.state, title: a.state.title, multipleText: NumberFormat.headroom(a.multiple), primary: "", secondary: "")
        let renewDay = reachPhrase(a.resetsAt), early = a.resetsAt.timeIntervalSince(a.evenRunOut)
        if a.isOut {
            (v.state, v.title) = (.veryTight, "Limit reached")
            (v.primary, v.secondary) = (a.isMonthly ? "Monthly limit reached." : "Weekly limit reached.", "Back \(dayAndClock(a.resetsAt)).")
        } else if let runOut = a.recentRunOut {
            // A heavy stretch right now runs out well before the 24-hour average says: lead with it,
            // as the glide does, and give the longer view underneath.
            let lasts = a.projectedRunOut.flatMap { $0 < a.resetsAt ? weekdayOrDay($0) : nil } ?? renewDay
            v.primary = "At this rate you run out \(shortDayTime(runOut)), \(TimeFormat.spokenSpan(a.resetsAt.timeIntervalSince(runOut))) early."
            v.secondary = "At today's rate it lasts to \(lasts)."
        } else if a.state == .plenty {
            v.primary = "Spend it before it renews \(relative(a.resetsAt))."
            v.secondary = a.projectedUnusedAtReset.map { "At today's rate, \($0.percent) renews unused." }
                ?? "\(a.remaining.percent) left with \(TimeFormat.spokenSpan(a.timeLeft)) to go."
        } else if a.state == .onPace {
            (v.primary, v.secondary) = ("Roughly on track for the \(a.period).", "At this rate it lasts to renewal.")
        } else if a.state == .tight, a.rule == .projection || a.rawState < .tight, let burn = a.burnPerHour,
                  let runOut = a.projectedRunOut, runOut < a.resetsAt {
            // A held state can outlive its numbers: only a run-out that comes before renewal is "early".
            let ease = Verdict.atLeastFive(1 - a.remaining / (a.timeLeft / 3600) / burn)
            v.primary = "Runs out \(weekdayOrDay(runOut)) at today's rate."
            v.secondary = "\(TimeFormat.spokenSpan(a.resetsAt.timeIntervalSince(runOut))) early · ease off ~\(ease)% to reach \(renewDay)."
        } else if early <= 0 || !a.multiple.isFinite {
            // The state last shown for a reading that has since gone stale: S has recovered past 1,
            // or is ∞ (last hour, renewal passed), and would trap as a percent.
            (v.primary, v.secondary) = ("Just off track for the \(a.period).", "Ease off a little to reach \(renewDay).")
        } else {
            let span = "\(shortDayTime(a.evenRunOut)), \(TimeFormat.spokenSpan(early)) early."
            (v.primary, v.secondary) = a.state == .tight
                ? ("An even rate runs out " + span, "Ease off about \(Verdict.atLeastFive(1 - a.multiple))% to reach \(renewDay).")
                : ("At an even rate you run out " + span, "Slow to about \(Verdict.fractionPhrase(a.multiple)) your usual rate.")
        }
        return v
    }

    // MARK: The card's verdict

    /// The verdict for a whole reading: what the lead means, and what the other limits change about it.
    public func verdict(for stack: LimitStack) -> Verdict {
        let lead = stack.lead, left = stack.scoped.filter { !$0.isOut }

        // The week is out: nothing else helps until it renews.
        if !lead.isScoped, lead.isOut {
            let until = shortDayTime(lead.resetsAt)
            var v = Verdict(state: .veryTight, title: "Out for the \(lead.period)", primary: "Everything is paused until \(until).", secondary: "")
            if !stack.broadCoversAll {
                v.primary = "Gemini models are out until \(until)."
                if let other = left.first { v.secondary = "\(subject(other, in: stack)) still has \(other.remaining.percent) left." }
            } else if let waiting = left.max(by: { ($0.isActive ? 1 : 0, -$0.remaining) < ($1.isActive ? 1 : 0, -$1.remaining) }) {
                v.secondary = "\(waiting.shortLabel) had \(waiting.remaining.percent) left; it waits for the \(lead.period)."
            }
            return v
        }

        if let s = stack.session, s.level == .blocked {
            return Verdict(state: .veryTight, title: "Paused", primary: s.resetsAt.map { "Back at \(clock($0))." } ?? "Paused until the session resets.",
                           secondary: untouched(stack))
        }
        if lead.isScoped { return scopedVerdict(stack) }

        var v = verdict(for: lead)
        let roomy = left.filter { $0.state <= .onPace && $0.remaining > lead.remaining }.min { $0.remaining < $1.remaining }
        if lead.state == .veryTight, lead.recentRunOut == nil, stack.scopesDrawFromWeek, let roomy {
            v.primary = "\(lead.remaining.percent) of the \(lead.period) left with \(roughSpan(lead.timeLeft)) to go."
            v.secondary = "\(roomy.shortLabel) has \(roomy.remaining.percent) left, but it draws from the \(lead.period) too."
        }
        if let s = stack.session, s.level == .rose || (s.level == .amber && s.runsOutAt != nil) {
            v.secondary = "The 5-hour session is the one to watch"
                + (s.runsOutAt.map { ": at this rate it runs out around \(clock($0))." } ?? " right now.")
        } else if lead.state <= .onPace, lead.recentRunOut == nil {
            if let out = stack.scoped.first(where: { $0.isOut && stack.isQuiet($0) && $0.hasRenewal }) {
                v.secondary = "\(out.shortLabel) is out until \(shortDayTime(out.resetsAt)), and you're on other models."
            } else if let soon = stack.renewalTicks.first(where: { $0.isScoped && $0.remaining <= 0.15 }) {
                let back = "but it renews \(relative(soon.resetsAt))"
                v.secondary = soon.isOut ? "\(soon.shortLabel) is out, \(back)."
                    : "\(soon.shortLabel) is nearly used, \(back)\(soon.runsOutAt == nil ? ", before it runs out at this rate" : "")."
            }
        }
        return v
    }

    private func scopedVerdict(_ stack: LimitStack) -> Verdict {
        let lead = stack.lead, who = subject(lead, in: stack), name = lead.shortLabel
        var v = Verdict(state: lead.state, title: "\(lead.state == .plenty ? "Plenty" : lead.state.title) · \(name)",
                        multipleText: NumberFormat.headroom(lead.multiple), primary: "",
                        secondary: stack.session == nil ? "Other models have no weekly limit." : "Other models are only held by the 5-hour limit.")
        if lead.isOut {
            return Verdict(state: .veryTight, title: "\(name) is out", primary: "\(who) is used up until \(shortDayTime(lead.resetsAt)).",
                           secondary: stack.broad == nil ? v.secondary : "")
        }

        if let broad = stack.broad {
            let left = broad.remaining.percent, tight = broad.state >= .tight
            v.secondary = if stack.broadCoversAll {
                "Your \(broad.period) is \(tight ? "\(broad.state.title.lowercased()) too" : "fine"): \(left) left for other models."
            } else if broad.isOut {
                "Gemini models are out too."
            } else {
                tight ? "Gemini models have \(left) of the week left." : "Gemini models are fine: \(left) of the week left."
            }
        }

        if let out = lead.runsOutAt, lead.state == .veryTight || lead.recentRunOut != nil {
            // "first" only when the week wouldn't run out sooner.
            let first = stack.broad.map { ($0.runsOutAt ?? .distantFuture) > out } ?? false
            v.primary = "\(who) runs out\(first ? " first," : "") around \(aroundTime(out)) at \(lead.recentRunOut != nil ? "this" : "today's") rate."
        } else {
            v.primary = switch lead.state {
            case .plenty: "Plenty of \(name) left for the week."
            case .onPace: "Roughly on track for \(name) this week."
            case .tight: "\(who) is getting tight at today's rate."
            case .veryTight: "\(lead.remaining.percent) of \(name) left with \(roughSpan(lead.timeLeft)) to go."
            }
        }
        return v
    }

    /// The limit as a sentence's subject: "Fable", "The Claude and GPT pool".
    private func subject(_ a: PacingAnalysis, in stack: LimitStack) -> String {
        guard !stack.broadCoversAll, let label = a.label else { return a.shortLabel }
        return "The \(label) pool"
    }

    /// "Week and Fable are untouched.", for a session that's paused.
    private func untouched(_ stack: LimitStack) -> String {
        let week = stack.broad.flatMap { $0.isOut ? nil : $0.period }
        let names = [week?.capitalized].compactMap { $0 } + stack.scoped.filter { !$0.isOut }.map(\.shortLabel)
        return switch names.count {
        case 0: ""
        case 1: (week.map { "Your \($0)" } ?? names[0]) + " is untouched."
        case 2, 3: names.dropLast().joined(separator: ", ") + " and \(names[names.count - 1]) are untouched."
        default: "Your other limits are untouched."
        }
    }

    /// The hour something happens, said loosely: "8 PM today", "10 AM tomorrow", "Wed 10 AM".
    private func aroundTime(_ date: Date) -> String {
        // To the nearest hour, unless it's too close for that to mean anything.
        var d = date
        if date.timeIntervalSince(now) > 2 * 3600, let hour = calendar.dateInterval(of: .hour, for: date) {
            d = date.timeIntervalSince(hour.start) < 1800 ? hour.start : hour.end
        }
        let day = dayOffset(d)
        return (0...1).contains(day) ? "\(shortClock(d)) \(day == 0 ? "today" : "tomorrow")" : shortDayTime(d)
    }

    /// "nearly two days", "just over a day", "about three and a half days", "5 hours".
    private func roughSpan(_ seconds: TimeInterval) -> String {
        let days = seconds / 86400, n = Int(days.rounded()), off = days - Double(n)
        let words = ["", "a", "two", "three", "four", "five", "six", "seven"]
        guard days >= 0.85 else { return TimeFormat.spokenSpan(seconds) }
        guard n < words.count else { return "\(n) days" }
        if abs(off) > 0.25 { return days < 2 ? "about a day and a half" : "about \(words[Int(days)]) and a half days" }
        return (abs(off) <= 0.04 ? "" : off < 0 ? "nearly " : "just over ") + words[n] + (n == 1 ? " day" : " days")
    }

    /// The renewal day for "to reach Saturday"; "renewal" when it renews today.
    private func reachPhrase(_ date: Date) -> String {
        switch dayOffset(date) {
        case 0: "renewal"
        case 1: "tomorrow"
        case ...6: weekdayLong(date)
        default: monthDay(date)
        }
    }
}
