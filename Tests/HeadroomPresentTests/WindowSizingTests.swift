import Testing
@testable import HeadroomPresent

/// One height for every tab, and plain scrolling inside it.
@Suite struct WindowSizingTests {
    @Test func restingHeightIsTheLimitsTabCapped() {
        #expect(WindowSizing.resting(limitsNatural: 540, screenMax: 884) == 540)
        #expect(WindowSizing.resting(limitsNatural: 900, screenMax: 884) == WindowSizing.restingCap)
        #expect(WindowSizing.resting(limitsNatural: 900, screenMax: 600) == 600)
    }

    /// Activity: 1400 pt of cards under 130 pt of chrome, in a 660 pt window.
    func activity(offset: Double = 0) -> WindowSizing { WindowSizing(height: 660, chrome: 130, content: 1400, offset: offset) }

    @Test func scrollingMovesTheContentAndNeverTheWindow() {
        var s = activity()
        #expect(s.offset == 0 && s.hasMoreBelow)
        s.scroll(down: 100)
        #expect(s.height == 660 && s.offset == 100)
        s.scroll(down: 10_000)
        #expect(s.height == 660 && s.offset == 1400 - 530)
        #expect(!s.hasMoreBelow)
        s.scroll(down: -10_000)
        #expect(s.height == 660 && s.offset == 0)
    }

    @Test func aShortTabHasNothingToScroll() {
        var s = WindowSizing(height: 600, chrome: 120, content: 200)
        s.scroll(down: 50)
        #expect(s.height == 600 && s.offset == 0)
        #expect(!s.hasMoreBelow && s.thumb() == nil)
    }

    @Test func theOffsetFollowsShrinkingContent() {
        var s = activity(offset: 800)
        s.content = 700
        s.clamp()
        #expect(s.offset == 170)
        s.content = 300
        s.clamp()
        #expect(s.offset == 0)
    }

    @Test func theIndicatorSpansTheTrack() throws {
        let top = try #require(activity().thumb())
        #expect(top.y == 0 && abs(top.length - 530.0 * 530 / 1400) < 1e-9)
        let end = try #require(activity(offset: 10_000).thumb())
        #expect(abs(end.y + end.length - 530) < 1e-9)
        let long = try #require(WindowSizing(height: 660, chrome: 130, content: 100_000).thumb())
        #expect(long.length == 28)
    }
}
