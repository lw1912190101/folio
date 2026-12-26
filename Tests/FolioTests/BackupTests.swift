import Foundation
import Metal
import Testing
@testable import Folio

@MainActor
struct BackupTests {
    private func withSettings(_ body: (Settings, UserDefaults) throws -> Void) throws {
        let suite = "FolioTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        try body(Settings(defaults: defaults), defaults)
    }

    @Test func modesPersistAndBackupsRestoreThem() throws {
        try withSettings { settings, defaults in
            #expect(settings.performanceMode == .balanced)
            for mode in PerformanceMode.allCases {
                settings.performanceMode = mode
                #expect(Settings(defaults: defaults).performanceMode == mode)
                let data = try settings.backupData()
                let snapshot = try SettingsBackup.validated(data)
                #expect(snapshot.version == SettingsBackup.currentVersion)
                #expect(snapshot.performanceMode == mode)
                settings.performanceMode = mode == .economy ? .smooth : .economy
                try settings.importJSON(data)
                #expect(settings.performanceMode == mode)
            }
            defaults.set("unknown", forKey: "performanceMode")
            #expect(Settings(defaults: defaults).performanceMode == .balanced)
        }
    }

    @Test func previousBackupVersionsMigrateWithoutLosingTheirRules() throws {
        try withSettings { settings, _ in
            settings.appOverrides = ["one": AppRule(open: .random), "two": .legacy(.effect("my shader"))]
            settings.excludedApps = ["first", "second", "first"]
            var previous = try #require(JSONSerialization.jsonObject(with: settings.backupData()) as? [String: Any])
            previous["performanceMode"] = nil
            previous["version"] = 2
            settings.performanceMode = .economy
            settings.appOverrides = [:]
            try settings.importJSON(JSONSerialization.data(withJSONObject: previous))
            #expect(settings.performanceMode == .balanced)
            #expect(settings.appOverrides["one"]?.open == .random)
            #expect(settings.excludedApps == ["first", "second"])

            previous["version"] = 1
            previous["appRules"] = nil
            try settings.importJSON(JSONSerialization.data(withJSONObject: previous))
            #expect(settings.appOverrides == ["two": .legacy(.effect("my shader"))])
        }
    }

    @Test func invalidBackupsCannotPartiallyApplyOrChangePersistedSettings() throws {
        try withSettings { settings, defaults in
            let snapshot = try #require(JSONSerialization.jsonObject(with: settings.backupData()) as? [String: Any])
            settings.speed = 1.9
            settings.performanceMode = .smooth
            settings.appOverrides = ["app": AppRule(quit: .off)]
            settings.passThroughApps = ["tabs"]
            settings.assignments[.open] = .random
            let cases = [
                ["version": 0],
                ["version": 999],
                ["performanceMode": "future"],
                ["assignments": []],
                ["excludedApps": ["  "]],
                ["appRules": ["": [:]]],
                ["effectParameters": ["id": ["bad": "string"]]]
            ] as [[String: Any]]
            for changes in cases {
                let invalid = snapshot.merging(changes) { _, new in new }
                let data = try JSONSerialization.data(withJSONObject: invalid)
                #expect(throws: SettingsBackup.BackupError.self) { try settings.importJSON(data) }
                for model in [settings, Settings(defaults: defaults)] {
                    #expect(model.speed == 1.9)
                    #expect(model.performanceMode == .smooth)
                    #expect(model.appOverrides == ["app": AppRule(quit: .off)])
                    #expect(model.passThroughApps == ["tabs"])
                    #expect(model.assignment(for: .open) == .random)
                }
            }
            #expect(throws: SettingsBackup.BackupError.unsupported(9)) {
                try settings.importJSON(Data(#"{"version":9}"#.utf8))
            }
            #expect(throws: SettingsBackup.BackupError.invalid) { try settings.importJSON(Data()) }
            #expect(throws: SettingsBackup.BackupError.tooLarge) {
                try settings.importJSON(Data(count: SettingsBackup.sizeLimit + 1))
            }
        }
    }

    @Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil))
    func emptyShuffleHasNoPreviewOrPlayAction() throws {
        try withSettings { settings, _ in
            settings.shuffleExcluded = Set(EffectLibrary.shared.effects.map(\.id))
            for event in WindowEvent.allCases {
                let preview = AssignmentPreview(.random, for: event, settings: settings)
                #expect(!preview.canPlay)
                #expect(preview.shuffle.isEmpty)
                #expect(preview.fixed == nil)
                #expect(preview.title != T("Shuffle", "随机"))
                #expect(!AssignmentPreview(.off, for: event, settings: settings).canPlay)
            }
        }
    }
}
