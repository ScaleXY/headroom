import Foundation

/// The popover's height and scroll position: one height for every tab, and plain scrolling.
///
/// The height is the Limits tab's natural height, capped at `restingCap` and at the screen. Every
/// tab opens at it and keeps it; a shorter tab leaves room above the footer, and a longer one
/// scrolls inside the window, which never changes size under the pointer.
///
/// Heights are in points. `chrome` is everything that isn't the scrolling card stack (header,
/// controls, banner, footer and padding), so the viewport is `height - chrome`.
public struct WindowSizing: Equatable, Sendable {
    /// One provider's whole Limits card fits under this, and a laptop screen isn't filled.
    public static let restingCap: Double = 800

    /// min(Limits tab's natural height, the cap, screen max).
    public static func resting(limitsNatural: Double, screenMax: Double) -> Double {
        max(0, min(limitsNatural, restingCap, screenMax))
    }

    public var height: Double
    public var chrome: Double
    /// The card stack's full height on the current tab.
    public var content: Double
    /// How far the card stack is scrolled.
    public private(set) var offset: Double

    public init(height: Double, chrome: Double, content: Double, offset: Double = 0) {
        self.height = height
        self.chrome = chrome
        self.content = content
        self.offset = offset
        clamp()
    }

    public var viewport: Double { max(0, height - chrome) }
    public var maxOffset: Double { max(0, content - viewport) }
    /// Content sits below the visible area (the fade and the "Scroll for more" cue).
    public var hasMoreBelow: Bool { maxOffset - offset > 4 }

    /// Applies a scroll of `down` points (positive: toward the bottom of the content).
    public mutating func scroll(down: Double) {
        offset += down
        clamp()
    }

    /// Keeps the offset in range after the content or the height changed.
    public mutating func clamp() { offset = min(max(offset, 0), maxOffset) }

    /// The scroll indicator in a track as tall as the viewport: its length and its distance from
    /// the top. Nil when everything fits.
    public func thumb(minLength: Double = 28) -> (y: Double, length: Double)? {
        guard maxOffset > 4, viewport > minLength else { return nil }
        let length = max(minLength, viewport * viewport / content)
        return ((viewport - length) * offset / maxOffset, length)
    }
}
