import Foundation
import Darwin

/// Immutable identity of both sides of an update. Only a random attempt ID is passed to the helper.
/// The installed app and staging root are derived locally, never from a package or network response.
struct UpdatePlan: Codable, Sendable, Equatable {
    let id: UUID
    let old: SignedRelease
    let new: SignedRelease
    // Optional for compatibility with a 1.3.0 helper's approval file.
    let restoreID: UUID?

    private struct Approval: Codable {
        let plan: UpdatePlan
        let backupDigest: String
    }

    static func location(_ target: URL) throws {
        let fm = FileManager.default
        let valid = [URL(fileURLWithPath: "/Applications/Folio.app"),
                     fm.homeDirectoryForCurrentUser.appendingPathComponent("Applications/Folio.app")]
        guard valid.contains(where: { $0.standardizedFileURL.path == target.standardizedFileURL.path }),
              fm.isWritableFile(atPath: target.deletingLastPathComponent().path),
              target.resolvingSymlinksInPath().path == target.path else { throw UpdateFailure.location }
    }

    func directory(_ root: URL) -> URL { root.appendingPathComponent("Updates/\(id.uuidString)", isDirectory: true) }
    func staged(_ root: URL) -> URL { directory(root).appendingPathComponent("Folio.app") }
    func backup(_ root: URL) -> URL {
        root.appendingPathComponent("Backups/\(id.uuidString)/Folio-\(old.version)-macOS-universal.zip")
    }

    static func prepare(target: URL, source: URL, root: URL, expectedVersion: String? = nil) throws -> Self {
        try stage(target: target, source: source, root: root, expectedVersion: expectedVersion, restore: nil)
    }

    static func prepareRestore(target: URL, root: URL, id: UUID) throws -> Self {
        let entry = try UpdateHistory.read(id, root: root)
        try entry.validate(root)
        return try stage(target: target, source: entry.archive(root), root: root,
                         expectedVersion: entry.release.version, restore: entry)
    }

