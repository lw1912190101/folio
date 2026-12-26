import Foundation
import Testing
@testable import Folio

@MainActor
struct ProfilesSyncTests {
    private typealias Document = SharedMotionDocument

    /// Two independent preference domains and a temporary shared folder. Never
    /// start the live service or touch the user's effect or sync directories.
    private func withMacs(_ body: (Settings, Settings, UserDefaults, URL) throws -> Void) throws {
        let id = UUID().uuidString
        let left = "FolioTests.sender.\(id)", right = "FolioTests.receiver.\(id)"
        let sender = try #require(UserDefaults(suiteName: left))
        let receiver = try #require(UserDefaults(suiteName: right))
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(id, isDirectory: true)
        defer {
            sender.removePersistentDomain(forName: left)
            receiver.removePersistentDomain(forName: right)
            try? FileManager.default.removeItem(at: root)
        }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try body(Settings(defaults: sender), Settings(defaults: receiver), receiver, root)
    }

    /// Inject source choices so shader tests don't read the live defaults domain.
    private func shaderDocument(_ settings: Settings, files: [String: String] = [:]) -> Document {
        var doc = Document(sender: UUID(), settings: settings, parts: [])
        doc.shaders = files
        doc.choices = [:]
        return doc
    }

    @Test func sharingHonorsBothSelectionsAndNeverMovesMachineSettings() throws {
        try withMacs { source, target, defaults, root in
            source.speed = 1.8
            source.shuffleExcluded = ["glitch"]
            source.assignments[.close] = .random
            source.effectParameters = ["glint": ["speed": 0.8]]
            source.appOverrides = ["com.example": AppRule(quit: .off)]
            source.performanceMode = .economy
            source.enabled = false
            source.profiles = [MotionProfile(name: "Private", settings: source)]
            target.performanceMode = .smooth
            target.shuffleExcluded = ["glint"]
            target.passThroughApps = ["my.tabs"]
            defaults.set("local-folder", forKey: "folioUpdateFolder")
            let before = MotionValues(target)
            let doc = Document(sender: UUID(), settings: source, parts: SharedPart.basic)
            #expect(doc.included == SharedPart.basic)
            let json = try #require(JSONSerialization.jsonObject(with: doc.encoded()) as? [String: Any])
            #expect(Set(json.keys) == ["format", "sender", "revision", "date", "values"])
            let values = try #require(json["values"] as? [String: Any])
            #expect(Set(values.keys) == ["speed", "assignments", "shuffle", "parameters"])
            try doc.publish(to: root, replacing: nil)
            let received = try #require(try Document.read(root))
            received.apply(to: target, parts: [.speed, .parameters, .rules, .profiles])
            let reloaded = Settings(defaults: defaults)
            #expect(reloaded.speed == 1.8)
            #expect(reloaded.effectParameters == source.effectParameters)
            #expect(reloaded.shuffleExcluded == ["glint"])
            #expect(reloaded.assignments == before.assignments)
            #expect(MotionValues(reloaded).rules == before.rules)
            #expect(reloaded.profiles.isEmpty)
            #expect(reloaded.enabled)
            #expect(reloaded.performanceMode == .smooth)
            #expect(defaults.string(forKey: "folioUpdateFolder") == "local-folder")
        }
    }

