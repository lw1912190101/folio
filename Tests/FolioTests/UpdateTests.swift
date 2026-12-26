import Foundation
import Testing
@testable import Folio

struct UpdateTests {
    private func temp(_ block: (URL) throws -> Void) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        try block(root)
    }

    @Test func archivePathsAreBoundedAndCannotEscape() {
        #expect(ReleaseArchive.allowed("Folio.app/Contents/Resources/Effects/shatter.metal"))
        for bad in ["/Folio.app/Contents/MacOS/Folio", "Folio.app/Contents/../Other.app",
                    "Folio.app/Contents//file", "Other.app/Contents/file", "Folio.app/Contents/a\\b",
                    "Folio.app/Contents/./file", "Folio.app/Contents/bad\0name"] {
            #expect(!ReleaseArchive.allowed(bad))
        }
    }

    @Test func invalidZIPsAndLinksAreRejected() throws {
        try temp { root in
            let file = root.appendingPathComponent("candidate.zip")
            try Data(repeating: 0xff, count: 512).write(to: file)
            let archive = try ReleaseArchive(url: file)
            #expect(throws: UpdateFailure.archive) { try archive.unpack(into: root) }
            let link = root.appendingPathComponent("linked.zip")
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
            #expect(throws: UpdateFailure.archive) { _ = try ReleaseArchive(url: link) }
            try Data([0x00]).write(to: file)
            #expect(throws: UpdateFailure.archive) { _ = try ReleaseArchive(url: file) }
        }
    }

    @Test func sharedFolderSelectsNewestNumericRelease() throws {
        try temp { root in
            for ver in ["1.2.1", "1.9.9", "1.11.0", "2", "1.99.0-beta", "9999999999.9.9", "v1.4.5", "1..7"] {
                try Data().write(to: root.appendingPathComponent("Folio-\(ver)-macOS-universal.zip"))
            }
            let newest = try SignedRelease.latest(in: root, after: "1.3.0")
            #expect(newest?.lastPathComponent == "Folio-1.11.0-macOS-universal.zip")
            #expect(try SignedRelease.latest(in: root, after: "1.11.0") == nil)
        }
    }

    @Test func noImplicitDowngradesOrSidegrades() {
        let old = SignedRelease(version: "1.3.0", build: 10300, executableHash: "old")
        #expect(!old.isNewer(than: old))
        #expect(!SignedRelease(version: "1.2.0", build: 10301, executableHash: "x").isNewer(than: old))
        #expect(!SignedRelease(version: "1.4.0", build: 10300, executableHash: "x").isNewer(than: old))
        #expect(SignedRelease(version: "1.3.1", build: 10301, executableHash: "new").isNewer(than: old))
    }

    @Test func realUserEditsTakePriorityOverAutomaticMigration() throws {
        try temp { root in
            let built = root.appendingPathComponent("built")
            try FileManager.default.createDirectory(at: built, withIntermediateDirectories: false)
            let defaults = try #require(UserDefaults(suiteName: root.lastPathComponent))
            defer { defaults.removePersistentDomain(forName: root.lastPathComponent) }
            let user = root.appendingPathComponent("glint.metal")
            let current = built.appendingPathComponent("glint.metal")
            try Data("current".utf8).write(to: current)
            try Data("old".utf8).write(to: user)
            try "\(EffectGuard.hash("old")) glint\n".write(to: built.appendingPathComponent("LegacySHA256.txt"), atomically: true, encoding: .utf8)
            func result() throws -> EffectOverride {
                try #require(EffectOverride.inspect(user: [user], bundled: built, defaults: defaults).first)
            }
            #expect(try result().source == .previousRelease)
            #expect(try result().usesBuiltIn)
            EffectOverride.set(.mine, id: "glint", defaults: defaults)
            #expect(try !result().usesBuiltIn)
            EffectOverride.set(.automatic, id: "glint", defaults: defaults)
            try Data("current".utf8).write(to: user)
            #expect(try result().source == .same)
            try Data("custom".utf8).write(to: user)
            #expect(try !result().usesBuiltIn)
            EffectOverride.set(.builtIn, id: "glint", defaults: defaults)
            #expect(try result().usesBuiltIn)
            #expect(try Data(contentsOf: user) == Data("custom".utf8))
        }
    }

    @Test func recoveryOnlyRetriesUnexpectedExits() {
        #expect(UpdateHelper.action(ready: true, exited: false, clean: false, attempt: 0) == .accept)
        #expect(UpdateHelper.action(ready: true, exited: true, clean: true, attempt: 0) == .accept)
        #expect(UpdateHelper.action(ready: false, exited: false, clean: false, attempt: 0) == .rollback)
        for ready in [true, false] {
            #expect(UpdateHelper.action(ready: ready, exited: true, clean: false, attempt: 0) == .retry)
            #expect(UpdateHelper.action(ready: ready, exited: true, clean: false, attempt: 1) == .rollback)
        }
    }

    @Test func legacyApprovalAndUnmanagedBackups() throws {
        let data = Data(#"{"id":"12345678-1234-1234-1234-123456789012","old":{"version":"1.3.0","build":10300,"executableHash":"old"},"new":{"version":"1.4.0","build":10400,"executableHash":"new"}}"#.utf8)
        let plan = try JSONDecoder().decode(UpdatePlan.self, from: data)
        #expect(plan.restoreID == nil)
        try temp { root in
            let dir = UpdateHistory.folder(plan.id, root)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let zip = plan.backup(root)
            try Data("old data".utf8).write(to: zip)
            #expect(UpdateHistory.list(root).isEmpty)
            UpdateHistory.prune(root)
            #expect(FileManager.default.fileExists(atPath: zip.path))
        }
    }

    @Test func signaturePinMatchesBuildConfiguration() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let pin = try String(contentsOf: root.appendingPathComponent("SIGNING_CERT.sha1"), encoding: .utf8)
        #expect(SignedRelease.fingerprint == pin.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
        #expect(SignedRelease.leafSHA256.count == 64)
    }
}
