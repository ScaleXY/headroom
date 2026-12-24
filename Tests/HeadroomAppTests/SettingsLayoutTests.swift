import AppKit
import Foundation
import HeadroomKit
import Testing
@testable import HeadroomApp

/// Every Settings page at its fullest (`SettingsFixture.worst`): what's on it keeps its margins and says all of its own words.
@MainActor @Suite struct SettingsLayoutTests {
    /// Draws a page as the window does and hands it over with its pixels, one per point.
    func eachPage(_ check: (SettingsFixture, SettingsView, NSBitmapImageRep) throws -> Void) throws {
        let suite = "com.scalexy.headroom.tests.settings-layout", defaults = UserDefaults(suiteName: suite)!
        for fixture in SettingsFixture.worst {
            defaults.removePersistentDomain(forName: suite)
            let view = fixture.view(AppSettings(defaults: defaults))
            view.appearance = NSAppearance(named: .darkAqua)
            try check(fixture, view, #require(renderImage(size: view.frame.size, scale: 1, appearance: view.appearance, view.render)))
        }
        defaults.removePersistentDomain(forName: suite)
    }

    /// The bottom margin, and the gap between the controls and the preview, hold nothing but the window's own surface.
    @Test func nothingReachesTheEdges() throws {
        try eachPage { fixture, view, image in
            let column = (left: Int(SettingsView.sidebarWidth) + 4, right: Int(view.x + view.w)), bottom = Int(view.frame.height)
            func plain(_ xs: Range<Int>, _ y: Int) -> Bool {
                let colors = xs.compactMap { image.colorAt(x: $0, y: y) }.map { [$0.redComponent, $0.greenComponent, $0.blueComponent] }
                return colors.allSatisfy { zip($0, colors[0]).allSatisfy { abs($0 - $1) < 0.02 } }
            }
            #expect((bottom - 24..<bottom).allSatisfy { plain(column.left..<column.right + 30, $0) }, "\(fixture.name) runs into the bottom margin")
            // Below the light at the top of the window, which isn't one color across.
            #expect((280..<bottom).allSatisfy { plain(column.right + 12..<column.right + 32, $0) }, "\(fixture.name) runs out of its column")
        }
    }

    /// Only what comes from outside may be cut: an email, or what an installer said. Headroom's own words fit beside their controls.
    @Test func onlyNamesAndMessagesAreCut() throws {
        try eachPage { fixture, view, _ in
            let outside = view.facts.readings.values.compactMap(\.accountEmail) + [view.setupMessage?.text].compactMap { $0 }
            for cut in view.cuts where !outside.contains(where: { $0.replacingOccurrences(of: NSHomeDirectory(), with: "~") == cut.text }) {
                Issue.record("\(fixture.name) has no room for “\(cut.text)”")
            }
            if fixture.section == .sync, fixture.facts.readings.count == 3 { #expect(view.cuts.count == 3, "Each long email has its tooltip") }
        }
    }

    /// AppKit asks the windows' controllers by selector, which a subclass of a generic class only answers when told to.
    @Test func theWindowsHearThatTheyClose() throws {
        let suite = "com.scalexy.headroom.tests.settings-window", settings = AppSettings(defaults: UserDefaults(suiteName: suite)!)
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        settings.onboardingCompleted = false
        let welcome = OnboardingWindowController(OnboardingView(settings: settings, model: nil), title: "Welcome")
        var completed: Bool?
        welcome.onFinish = { completed = $0 }
        welcome.window?.close()
        #expect(settings.onboardingCompleted && completed == false)
        let window = SettingsWindowController(SettingsFixture.worst[0].view(settings), title: "Settings")
        #expect(window.responds(to: #selector(NSWindowDelegate.windowWillClose)) && window.responds(to: #selector(NSWindowDelegate.windowDidBecomeKey)))
        #expect(window.window?.delegate === window)
    }

    @Test func anEmailIsCutInItsMiddle() {
        let font = F.sf(12.5, 600), email = "margaret.hamilton@engineering.example.com"
        let cut = Text(email, font, .black, fit: 200, middle: true)
        #expect(cut.width <= 200)
        #expect(cut.string.string.hasPrefix("margaret") && cut.string.string.hasSuffix("example.com"))
        #expect(Text(email, font, .black, fit: 1000, middle: true).string.string == email)
    }
}
