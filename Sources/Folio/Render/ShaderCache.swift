import Foundation
import Metal

/// Bundled MSL libraries are GPU-independent. User pipelines also depend on the OS and device.
/// A cache miss or a corrupt archive must never prevent compiling the original source.
struct ShaderCache {
    private let device: MTLDevice
    private let directory: URL
    private let environment: String

    init(device: MTLDevice, directory: URL? = nil) {
        self.device = device
        self.directory = directory ?? URL.cachesDirectory.appending(path: "Folio/Metal-v1", directoryHint: .isDirectory)
        environment = "\(device.registryID):\(device.name):\(ProcessInfo.processInfo.operatingSystemVersionString)"
    }

    static func builtInURL(source: String) -> URL? {
        let root = Paths.builtInEffects.appendingPathComponent("Compiled", isDirectory: true)
        guard FileManager.default.fileExists(atPath: root.path) else { return nil }
        let file = root.appendingPathComponent(EffectGuard.hash(source) + ".metallib")
        return FileManager.default.fileExists(atPath: file.path) ? file : nil
    }

    func archiveURL(source: String) -> URL {
        directory.appendingPathComponent(EffectGuard.hash(environment + "\n" + source) + ".archive")
    }

    func load(_ descriptor: MTLRenderPipelineDescriptor, from url: URL) -> MTLRenderPipelineState? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let config = MTLBinaryArchiveDescriptor()
        config.url = url
        guard let archive = try? device.makeBinaryArchive(descriptor: config) else { return nil }
        descriptor.binaryArchives = [archive]
        defer { descriptor.binaryArchives = [] }
        // An incompatible archive must be replaced, even if Metal's own cache has a usable copy.
        return try? device.makeRenderPipelineState(descriptor: descriptor, options: .failOnBinaryArchiveMiss,
                                                   reflection: nil)
    }

    func store(_ descriptor: MTLRenderPipelineDescriptor, at url: URL) {
        let fm = FileManager.default
        let temp = directory.appendingPathComponent(UUID().uuidString + ".tmp")
        do {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
            let archive = try device.makeBinaryArchive(descriptor: MTLBinaryArchiveDescriptor())
            try archive.addRenderPipelineFunctions(descriptor: descriptor)
            defer { try? fm.removeItem(at: temp) }
            try archive.serialize(to: temp)
            // Atomic replacement keeps concurrent readers away from partially written files.
            guard rename(temp.path, url.path) == 0 else { return }
            // Bound disk use when the editor saves many revisions.
            let entries = try fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.contentModificationDateKey])
                .filter { $0.pathExtension == "archive" }
            if entries.count > 64 {
                let dated = entries.map { ($0, (try? $0.resourceValues(forKeys: [.contentModificationDateKey])
                    .contentModificationDate) ?? .distantPast) }
                for (file, _) in dated.sorted(by: { $0.1 > $1.1 }).dropFirst(64) {
                    try? fm.removeItem(at: file)
                }
            }
        } catch {
            // Optional optimization. Read-only folders and unsupported GPUs use normal compilation.
        }
    }
}
