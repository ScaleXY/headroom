import Foundation
import HeadroomKit

/// Everything a share may contain (PLAN §8). By construction it has no field for project names,
/// paths, session IDs or historical glide curves, so none can leak into a card or text block.
struct ShareModel: Equatable {
    struct Pace: Equatable {
        var state: PacingState
        var cells: Int
        var percentLeft: Int
        var period: String          // "week" / "month"
        var renewCaption: String    // "renews Wed 6:00 AM"
        /// The model whose own limit the numbers are ("Fable"); nil for the week or month.
        var scope: String? = nil

        /// "82% of week left", "12% of Fable left".
        var whatsLeft: String { "\(percentLeft)% of \(scope ?? period) left" }
    }

    var provider: Provider
    var plan: String?
    var spanLong: String            // "Mon, 2 – 6 PM · 4 hours"
    var spanDuration: String        // "4 hours"
    var tokens: Int64
    var newOnly: Bool
    /// Nil when "Show cost on share cards" is off.
    var costMicros: Int64?
    var cachedShare: Double
    var newShare: Double
    var outputShare: Double
    /// Tokens per bar across the selected span (≤ 24 bars) and their labels.
    var bars: [Int64]
    var barLabels: [String]
    var barUnit: String             // "hr", "4h", "day", "2d"
    var pace: Pace?
    /// Share of the weekly allowance the span used, when known ("≈ 1% used in 4 hours").
    var allowanceUsed: Double?

    /// "≈ $12.40"
    var cost: String? { costMicros.map { "≈ " + NumberFormat.dollars(micros: $0, style: .precise) } }

    /// "91% cached · 8% new · 1% out"
    var composition: String {
        let parts = [(cachedShare, "cached"), (newShare, "new"), (outputShare, "out")].dropFirst(newOnly ? 1 : 0)
        return parts.map { "\(NumberFormat.percent($0)) \($1)" }.joined(separator: " · ")
    }
}

@MainActor
enum ShareBuilder {
    /// Builds a share from an Activity card (selected span) and the provider's pace numbers.
    static func make(activity: ActivityCardModel, pace: PaceCardModel?, mode: ActivityMode, includeCost: Bool, burnInSpan: Double?,
                     durationText: String) -> ShareModel {
        let selected = activity.bars[activity.selection], totals = activity.totals
        func tokens(_ t: TokenCounts) -> Int64 { mode == .all ? t.total : t.fresh }
        // Merge into at most 24 bars.
        let group = max(1, Int(ceil(Double(selected.count) / 24)))
        let barSeconds = selected.first.map { $0.end.timeIntervalSince($0.start) } ?? 3600
        // A day is 23 hours when the clocks go forward.
        let daily = barSeconds >= 23 * 3600
        let f = DateFormatter()
        f.locale = Display.locale
        f.calendar = Display.calendar
        f.timeZone = Display.calendar.timeZone
        f.setLocalizedDateFormatFromTemplate(selected.count > 30 || daily ? "MMMd" : "j")
        let merged = stride(from: selected.startIndex, to: selected.endIndex, by: group).map { selected[$0..<min($0 + group, selected.endIndex)] }
        // What one drawn bar holds: merged days say so ("2d"), or the peak would read as a day's.
        let hours = barSeconds * Double(group) / 3600
        let total = Double(max(1, tokens(totals)))
        var share = ShareModel(
            provider: activity.provider, plan: pace?.plan, spanLong: activity.spanLong, spanDuration: durationText,
            tokens: tokens(totals), newOnly: mode == .newOnly, costMicros: includeCost ? activity.micros : nil,
            cachedShare: mode == .all ? Double(totals.cacheRead) / total : 0,
            newShare: Double(totals.newInput + totals.cacheWrite) / total, outputShare: Double(totals.output) / total,
            bars: merged.map { $0.reduce(0) { $0 + tokens($1.tokens) } },
            barLabels: merged.map { f.string(from: $0.first!.start).replacingOccurrences(of: "\u{202F}", with: " ") },
            barUnit: daily ? (group > 1 ? "\(group)d" : "day") : hours >= 4 ? "\(Int(hours))h" : "hr", allowanceUsed: burnInSpan
        )
        if let hero = pace?.hero, let meter = pace?.meter {
            share.pace = .init(state: meter.state, cells: meter.cells, percentLeft: hero.percentLeft,
                               period: hero.label.contains("month") ? "month" : "week", renewCaption: hero.renewCaption, scope: hero.scope)
        }
        return share
    }

    /// The aligned monospace text block (Copy as Text).
    static func text(_ shares: [ShareModel]) -> String {
        let blocks = shares.map { s in
            var lines = ["\(NumberFormat.tokens(s.tokens)) \(s.provider.displayName)\(s.newOnly ? " new" : "") tokens" + (s.cost.map { " · \($0) at API rates" } ?? "")]
            lines += [sparkline(s.bars), s.composition]
            if let p = s.pace {
                if let used = s.allowanceUsed { lines.append("ate \(wholePercent(used)) of my \(p.scope.map { "\($0) limit" } ?? p.period)") }
                lines.append((0..<5).map { $0 < p.cells ? p.state.emojiCell : PacingState.emptyEmojiCell }.joined() + " \(p.whatsLeft)")
            }
            return lines.joined(separator: "\n")
        }
        return (shares.first.map { "Headroom · \($0.spanLong)\n" } ?? "") + blocks.joined(separator: "\n\n")
    }

    /// "1%", or "<1%" for a sliver.
    static func wholePercent(_ f: Double) -> String { f > 0 && f < 0.005 ? "<1%" : percent(f) }

    private static func sparkline(_ values: [Int64]) -> String {
        let ticks = Array("▁▂▃▄▅▆▇█"), top = Double(values.max() ?? 0)
        guard top > 0 else { return String(repeating: "▁", count: max(values.count, 1)) }
        return String(values.map { ticks[Int((Double(max($0, 0)) / top * 7).rounded())] })
    }
}
