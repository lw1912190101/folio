import CoreGraphics
import Testing
@testable import Folio

struct CloseFallbackTests {
    @Test func largeDrawableCannotStarveForegroundClose() throws {
        let size = CGSize(width: 2440, height: 1340)
        let screen = OverlayLayout.Display(frame: CGRect(x: 0, y: 0, width: 2560, height: 1440), scale: 2, fps: 120)
        let layout = try #require(OverlayLayout(window: CGRect(origin: CGPoint(x: 60, y: 50), size: size),
                                                padding: 16, displays: [screen]))
        let buffers = RenderSizing.bytes(pixels: layout.surfacePixels, scale: 1)
        for policy in [PerformanceBudget.resolve(.balanced), .resolve(.economy),
                       .resolve(.balanced, pressure: .critical)] {
            let pool = ResourceBudget(budget: policy)
            pool.report(.render, bytes: buffers)
            #expect(pool.available(.capture) == 0)
            #expect(pool.available(.placeholder) == 0)
            var releases = 0
            let background = pool.placeholderAllowance(foregroundExit: false) { releases += 1 }
            #expect(background == 0)
            #expect(releases == 0)
            let small = pool.placeholderAllowance(foregroundExit: true) { releases += 1 }
            let card = try #require(CaptureAllocation.placeholder(size: size, scale: 2, available: small, background: false))
            #expect(card.bytes > 0 && card.bytes <= small)
            #expect(small == (policy.pressured ? ResourceBudget.mib / 2 : ResourceBudget.mib))
            #expect(releases == 1)
            let recovered = pool.placeholderAllowance(foregroundExit: true) {
                releases += 1
                pool.report(.render, bytes: 0)
            }
            #expect(recovered == pool.available(.placeholder))
            #expect(recovered > small)
            _ = pool.placeholderAllowance(foregroundExit: true) { releases += 1 }
            #expect(releases == 2)
        }
    }
}
