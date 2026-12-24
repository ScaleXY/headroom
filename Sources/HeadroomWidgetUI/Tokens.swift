import HeadroomKit
import SwiftUI

/// sRGB color from a hex literal, as in the app's `rgb(_:_:)`.
public func hex(_ value: UInt32, _ alpha: Double = 1) -> Color {
    Color(.sRGB, red: Double((value >> 16) & 0xFF) / 255, green: Double((value >> 8) & 0xFF) / 255,
          blue: Double(value & 0xFF) / 255, opacity: alpha)
}

public func rgb(_ red: Double, _ green: Double, _ blue: Double) -> Color { Color(red: red, green: green, blue: blue) }

func white(_ a: Double) -> Color { Color(.sRGB, white: 1, opacity: a) }
func black(_ a: Double) -> Color { Color(.sRGB, white: 0, opacity: a) }

extension EnvironmentValues {
    /// The design tokens for the appearance in force.
    public var palette: Palette { Palette(colorScheme) }
}

/// The app's design tokens (`Theme`), resolved for one appearance.
public struct Palette: Sendable {
    public let dark: Bool

    public init(_ scheme: ColorScheme) { dark = scheme == .dark }

    func pick(_ onDark: UInt32, _ onLight: UInt32) -> Color { hex(dark ? onDark : onLight) }
    /// Ink at an opacity, one for each appearance where they differ.
    public func ink(_ onDark: Double, _ onLight: Double? = nil) -> Color {
        dark ? hex(0xF4F4F6, onDark) : hex(0x1C1C1E, onLight ?? onDark)
    }

    /// White laid over dark, black over light.
    public func wash(_ onDark: Double, _ onLight: Double) -> Color { dark ? white(onDark) : black(onLight) }

    public var ink: Color { ink(1) }
    public var muted: Color { ink(0.58, 0.55) }
    public var muted2: Color { ink(0.40) }

    public var cardSolid: Color { pick(0x1C1D22, 0xFFFFFF) }
    public var groupFill: Color { black(dark ? 0.22 : 0.035) }
    public var groupBorder: Color { wash(0.07, 0.05) }
    public var separator: Color { wash(0.07, 0.07) }

    public var meterTrack: Color { black(dark ? 0.32 : 0.06) }
    public var meterTrackBorder: Color { dark ? white(0.06) : .clear }
    public var meterEmpty: Color { wash(0.07, 0.085) }

    public var chartGrid: Color { wash(0.05, 0.055) }
    public var chartLabel: Color { ink(0.42, 0.45) }
    public var chartPill: Color { wash(0.10, 0.06) }
    public var chartDash: Color { ink(0.30, 0.28) }
    public var chipFill: Color { wash(0.07, 0.045) }
    public var chipBorder: Color { wash(0.07, 0.04) }

    public var ok: Color { hex(0x30D158) }
    public var stale: Color { hex(0xFFB020) }
    public var amber: Color { tone(.tight).text }
    public var rose: Color { tone(.veryTight).text }
    public var azure: Color { tone(.plenty).text }

    public func tone(_ state: PacingState) -> Tone {
        let tone = state.tone(dark: dark)
        return Tone(top: hex(tone.top), bottom: hex(tone.bottom), glow: hex(tone.glow, tone.glowAlpha), text: hex(tone.text))
    }

    /// The provider's tone (Claude clay, Codex jade) at `strength` opacity: marks, plan pills, the
    /// card's top-edge light and Activity data. Named strengths live on `ProviderTone`
    /// (`cachedReads`, `newInput`, `output`, `modelBar`, `pastWeek`, `pillFill`, `pillStroke`, ...).
    /// A tone is a signature: it never glows.
    public func providerTone(_ provider: Provider, _ strength: Double = 1) -> Color {
        hex(ProviderTone.hex(provider, dark: dark), strength)
    }

    /// The running session's outline below the warning level, and the lane's key.
    public var laneBarStrong: Color { ink(0.62, 0.55) }
    /// The Limits lane's neutral bars: ink at 34% (26% on light, where ink is darker).
    public var laneBar: Color { ink(0.34, 0.26) }

    /// A 5-hour session's bar: neutral, amber from the warning level, rose once it hit the limit.
    public func laneSession(peak: Double, hit: Bool, warnAt: Double = 0.75) -> Color {
        hit || peak >= 0.999 ? rose : peak >= warnAt - 1e-9 ? amber : laneBar
    }

    /// Recent 5-hour sessions as `HistoryBars`.
    public func sessionBars(_ recent: [WidgetSessionSummary]) -> [(share: Double, color: Color)] {
        recent.map { ($0.peak, laneSession(peak: $0.peak, hit: $0.hitLimit)) }
    }
}

public struct Tone {
    public let top: Color
    public let bottom: Color
    public let glow: Color
    /// Text, dot and chart line color.
    public let text: Color

    public var fill: LinearGradient { LinearGradient([top, bottom]) }
}

extension WidgetProvider {
    /// Some Mac has read a limit of it.
    public var hasReading: Bool { week != nil || session != nil }
    /// How fast the session burns against the rate that lasts, while one runs, and the busier of it and the week.
    var sessionRatio: Double? { session.flatMap { $0.isIdle ? nil : $0.burn.ratio } }
    var burnRatio: Double? { [sessionRatio, week?.burn.ratio].compactMap { $0 }.max() }
    /// "Claude", or "Claude · athul" when there are two.
    public var name: String { shortLabel ?? id.displayName }

    /// How much an account needs watching, for lists that lead with the one that does.
    public func pressure(sessionWeight: Double = 1.5) -> Double {
        if blockedUntil != nil { return 100 }
        let running = session.map { $0.isIdle ? 0 : Double($0.level.rawValue) * sessionWeight } ?? 0
        return Double(week?.state.rawValue ?? 0) * 2 + running + (1 - (week?.left ?? 1))
    }
}
