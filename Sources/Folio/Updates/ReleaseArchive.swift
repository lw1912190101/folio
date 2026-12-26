import Foundation
import zlib

/// Restricted reader for the ZIPs made by package-release.sh. Never extract links,
/// metadata forks, absolute paths, permissions or a second app from an untrusted ZIP.
struct ReleaseArchive {
    static let maxSize = 64 * 1024 * 1024
    static let maxExpanded = 128 * 1024 * 1024
    private let bytes: Data

    init(url: URL) throws {
        let attrs = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey])
        guard attrs.isRegularFile == true, attrs.isSymbolicLink != true,
              let size = attrs.fileSize, (22...Self.maxSize).contains(size) else { throw UpdateFailure.archive }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        guard let data = try handle.read(upToCount: size + 1), data.count == size else { throw UpdateFailure.archive }
        bytes = data
    }

    // Offsets and lengths in ZIP32 are unsigned and limited to 32 bits. All math uses Int64 on macOS.
    private func u16(_ i: Int) -> Int { Int(bytes[i]) | Int(bytes[i + 1]) << 8 }
    private func u32(_ i: Int) -> Int { u16(i) | u16(i + 2) << 16 }

    static func allowed(_ name: String) -> Bool {
        guard name.hasPrefix("Folio.app/Contents/"), name.utf8.count < 512 else { return false }
        return name.split(separator: "/", omittingEmptySubsequences: false).allSatisfy {
            !$0.isEmpty && $0 != "." && $0 != ".." && $0.utf8.count <= 200 &&
            $0.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "._- ".contains($0)) }
        }
    }

    func unpack(into root: URL) throws {
        let end = bytes.count - 22
        guard u32(end) == 0x06054b50, u32(end + 4) == 0, u16(end + 20) == 0,
              u16(end + 8) == u16(end + 10), (1...1024).contains(u16(end + 10)),
              u32(end + 12) + u32(end + 16) == end else { throw UpdateFailure.archive }
        let start = u32(end + 16)
        var index = start, expanded = 0
        let fm = FileManager.default
        let app = root.appendingPathComponent("Folio.app")
        // Only a fresh directory under the private per-attempt location is writable.
        try fm.createDirectory(at: app, withIntermediateDirectories: false)
        for _ in 0..<u16(end + 10) {
            guard index + 46 <= end, u32(index) == 0x02014b50 else { throw UpdateFailure.archive }
            let nameEnd = index + 46 + u16(index + 28)
            let next = nameEnd + u16(index + 30) + u16(index + 32)
            guard next <= end, let name = String(data: bytes[(index + 46)..<nameEnd], encoding: .utf8)
            else { throw UpdateFailure.archive }
            defer { index = next }
            if name.hasPrefix("__MACOSX/") || name.hasSuffix("/") { continue }
            let mode = u16(index + 40) & 0xf000
            let size = u32(index + 24), packed = u32(index + 20), method = u16(index + 10)
            let local = u32(index + 42)
            expanded += size
            guard Self.allowed(name), mode == 0x8000 || mode == 0,
                  expanded <= Self.maxExpanded, size <= Self.maxSize, u16(index + 8) & 1 == 0,
                  local + 30 <= start, u32(local) == 0x04034b50, u16(local + 8) == method else {
                throw UpdateFailure.archive
            }
            let header = local + 30, body = header + u16(local + 26) + u16(local + 28)
            guard body + packed <= start,
                  bytes[header..<(header + u16(local + 26))] == bytes[(index + 46)..<nameEnd]
            else { throw UpdateFailure.archive }
            let input = bytes[body..<(body + packed)]
            let data: Data
            switch method {
            case 0 where size == packed: data = Data(input)
            case 8 where packed > 0: data = try Self.decompress(input, size: size)
            default: throw UpdateFailure.archive
            }
            let crc = data.withUnsafeBytes { crc32(0, $0.bindMemory(to: Bytef.self).baseAddress, uInt(size)) }
            guard crc == u32(index + 16) else { throw UpdateFailure.archive }
            let url = root.appendingPathComponent(name)
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url, options: .withoutOverwriting)
            if name == "Folio.app/Contents/MacOS/Folio" {
                try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
            }
        }
        guard index == end else { throw UpdateFailure.archive }
    }

    private static func decompress(_ input: Data, size: Int) throws -> Data {
        var stream = z_stream()
        guard inflateInit2_(&stream, -MAX_WBITS, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK
        else { throw UpdateFailure.archive }
        defer { inflateEnd(&stream) }
        var data = Data(count: size + 1)
        let status = input.withUnsafeBytes { src in
            data.withUnsafeMutableBytes { dest -> Int32 in
                stream.next_in = UnsafeMutablePointer(mutating: src.bindMemory(to: Bytef.self).baseAddress)
                stream.avail_in = uInt(input.count)
                stream.next_out = dest.bindMemory(to: Bytef.self).baseAddress
                stream.avail_out = uInt(size + 1)
                return inflate(&stream, Z_FINISH)
            }
        }
        guard status == Z_STREAM_END, stream.total_out == size, stream.total_in == input.count else {
            throw UpdateFailure.archive
        }
        data.removeLast()
        return data
    }
}
