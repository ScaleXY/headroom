import HeadroomKit
import SwiftUI
import WidgetKit

/// The complications: one set for the iPhone and iPad Lock Screen and for Apple Watch faces.
public enum ComplicationKind: String, CaseIterable, Sendable {
    /// The 5-hour session: what's left and the time to its reset.
    case session
    /// The week (or the month): what's left and the pacing state.
    case week
    /// Week and session together, or the two accounts that need watching most.
    case pace
    /// The Burn-o-meter: how fast you're spending against the rate that lasts.
    case burn

    public var kind: String { "com.scalexy.headroom.complication.\(rawValue)" }
    public var title: String { gallery.title }
    public var summary: String { gallery.summary }

    private var gallery: (title: String, summary: String) {
        switch self {
        case .session: ("5-Hour Session", "Time to the 5-hour reset, and what's left.")
        case .week: ("This Week", "What's left this week, and whether you're on track.")
        case .pace: ("Headroom", "The week and the 5-hour session at a glance.")
        case .burn: ("Burn-o-meter", "How fast you're spending against the rate that lasts.")
        }
    }

    /// Shapes this kind draws (the Pace kind has no circle; corners are watchOS only).
    public var shapes: [AccessoryShape] { self == .pace ? [.rectangular, .inline] : [.circular, .rectangular, .inline, .corner] }
}

/// Accessory widget shapes, independent of `WidgetFamily` so the Mac can render previews.
public enum AccessoryShape: String, CaseIterable, Sendable {
    case circular, rectangular, inline, corner
}

/// Full color on colorful faces; one tint on the Lock Screen, StandBy at night and tinted faces.
public enum AccessoryTint: Sendable {
    case color, mono

    func callAsFunction(_ color: Color) -> Color { self == .color ? color : .primary }
}

extension EnvironmentValues {
    /// Set by the extension from `widgetRenderingMode`, and by previews directly.
    @Entry public var accessoryTint: AccessoryTint = .color
    /// Previews drawn at a fixed moment can't use ticking timers (they always count from the real
    /// clock), so they set this and countdowns print as of `now` instead.
    @Entry public var staticTimers = false
    /// Drawn by `ImageRenderer` (previews, review PNGs), which can't draw controls such as `Link`.
    @Entry public var drawnOffscreen = false
}

/// One limit as the complications say it. Past its reset it's whole again, whatever the last sync said.
private struct Reading {
    /// "5H", "WK", or the model whose limit leads ("FABLE").
    var tag: String
    var left = 1.0
    var tone = PacingState.plenty
    /// "62% left", over a line about where it's going.
    var title: String, line: String
    /// The line at its shortest, beside the percent.
    var detail: String
    /// The time to the reset, while there's one to wait for.
    var resetsAt: Date?

    init(session: WidgetSession?, _ copy: Copy) {
        tag = "5H"
        guard let s = session, let end = s.resetsAt, end > copy.now, !s.isIdle else {
            title = "Ready · 100%"; line = "Starts with your next prompt"; detail = "ready"
            return
        }
        left = s.left; tone = s.state; resetsAt = end; title = "\(left.percent) left"; detail = "resets " + copy.when(end)
        line = if let out = s.runsOutAt, out < end {
            "Runs out \(copy.when(out)) · resets \(copy.when(end))"
        } else {
            "Resets \(copy.when(end))" + (s.leftAtReset.map { " · \($0.percent) left then" } ?? "")
        }
    }

    init(week: WidgetWeek?, _ copy: Copy) {
        tag = week.map { $0.scope?.uppercased() ?? ($0.monthly == true ? "MO" : "WK") } ?? "WK"
        let current = week.flatMap { $0.resetsAt > copy.now ? $0 : nil }
        if let current { left = current.left; tone = current.state }
        title = "\(left.percent) left"; detail = tone.word
        line = "\(tone.word) · " + (current.map { copy.renews($0.resetsAt) } ?? "renews soon")
    }
}

/// One complication for one account, as of `now`.
public struct ComplicationView: View {
    var kind: ComplicationKind
    var shape: AccessoryShape
    /// The account it shows; nil before the first sync.
    var provider: WidgetProvider?
    /// The next account down, for the Pace kind's second row.
    var second: WidgetProvider?
    /// When the Macs were last heard from.
    var generatedAt: Date?
    var now: Date

