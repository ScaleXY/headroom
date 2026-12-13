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
        var out: [LimitLine] = []
        if let s = session {
            let running = !s.isIdle && (s.resetsAt ?? .distantPast) > copy.now
            let warning: PacingState? = switch s.level {
            case .normal: nil
            case .amber: .tight
            case .rose, .blocked: .veryTight
            }
            out.append(LimitLine(name: "5-hour", short: "5h", left: running ? s.left : 1,
                                 detail: running ? s.resetsAt.map { "resets " + copy.when($0) } : "ready", warning: running ? warning : nil, isSession: true))
        }
        for l in limits ?? [] {
            let renewed = l.resetsAt.map { $0 <= copy.now } ?? false
            let day: String? = renewed ? nil : l.resetsAt.map {
                "renews " + (TimeFormat.dayOffset($0, now: copy.now, calendar: copy.calendar) == 0 ? copy.when($0)
                    : TimeFormat.weekdayShort($0, calendar: copy.calendar, locale: copy.locale))
            }
            out.append(LimitLine(name: l.name, short: l.short, left: renewed ? 1 : l.left, detail: l.inUse == false ? "not in use" : day,
                                 warning: renewed ? nil : l.warning))
        }
        return out
    }
}

/// A limit's name, what's left of it and a thin bar: "5-hour · resets 12:12 PM  58%".
public struct LimitBar: View {
    public var line: LimitLine
    /// The short name alone.
    public var compact = false
    public var dim = false
    @Environment(\.colorScheme) private var scheme

    public var body: some View {
        let p = Palette(scheme)
        let tone = line.warning.map { p.tone($0).text } ?? p.ink.opacity(0.78)
        VStack(spacing: 3) {
            HStack(spacing: 4) {
                if compact {
                    Text(line.short).foregroundStyle(p.muted)
                } else {
                    ViewThatFits(in: .horizontal) {
                        (Text(line.name).foregroundStyle(p.ink.opacity(0.85)) + Text(line.detail.map { " · \($0)" } ?? "").foregroundStyle(p.muted)).fixedSize()
                        Text(line.name).foregroundStyle(p.ink.opacity(0.85))
                    }
                }
                Spacer(minLength: 2)
                Text("\(Int((max(0, line.left) * 100).rounded()))%").fontWeight(.bold).monospacedDigit().foregroundStyle(line.warning == nil ? p.ink : tone)
            }
            .font(Fonts.text(9.5, .semibold)).lineLimit(1)
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(p.ink.opacity(0.14))
                    Capsule().fill(tone).frame(width: line.left <= 0 ? 0 : max(3.5, g.size.width * min(line.left, 1))).widgetAccentable()
                }
            }
            .frame(height: 3.5)
            .opacity(dim ? 0.5 : 1)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(line.name), \(Int((max(0, line.left) * 100).rounded())) percent left" + (line.detail.map { ", \($0)" } ?? ""))
    }

    public init(line: LimitLine, compact: Bool = false, dim: Bool = false) {
        self.line = line; self.compact = compact; self.dim = dim
    }
}