    @Test func profileOnlyTransferDoesNotActivateItAndApplyingRestoresAllMotionRules() throws {
        try withMacs { source, target, defaults, _ in
            source.speed = 1.6
            source.assignments[.open] = .random
            source.shuffleExcluded = ["burn"]
            source.effectParameters = ["confetti": ["gravity": 0.9]]
            source.excludedApps = ["skip"]
            source.passThroughApps = ["tabs"]
            source.appOverrides = ["editor": AppRule(open: .effect("glint"), close: .off, quit: .random)]
            let profile = MotionProfile(name: "  日常办公  ", settings: source)
            #expect(profile.name == "日常办公")
            #expect(profile.values.included == SharedPart.motion)
            source.profiles = [profile]
            source.speed = 0.4
            let transfer = Document(sender: UUID(), settings: source, parts: [.profiles])
            let doc = try JSONDecoder().decode(Document.self, from: transfer.encoded())
            #expect(doc.included == [.profiles])
            let original = MotionValues(target)
            doc.apply(to: target, parts: [.profiles])
            #expect(MotionValues(target) == original)
            #expect(Settings(defaults: defaults).profiles == [profile])
            let received = try #require(target.profiles.first)
            received.values.apply(to: target)
            #expect(MotionValues(Settings(defaults: defaults)) == profile.values)
            #expect(target.speed == 1.6)
            #expect(target.appOverrides["editor"]?.minimize == nil)
        }
    }

    @Test func profileLimitsAndIncompleteOrInvalidSettings() throws {
        try withMacs { source, target, _, _ in
            let profiles = (1...51).map { MotionProfile(name: "Preset \($0)", settings: source) }
            #expect(MotionProfile.valid(Array(profiles.prefix(50))))
            #expect(!MotionProfile.valid(profiles))
            let first = profiles[0]
            #expect(!MotionProfile.valid([first, MotionProfile(name: "other", settings: source, id: first.id)]))
            #expect(!MotionProfile.valid([first, MotionProfile(name: "PRESET 1", settings: source)]))
            for name in [" ", "a\nb", String(repeating: "a", count: 41)] {
                #expect(!MotionProfile.valid([MotionProfile(name: name, settings: source)]))
            }
            var partial = first
            partial.values.rules = nil
            #expect(!MotionProfile.valid([partial]))
            let initial = MotionValues(target)
            var invalid = first.values
            invalid.assignments = [.open: .random]
            for speed in [0.39, 2.51, .infinity, .nan] {
                invalid.speed = speed
                #expect(!invalid.valid)
                invalid.apply(to: target)
                #expect(MotionValues(target) == initial)
            }
            invalid.speed = 0.4
            #expect(invalid.valid)
            invalid.speed = 2.5
            #expect(invalid.valid)
            invalid.assignments = [.close: .effect("../outside")]
            #expect(!invalid.valid)
            invalid.assignments = [:]
            #expect(!invalid.valid)
            invalid.assignments = first.values.assignments
            invalid.parameters = ["shader": ["parameter": .infinity]]
            #expect(!invalid.valid)
        }
    }

    @Test func currentBackupRestoresProfilesAndInvalidProfileRejectsWholeImport() throws {
        try withMacs { source, target, defaults, _ in
            source.speed = 1.6
            source.performanceMode = .economy
            source.profiles = [MotionProfile(name: "Profile", settings: source)]
            let data = try source.backupData()
            let backup = try SettingsBackup.validated(data)
            #expect(backup.version == SettingsBackup.currentVersion)
            #expect(backup.profiles == source.profiles)
            try target.importJSON(data)
            #expect(Settings(defaults: defaults).profiles == source.profiles)
            var invalid = backup
            invalid.speed = 2.3
            invalid.performanceMode = .smooth
            invalid.profiles = source.profiles + source.profiles
            let malformed = try JSONEncoder().encode(invalid)
            #expect(throws: SettingsBackup.BackupError.invalid) { try target.importJSON(malformed) }
            let persisted = Settings(defaults: defaults)
            #expect(persisted.speed == 1.6)
            #expect(persisted.performanceMode == .economy)
            #expect(persisted.profiles == source.profiles)
            source.profiles = []
            try target.importJSON(source.backupData())
            #expect(Settings(defaults: defaults).profiles.isEmpty)
        }
    }

