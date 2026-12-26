import Foundation
import Metal
import Testing
@testable import Folio

struct LibraryTests {
    @Test func onlyConsecutiveSlowFramesTripTheGuard() {
        let effect = Effect(id: "test", url: URL(fileURLWithPath: "/test.metal"), origin: .user,
                            meta: EffectMeta(name: "test"), modified: .distantPast)
        let monitor = effect.monitor
        let slow = EffectGuard.frameLimit + 0.1
        #expect(!monitor.recordFrame(seconds: slow))
        #expect(!monitor.recordFrame(seconds: slow))
        #expect(!monitor.recordFrame(seconds: 0.001))
        #expect(!monitor.recordFrame(seconds: slow))
        #expect(!monitor.recordFrame(seconds: slow))
        #expect(monitor.recordFrame(seconds: slow))
        #expect(!monitor.recordFrame(seconds: slow))
        effect.monitor = EffectGuard.Monitor(effect: effect)
        #expect(!effect.monitor.recordFrame(seconds: slow))
    }

    @Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil))
    func binaryArchiveSurvivesReloadAndRecoversFromCorruption() throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = """
        #include <metal_stdlib>
        using namespace metal;
        vertex float4 test_vertex(uint vid [[vertex_id]]) { return float4(vid, 0, 0, 1); }
        fragment float4 test_fragment() { return float4(1.0); }
        """
        let cache = ShaderCache(device: device, directory: root)
        let url = cache.archiveURL(source: source)
        #expect(url != cache.archiveURL(source: source + "\n"))
        let library = try device.makeLibrary(source: source, options: nil)
        let desc = MTLRenderPipelineDescriptor()
        desc.vertexFunction = library.makeFunction(name: "test_vertex")
        desc.fragmentFunction = library.makeFunction(name: "test_fragment")
        desc.colorAttachments[0].pixelFormat = .bgra8Unorm
        #expect(cache.load(desc, from: url) == nil)
        cache.store(desc, at: url)
        let reloaded = ShaderCache(device: device, directory: root)
        #expect(reloaded.load(desc, from: url) != nil)
        try Data("invalid".utf8).write(to: url, options: .atomic)
        #expect(reloaded.load(desc, from: url) == nil)
        reloaded.store(desc, at: url)
        #expect(reloaded.load(desc, from: url) != nil)
    }
}
