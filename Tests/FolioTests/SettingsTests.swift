import Foundation
import Metal
import Testing
@testable import Folio

@MainActor
struct SettingsTests {
    private func withSettings(_ body: (Settings, UserDefaults) throws -> Void) throws {
        let suite = "FolioTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        try body(Settings(defaults: defaults), defaults)
    }

    @Test func commandWExceptionsPersistAndRoundTripSeparatelyFromEffects() throws {
        try withSettings { settings, defaults in
            #expect(settings.passThroughApps.isEmpty)
            settings.appOverrides = ["app.editor": .legacy(.random)]
            settings.passThroughApps = ["app.editor", "app.tabs"]
            let backup = try #require(settings.exportJSON())
            settings.passThroughApps.removeAll()
            settings.appOverrides.removeAll()
            try settings.importJSON(backup)
            #expect(settings.passThroughApps == ["app.editor", "app.tabs"])
            #expect(settings.appOverrides == ["app.editor": .legacy(.random)])

            let restored = Settings(defaults: defaults)
            #expect(restored.passThroughApps == settings.passThroughApps)
            restored.passThroughApps.remove("app.editor")
            #expect(restored.appOverrides == ["app.editor": .legacy(.random)])
            #expect(Settings(defaults: defaults).passThroughApps == ["app.tabs"])
        }
    }

    @Test func oldBackupsLoadWithoutCommandWExceptionsAndClampValues() throws {
        try withSettings { settings, _ in
            settings.appOverrides = ["app.off": .legacy(.off)]
            settings.assignments[.minimize] = .effect("vacuum")
            let data = try #require(settings.exportJSON())
            var legacy = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
            legacy["version"] = 1
            legacy.removeValue(forKey: "appRules")
            legacy.removeValue(forKey: "usePresetSpeed")
            legacy.removeValue(forKey: "passThroughApps")
            settings.passThroughApps = ["app.tabs"]
            settings.appOverrides.removeAll()
            settings.assignments.removeAll()
            for (speed, size, expectedSpeed, expectedSize) in [(0.1, 0, 0.4, 40), (9.0, 999, 2.5, 600)] {
                legacy["speed"] = speed
                legacy["minWindowSize"] = size
                try settings.importJSON(JSONSerialization.data(withJSONObject: legacy))
                #expect(settings.speed == expectedSpeed)
                #expect(settings.minWindowSize == Double(expectedSize))
                #expect(settings.passThroughApps.isEmpty)
                #expect(settings.appOverrides == ["app.off": .legacy(.off)])
                #expect(settings.assignment(for: .minimize) == .effect("vacuum"))
            }
        }
    }

    @Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil))
    func presetsDoNotEnableAnExtraMinimizeAnimation() throws {
        try withSettings { settings, _ in
            settings.passThroughApps = ["app.tabs"]
            for preset in StylePreset.allCases {
                settings.assignments[.minimize] = .random
                preset.apply(to: settings)
                #expect(settings.assignment(for: .minimize) == .off)
                #expect(settings.passThroughApps == ["app.tabs"])
            }
        }
    }
}
