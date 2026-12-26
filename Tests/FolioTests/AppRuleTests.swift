import AppKit
import Metal
import Testing
@testable import Folio

@MainActor
struct AppRuleTests {
    private func withDefaults(_ body: (UserDefaults) throws -> Void) throws {
        let suite = "FolioTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        try body(defaults)
    }

    @Test func oldPreferencesTargetOnlyExitEvents() throws {
        try withDefaults { defaults in
            let old: [String: Assignment] = ["app.editor": .effect("fade"), "app.quiet": .off, "app.tabs": .random]
            defaults.set(try JSONEncoder().encode(old), forKey: "appOverrides")
            let settings = Settings(defaults: defaults)
            for (id, value) in old {
                let rule = try #require(settings.appOverrides[id])
                #expect(rule.open == nil)
                for event in CapturePolicy.exitEvents { #expect(rule[event] == value) }
            }
            settings.appOverrides["app.editor"]?[.open] = .effect("glint")
            settings.appOverrides["app.editor"]?[.quit] = nil
            let restored = Settings(defaults: defaults)
            #expect(restored.appOverrides["app.editor"] == AppRule(open: .effect("glint"), close: .effect("fade"),
                                                                   minimize: .effect("fade")))
        }
    }

    @Test func rulesRoundTripWithoutBroadeningOlderAssignments() throws {
        try withDefaults { defaults in
            let settings = Settings(defaults: defaults)
            let mixed = AppRule(open: .effect("glint"), close: .effect("oldtv"), quit: .random, minimize: .off)
            settings.appOverrides = ["app.mixed": mixed, "app.empty": AppRule(), "app.quiet": .legacy(.off)]
            settings.usePresetSpeed = true
            let encoded = try #require(settings.exportJSON())
            let backup = try JSONDecoder().decode(SettingsBackup.self, from: encoded)
            #expect(backup.appOverrides == ["app.quiet": .off])
            settings.appOverrides.removeAll()
            settings.usePresetSpeed = false
            try settings.importJSON(encoded)
            #expect(settings.appOverrides["app.mixed"] == mixed)
            #expect(settings.appOverrides["app.empty"] == AppRule())
            #expect(Set(mixed.effectIDs) == ["glint", "oldtv"])
            #expect(settings.usePresetSpeed)
        }
    }

    @Test func eventOverridesInheritIndividuallyAndOpeningNeedsNoTap() {
        let w = WindowInfo(windowID: 1, pid: 1, frame: CGRect(x: 0, y: 0, width: 640, height: 480),
                           title: "", bundleID: "app.editor", appName: "Editor")
        var policy = CapturePolicy(active: true, precise: true,
                                   overrides: ["app.editor": AppRule(open: .effect("glint"), close: .off)],
                                   readyIDs: [.open: ["glint"], .close: ["oldtv"], .quit: ["oldtv"], .minimize: ["oldtv"]])
        #expect(policy.allows(.open, for: w))
        #expect(!policy.needsTap)
        #expect(!policy.needsSnapshot(w))
        policy.assignments = [.close: .effect("oldtv"), .quit: .effect("oldtv")]
        #expect(policy.action(.closeWindow, for: w) == .pass)
        #expect(policy.action(.quitApp, for: w) == .hold)
        policy.overrides["app.editor"]?[.close] = nil
        #expect(policy.action(.closeWindow, for: w) == .hold)
        policy.overrides["app.editor"]?[.minimize] = .effect("oldtv")
        #expect(policy.action(.minimize, for: w) == .watch)
        policy.excluded.insert("app.editor")
        #expect(!policy.allows(.open, for: w))
        #expect(!policy.needsSnapshot(w))
    }

    @Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil))
    func speedIsPreservedUnlessExplicitlyOptedIn() throws {
        try withDefaults { defaults in
            let settings = Settings(defaults: defaults)
            settings.speed = 2.2
            for preset in StylePreset.allCases {
                preset.apply(to: settings)
                #expect(settings.speed == 2.2)
            }
            settings.usePresetSpeed = true
            StylePreset.tactile.apply(to: settings)
            #expect(settings.speed == 1.1)
            StylePreset.cyberpunk.apply(to: settings)
            #expect(settings.speed == 1)
        }
    }

    @Test func previewsScaleWithSpeedAndShareTheOverlayMinimum() {
        let meta = EffectMeta(name: "test", duration: 0.8)
        #expect(meta.playbackDuration(speed: 0.5) == 1.6)
        #expect(meta.playbackDuration(speed: 2) == 0.4)
        #expect(EffectMeta(name: "test", duration: 0.15).playbackDuration(speed: 2.5) == 0.1)
    }
}
