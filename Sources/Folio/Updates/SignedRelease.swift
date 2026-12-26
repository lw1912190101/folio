import Foundation
import CryptoKit

enum UpdateFailure: LocalizedError, Equatable {
    case archive, signature, identifier, version, location, backup, launch, running, rollback, busy, unsupported
    var errorDescription: String? {
        switch self {
        case .archive: return T("Invalid or incomplete Folio ZIP.", "更新包不完整或不是受支持的 Folio ZIP。")
        case .signature: return T("The release needs the same certificate and valid signatures for Intel and Apple silicon.", "签名校验失败，请使用同一证书签名的完整双架构版本。")
        case .identifier: return T("This isn't a Folio release.", "请选择正式的 Folio 安装包。")
        case .version: return T("Choose a newer version and build.", "请选择比当前版本和构建号都更新的安装包。")
        case .location: return T("Install Folio in a writable Applications folder first.", "请将 Folio 安装到可写的「应用程序」目录，且与用户目录位于同一磁盘卷。")
        case .backup: return T("Could not verify the backup. The current app is unchanged.", "无法校验备份，已保留当前版本。")
        case .launch: return T("The new release failed its startup check.", "新版未通过启动检查。")
        case .running: return T("Folio is still running. Close the other instance and retry.", "仍有 Folio 实例在运行，请退出其他实例后重试。")
        case .rollback: return T("Automatic recovery could not finish. Restore the previous app from Backups.", "自动恢复未完成，请从备份文件夹恢复原程序。")
        case .busy: return T("Another update is in progress.", "另一项更新正在进行中。")
        case .unsupported: return T("This release needs a newer macOS.", "此版本需要更新的 macOS。")
        }
    }
}

/// Only the system's codesign and ditto tools are used. The receiving Mac needs no developer tools or keys.
struct SignedRelease: Codable, Sendable, Equatable {
    let version: String
    let build: Int
    let executableHash: String

    static let bundleID = "app.folio.mac"
    static let fingerprint = "cd15ef457f06be6c331f5d3499f3a844bb87ffb5"
    static let leafSHA256 = "0919a38a18ab758a4fab12e7c0c5a0dba02802031620b88eab8f51f39175d76d"
    static let requirement = "identifier \"\(bundleID)\" and certificate leaf = H\"\(fingerprint)\""

    static func run(_ program: String, _ arguments: [String], failure: UpdateFailure) throws -> String {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: program)
        task.arguments = arguments
        task.standardError = FileHandle.nullDevice
        let output = Pipe()
        task.standardOutput = output
        try task.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        guard task.terminationStatus == 0 else { throw failure }
        return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func digest(_ url: URL) throws -> String {
        let data = try Data(contentsOf: url, options: [.mappedIfSafe])
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static func inspect(_ app: URL) throws -> Self {
        let attrs = try app.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard attrs.isDirectory == true, attrs.isSymbolicLink != true, app.pathExtension == "app" else {
            throw UpdateFailure.identifier
        }
        let binary = app.appendingPathComponent("Contents/MacOS/Folio")
        let info = app.appendingPathComponent("Contents/Info.plist")
        guard let data = try? Data(contentsOf: info),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              plist["CFBundleIdentifier"] as? String == bundleID,
              plist["CFBundleExecutable"] as? String == "Folio",
              plist["CFBundlePackageType"] as? String == "APPL",
              let version = plist["CFBundleShortVersionString"] as? String, validVersion(version),
              let rawBuild = plist["CFBundleVersion"] as? String, let build = Int(rawBuild), build > 0,
              FileManager.default.isExecutableFile(atPath: binary.path) else { throw UpdateFailure.identifier }
        let tool = "/usr/bin/codesign"
        _ = try run(tool, ["--verify", "--strict", "--deep", "--all-architectures", "-R", "=\(requirement)", app.path], failure: .signature)
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: temp) }
        for arch in ["arm64", "x86_64"] {
            let prefix = temp.appendingPathComponent(arch).path
            let dr = try run(tool, ["--display", "--architecture", arch, "--extract-certificates=\(prefix)", "-r-", app.path], failure: .signature)
            guard dr == "designated => \(requirement)",
                  try digest(URL(fileURLWithPath: prefix + "0")) == leafSHA256 else { throw UpdateFailure.signature }
        }
        if let minimum = plist["LSMinimumSystemVersion"] as? String {
            let os = ProcessInfo.processInfo.operatingSystemVersion
            guard AppVersion.compare(minimum, "\(os.majorVersion).\(os.minorVersion).\(os.patchVersion)") != .orderedDescending else {
                throw UpdateFailure.unsupported
            }
        }
        return try Self(version: version, build: build, executableHash: digest(binary))
    }

    static func validVersion(_ version: String) -> Bool {
        let parts = version.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count == 3 && parts.allSatisfy {
            (1...6).contains($0.count) && $0.allSatisfy { $0.isASCII && $0.isNumber }
        }
    }

    func isNewer(than old: Self) -> Bool {
        build > old.build && AppVersion.compare(version, old.version) == .orderedDescending
    }

    static func latest(in directory: URL, after current: String) throws -> URL? {
        let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey], options: .skipsHiddenFiles)
        let prefix = "Folio-", suffix = "-macOS-universal.zip"
        let releases: [(String, URL)] = files.compactMap { url in
            let name = url.lastPathComponent
            guard name.hasPrefix(prefix), name.hasSuffix(suffix),
                  let attrs = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
                  attrs.isRegularFile == true, attrs.isSymbolicLink != true else { return nil }
            let version = String(name.dropFirst(prefix.count).dropLast(suffix.count))
            guard validVersion(version), AppVersion.compare(current, version) == .orderedAscending else { return nil }
            return (version, url)
        }
        return releases.max { AppVersion.compare($0.0, $1.0) == .orderedAscending }?.1
    }
}
