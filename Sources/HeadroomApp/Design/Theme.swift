import AppKit
import HeadroomKit

/// sRGB color from a hex literal, e.g. `rgb(0xD97757)`.
func rgb(_ hex: UInt32, _ alpha: CGFloat = 1) -> NSColor {
    NSColor(
        srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
        green: CGFloat((hex >> 8) & 0xFF) / 255,
        blue: CGFloat(hex & 0xFF) / 255,
        alpha: alpha
    )
}

func white(_ alpha: CGFloat) -> NSColor { NSColor(srgbRed: 1, green: 1, blue: 1, alpha: alpha) }
func black(_ alpha: CGFloat) -> NSColor { NSColor(srgbRed: 0, green: 0, blue: 0, alpha: alpha) }

/// Design tokens (PLAN §3.3), resolved for one appearance.
struct Theme: Sendable {
    let isDark: Bool

    static let dark = Theme(isDark: true)
    static let light = Theme(isDark: false)

    static func current(for appearance: NSAppearance) -> Theme {
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? .dark : .light
    }

    /// A veil over the surface: white at `dark` alpha on dark, black at `light` alpha on light.
    func tint(_ dark: CGFloat, _ light: CGFloat) -> NSColor { isDark ? white(dark) : black(light) }

    func hex(_ dark: UInt32, _ light: UInt32) -> NSColor { rgb(isDark ? dark : light) }

    // MARK: Text

    var ink: NSColor { hex(0xF4F4F6, 0x1C1C1E) }
    var muted: NSColor { ink.alpha(isDark ? 0.58 : 0.55) }
    var muted2: NSColor { ink.alpha(0.40) }
    var faint: NSColor { ink.alpha(0.30) }

    // MARK: Surfaces

    var windowFill: NSColor { hex(0x131418, 0xEDEDF1) }
    var windowSheen: NSColor { white(isDark ? 0.05 : 1) }
    var windowBorder: NSColor { tint(0.09, 0.07) }

    var cardTop: NSColor { white(isDark ? 0.058 : 1) }
    var cardBottom: NSColor { white(isDark ? 0.03 : 1) }
    var cardBorder: NSColor { tint(0.075, 0.05) }
    var cardHighlight: NSColor { tint(0.07, 0) }
    /// Opaque approximation of the card surface, used where shapes need a "hole" (chart dots).
    var cardSolid: NSColor { hex(0x202125, 0xFFFFFF) }

    var groupFill: NSColor { black(isDark ? 0.20 : 0.035) }
    var groupBorder: NSColor { tint(0.07, 0.04) }
    var separator: NSColor { tint(0.07, 0.06) }

    var segmentTrack: NSColor { tint(0.06, 0.05) }
    var segmentTrackBorder: NSColor { tint(0.06, 0) }
    var segmentOnTop: NSColor { white(isDark ? 0.17 : 1) }
    var segmentOnBottom: NSColor { white(isDark ? 0.10 : 1) }

    var meterTrack: NSColor { black(isDark ? 0.30 : 0.06) }
    var meterTrackBorder: NSColor { tint(0.06, 0) }
    var meterEmpty: NSColor { white(isDark ? 0.055 : 0.7) }

    var chartGrid: NSColor { tint(0.05, 0.05) }
    var chartBaseline: NSColor { tint(0.05, 0.10) }
    var chartLabel: NSColor { ink.alpha(0.42) }
    var chartPill: NSColor { tint(0.10, 0.06) }
    var chartDash: NSColor { ink.alpha(isDark ? 0.30 : 0.28) }

    var chipFill: NSColor { tint(0.06, 0.045) }
    var chipBorder: NSColor { tint(0.07, 0.04) }
    var tileFill: NSColor { tint(0.045, 0.035) }

    var ok: NSColor { rgb(0x30D158) }
    var stale: NSColor { rgb(0xFFB020) }
    var error: NSColor { rose }

    var amber: NSColor { hex(0xFFC248, 0xB87200) }
    var rose: NSColor { hex(0xFF6982, 0xD21F45) }
    var azure: NSColor { hex(0x6AA8FF, 0x1F6FEB) }
    var azureLight: NSColor { hex(0x8CC2FF, 0x2270F0) }