    private static func stage(target: URL, source: URL, root: URL, expectedVersion: String?,
                              restore: UpdateHistory?) throws -> Self {
        let installed = try SignedRelease.inspect(target)
        let fm = FileManager.default
        let id = UUID()
        let parent = root.appendingPathComponent("Updates", isDirectory: true)
        try fm.createDirectory(at: parent, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let attempt = parent.appendingPathComponent(id.uuidString, isDirectory: true)
        try fm.createDirectory(at: attempt, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        var candidate = attempt.appendingPathComponent("Folio.app")
        do {
            let volume = try fm.attributesOfItem(atPath: target.path)[.systemNumber] as? NSNumber
            let stagingVolume = try fm.attributesOfItem(atPath: attempt.path)[.systemNumber] as? NSNumber
            guard let volume, volume == stagingVolume else { throw UpdateFailure.location }
            switch source.pathExtension.lowercased() {
            case "zip":
                try ReleaseArchive(url: source).unpack(into: attempt)
                if let props = try source.resourceValues(forKeys: [.quarantinePropertiesKey]).quarantineProperties {
                    var values = URLResourceValues()
                    values.quarantineProperties = props
                    try candidate.setResourceValues(values)
                }
            case "app":
                let incoming = try SignedRelease.inspect(source)
                guard incoming.isNewer(than: installed) else { throw UpdateFailure.version }
                try fm.copyItem(at: source, to: candidate)
            default: throw UpdateFailure.archive
            }
            let incoming = try SignedRelease.inspect(candidate)
            guard expectedVersion == nil || incoming.version == expectedVersion else { throw UpdateFailure.version }
            let plan = Self(id: id, old: installed, new: incoming, restoreID: restore?.id)
            try plan.validateDirection(root)
            return plan
        } catch {
            try? fm.removeItem(at: attempt)
            throw error
        }
    }

    private func validateDirection(_ root: URL) throws {
        if let restoreID {
            let entry = try UpdateHistory.read(restoreID, root: root)
            guard new.build >= 10300, old.isNewer(than: new), entry.release == new else { throw UpdateFailure.version }
            try entry.validate(root)
        } else if !new.isNewer(than: old) { throw UpdateFailure.version }
    }

    func verify(target: URL, root: URL, swapped: Bool = false) throws {
        try validateDirection(root)
        guard try SignedRelease.inspect(target) == (swapped ? new : old),
              try SignedRelease.inspect(staged(root)) == (swapped ? old : new) else { throw UpdateFailure.signature }
    }

    func storeSettings(_ data: Data, root: URL) throws {
        let file = backup(root).deletingLastPathComponent().appendingPathComponent(UpdateHistory.settingsName)
        try data.write(to: file, options: .withoutOverwriting)
    }

    /// Restore and check the archived program before asking Folio to exit.
    func authorize(target: URL, root: URL, settings: Data? = nil) throws {
        try verify(target: target, root: root)
        let fm = FileManager.default
        let zip = backup(root)
        let probe = directory(root).appendingPathComponent("verify")
        try fm.createDirectory(at: zip.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try fm.createDirectory(at: probe, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: probe) }
        do {
            _ = try SignedRelease.run("/usr/bin/ditto", ["-c", "-k", "--sequesterRsrc", "--keepParent", target.path, zip.path], failure: .backup)
            try ReleaseArchive(url: zip).unpack(into: probe)
            guard try SignedRelease.inspect(probe.appendingPathComponent("Folio.app")) == old else {
                throw UpdateFailure.backup
            }
            if let settings { try storeSettings(settings, root: root) }
            let approval = try Approval(plan: self, backupDigest: SignedRelease.digest(zip))
            try JSONEncoder().encode(approval).write(to: directory(root).appendingPathComponent("approved.json"), options: .atomic)
        } catch {
            try? fm.removeItem(at: zip)
            throw UpdateFailure.backup
        }
    }

    static func approved(id: UUID, root: URL) throws -> Self {
        try approval(id: id, root: root).plan
    }

    func history(_ root: URL) throws -> UpdateHistory {
        let approval = try Self.approval(id: id, root: root)
        guard approval.plan == self else { throw UpdateFailure.backup }
        let settings = backup(root).deletingLastPathComponent().appendingPathComponent(UpdateHistory.settingsName)
        return UpdateHistory(id: id, date: Date(), release: old, installed: new, digest: approval.backupDigest,
                             settingsDigest: try? SignedRelease.digest(settings))
    }

    private static func approval(id: UUID, root: URL) throws -> Approval {
        let file = root.appendingPathComponent("Updates/\(id.uuidString)/approved.json")
        let approval = try JSONDecoder().decode(Approval.self, from: Data(contentsOf: file))
        guard approval.plan.id == id, SignedRelease.validVersion(approval.plan.old.version),
              SignedRelease.validVersion(approval.plan.new.version) else { throw UpdateFailure.backup }
        let zip = approval.plan.backup(root)
        let attrs = try zip.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey])
        guard attrs.isRegularFile == true, attrs.isSymbolicLink != true,
              let size = attrs.fileSize, (22...ReleaseArchive.maxSize).contains(size),
              try SignedRelease.digest(zip) == approval.backupDigest else { throw UpdateFailure.backup }
        return approval
    }

    /// Atomic swap, with the original kept in place until the new process acknowledges a healthy startup.
    /// Both the production helper and on-disk integration tests exercise this exact transaction.
    func activate(target: URL, root: URL, launchAndCheck: () throws -> Void,
                  stopNew: () -> Bool) throws {
        let lock = open(root.appendingPathComponent("Updates/.lock").path, O_CREAT | O_RDWR | O_NOFOLLOW, 0o600)
        guard lock >= 0 else { throw UpdateFailure.busy }
        defer { close(lock) }
        guard flock(lock, LOCK_EX | LOCK_NB) == 0 else { throw UpdateFailure.busy }
        try verify(target: target, root: root)
        let entry = try history(root)
        let candidate = staged(root)
        let fm = FileManager.default
        func swap() throws {
            guard renamex_np(target.path, candidate.path, UInt32(RENAME_SWAP)) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
        }
        try swap()
        do {
            try verify(target: target, root: root, swapped: true)
            try launchAndCheck()
        } catch {
            guard stopNew(), (try? SignedRelease.inspect(candidate)) == old else { throw UpdateFailure.rollback }
            do {
                try swap()
                guard try SignedRelease.inspect(target) == old else { throw UpdateFailure.rollback }
            } catch { throw UpdateFailure.rollback }
            try? fm.removeItem(at: directory(root))
            throw error
        }
        // A bridge install may have exported settings while the new app launched.
        let completed = (try? history(root)) ?? entry
        if (try? completed.register(root)) != nil { UpdateHistory.prune(root) }
        try? fm.removeItem(at: directory(root))
    }
}
