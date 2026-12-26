import Foundation
import Metal
import Testing
@testable import Folio

struct ParameterTests {
    @Test func headerOrderAndBounds() {
        let source = """
        // @param broken nan 0..1
        // @param zeroStep 1 0..2 0
        // @param intense 1 0.2..2 0.05 Light intensity|亮度
        // @param intense 4 1..4
        // @param wind 0 -2..2
        // @param backwards 1 3..1
        // @param count 8 1..20 1
        // @param shade 0.5 0..1
        // @param fifth 1 0..2
        """
        let meta = EffectMeta.parse(source: source, fallbackName: "Test")
        #expect(meta.parameters.map(\.id) == ["intense", "wind", "count", "shade"])
        #expect(meta.parameters.first?.nameZh == "亮度")
        #expect(EffectParameters.resolve(meta) == SIMD4(1, 0, 8, 0.5))
        let values = EffectParameters.resolve(meta, overrides: ["wind": -90, "count": 999, "intense": .nan])
        #expect(values == SIMD4(1, -2, 20, 0.5))
        #expect(MemoryLayout<ExitUniforms>.offset(of: \ExitUniforms.params) == 96)
        #expect(MemoryLayout<ExitUniforms>.stride == 112)
    }

    @MainActor @Test func settingsPersistIndependentlyAndOldBackupsUseDefaults() throws {
        let suite = "FolioTests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = Settings(defaults: defaults)
        let meta = EffectMeta.parse(source: "// @param gravity 1 0.2..2", fallbackName: "Demo")
        let e = Effect(id: "A", url: URL(fileURLWithPath: "/A.metal"), origin: .user,
                       meta: meta, modified: .distantPast)
        settings.effectParameters = ["A": ["gravity": 1.3], "B": ["gravity": 0.8]]
        let saved = try #require(settings.exportJSON())
        #expect(Settings(defaults: defaults).effectParameters == settings.effectParameters)
        let previous = EffectParameters.values(for: e, settings: settings)
        settings.effectParameters[e.id] = nil
        #expect(EffectParameters.values(for: e, settings: settings).x == 1)
        #expect(settings.effectParameters["B"]?["gravity"] == 0.8)
        try settings.importJSON(saved)
        #expect(EffectParameters.values(for: e, settings: settings).x == 1.3)
        var legacy = try #require(JSONSerialization.jsonObject(with: saved) as? [String: Any])
        legacy.removeValue(forKey: "effectParameters")
        try settings.importJSON(JSONSerialization.data(withJSONObject: legacy))
        #expect(settings.effectParameters.isEmpty)

        var u = ExitUniforms()
        u.params = previous
        let key = ThumbnailView.stillCacheKey(e, uniforms: u)
        u.params = EffectParameters.values(for: e, settings: settings)
        #expect(key != ThumbnailView.stillCacheKey(e, uniforms: u))
    }

    @Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil))
    func builtInControlsChangeRenderedPixels() throws {
        let root = Paths.builtInEffects
        let files = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
        let prelude = try String(contentsOf: root.appendingPathComponent("prelude.metal"), encoding: .utf8)
        let image = try #require(Images.demoWindow(size: CGSize(width: 360, height: 230), scale: 1))
        let texture = try #require(Renderer.shared.makeTexture(from: image))
        let renderer = try #require(OffscreenRenderer(width: 480, height: 350))
        for file in files where file.pathExtension == "metal" && file.lastPathComponent != "prelude.metal" {
            let source = try String(contentsOf: file, encoding: .utf8)
            let meta = EffectMeta.parse(source: source, fallbackName: file.lastPathComponent)
            let result = EffectLibrary.shared.compile(source: source, fileName: file.lastPathComponent, prelude: prelude)
            let pipeline = try #require(result.pipeline)
            var u = ExitUniforms()
            u.win = SIMD4(60, 60, 360, 230)
            u.size = SIMD2(480, 350)
            u.cursor = SIMD2(80, 80)
            u.duration = Float(meta.duration)
            u.scale = 1
            u.seed = 0.37
            u.event = Int32(meta.events == [.open] ? WindowEvent.open.rawValue : WindowEvent.close.rawValue)
            func render(_ t: Float, _ params: SIMD4<Float>) throws -> [UInt8] {
                u.progress = t
                u.time = u.duration * t
                u.params = params
                return try #require(renderer.renderBytes(pipeline, uniforms: u, texture: texture))
            }
            let defaults = EffectParameters.resolve(meta)
            for (index, parameter) in meta.parameters.enumerated() {
                var low = defaults, high = defaults
                low[index] = Float(parameter.range.lowerBound)
                high[index] = Float(parameter.range.upperBound)
                var changed = false
                for time: Float in [0.45, 0.24, 0.72] {
                    let a = try render(time, low), b = try render(time, high)
                    if !a.elementsEqual(b) { changed = true; break }
                }
                #expect(changed, "\(file.lastPathComponent): \(parameter.id)")
            }
        }
    }
}