    // MARK: Pacing (PLAN §3.3)

    func pacing(_ state: PacingState) -> PacingColors {
        switch (state, isDark) {
        case (.plenty, true): PacingColors(0x8CC2FF, 0x4A8EFF, glow: 0.55, text: 0x6AA8FF)
        case (.plenty, false): PacingColors(0x64A8FF, 0x2270F0, glow: 0.30, text: 0x1F6FEB)
        case (.onPace, true): PacingColors(0xFFFFFF, 0xD3D6DD, glow: 0.28, of: 0xFFFFFF, text: 0xECEDF1)
        case (.onPace, false): PacingColors(0x50535B, 0x25272C, glow: 0.16, of: 0x000000, text: 0x2A2C31)
        case (.tight, true): PacingColors(0xFFDA7A, 0xF4A51F, glow: 0.50, text: 0xFFC248)
        case (.tight, false): PacingColors(0xFFCB55, 0xE99200, glow: 0.30, text: 0xB87200)
        case (.veryTight, true): PacingColors(0xFF8FA2, 0xEE3459, glow: 0.55, text: 0xFF6982)
        case (.veryTight, false): PacingColors(0xFF6F86, 0xDD2448, glow: 0.30, text: 0xD21F45)
        }
    }

    /// The Limits card's top-right glow in the state color (spec §2 rule 4). Signals glow; provider tones never do.
    func stateGlow(_ state: PacingState) -> NSColor {
        let g = state.cardGlow(dark: isDark)
        return rgb(g.hex, CGFloat(g.alpha))
    }

    // MARK: Provider tones

    /// The provider's tone (clay or jade) at `strength` alpha (spec §2): marks, plan pills, the card's
    /// top-edge light, and Activity data. Strengths in use are named on `ProviderTone`
    /// (`cachedReads`, `newInput`, `output`, `modelBar`, `pastWeek`, `pillFill`, ...).
    func providerTone(_ provider: Provider, _ strength: CGFloat = 1) -> NSColor {
        rgb(ProviderTone.hex(provider, dark: isDark), strength)
    }

    func session(_ level: SessionLevel) -> NSColor {
        switch level {
        case .normal: ink
        case .amber: amber
        case .rose, .blocked: rose
        }
    }
}

struct PacingColors: Sendable {
    let top: NSColor
    let bottom: NSColor
    let glow: NSColor
    /// Text, dot and chart line color.
    let text: NSColor

    /// The glow is the bottom color at `glow` alpha, unless it's `of` another.
    init(_ top: UInt32, _ bottom: UInt32, glow: CGFloat, of glowHex: UInt32? = nil, text: UInt32) {
        (self.top, self.bottom, self.glow, self.text) = (rgb(top), rgb(bottom), rgb(glowHex ?? bottom, glow), rgb(text))
    }
}

/// Brand identity colors (PLAN §3.3). Identity only, never a pacing state.
///
/// In the UI a provider is drawn in its **tone** (`Theme.providerTone`): clay or jade recut onto
/// Headroom's palette. These stay for pure identity, such as the share card's brand art.
struct Brand: Sendable {
    let provider: Provider
    let base: NSColor
    let light: NSColor
    let deep: NSColor
    /// Activity "new input" segment color.
    let newInput: NSColor

    static func of(_ provider: Provider) -> Brand {
        switch provider {
        case .claude: Brand(provider: provider, base: rgb(0xD97757), light: rgb(0xF0A084), deep: rgb(0x9E4A2F), newInput: rgb(0xE58A6B))
        case .codex: Brand(provider: provider, base: rgb(0x10A37F), light: rgb(0x3FD0A3), deep: rgb(0x07664F), newInput: rgb(0x2FB78F))
        case .gemini: Brand(provider: provider, base: rgb(0x927DDD), light: rgb(0xBBAFF6), deep: rgb(0x55438E), newInput: rgb(0xA18EE8))
        }
    }

    func tone(_ theme: Theme, _ strength: CGFloat = 1) -> NSColor { theme.providerTone(provider, strength) }
}
