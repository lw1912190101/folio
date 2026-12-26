import CryptoKit
import Foundation

/// All times are wall-clock dates. Recompute delay on wake and at launch so
/// sleeping or restarting Folio doesn't move a successful check's due date.
struct FolderCheckSchedule {
    static let day: TimeInterval = 24 * 3600
    static let retryDelays: [TimeInterval] = [30, 120, 600]
    var launchDue = false
    private(set) var retryAt: Date?
    private(set) var failures = 0

    static func key(for directory: URL) -> String {
        let path = directory.standardized.path
        return Data(SHA256.hash(data: Data(path.utf8))).base64EncodedString()
    }

    func due(lastSuccess: Date?, periodic: Bool, now: Date) -> Date? {
        guard periodic || launchDue else { return nil }
        if let retryAt { return max(now, retryAt) }
        guard !launchDue, let lastSuccess, lastSuccess <= now else { return now }
        return max(now, lastSuccess.addingTimeInterval(Self.day))
    }

    /// Never mark a busy check, a partially synchronized ZIP, or a failed
    /// verification as a successful check. Terminal failures wait for the next day.
    mutating func failed(at now: Date, transient: Bool) {
        guard transient, failures < Self.retryDelays.count else {
            launchDue = false
            failures = 0
            retryAt = now.addingTimeInterval(Self.day)
            return
        }
        retryAt = now.addingTimeInterval(Self.retryDelays[failures])
        failures += 1
    }

    static func retryable(_ error: Error) -> Bool {
        if error is FolderZIP.Changing { return true }
        if let failure = error as? UpdateFailure { return failure == .archive || failure == .busy }
        guard let file = error as? CocoaError else { return false }
        return [.fileReadNoSuchFile, .fileNoSuchFile, .fileReadUnknown, .fileReadCorruptFile].contains(file.code)
    }
}

/// Metadata observations do not replace archive and signature verification.
/// Always select the highest eligible release, even if a lower ZIP is ready first.
struct FolderZIP: Equatable {
    struct Changing: LocalizedError {
        var errorDescription: String? {
            T("The latest ZIP is still syncing. Check again when it finishes.",
              "最新 ZIP 可能仍在同步，请在同步完成后重试。")
        }
    }

    let url: URL
    private let bytes: UInt64
    private let modified: Date
    private let fileNumber: UInt64?

    var version: String {
        String(url.lastPathComponent.dropFirst("Folio-".count).dropLast("-macOS-universal.zip".count))
    }

    static func newest(in directory: URL, after current: String) throws -> Self? {
        guard let file = try SignedRelease.latest(in: directory, after: current) else { return nil }
        // Read fresh attributes. URL resource values may still be cached from enumeration.
        let info = try FileManager.default.attributesOfItem(atPath: file.path)
        guard info[.type] as? FileAttributeType == .typeRegular,
              let size = info[.size] as? NSNumber, size.uint64Value > 0,
              let modified = info[.modificationDate] as? Date else { throw Changing() }
        return Self(url: file, bytes: size.uint64Value, modified: modified,
                    fileNumber: (info[.systemFileNumber] as? NSNumber)?.uint64Value)
    }

    func ensureCurrent(in directory: URL, after current: String) throws {
        guard try Self.newest(in: directory, after: current) == self else { throw Changing() }
    }

    static func prepare(directory: URL, after current: String, installed: URL, root: URL) async throws -> UpdatePlan? {
        guard let zip = try newest(in: directory, after: current) else { return nil }
        try await Task.sleep(for: .seconds(1))
        try zip.ensureCurrent(in: directory, after: current)
        try UpdatePlan.location(installed)
        let plan = try UpdatePlan.prepare(target: installed, source: zip.url, root: root, expectedVersion: zip.version)
        do {
            try zip.ensureCurrent(in: directory, after: current)
            return plan
        } catch {
            try? FileManager.default.removeItem(at: plan.directory(root))
            throw error
        }
    }
}
