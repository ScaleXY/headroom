import Foundation
import HeadroomPresent
import Testing

@Suite struct GeminiMenuBarTests {
    @Test func bothDecodesWithTheAllTitle() throws {
        let mode = try JSONDecoder().decode(MenuBarMode.self, from: Data(#""both""#.utf8))
        #expect(mode == .both)
        #expect(mode.title == "All")
        #expect(MenuBarMode.gemini.title == "Gemini")
    }

    @MainActor @Test func geminiModeFiltersToGemini() {
        let now = Date(timeIntervalSince1970: 1_796_294_794)
        let presenter = Presenter(now: now)
        let inputs = [Demo.claudeMockup(now: now), Demo.state(.gemini, used: 0.62, elapsedH: 95, now: now)]
        #expect(presenter.menuBarItems(inputs, mode: .both, enabled: [.claude, .gemini]).map(\.provider) == [.claude, .gemini])
        #expect(presenter.menuBarItems(inputs, mode: .gemini, enabled: [.claude, .gemini]).map(\.provider) == [.gemini])
        #expect(presenter.menuBarItems(inputs, mode: .gemini, enabled: [.claude]).isEmpty)
    }
}