    public init(kind: ComplicationKind, shape: AccessoryShape, provider: WidgetProvider?, second: WidgetProvider? = nil,
                generatedAt: Date?, now: Date) {
        self.kind = kind; self.shape = shape; self.provider = provider; self.second = second?.key == provider?.key ? nil : second
        self.generatedAt = generatedAt; self.now = now
    }

    @Environment(\.accessoryTint) private var tint
    @Environment(\.palette) private var p
    @Environment(\.calendar) private var calendar
    @Environment(\.locale) private var locale

    private var stale: Bool { generatedAt.map(copy.isStale) ?? true }
    private var copy: Copy { Copy(now: now, (calendar, locale)) }
    private func week(_ a: WidgetProvider) -> Reading { Reading(week: a.week, copy) }

    public var body: some View {
        if let a = provider, a.hasReading {
            let session = Reading(session: a.session, copy), week = week(a), burn = burn(a)
            let main = kind == .week ? week : session
            switch shape {
            case .circular:
                if kind == .burn {
                    AccessoryDial(ratio: burn.ratio, dim: stale) { Text(Self.ratioText(burn.ratio)).font(.number(12)).minimumScaleFactor(0.6) }
                } else {
                    circle(main)
                }
            case .rectangular:
                VStack(alignment: .leading, spacing: 2) {
                    rectangle(a, main, session, week, burn)
                    if stale, let generatedAt { Text(copy.ago(generatedAt)).font(.system(size: 9, weight: .medium)).opacity(0.6) }
                }
                .fullWidth()
            case .inline: Text(inline(a, session, week, burn.ratio))
            case .corner:
                if kind == .burn {
                    Text(Self.ratioText(burn.ratio)).font(.number(14))
                        .cornerLabel(min((burn.ratio ?? 0) / BurnGauge.maxRatio, 1), "Burn")
                } else {
                    Text(main.left.percent).font(.number(14)).cornerLabel(main.left, cornerText(a, session))
                }
            }
        } else {
            empty
        }
    }

    // MARK: Circular

    private func circle(_ r: Reading) -> some View {
        AccessoryRing(fraction: r.left, tone: r.tone, dim: stale) {
            VStack(spacing: 0) {
                if let end = r.resetsAt {
                    Countdown(now: now, to: end).font(.number(12)).multilineTextAlignment(.center).minimumScaleFactor(0.6).lineLimit(1)
                } else {
                    Text(r.left.percent).font(.number(14)).minimumScaleFactor(0.6)
                }
                Text(r.tag).font(.system(size: 7.5, weight: .bold)).opacity(0.7).lineLimit(1).minimumScaleFactor(0.7).padding(.horizontal, 8)
            }
            .padding(.horizontal, kind == .week ? 0 : 6)
        }
    }

    // MARK: Rectangular

    @ViewBuilder
    private func rectangle(_ a: WidgetProvider, _ main: Reading, _ session: Reading, _ week: Reading, _ burn: Burn) -> some View {
        switch kind {
        case .session, .week:
            header(a, main.tag)
            figure(main.title, 15)
            AccessoryCells(fraction: main.left, tone: main.tone)
            note(main.line)
        case .pace:
            if let second {
                row(a, week)
                row(second, self.week(second))
            } else {
                header(a, nil)
                line(week.tag, week.left, week.tone, week.detail)
                if a.session != nil {
                    line(session.tag, session.left, session.tone, session.detail)
                } else if let other = a.otherLimits(copy).first {
                    line(other.short.uppercased(), other.left, other.warning ?? .onPace, other.detail ?? "")
                }
            }
        case .burn:
            header(a, "BURN")
            HStack(spacing: 10) {
                gauge(session.tag, burn.session)
                gauge(week.tag, burn.week)
            }
            note(burn.sentence)
        }
    }

    private func figure(_ text: String, _ size: CGFloat) -> some View { Text(text).font(.number(size)).widgetAccentableIfMono(tint) }
    private func note(_ text: String) -> some View { Text(text).font(.system(size: 11, weight: .medium)).lineLimit(1).opacity(0.8) }
    private func tag(_ text: String, _ size: CGFloat = 9) -> some View { Text(text).font(.system(size: size, weight: .bold)).opacity(0.6) }

