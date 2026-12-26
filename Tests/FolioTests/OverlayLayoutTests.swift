import CoreGraphics
import Foundation
import Metal
import Testing
@testable import Folio

struct OverlayLayoutTests {
    private let left = OverlayLayout.Display(frame: CGRect(x: -100, y: 0, width: 100, height: 96), scale: 1, fps: 60)
    private let right = OverlayLayout.Display(frame: CGRect(x: 0, y: 0, width: 100, height: 120), scale: 2, fps: 120)

    @Test func mixedDensityDisplaysUseOneClockAndCanvas() throws {
        let window = CGRect(x: -20, y: 30, width: 70, height: 80)
        let layout = try #require(OverlayLayout(window: window, padding: 5, displays: [left, right]))
        #expect(layout.canvas == CGRect(x: -25, y: 25, width: 80, height: 90))
        #expect(layout.scale == 2)
        #expect(layout.fps == 60)
        // Most of the window is on the right display, so it drives the shared clock.
        #expect(layout.tiles.map(\.displayIndex) == [1, 0])
        #expect(layout.tiles.first?.origin == SIMD2<Float>(50, 0))
        #expect(layout.tiles.first?.pixelScale == 1)
        #expect(layout.tiles.last?.origin == SIMD2<Float>(0, 38))
        #expect(layout.tiles.last?.pixelScale == 2)
    }

    @Test func noDuplicatedOrUnrelatedPanels() throws {
        let window = CGRect(x: 0, y: 0, width: 40, height: 80)
        let layout = try #require(OverlayLayout(window: window, padding: nil, displays: [left, right, right]))
        #expect(layout.tiles.count == 1)
        #expect(layout.canvas == right.frame)
        #expect(layout.fps == 120)
        #expect(OverlayLayout(window: window, padding: 150, displays: [left]) == nil)
    }

    @Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil))
    func renderedTilesMatchOneContinuousCanvas() throws {
        let window = CGRect(x: 0, y: 0, width: 128, height: 96)
        let displays = [0, 64].map { x in
            OverlayLayout.Display(frame: CGRect(x: x, y: 0, width: 64, height: 96), scale: 1, fps: 60)
        }
        let layout = try #require(OverlayLayout(window: window, padding: 0, displays: displays))
        let prelude = try String(contentsOf: Paths.builtInEffects.appendingPathComponent("prelude.metal"), encoding: .utf8)
        let source = """
        float4 effect(float2 p, constant Exit& u, texture2d<float> tex) {
            return float4(p / u.size, u.seed, 1);
        }
        """
        let result = EffectLibrary.shared.compile(source: source, fileName: "canvas.metal", prelude: prelude)
        let pipeline = try #require(result.pipeline)
        let full = try #require(OffscreenRenderer(width: 128, height: 96))
        let half = try #require(OffscreenRenderer(width: 64, height: 96))
        var u = ExitUniforms()
        u.size = SIMD2(128, 96)
        u.seed = 0.37
        let reference = try #require(full.renderBytes(pipeline, uniforms: u, texture: nil))
        for tile in layout.tiles {
            u.tileOrigin = tile.origin
            u.tileScale = tile.pixelScale
            let bytes = try #require(half.renderBytes(pipeline, uniforms: u, texture: nil))
            let offset = Int(tile.frame.minX) * 4
            let expected = (0..<96).flatMap { y in
                let start = y * 128 * 4 + offset
                return reference[start..<(start + 64 * 4)]
            }
            #expect(bytes.elementsEqual(expected))
        }
    }
}