    @Test(arguments: [1, 2, 3])
    func olderBackupsPreserveLocalProfiles(version: Int) throws {
        try withMacs { source, target, defaults, _ in
            target.profiles = [MotionProfile(name: "Keep", settings: target)]
            let kept = target.profiles
            source.performanceMode = .economy
            source.speed = 0.8
            source.appOverrides = ["editor": .legacy(.random)]
            var old = try SettingsBackup.validated(source.backupData())
            old.version = version
            old.profiles = nil
            if version < 3 { old.performanceMode = nil }
            if version == 1 {
                old.usePresetSpeed = nil
                old.appRules = nil
                old.effectParameters = nil
                old.passThroughApps = nil
            }
            try target.importJSON(JSONEncoder().encode(old))
            let restored = Settings(defaults: defaults)
            #expect(restored.profiles == kept)
            #expect(restored.speed == 0.8)
            #expect(restored.performanceMode == (version < 3 ? .balanced : .economy))
            #expect(restored.appOverrides == source.appOverrides)
        }
    }

    @Test func publishingRequiresTheExactPreviouslyReviewedRevision() throws {
        try withMacs { settings, other, _, folder in
            let sender = UUID()
            let first = Document(sender: sender, settings: settings, parts: [.speed])
            let identical = Document(sender: UUID(), settings: other, parts: [.speed])
            #expect(first.sameContent(as: identical))
            #expect(try Document.read(folder) == nil)
            try first.publish(to: folder, replacing: nil)
            let prior = try #require(try Document.read(folder))
            #expect(prior == first)
            settings.speed = 1.9
            let next = Document(sender: sender, settings: settings, parts: [.speed])
            #expect(!first.sameContent(as: next))
            #expect(throws: SyncFailure.conflict) { try next.publish(to: folder, replacing: nil) }
            try next.publish(to: folder, replacing: prior)
            #expect(throws: SyncFailure.conflict) { try first.publish(to: folder, replacing: prior) }
            var stale = next
            stale.values.speed = 2.1
            #expect(throws: SyncFailure.conflict) { try first.publish(to: folder, replacing: stale) }
            #expect(try Document.read(folder) == next)
        }
    }

    @Test func invalidDocumentsAreRejectedBeforePublishing() throws {
        try withMacs { source, _, _, folder in
            let file = folder.appendingPathComponent(Document.fileName)
            let empty = Document(sender: UUID(), settings: source, parts: [])
            #expect(throws: SyncFailure.invalid) { try empty.encoded() }
            var document = Document(sender: UUID(), settings: source, parts: [.speed])
            document.format = 99
            #expect(throws: SyncFailure.invalid) { try document.publish(to: folder, replacing: nil) }
            #expect(!FileManager.default.fileExists(atPath: file.path))
            try JSONEncoder().encode(document).write(to: file)
            #expect(throws: SyncFailure.invalid) { try Document.read(folder) }
            try Data("{".utf8).write(to: file)
            #expect(throws: SyncFailure.invalid) { try Document.read(folder) }
            document.format = 1
            document.values.speed = 3
            #expect(throws: SyncFailure.invalid) { try document.validate() }
        }
    }

    @Test func onlySafeShaderFilesAndMatchingSourceChoicesCanTravel() throws {
        try withMacs { source, _, _, root in
            var doc = shaderDocument(source)
            for name in ["prelude.metal", "PRELUDE.metal", ".hidden.metal", "../bad.metal", "bad:dir.metal",
                         "path\\bad.metal", "x\n.metal", "abc.txt", String(repeating: "字", count: 72) + ".metal"] {
                #expect(!Document.allowedName(name))
            }
            #expect(Document.allowedName("花瓣.metal"))
            for name in ["prelude.metal", ".hidden.metal", "other.txt", "花瓣.metal"] {
                try Data("// source".utf8).write(to: root.appendingPathComponent(name))
            }
            doc.choices = ["花瓣": "mine", "absent": "builtIn"]
            try doc.addFiles(in: root)
            #expect(doc.shaders == ["花瓣.metal": "// source"])
            #expect(doc.choices == ["花瓣": "mine"])
            try doc.validate()
            doc.choices = ["花瓣": "unknown"]
            #expect(throws: SyncFailure.invalid) { try doc.validate() }
            doc.choices = ["absent": "mine"]
            #expect(throws: SyncFailure.invalid) { try doc.validate() }
            doc.choices = [:]
            doc.shaders = ["A.metal": "one", "a.metal": "two"]
            #expect(throws: SyncFailure.unsafeFile) { try doc.validate() }
            for text in ["", "a\0b", String(repeating: "x", count: 1024 * 1024 + 1)] {
                doc.shaders = ["a.metal": text]
                #expect(throws: SyncFailure.unsafeFile) { try doc.validate() }
            }
            doc.shaders = Dictionary(uniqueKeysWithValues: (0...256).map { ("\($0).metal", "source") })
            #expect(throws: SyncFailure.invalid) { try doc.validate() }
        }
    }

