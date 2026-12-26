import Foundation
import Metal
import Testing
@testable import Folio

struct LightweightExitTests {
    private func fixture(_ id: String, origin: EffectOrigin = .builtIn,
                         code: String? = nil) throws -> (Effect, MTLRenderPipelineState) {
        let root = Paths.builtInEffects
        let url = root.appendingPathComponent(id + ".metal")
        let source = try code ?? String(contentsOf: url, encoding: .utf8)
        let prelude = try String(contentsOf: root.appendingPathComponent("prelude.metal"), encoding: .utf8)
        let result = EffectLibrary.shared.compile(source: source, fileName: url.lastPathComponent, prelude: prelude)
        let pipeline = try #require(result.pipeline, "\(result.error ?? "No Metal pipeline")")
        return (Effect(id: id, url: url, origin: origin, meta: EffectMeta.parse(source: source, fallbackName: id),
                       modified: .distantPast), pipeline)
    }

    private func white() throws -> MTLTexture {
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: 64, height: 64, mipmapped: false)
        desc.storageMode = .shared
        let texture = try #require(Renderer.shared.device.makeTexture(descriptor: desc))
        let bytes = [UInt8](repeating: 255, count: 64 * 64 * 4)
        bytes.withUnsafeBytes { ptr in
            texture.replace(region: MTLRegionMake2D(0, 0, 64, 64), mipmapLevel: 0, withBytes: ptr.baseAddress!, bytesPerRow: 256)
        }
        return texture
    }

    private func uniforms(_ effect: Effect) -> ExitUniforms {
        var u = ExitUniforms()
        u.size = SIMD2(480, 360)
        u.win = SIMD4(80, 80, 320, 200)
        u.cursor = SIMD2(98, 96)
        u.scale = 1
        u.seed = 0.37
        u.duration = Float(effect.meta.duration)
        u.event = Int32(WindowEvent.close.rawValue)
        u.params = EffectParameters.resolve(effect.meta)
        return u
    }

    @Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil),
          arguments: ["confetti", "petal-breeze", "burn", "dust", "ripple-vanish", "shatter"])
    func lightweightStartsVisibleWithoutASnapshotAndEndsTransparent(_ id: String) throws {
        let (effect, pipeline) = try fixture(id)
        let texture = try white()
        let target = try #require(OffscreenRenderer(width: 480, height: 360))
        let empty = [UInt8](repeating: 0, count: target.width * target.height * 4)
        var u = uniforms(effect)
        for seed: Float in [0.07, 0.37, 0.62, 0.74, 0.97] {
            u.seed = seed
            for t: Float in [0, 0.45, 1] {
                u.progress = t
                u.time = t * u.duration
                var variant = u
                variant.shadow = 1
                variant.useLightweightExit(for: effect)
                #expect(variant.shadow == 0)
                let plain = try #require(target.renderBytes(pipeline, uniforms: variant, texture: nil))
                let preview = try #require(target.renderBytes(pipeline, uniforms: variant, texture: texture))
                #expect(plain == preview)
                if t == 1 {
                    #expect(plain == empty)
                } else {
                    var visible = 0, i = 3
                    while i < plain.count {
                        if plain[i] > 16 { visible += 1 }
                        i += 4
                    }
                    #expect(visible > 12 && visible < 320 * 200 / 2, "\(id) \(seed) \(t) visible: \(visible)")
                }
                let normal = try #require(target.renderBytes(pipeline, uniforms: u, texture: texture))
                if effect.exitStyle == .particles {
                    #expect(!effect.meta.samplesTexture && effect.meta.declaredExit == .independent)
                    #expect(plain == normal)
                } else {
                    if t == 0 { #expect(normal[(180 * 480 + 240) * 4 + 3] == 255) }
                    if effect.exitStyle == .hybrid {
                        #expect(effect.meta.samplesTexture && effect.meta.declaredExit == .hybrid)
                        var mixed = u
                        mixed.hasSnapshot = 0
                        let whiteBound = try #require(target.renderBytes(pipeline, uniforms: mixed, texture: texture))
                        #expect(plain == whiteBound)
                    }
                }
            }
        }
    }

    @Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil))
    func customNamesCannotOptOutOfTheTrustedFallback() throws {
        let code = """
        // @exit independent
        float4 effect(float2 p, constant Exit& u, texture2d<float> tex) {
            return float4(1, 0, 0, 1);
        }
        """
        let (copy, own) = try fixture("confetti", origin: .user, code: code)
        let (surface, shatter) = try fixture("shatter")
        let target = try #require(OffscreenRenderer(width: 480, height: 360))
        let texture = try white()
        var u = uniforms(copy)
        let normal = try #require(target.renderBytes(own, uniforms: u, texture: texture))
        let subdued = try #require(target.renderBytes(own, uniforms: u, texture: texture, opacity: 0.2))
        #expect(Array(normal.prefix(4)) == [0, 0, 255, 255])
        #expect(Array(subdued.prefix(4)) == [0, 0, 51, 51])
        var reference = u
        reference.useLightweightExit(for: surface)
        u.useLightweightExit(for: copy)
        let expected = try #require(target.renderBytes(shatter, uniforms: reference, texture: nil))
        let actual = try #require(target.renderBytes(own, uniforms: u, texture: texture))
        #expect(expected == actual)
        #expect(normal != actual)
        var open = uniforms(copy)
        open.event = Int32(WindowEvent.open.rawValue)
        open.useLightweightExit(for: copy)
        #expect(open.hasSnapshot == 1)
    }
}
