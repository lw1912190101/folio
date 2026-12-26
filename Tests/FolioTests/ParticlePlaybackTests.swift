import CoreGraphics
import Foundation
import Metal
import Testing
@testable import Folio

struct ParticlePlaybackTests {
    private func fixture() throws -> MTLTexture {
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try #require(CGContext(data: nil, width: 320, height: 200, bitsPerComponent: 8,
                                            bytesPerRow: 320 * 4, space: space,
                                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(red: 0.6, green: 0.4, blue: 0.2, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 320, height: 200))
        context.setFillColor(red: 0.4, green: 0.2, blue: 0.7, alpha: 1)
        context.fill(CGRect(x: 24, y: 17, width: 138, height: 89))
        let image = try #require(context.makeImage())
        return try #require(Renderer.shared.makeTexture(from: image))
    }

    @Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil),
          arguments: ["burn", "sand-dune", "dust", "ripple-vanish", "black-hole", "confetti", "petal-breeze", "sparkle"])
    func sameMotionAtDoubleSpeed(_ name: String) throws {
        let root = Paths.builtInEffects
        let file = name + ".metal"
        let source = try String(contentsOf: root.appendingPathComponent(file), encoding: .utf8)
        let meta = EffectMeta.parse(source: source, fallbackName: name)
        let prelude = try String(contentsOf: root.appendingPathComponent("prelude.metal"), encoding: .utf8)
        func compile(_ code: String) throws -> MTLRenderPipelineState {
            let result = EffectLibrary.shared.compile(source: code, fileName: file, prelude: prelude)
            return try #require(result.pipeline)
        }
        let pipeline = try compile(source)
        let texture = meta.samplesTexture ? try fixture() : nil
        let target = try #require(OffscreenRenderer(width: 420, height: 300))
        var u = ExitUniforms()
        u.size = SIMD2(420, 300)
        u.win = SIMD4(50, 50, 320, 200)
        u.cursor = SIMD2(80, 80)
        u.params = EffectParameters.resolve(meta)
        u.seed = 0.5
        u.scale = 1
        u.event = Int32((name == "sparkle" ? WindowEvent.open : .close).rawValue)
        u.hasSnapshot = texture == nil ? 0 : 1
        let metrics = WindowRenderMetrics()
        func frame(_ p: MTLRenderPipelineState, speed: Double) throws -> [UInt8] {
            u.duration = Float(meta.playbackDuration(speed: speed))
            u.time = u.progress * u.duration
            return try #require(target.renderBytes(p, uniforms: u, texture: texture, watch: { buffer in
                buffer.addCompletedHandler { metrics.record(command: $0, missed: 0) }
            }))
        }

        // Burn and Sparkle vary brightness with elapsed time. Pin just their
        // brightness expressions to compare geometry byte-for-byte too.
        let geometry: MTLRenderPipelineState?
        if name == "burn" || name == "sparkle" {
            let pinned = source.components(separatedBy: "\n").map { line in
                if line.contains("float flick =") || line.contains("float twinkle =") || line.contains("tw *=") {
                    return line.replacingOccurrences(of: "u.time", with: "0.25")
                }
                return line
            }.joined(separator: "\n")
            geometry = try compile(pinned)
        } else {
            geometry = nil
        }
        #expect(meta.playbackDuration(speed: 2) == meta.playbackDuration(speed: 1) / 2)
        for fraction: Float in [0.3, 0.5, 0.68] {
            u.progress = fraction
            let normal = try frame(pipeline, speed: 1)
            let fast = try frame(pipeline, speed: 2)
            #expect(normal.contains { $0 > 0 })
            if let geometry {
                #expect(!normal.elementsEqual(fast))
                let first = try frame(geometry, speed: 1)
                let second = try frame(geometry, speed: 2)
                #expect(first.elementsEqual(second))
            } else {
                #expect(normal.elementsEqual(fast))
            }
        }
        #expect(metrics.snapshot.frameCount == (geometry == nil ? 6 : 12))

        if ProcessInfo.processInfo.environment["FOLIO_BENCH_SPEEDS"] == "1" {
            let large = try #require(OffscreenRenderer(width: 1440, height: 920))
            u.size = SIMD2(1440, 920)
            u.win = SIMD4(80, 60, 1280, 800)
            u.scale = 2
            for speed: Double in [1, 2] {
                u.duration = Float(meta.playbackDuration(speed: speed))
                let ms = try #require(large.benchmark(pipeline, uniforms: u, texture: texture, frames: 30))
                print("\(name) \(speed)× \(u.duration)s \(ms) ms/frame")
            }
        }
    }
}
