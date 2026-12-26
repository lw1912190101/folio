import Foundation
import Testing
@testable import Folio

@MainActor
struct AutomaticSyncTests {
    @Test func automaticTransferRespectsBothMachinesAndExplicitApproval() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let shared = root.appendingPathComponent("shared", isDirectory: true)
        let id = UUID()
        let leftDomain = "FolioTests.left.\(id)", rightDomain = "FolioTests.right.\(id)"
        let left = try #require(UserDefaults(suiteName: leftDomain))
        let right = try #require(UserDefaults(suiteName: rightDomain))
        defer {
            left.removePersistentDomain(forName: leftDomain)
            right.removePersistentDomain(forName: rightDomain)
            try? fm.removeItem(at: root)
        }
        try fm.createDirectory(at: shared, withIntermediateDirectories: true)
        let a = Settings(defaults: left), b = Settings(defaults: right)
        a.speed = 1.25
        b.speed = a.speed
        a.performanceMode = .smooth
        b.performanceMode = .economy
        let initial = SharedMotionDocument(sender: id, settings: a, parts: [.speed])
        try await Task.detached { try initial.publish(to: shared, replacing: nil) }.value
        let (_, digest) = try SharedMotionDocument.readWithDigest(shared)
        // Recreate the exact saved state following an approved first transfer.
        @MainActor func initialized(_ role: FolderSync.Role, _ defaults: UserDefaults, _ settings: Settings) throws -> FolderSync {
            let dir = root.appendingPathComponent(role.rawValue, isDirectory: true)
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            let state = FolderSync.State(folder: shared.standardizedFileURL.path, role: role,
                                         parts: [.speed], revision: initial.revision, sender: id, signature: digest,
                                         local: initial, date: Date())
            try JSONEncoder().encode(state).write(to: dir.appendingPathComponent("SyncState.json"))
            defaults.set(role.rawValue, forKey: "motionSyncRole")
            defaults.set(shared, forKey: "motionSyncFolder")
            defaults.set(id.uuidString, forKey: "motionSyncSender")
            defaults.set(["speed"], forKey: "motionSyncParts")
            defaults.set(true, forKey: "motionSyncAuto")
            defaults.set(state.date, forKey: "motionSyncLast")
            return FolderSync(defaults: defaults, settings: settings, root: dir, effects: dir)
        }
        let publisher = try initialized(.send, left, a)
        let follower = try initialized(.receive, right, b)
        @MainActor func run(_ service: FolderSync) async throws {
            service.transfer(manual: false)
            for _ in 0..<500 where service.busy { try await Task.sleep(for: .milliseconds(10)) }
            try #require(!service.busy)
        }
        a.speed = 1.6
        try await run(publisher)
        try #require(!publisher.failed)
        try await run(follower)
        try #require(!follower.failed)
        #expect(b.speed == 1.6)
        #expect(b.performanceMode == .economy)
        let backup = root.appendingPathComponent("receive/SyncBackups")
        let copies = try fm.contentsOfDirectory(at: backup, includingPropertiesForKeys: nil)
        try #require(copies.count == 1)
        let old = try SettingsBackup.validated(Data(contentsOf: copies[0].appendingPathComponent("Settings.json")))
        #expect(old.speed == 1.25)
        try await run(follower)
        #expect(try fm.contentsOfDirectory(atPath: backup.path).count == 1)
        for speed in [1.0, 1.791, 1.2, 1.3, 1.05, 1.6] {
            a.speed = speed
            try await run(publisher)
            try #require(!publisher.failed, "Send failed at \(speed) \(publisher.message ?? "-")")
            try await run(follower)
            try #require(!follower.failed, "Receive failed at \(speed) \(follower.message ?? "-")")
            try #require(b.speed == speed)
        }
        b.speed = 0.8
        a.speed = 2.1
        try await run(publisher)
        try #require(!publisher.failed, "Failed second send \(publisher.message ?? "-")")
        let currentSource = try SharedMotionDocument.read(shared)
        #expect(currentSource?.values.speed == 2.1)
        try await run(follower)
        #expect(follower.failed)
        #expect(b.speed == 0.8)
        let other = SharedMotionDocument(sender: UUID(), settings: a, parts: [.speed])
        let previous = try SharedMotionDocument.read(shared)
        try await Task.detached { try other.publish(to: shared, replacing: previous) }.value
        try await run(publisher)
        #expect(publisher.failed)
        #expect(try SharedMotionDocument.read(shared) == other)
        b.speed = 1.6
        try await run(follower)
        #expect(follower.failed)
        #expect(b.speed == 1.6)
        follower.configure(folder: nil, role: .receive, parts: [.speed, .rules])
        follower.setAutomatic(true)
        #expect(!follower.automatic)
        #expect(follower.last == nil)
        publisher.setAutomatic(false)
    }

    @Test func stateReaderReopensAtomicallyReplacedFiles() throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: path) }
        for n in [1, 30, 5, 259, 240] {
            let bytes = Data(repeating: 7, count: n)
            try bytes.write(to: path, options: .atomic)
            try #require(try SharedMotionDocument.readBytes(path, limit: 500) == bytes)
        }
    }

    @Test func automaticBackupLimitPreservesUserEditsAndManualCopies() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? fm.removeItem(at: root) }
        let data = Data("saved".utf8)
        var copies: [URL] = []
        for i in 0..<16 {
            let dir = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            let file = dir.appendingPathComponent("Settings.json")
            try data.write(to: file)
            if i > 0 { FolderSync.rotateBackups(data, in: root, newest: dir) }
            if i == 1 { try Data("edited".utf8).write(to: file) }
            copies.append(file)
        }
        let remaining = copies.filter { fm.fileExists(atPath: $0.path) }
        #expect(remaining.count == 12)
        #expect(remaining.contains(copies[0]))
        #expect(try Data(contentsOf: copies[1]) == Data("edited".utf8))
        #expect(remaining.contains(copies[15]))
    }
}
