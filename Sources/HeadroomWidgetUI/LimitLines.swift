import HeadroomKit
import SwiftUI

/// One of the limits that isn't the big number, ready to draw.
public struct LimitLine: Identifiable {
    public var id: String { name }
    /// "5-hour", "This week", "Fable".
    public var name: String
    /// "5h", "Week", "Fable".
    public var short: String
    public var left: Double
    /// "resets 12:12 PM", "renews Sat", "not in use".
    public var detail: String?
    /// Set when the limit itself is getting tight; neutral otherwise.
    public var warning: PacingState?
    public var isSession = false
}

extension WidgetProvider {
    /// The session, then the other long limits, in the Limits card's order. Past its reset, a limit is whole again.
    public func otherLimits(_ copy: Copy) -> [LimitLine] {
        let session = session.map { s in
            let resets = s.isIdle ? nil : s.resetsAt.flatMap { $0 > copy.now ? $0 : nil }
            return LimitLine(name: "5-hour", short: "5h", left: resets == nil ? 1 : s.left, detail: resets.map { "resets " + copy.when($0) } ?? "ready",
                             warning: resets == nil ? nil : s.level.warning, isSession: true)
        }
        return [session].compactMap { $0 } + (limits ?? []).map { l in
            let renewed = l.resetsAt.map { $0 <= copy.now } ?? false
            let day = renewed ? nil : l.resetsAt.map {
                "renews " + (copy.isToday($0) ? copy.when($0) : TimeFormat.weekdayShort($0, calendar: copy.calendar, locale: copy.locale))
            }
            return LimitLine(name: l.name, short: l.short, left: renewed ? 1 : l.left, detail: l.inUse == false ? "not in use" : day,
                             warning: renewed ? nil : l.warning)
        }
    }
}

@MainActor
extension Palette {
    /// A limit's name (the short one alone when `compact`), what's left of it and a thin bar: "5-hour · resets 12:12 PM  58%".
    public func limit(_ line: LimitLine, compact: Bool = false, dim: Bool = false) -> some View {
        let tone = line.warning.map { tone($0).text } ?? ink(0.78)
        return VStack(spacing: 3) {
            HStack(spacing: 4) {
                if compact {
                    Text(line.short).foregroundStyle(muted)
                } else {
                    let name = Text(line.name).foregroundStyle(ink(0.85))
                    ViewThatFits(in: .horizontal) {
                        (name + Text(line.detail.map { " · \($0)" } ?? "").foregroundStyle(muted)).fixedSize()
                        name
                    }
                }
                Spacer(minLength: 2)
                Text(line.left.percent).fontWeight(.bold).monospacedDigit().foregroundStyle(line.warning == nil ? ink : tone)
            }
            .font(.fixed(9.5, .semibold)).lineLimit(1)
            thinBar(line.left, tone, track: ink(0.14), least: 3.5).frame(height: 3.5).opacity(dim ? 0.5 : 1)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(line.name), \(line.left.percent.dropLast()) percent left" + (line.detail.map { ", \($0)" } ?? ""))
    }
}
