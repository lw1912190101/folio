import CoreGraphics
import Foundation
import Metal
import Testing
@testable import Folio

struct RendererTests {
    @Test func builtInOpenEffectsNeedNoSnapshot() throws {
        let files = try FileManager.default.contentsOfDirectory(at: Paths.builtInEffects, includingPropertiesForKeys: nil)
        var openCount = 0
        for file in files where file.pathExtension == "metal" && file.lastPathComponent != "prelude.metal" {
            let source = try String(contentsOf: file, encoding: .utf8)
            let meta = EffectMeta.parse(source: source, fallbackName: file.lastPathComponent)
            if meta.events == [.open] {
                openCount += 1
                #expect(!meta.samplesTexture, "\(file.lastPathComponent) requires a screenshot")
            }
        }
        #expect(openCount > 0)
    }

    private func sampleImage(space: CFString, bgra: Bool = true) throws -> CGImage {
        let alpha: CGImageAlphaInfo = bgra ? .premultipliedFirst : .premultipliedLast
        let order: CGBitmapInfo = bgra ? .byteOrder32Little : .byteOrder32Big
        let colorSpace = try #require(CGColorSpace(name: space))
        let context = try #require(CGContext(data: nil, width: 128, height: 96, bitsPerComponent: 8,
                                             bytesPerRow: 128 * 4, space: colorSpace,
                                             bitmapInfo: alpha.rawValue | order.rawValue))
        context.setFillColor(red: 0.6, green: 0.4, blue: 0.2, alpha: 0.5)
        context.fill(CGRect(x: 0, y: 0, width: 128, height: 96))
        return try #require(context.makeImage())
    }

    @Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil))
    func colorSpaceDescribesUploadedBytes() throws {
        let p3 = CGColorSpace.displayP3, srgb = CGColorSpace.sRGB
        for (input, bgra, expected) in [(p3, true, p3), (srgb, true, srgb), (p3, false, srgb),
                                        (CGColorSpace.linearSRGB, true, srgb)] {
            let image = try sampleImage(space: input, bgra: bgra)
            let upload = try #require(Renderer.shared.uploadTexture(from: image))
            #expect(upload.colorSpace.name == expected)
        }
    }

    private func pipeline(for file: String) throws -> MTLRenderPipelineState {
        let folder = Paths.builtInEffects
        let source = try String(contentsOf: folder.appendingPathComponent(file), encoding: .utf8)
        let prelude = try String(contentsOf: folder.appendingPathComponent("prelude.metal"), encoding: .utf8)
        let result = EffectLibrary.shared.compile(source: source, fileName: file, prelude: prelude)
        return try #require(result.pipeline)
    }

    @Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil))
    func glintRendersWithoutATexture() throws {
        let glint = try pipeline(for: "glint.metal")
        let renderer = try #require(OffscreenRenderer(width: 160, height: 120))
        var u = ExitUniforms()
        u.size = SIMD2(160, 120)
        u.win = SIMD4(16, 12, 128, 96)
        u.event = Int32(WindowEvent.open.rawValue)
        u.progress = 0.4
        let frame = try #require(renderer.renderBytes(glint, uniforms: u, texture: nil))
        #expect(frame.contains { $0 > 0 })
    }

    @Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil))
    func transparentShardsOverlapAndFollowTheSamePathAtEverySpeed() throws {
        let shatter = try pipeline(for: "shatter.metal")
        let image = try sampleImage(space: CGColorSpace.sRGB)
        let texture = try #require(Renderer.shared.makeTexture(from: image))
        let renderer = try #require(OffscreenRenderer(width: 240, height: 240))
        var u = ExitUniforms()
        u.size = SIMD2(240, 240)
        u.win = SIMD4(56, 72, 128, 96)
        u.cursor = SIMD2(120, 120)
        u.scale = 1
        u.seed = 0.37
        u.progress = 0.35
        func frame(speed: Float) throws -> [UInt8] {
            u.duration = 1.05 / speed
            u.time = u.duration * u.progress
            return try #require(renderer.renderBytes(shatter, uniforms: u, texture: texture))
        }
        let reference = try frame(speed: 1)
        // The source alpha is 0.5. Only a composite can exceed it.
        #expect(stride(from: 3, to: reference.count, by: 4).contains { reference[$0] > 130 })
        let slow = try frame(speed: 0.5), fast = try frame(speed: 2)
        #expect(slow.elementsEqual(reference))
        #expect(fast.elementsEqual(reference))
    }
}
