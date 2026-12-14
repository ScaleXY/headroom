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

/// A limit's name, what's left of it and a thin bar: "5-hour · resets 12:12 PM  58%".
public struct LimitBar: View {
    var line: LimitLine
    /// The short name alone.
    var compact: Bool
    var dim: Bool
    @Environment(\.palette) private var p

    public init(_ line: LimitLine, compact: Bool = false, dim: Bool = false) { self.line = line; self.compact = compact; self.dim = dim }

    public var body: some View {
        let tone = line.warning.map { p.tone($0).text } ?? p.ink(0.78), percent = Int((max(0, line.left) * 100).rounded())
        VStack(spacing: 3) {
            HStack(spacing: 4) {
                if compact {
                    Text(line.short).foregroundStyle(p.muted)
                } else {
                    let name = Text(line.name).foregroundStyle(p.ink(0.85))
                    ViewThatFits(in: .horizontal) {
                        (name + Text(line.detail.map { " · \($0)" } ?? "").foregroundStyle(p.muted)).fixedSize()
                        name
                    }
                }
                Spacer(minLength: 2)
                Text("\(percent)%").fontWeight(.bold).monospacedDigit().foregroundStyle(line.warning == nil ? p.ink : tone)
            }
            .font(.system(size: 9.5, weight: .semibold)).lineLimit(1)
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(p.ink(0.14))
                    Capsule().fill(tone).frame(width: line.left <= 0 ? 0 : max(3.5, g.size.width * min(line.left, 1))).widgetAccentable()
                }
            }
            .frame(height: 3.5)
            .opacity(dim ? 0.5 : 1)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(line.name), \(percent) percent left" + (line.detail.map { ", \($0)" } ?? ""))
    }
}
