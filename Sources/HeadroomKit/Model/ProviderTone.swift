import Foundation

/// Provider tones: Claude's clay, Codex's jade and Gemini's violet, recut onto Headroom's palette (the same
/// lightness and chroma as the state colors; only the hue is the provider's). One source for the
/// Mac (`Brand.tone`) and SwiftUI (`BrandColors.tone`, `Palette.providerTone`).
///
/// A tone is a signature, never a signal: it draws marks, plan pills, the card's top-edge light
/// and data where the provider is the subject (Activity). It never glows, tints a card or overrides
/// a state color.
public enum ProviderTone {
    /// sRGB hex of the provider's tone for one appearance.
    public static func hex(_ provider: Provider, dark: Bool) -> UInt32 {
        switch (provider, dark) {
        case (.claude, true): 0xE89270
        case (.claude, false): 0xC06240
        case (.codex, true): 0x6ACAA7
        case (.codex, false): 0x268769
        // Violet rather than Google blue: blue is Headroom's "room to spare" state color.
        case (.gemini, true): 0xB4A1EE
        case (.gemini, false): 0x806BB7
        }
    }

    // MARK: Strengths (alpha of the tone)

    /// Activity data: cached reads, new input and output.
    public static let cachedReads = 0.26
    public static let newInput = 0.62
    public static let output = 1.0
    /// Activity's by-model bars.
    public static let modelBar = 0.85
    /// Past weeks: lit cells, and the current week's lit cells.
    public static let pastWeek = 0.80
    public static let pastWeekCurrent = 0.32
    /// Plan pill fill and its 0.5 pt inner stroke.
    public static let pillFill = 0.10
    public static let pillStroke = 0.42

    /// The card's 1.5 pt top-edge light at its brightest.
    public static func edgeLight(dark: Bool) -> Double { dark ? 0.90 : 0.75 }
    /// The soft wash under the edge light.
    public static func edgeWash(dark: Bool) -> Double { dark ? 0.11 : 0.09 }
}

/// What a pacing state is drawn in, for one appearance, in sRGB: a fill from `top` to `bottom`, the color of its text,
/// dots and chart line, and the light it throws on the Mac, the widgets and the phone alike.
public struct StateTone: Sendable {
    public var top: UInt32, bottom: UInt32, text: UInt32
    /// The light's color, and its strength around a fill and from the top-right corner of the Limits card.
    public var glow: UInt32, glowAlpha: Double, cardGlowAlpha: Double

    /// The light is the bottom color's, unless it's `of` another.
    fileprivate init(_ top: UInt32, _ bottom: UInt32, text: UInt32, glow alpha: Double, card: Double, of glow: UInt32? = nil) {
        (self.top, self.bottom, self.text) = (top, bottom, text)
        (self.glow, glowAlpha, cardGlowAlpha) = (glow ?? bottom, alpha, card)
    }
}

extension PacingState {
    public func tone(dark: Bool) -> StateTone {
        switch (self, dark) {
        case (.plenty, true): StateTone(0x8CC2FF, 0x4A8EFF, text: 0x6AA8FF, glow: 0.55, card: 0.16)
        case (.plenty, false): StateTone(0x64A8FF, 0x2270F0, text: 0x1F6FEB, glow: 0.30, card: 0.08)
        case (.onPace, true): StateTone(0xFFFFFF, 0xD3D6DD, text: 0xECEDF1, glow: 0.28, card: 0.07, of: 0xFFFFFF)
        case (.onPace, false): StateTone(0x50535B, 0x25272C, text: 0x2A2C31, glow: 0.16, card: 0.025, of: 0x000000)
        case (.tight, true): StateTone(0xFFDA7A, 0xF4A51F, text: 0xFFC248, glow: 0.50, card: 0.17)
        case (.tight, false): StateTone(0xFFCB55, 0xE99200, text: 0xB87200, glow: 0.30, card: 0.08)
        case (.veryTight, true): StateTone(0xFF8FA2, 0xEE3459, text: 0xFF6982, glow: 0.55, card: 0.20)
        case (.veryTight, false): StateTone(0xFF6F86, 0xDD2448, text: 0xD21F45, glow: 0.30, card: 0.08)
        }
    }
}