    @Test func linksInvalidUTF8AndOversizedFilesAreRejected() throws {
        try withMacs { source, _, _, root in
            var doc = shaderDocument(source)
            let file = root.appendingPathComponent("example.metal")
            try Data([255, 0, 254]).write(to: file)
            #expect(throws: SyncFailure.unsafeFile) { try doc.addFiles(in: root) }
            #expect(throws: SyncFailure.unsafeFile) { try Document.readBytes(file, limit: 2) }
            try Data("// local".utf8).write(to: file)
            let link = root.appendingPathComponent("link.metal")
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
            #expect(throws: SyncFailure.unsafeFile) { try doc.addFiles(in: root) }
            let shared = root.appendingPathComponent(Document.fileName)
            try FileManager.default.createSymbolicLink(at: shared, withDestinationURL: file)
            #expect(throws: SyncFailure.unsafeFile) { try Document.read(root) }
        }
    }

    @Test func receivingBacksUpChangedShadersAndPreservesLocalOnlyFiles() throws {
        try withMacs { source, target, _, root in
            let backup = root.appendingPathComponent("backup", isDirectory: true)
            let changed = root.appendingPathComponent("changed.metal")
            let privateFile = root.appendingPathComponent("private.metal")
            try ShaderFile.create("original", at: changed)
            try ShaderFile.create("local only", at: privateFile)
            var local = shaderDocument(target)
            try local.addFiles(in: root)
            let remote = shaderDocument(source, files: ["changed.metal": "updated", "new.metal": "added"])
            try remote.installFiles(over: local, folder: root, backup: backup)
            #expect(try ShaderFile(reading: changed).source == "updated")
            #expect(try ShaderFile(reading: privateFile).source == "local only")
            #expect(try ShaderFile(reading: root.appendingPathComponent("new.metal")).source == "added")
            #expect(try ShaderFile(reading: backup.appendingPathComponent("Effects/changed.metal")).source == "original")
            #expect(!FileManager.default.fileExists(atPath: backup.appendingPathComponent("Effects/new.metal").path))
        }
    }