    @ViewBuilder
    private func name(_ a: WidgetProvider, hides: Bool = false) -> some View {
        a.id.mark.fill(tint(p.providerTone(a.id))).square(10)
        Text(a.name).font(.system(size: 11, weight: .semibold)).lineLimit(1).privacySensitive(hides)
    }

    private func header(_ a: WidgetProvider, _ trailing: String?) -> some View {
        HStack(spacing: 4) {
            name(a, hides: a.name != a.id.displayName)
            Spacer(minLength: 2)
            if let trailing { tag(trailing) }
        }
    }

    private func row(_ a: WidgetProvider, _ week: Reading) -> some View {
        HStack(spacing: 5) {
            name(a)
            Spacer(minLength: 2)
            AccessoryCells(fraction: week.left, tone: week.tone).frame(width: 40)
            figure(week.left.percent, 12)
        }
    }

    private func line(_ label: String, _ left: Double, _ tone: PacingState, _ detail: String) -> some View {
        HStack(spacing: 5) {
            tag(label).fixedSize().frame(minWidth: 16, alignment: .leading)
            AccessoryCells(fraction: left, tone: tone).frame(width: 40)
            figure(left.percent, 12)
            ViewThatFits(in: .horizontal) {
                Text(detail).font(.system(size: 10, weight: .medium)).lineLimit(1).fixedSize().opacity(0.75)
                Color.clear.square(0)
            }
        }
    }

    private func gauge(_ label: String, _ ratio: Double?) -> some View {
        HStack(spacing: 4) {
            AccessoryDial(ratio: ratio, dim: stale) { EmptyView() }.square(22)
            VStack(alignment: .leading, spacing: 0) {
                tag(label, 8.5)
                figure(Self.ratioText(ratio), 13)
            }
        }
    }

    // MARK: Words

    private func inline(_ a: WidgetProvider, _ session: Reading, _ week: Reading, _ ratio: Double?) -> String {
        let weekly = "\(a.week?.scope ?? a.name) \(week.left.percent) · "
        switch kind {
        case .session:
            return "\(a.name) 5h " + (session.resetsAt.map { "\(session.left.percent) · \(TimeFormat.countdown($0.timeIntervalSince(now)))" } ?? "ready")
        case .week: return weekly + week.detail
        case .pace:
            if let second { return "\(a.id.displayName) \(week.left.percent) · \(second.id.displayName) \(self.week(second).left.percent)" }
            return weekly + (a.session == nil ? week.detail : "5h \(session.left.percent)")
        case .burn: return "\(a.name) burning \(Self.ratioText(ratio))"
        }
    }

    private func cornerText(_ a: WidgetProvider, _ session: Reading) -> String {
        if kind == .week { return a.week?.scope.map { "\($0) left" } ?? "\(a.id.displayName) \(a.week?.monthly == true ? "month" : "week")" }
        return session.resetsAt.map { "5h · " + TimeFormat.countdown($0.timeIntervalSince(now)) } ?? "5h ready"
    }

    private typealias Burn = (session: Double?, week: Double?, ratio: Double?, sentence: String)

    private func burn(_ a: WidgetProvider) -> Burn {
        let session = a.session.flatMap { $0.isIdle ? nil : $0.burn.ratio }, week = a.week?.burn.ratio
        let ratio = [session, week].compactMap { $0 }.max()
        let sentence = switch ratio.map(BurnGauge.state) {
        case nil: "Gathering history…"
        case .plenty: "Cruising"
        case .onPace: "Right on track"
        case .tight: "Ease off a little"
        case .veryTight: ratio?.isFinite == true ? "Slow down" : "Used up"
        }
        return (session, week, ratio, sentence)
    }

    /// "1.4×", "Out", or "—" without a reading.
    public static func ratioText(_ ratio: Double?) -> String {
        guard let ratio else { return "—" }
        return ratio.isFinite ? String(format: ratio < 10 ? "%.1f×" : "%.0f×", ratio) : "Out"
    }

    // MARK: Empty

