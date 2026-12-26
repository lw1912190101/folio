import Foundation

/// Index only archives created by a completed Folio update. An ordinary ZIP
/// chosen in the file picker cannot request a downgrade.
struct UpdateHistory: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    let date: Date
    let release: SignedRelease
    let installed: SignedRelease
    let digest: String
    let settingsDigest: String?

    private static let marker = "FolioBackup.json"
    static let settingsName = "Settings.json"

    static func folder(_ id: UUID, _ root: URL) -> URL {
        root.appendingPathComponent("Backups/\(id.uuidString)", isDirectory: true)
    }

    func archive(_ root: URL) -> URL {
        Self.folder(id, root).appendingPathComponent("Folio-\(release.version)-macOS-universal.zip")
    }

    static func read(_ id: UUID, root: URL) throws -> Self {
        let parent = folder(id, root)
        let file = parent.appendingPathComponent(marker)
        let info = try file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard file.resolvingSymlinksInPath().path == folder(id, root.resolvingSymlinksInPath()).appendingPathComponent(marker).path,
              info.isRegularFile == true, let size = info.fileSize, size < 8192 else { throw UpdateFailure.backup }
        let entry = try JSONDecoder().decode(Self.self, from: Data(contentsOf: file))
        guard entry.id == id, SignedRelease.validVersion(entry.release.version),
              SignedRelease.validVersion(entry.installed.version) else { throw UpdateFailure.backup }
        return entry
    }

    static func list(_ root: URL) -> [Self] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("Backups").path)) ?? []
        return names.compactMap { UUID(uuidString: $0) }
            .compactMap { try? read($0, root: root) }
            .sorted { $0.date > $1.date }
    }

    func validate(_ root: URL) throws {
        let file = archive(root)
        let props = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard props.isRegularFile == true, props.isSymbolicLink != true,
              let size = props.fileSize, (22...ReleaseArchive.maxSize).contains(size),
              try SignedRelease.digest(file) == digest else { throw UpdateFailure.backup }
    }

    func register(_ root: URL) throws {
        let file = Self.folder(id, root).appendingPathComponent(Self.marker)
        if (try? Self.read(id, root: root)) != nil { return }
        try validate(root)
        try JSONEncoder().encode(self).write(to: file, options: .withoutOverwriting)
    }

    /// Never touch legacy, edited, incomplete or user-populated folders.
    /// The Trash keeps a second recovery path for superseded versions.
    static func prune(_ root: URL) {
        let fm = FileManager.default
        for item in list(root).dropFirst(3) {
            let dir = folder(item.id, root)
            let allowed: Set<String> = [marker, settingsName, item.archive(root).lastPathComponent]
            let settings = dir.appendingPathComponent(settingsName)
            if fm.fileExists(atPath: settings.path) {
                guard let settingsDigest = item.settingsDigest,
                      let attrs = try? settings.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
                      attrs.isRegularFile == true, attrs.isSymbolicLink != true,
                      (try? SignedRelease.digest(settings)) == settingsDigest else { continue }
            }
            guard let files = try? fm.contentsOfDirectory(atPath: dir.path),
                  Set(files).isSubset(of: allowed),
                  (try? item.validate(root)) != nil else { continue }
            try? fm.trashItem(at: dir, resultingItemURL: nil)
        }
    }
}