    @Test func lateLocalEditRollsBackBothReplacementsAndNewFiles() throws {
        try withMacs { source, target, _, root in
            let a = root.appendingPathComponent("a.metal"), z = root.appendingPathComponent("z.metal")
            try ShaderFile.create("original", at: a)
            try ShaderFile.create("original", at: z)
            var local = shaderDocument(target)
            try local.addFiles(in: root)
            let remote = shaderDocument(source, files: ["a.metal": "replacement", "m.metal": "added", "z.metal": "remote"])
            try Data("new local edit".utf8).write(to: z, options: .atomic)
            let backup = root.appendingPathComponent("backup", isDirectory: true)
            #expect(throws: SyncFailure.localChanges) {
                try remote.installFiles(over: local, folder: root, backup: backup)
            }
            #expect(try ShaderFile(reading: a).source == "original")
            #expect(try ShaderFile(reading: z).source == "new local edit")
            #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("m.metal").path))
            #expect(try ShaderFile(reading: backup.appendingPathComponent("Effects/a.metal")).source == "original")
        }
    }

    @Test func rollbackKeepsLaterEditsEvenIfTheirUnicodeSpellingLooksIdentical() throws {
        try withMacs { source, _, _, root in
            let local = shaderDocument(source, files: ["file.metal": "// original"])
            let remote = shaderDocument(source, files: ["file.metal": "// café"])
            var later = remote
            later.shaders = ["file.metal": "// cafe\u{301}"]
            #expect(!remote.sameContent(as: later))
            #expect(remote != later)
            #expect(remote.changedFiles(over: later).count == 1)
            let url = root.appendingPathComponent("file.metal")
            let changed = Data("// cafe\u{301}".utf8)
            try changed.write(to: url)
            remote.rollback(["file.metal"], over: local, folder: root)
            #expect(try Data(contentsOf: url) == changed)
        }
    }

    @Test func automaticSyncApprovalAppliesOnlyToTheReviewedFolderRoleAndFields() throws {
        try withMacs { source, _, _, root in
            let doc = Document(sender: UUID(), settings: source, parts: SharedPart.basic)
            let approval = FolderSync.State(folder: root.standardizedFileURL.path, role: .receive,
                                             parts: doc.included, revision: doc.revision, sender: doc.sender,
                                             signature: "fixture", local: doc, date: Date())
            let persisted = try JSONDecoder().decode(FolderSync.State.self, from: JSONEncoder().encode(approval))
            #expect(persisted.matches(root, SharedPart.basic, .receive))
            #expect(!persisted.matches(root, SharedPart.basic, .send))
            #expect(!persisted.matches(root, SharedPart.motion, .receive))
            #expect(!persisted.matches(root.appendingPathComponent("other"), SharedPart.basic, .receive))
        }
    }

    @Test func scenePriorityAndCapturePolicyAreIndependentOfTheManualMode() {
        func resolve(_ enabled: Set<MotionScene>, game: Bool = false, video: Bool = false,
                     sharing: Bool = false, battery: Bool = false, external: Bool = false,
                     manual: Bool = false) -> SceneState {
            SceneState.resolve(ScenePreferences(enabled: enabled), game: game, video: video, sharing: sharing,
                               battery: battery, external: external, manualShare: manual)
        }
        let all = Set(MotionScene.allCases)
        #expect(resolve([], game: true, video: true, sharing: true, battery: true, external: true) == SceneState())
        let manual = resolve([], manual: true)
        #expect(manual.active == [.sharing])
        #expect(manual.pauseEffects && manual.reduceCaptures)
        let combined = resolve(all, game: true, video: true, sharing: true, battery: true, external: true)
        #expect(combined.active == [.sharing, .game, .video, .battery])
        #expect(combined.pauseEffects && combined.reduceCaptures)
        #expect(combined.performanceMode == .economy)
        let player = resolve(all, video: true, external: true)
        #expect(player.active == [.video, .fastDisplay])
        #expect(!player.pauseEffects && player.reduceCaptures)
        #expect(player.performanceMode == .smooth)
        #expect(resolve([.fastDisplay], battery: true, external: true).performanceMode == nil)
        #expect(resolve([.game], game: true).pauseEffects)
        #expect(resolve([.sharing], sharing: true).pauseEffects)
        #expect(resolve(all).active == [.office])
        #expect(resolve(all).performanceMode == .balanced)
        #expect(!resolve(all).reduceCaptures)
    }

    @Test func scenePreferencesRejectInapplicableAppsAndOverlongLists() throws {
        var prefs = ScenePreferences(enabled: [.game, .video], apps: [.game: ["com.example.game"]])
        #expect(prefs.valid)
        #expect(try JSONDecoder().decode(ScenePreferences.self, from: JSONEncoder().encode(prefs)) == prefs)
        prefs.apps = [.battery: ["app"]]
        #expect(!prefs.valid)
        prefs.apps = [.sharing: ["bad/path"]]
        #expect(!prefs.valid)
        prefs.apps = [.video: Set((0..<128).map { "com.example.\($0)" })]
        #expect(prefs.valid)
        prefs.apps[.video]?.insert("one.more")
        #expect(!prefs.valid)
    }
}
