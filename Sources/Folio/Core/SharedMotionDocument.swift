import Foundation
import CryptoKit
import Darwin

enum SyncFailure: LocalizedError, Equatable {
    case invalid, conflict, unsafeFile, missing, selection, localChanges, review, shader(String)
    var errorDescription: String? {
        switch self {
        case .invalid: T("Incomplete or incompatible settings file.", "配置文件不完整或版本不兼容。")
        case .conflict: T("The shared copy changed. Review it before replacing.", "共享副本已变化，请核对后再替换。")
        case .unsafeFile: T("Check the file name, size and type. Links are excluded.", "请检查文件名、大小和类型。不同步链接文件。")
        case .missing: T("No shared copy yet. Send from the source Mac first.", "未找到共享配置，请先从主力 Mac 发送。")
        case .selection: T("No common settings selected.", "两台 Mac 没有选择相同的同步项目。")
        case .localChanges: T("Local changes detected. Review before receiving.", "本机配置有改动，请确认后再接收。")
        case .review: T("New files or a new sender. Review before receiving.", "收到新文件或来源已变化，请手动确认接收。")
        case .shader(let id): T("Could not compile \(id). No settings were applied.", "无法编译 \(id)，未应用配置。")
        }
    }
}

struct SharedMotionDocument: Codable, Equatable {
    static let fileName = "Folio-Motion-v1.json"
    static let limit = 16 * 1024 * 1024
    var format = 1
    let sender: UUID
    var revision = UUID()
    var date = Date()
    var values: MotionValues
    var profiles: [MotionProfile]?
    var shaders: [String: String]?
    var choices: [String: String]?

    init(sender: UUID, settings: Settings, parts: Set<SharedPart>, defaults: UserDefaults = .standard) {
        self.sender = sender
        values = MotionValues(settings, parts: parts)
        if parts.contains(.profiles) { profiles = settings.profiles }
        if parts.contains(.shaders) {
            shaders = [:]
            choices = defaults.dictionary(forKey: "effectSourceChoices") as? [String: String] ?? [:]
        }
    }

    var included: Set<SharedPart> {
        var result = values.included
        if profiles != nil { result.insert(.profiles) }
        if shaders != nil { result.insert(.shaders) }
        return result
    }

    func sameContent(as other: Self) -> Bool {
        values == other.values && profiles == other.profiles && choices == other.choices &&
            shaders?.count == other.shaders?.count && changedFiles(over: other).isEmpty
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.format == rhs.format && lhs.sender == rhs.sender && lhs.revision == rhs.revision &&
            lhs.date == rhs.date && lhs.sameContent(as: rhs)
    }

    func changedFiles(over local: Self) -> [String: String] {
        (shaders ?? [:]).filter { name, source in
            local.shaders?[name]?.utf8.elementsEqual(source.utf8) != true
        }
    }

    func apply(to settings: Settings, parts: Set<SharedPart>) {
        values.apply(to: settings, parts: parts)
        if parts.contains(.profiles), let profiles { settings.profiles = profiles }
    }

    static func allowedName(_ name: String) -> Bool {
        let normalized = name.lowercased()
        return name.utf8.count <= 220 && name.count > 6 && name.hasSuffix(".metal") &&
            normalized != "prelude.metal" && !name.hasPrefix(".") && !name.contains("/") &&
            !name.contains(":") && !name.contains("\\") && name.rangeOfCharacter(from: .controlCharacters) == nil
    }

    func validate() throws {
        guard format == 1, !included.isEmpty, values.valid, MotionProfile.valid(profiles ?? []),
              (shaders?.count ?? 0) <= 256 else { throw SyncFailure.invalid }
        // Shader text has a separate budget. Keep portable settings small
        // enough to allow the receiving Mac to export its next settings backup.
        var settingsOnly = self
        settingsOnly.shaders = nil
        settingsOnly.choices = nil
        guard try JSONEncoder().encode(settingsOnly).count <= SettingsBackup.sizeLimit else { throw SyncFailure.invalid }
        var keys = Set<String>()
        for (name, text) in shaders ?? [:] {
            guard Self.allowedName(name), keys.insert(name.lowercased()).inserted,
                  !text.isEmpty, text.utf8.count <= 1024 * 1024, !text.contains("\0") else { throw SyncFailure.unsafeFile }
        }
        for (id, raw) in choices ?? [:] {
            guard shaders?[id + ".metal"] != nil, EffectOverride.Choice(rawValue: raw) != nil else { throw SyncFailure.invalid }
        }
    }

