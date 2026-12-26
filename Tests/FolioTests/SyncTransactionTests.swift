import Foundation
import Testing
@testable import Folio

@MainActor struct SyncTransactionTests {
    func exercise(_ body: (Settings, SharedMotionDocument, SharedMotionDocument, URL) throws -> Void) throws {
        let suite = "FolioTests.merge.\(UUID())"
        let d = try #require(UserDefaults(suiteName: suite))
        let settings = Settings(defaults: d)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer {
            d.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: dir)
        }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var local = SharedMotionDocument(sender: UUID(), settings: settings, parts: [.speed, .shaders], defaults: d)
        var remote = local
        remote.values.speed = 2.25
        local.shaders = ["existing.metal": "before"]
        remote.shaders = ["existing.metal": "new", "other.metal": "second"]
        try Data("before".utf8).write(to: dir.appendingPathComponent("existing.metal"))
        try body(settings, local, remote, dir)
    }

    @Test func preflightRefusesCombinedExcessAndCaseConflicts() throws {
        try exercise { settings, local, remote, dir in
            var full = local
            for i in 1...255 { full.shaders?["\(i).metal"] = "// tests" }
            try full.validate()
            #expect(throws: SyncFailure.self) { try full.receiving(remote, parts: [.speed, .shaders]) }
            var collision = remote
            collision.shaders = ["EXISTING.metal": "collision"]
            #expect(throws: SyncFailure.self) { try local.receiving(collision, parts: [.shaders]) }
            let speed = try local.receiving(remote, parts: [.speed])
            #expect(speed.values.speed == 2.25 && speed.shaders == local.shaders)
            #expect(settings.speed == 1)
            #expect(try Data(contentsOf: dir.appendingPathComponent("existing.metal")) == Data("before".utf8))
        }
    }

    @Test func failedLedgerCommitRestoresFilesBeforeChangingPreferences() throws {
        try exercise { settings, local, remote, dir in
            let fm = FileManager.default
            let ledger = dir.appendingPathComponent("blocked")
            try fm.createDirectory(at: ledger, withIntermediateDirectories: true)
            let merged = try local.receiving(remote, parts: [.speed, .shaders])
            let transaction = SyncTransaction(ledger: ledger, effects: dir, merged: merged, local: local)
            try transaction.stage(state: Data("ledger".utf8), settings: settings.backupData(),
                                  backup: dir.appendingPathComponent("backup"), saveSources: true)
            try transaction.checkFiles()
            #expect(throws: (any Error).self) { try transaction.commit() }
            transaction.undo()
            #expect(!fm.fileExists(atPath: dir.appendingPathComponent("other.metal").path))
            #expect(!fm.fileExists(atPath: transaction.staging.path))
            #expect(try Data(contentsOf: dir.appendingPathComponent("existing.metal")) == Data("before".utf8))
            #expect(settings.speed == 1)
        }
    }

    @Test func concurrentEditorWinsOverRollback() throws {
        try exercise { settings, local, remote, dir in
            let merged = try local.receiving(remote, parts: [.speed, .shaders])
            let transaction = SyncTransaction(ledger: dir.appendingPathComponent("ledger"),
                                              effects: dir, merged: merged, local: local)
            try transaction.stage(state: Data("ledger".utf8), settings: settings.backupData(),
                                  backup: dir.appendingPathComponent("backup"), saveSources: true)
            let file = dir.appendingPathComponent("existing.metal")
            try Data("editor".utf8).write(to: file, options: .atomic)
            #expect(throws: SyncFailure.self) { try transaction.checkFiles() }
            transaction.undo()
            #expect(try Data(contentsOf: file) == Data("editor".utf8))
            #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent("other.metal").path))
        }
    }
}
