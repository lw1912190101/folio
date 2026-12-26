import Foundation
import Testing
@testable import Folio

struct FolderCheckTests {
    @Test func dailyCheckSurvivesRestartWakeAndFolderChanges() {
        let current = Date(timeIntervalSince1970: 1_740_000_000)
        let first = URL(fileURLWithPath: "/tmp/check-1", isDirectory: true)
        let other = URL(fileURLWithPath: "/tmp/check-2", isDirectory: true)
        let saved = [FolderCheckSchedule.key(for: first): current]
        let persisted = saved[FolderCheckSchedule.key(for: first)]
        let restart = current.addingTimeInterval(23 * 3600)
        let schedule = FolderCheckSchedule()
        #expect(schedule.due(lastSuccess: persisted, periodic: true, now: restart) == current.addingTimeInterval(24 * 3600))
        let wake = current.addingTimeInterval(25 * 3600)
        #expect(schedule.due(lastSuccess: persisted, periodic: true, now: wake) == wake)
        #expect(schedule.due(lastSuccess: persisted, periodic: false, now: wake) == nil)
        #expect(schedule.due(lastSuccess: saved[FolderCheckSchedule.key(for: other)], periodic: true, now: restart) == restart)
        #expect(schedule.due(lastSuccess: wake, periodic: true, now: current) == current)
    }

    @Test func retriesAreFiniteAndNeverTreatSignatureFailureAsSync() {
        let now = Date()
        var schedule = FolderCheckSchedule()
        schedule.launchDue = true
        #expect(schedule.due(lastSuccess: now, periodic: false, now: now) == now)
        for delay: TimeInterval in [30, 120, 600] {
            schedule.failed(at: now, transient: true)
            #expect(schedule.due(lastSuccess: now, periodic: false, now: now) == now.addingTimeInterval(delay))
        }
        schedule.failed(at: now, transient: true)
        #expect(schedule.due(lastSuccess: nil, periodic: false, now: now) == nil)
        #expect(schedule.due(lastSuccess: nil, periodic: true, now: now) == now.addingTimeInterval(24 * 3600))
        #expect(FolderCheckSchedule.retryable(UpdateFailure.archive))
        #expect(FolderCheckSchedule.retryable(UpdateFailure.busy))
        #expect(FolderCheckSchedule.retryable(FolderZIP.Changing()))
        #expect(!FolderCheckSchedule.retryable(UpdateFailure.signature))
        #expect(!FolderCheckSchedule.retryable(UpdateFailure.identifier))
    }

    @Test func highestArchiveMustStayStable() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        func file(_ version: String) -> URL {
            directory.appendingPathComponent("Folio-\(version)-macOS-universal.zip")
        }
        let high = file("1.10.0"), current = "1.4.0"
        try Data([1]).write(to: file("1.9.0"))
        try Data().write(to: high)
        #expect(throws: FolderZIP.Changing.self) { _ = try FolderZIP.newest(in: directory, after: current) }
        try Data([1, 2]).write(to: high)
        let initial = try #require(try FolderZIP.newest(in: directory, after: current))
        #expect(initial.version == "1.10.0")
        try initial.ensureCurrent(in: directory, after: current)
        try Data([1, 2, 3]).write(to: high)
        #expect(throws: FolderZIP.Changing.self) { try initial.ensureCurrent(in: directory, after: current) }
        let grown = try #require(try FolderZIP.newest(in: directory, after: current))
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -60)], ofItemAtPath: high.path)
        #expect(throws: FolderZIP.Changing.self) { try grown.ensureCurrent(in: directory, after: current) }
        let changed = try #require(try FolderZIP.newest(in: directory, after: current))
        try Data([1, 2]).write(to: file("1.11.0"))
        #expect(throws: FolderZIP.Changing.self) { try changed.ensureCurrent(in: directory, after: current) }
    }
}