    static func readBytes(_ url: URL, limit: Int) throws -> Data {
        // An atomic write replaces the inode. URL may retain the old size across
        // transfers, so check type and size on the very descriptor we read.
        guard url.isFileURL, limit > 0, limit < Int.max else { throw SyncFailure.unsafeFile }
        let fd = url.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { return -1 }
            return Darwin.open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        }
        guard fd >= 0 else { throw SyncFailure.unsafeFile }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_size > 0, info.st_size <= limit else { throw SyncFailure.unsafeFile }
        let size = Int(info.st_size)
        guard let bytes = try file.read(upToCount: size + 1), bytes.count == size else { throw SyncFailure.invalid }
        return bytes
    }

    mutating func addFiles(in folder: URL) throws {
        guard shaders != nil else { return }
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil,
                                                                options: .skipsHiddenFiles)
            .filter { $0.pathExtension == "metal" && $0.lastPathComponent != "prelude.metal" }
        guard files.count <= 256 else { throw SyncFailure.unsafeFile }
        var total = 0, result = [String: String]()
        for file in files {
            guard Self.allowedName(file.lastPathComponent) else { throw SyncFailure.unsafeFile }
            let bytes = try Self.readBytes(file, limit: 1024 * 1024)
            total += bytes.count
            guard total <= Self.limit, let string = String(data: bytes, encoding: .utf8) else { throw SyncFailure.unsafeFile }
            result[file.lastPathComponent] = string
        }
        shaders = result
        choices = choices?.filter { result[$0.key + ".metal"] != nil }
    }

    static func read(_ folder: URL) throws -> Self? {
        try readWithDigest(folder).0
    }

    static func readWithDigest(_ folder: URL) throws -> (Self?, String) {
        let url = folder.appendingPathComponent(fileName)
        guard FileManager.default.fileExists(atPath: url.path) else { return (nil, "") }
        let data = try readBytes(url, limit: limit)
        guard let doc = try? JSONDecoder().decode(Self.self, from: data) else { throw SyncFailure.invalid }
        try doc.validate()
        return (doc, Data(SHA256.hash(data: data)).base64EncodedString())
    }

    func encoded() throws -> Data {
        try validate()
        let bytes = try JSONEncoder().encode(self)
        guard bytes.count <= Self.limit else { throw SyncFailure.invalid }
        return bytes
    }

    /// Only replace the exact revision the user saw, or create a new file.
    func publish(to folder: URL, replacing previous: Self?) throws {
        let bytes = try encoded()
        let url = folder.appendingPathComponent(Self.fileName)
        var coordinationError: NSError?, result: Result<Void, Error>?
        NSFileCoordinator().coordinate(writingItemAt: url, options: .forReplacing, error: &coordinationError) { file in
            result = Result {
                guard file.standardizedFileURL == url.standardizedFileURL, try Self.read(folder) == previous else {
                    throw SyncFailure.conflict
                }
                try bytes.write(to: file, options: previous == nil ? .withoutOverwriting : .atomic)
            }
        }
        if let coordinationError { throw coordinationError }
        guard let result else { throw SyncFailure.conflict }
        try result.get()
    }

    /// A change never deletes local-only files. Recheck the baseline before
    /// each replacement, roll back partial writes and preserve backup copies.
    func installFiles(over local: Self, folder: URL, backup: URL) throws {
        try validate()
        let fm = FileManager.default
        let changes = changedFiles(over: local)
        guard !changes.isEmpty else { return }
        let dir = backup.appendingPathComponent("Effects", isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var applied = [String]()
        do {
            for name in changes.keys.sorted() {
                guard let incoming = changes[name] else { continue }
                let url = folder.appendingPathComponent(name)
                if let prior = local.shaders?[name] {
                    let bytes = try Self.readBytes(url, limit: 1024 * 1024)
                    guard bytes.elementsEqual(prior.utf8) else { throw SyncFailure.localChanges }
                    try bytes.write(to: dir.appendingPathComponent(name), options: .withoutOverwriting)
                    let file = try ShaderFile(reading: url)
                    guard file.source.utf8.elementsEqual(prior.utf8) else { throw SyncFailure.localChanges }
                    _ = try file.replacing(with: incoming)
                } else {
                    try ShaderFile.create(incoming, at: url)
                }
                applied.append(name)
            }
        } catch {
            rollback(applied, over: local, folder: folder)
            throw error
        }
    }

    func rollback(_ applied: [String], over local: Self, folder: URL) {
        for name in applied.reversed() {
            guard let written = shaders?[name], Self.allowedName(name) else { continue }
            let url = folder.appendingPathComponent(name)
            guard let file = try? ShaderFile(reading: url),
                  file.source.utf8.elementsEqual(written.utf8) else { continue }
            if let original = local.shaders?[name] { _ = try? file.replacing(with: original) }
            else { try? FileManager.default.removeItem(at: url) }
        }
    }
}