    @ViewBuilder
    private var empty: some View {
        switch shape {
        case .circular, .corner:
            ZStack {
                AccessoryBackdrop()
                HeadroomMarkView(22).opacity(0.8)
            }
        case .rectangular:
            VStack(alignment: .leading, spacing: 2) {
                Text("Headroom").font(.system(size: 13, weight: .semibold))
                Text("Turn on sync in Headroom on your Mac.").font(.system(size: 11, weight: .medium)).opacity(0.8).lineLimit(2)
            }
            .fullWidth()
        case .inline:
            Text("Headroom · waiting for your Mac")
        }
    }
}

// MARK: - Pieces

/// The accessory backing disc, as the system draws it.
private struct AccessoryBackdrop: View {
    var body: some View {
        #if os(iOS) || os(watchOS)
        AccessoryWidgetBackground()
        #else
        Circle().fill(Color.primary.opacity(0.18))
        #endif
    }
}

/// A full ring of what's left, drawn by hand so it looks the same on every platform and in previews.
private struct AccessoryRing<Center: View>: View {
    var fraction: Double, tone: PacingState, dim: Bool
    @ViewBuilder var center: Center
    @Environment(\.accessoryTint) private var tint
    @Environment(\.palette) private var p

    var body: some View {
        let circle = Circle().inset(by: 3.5)
        ZStack {
            AccessoryBackdrop()
            circle.stroke(Color.primary.opacity(0.18), lineWidth: 4.5)
            circle.trim(from: 0, to: max(0.001, min(fraction, 1)))
                .stroke(tint(p.tone(tone).text), 4.5, round: true)
                .rotationEffect(.degrees(-90))
                .widgetAccentableIfMono(tint)
                .opacity(dim ? 0.55 : 1)
            center
        }
    }
}

/// A Burn-o-meter in miniature: a 240° arc from 0 to 3× with a marker at the burn ratio.
private struct AccessoryDial<Center: View>: View {
    var ratio: Double?, dim: Bool
    @ViewBuilder var center: Center
    @Environment(\.accessoryTint) private var tint
    @Environment(\.palette) private var p

    var body: some View {
        GeometryReader { g in
            let side = min(g.size.width, g.size.height), width: CGFloat = side > 30 ? 4 : 2.5
            let arc = { (share: Double) in
                Path { $0.addArc(center: CGPoint(g.size.width / 2, g.size.height / 2), radius: side / 2 - 4, startAngle: .degrees(150),
                                 endAngle: .degrees(150 + 240 * share), clockwise: false) }
            }
            ZStack {
                if side > 30 { AccessoryBackdrop() }
                arc(1).stroke(.primary.opacity(0.2), width, round: true)
                arc(((ratio ?? 0) / BurnGauge.maxRatio).unit).stroke(tint(p.tone(BurnGauge.state(ratio ?? 0)).text), width, round: true)
                    .widgetAccentableIfMono(tint)
                    .opacity(ratio == nil || dim ? 0.5 : 1)
                center
            }
        }
    }
}

/// Five cells in one tone, like the menu bar meter, sized for accessories.
private struct AccessoryCells: View {
    var fraction: Double, tone: PacingState
    @Environment(\.accessoryTint) private var tint
    @Environment(\.palette) private var p

    var body: some View {
        let lit = PacingEngine.cells(remaining: fraction)
        HStack(spacing: 2) {
            ForEach(0..<5, id: \.self) { i in
                RoundedRectangle(cornerRadius: 1.5).fill(i < lit ? tint(p.tone(tone).text) : .primary.opacity(0.2)).widgetAccentableIfMono(tint, i < lit)
            }
        }
        .frame(height: 6)
    }
}

extension View {
    /// Marks the value layer for the system tint when the face or Lock Screen is monochrome.
    @ViewBuilder
    fileprivate func widgetAccentableIfMono(_ tint: AccessoryTint, _ on: Bool = true) -> some View {
        #if os(iOS) || os(watchOS)
        widgetAccentable(tint == .mono && on)
        #else
        self
        #endif
    }

    /// A watch-face corner: the value inside, a gauge along the bezel.
    @ViewBuilder
    fileprivate func cornerLabel(_ fraction: Double, _ text: String) -> some View {
        #if os(watchOS)
        widgetCurvesContent().widgetLabel { Gauge(value: fraction.unit) { Text(text) } }
        #else
        self
        #endif
    }
}
