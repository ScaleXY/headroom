import Foundation
import HeadroomKit
import Testing
@testable import HeadroomApp

@MainActor @Suite struct GeminiSettingsTests {
    @Test func planPersistsAndNilClearsIt() throws {
        let suite = "com.scalexy.headroom.tests.gemini.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = AppSettings(defaults: defaults)
        var changes = 0
        settings.onChange = { changes += 1 }

        #expect(settings.geminiPlan == nil)
        settings.geminiPlan = .ultra20x
        #expect(defaults.string(forKey: "plan.gemini") == "ultra_20x")
        #expect(AppSettings(defaults: defaults).geminiPlan == .ultra20x)
        settings.geminiPlan = nil
        #expect(defaults.object(forKey: "plan.gemini") == nil)
        #expect(changes == 2)
    }

    @Test(arguments: [false, true]) func providerIsSeededOnce(agyAvailable: Bool) throws {
        let suite = "com.scalexy.headroom.tests.gemini.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(["codex"], forKey: "disabledProviders")

        let settings = AppSettings(defaults: defaults)
        #expect(settings.needsGeminiSeed)
        settings.seedGemini(agyAvailable: agyAvailable)
        #expect(defaults.bool(forKey: "providers.geminiSeeded"))
        #expect(settings.enabledProviders.contains(.gemini) == agyAvailable)
        #expect(settings.enabledProviders.contains(.claude))
        #expect(!settings.enabledProviders.contains(.codex))
        let reopened = AppSettings(defaults: defaults)
        reopened.seedGemini(agyAvailable: !agyAvailable)
        #expect(reopened.enabledProviders.contains(.gemini) == agyAvailable)
    }

    @Test func disablingGeminiResetsItsMenuBarMode() throws {
        let suite = "com.scalexy.headroom.tests.gemini.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = AppSettings(defaults: defaults)
        settings.menuBarMode = .gemini
        settings.enabledProviders.remove(.gemini)
        #expect(settings.menuBarMode == .both)
        #expect(defaults.string(forKey: "menuBarMode") == "both")
    }
}
