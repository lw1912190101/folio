import AppKit
import Testing
@testable import Folio

struct CoreTests {
    @Test func numericVersionsAndSuffixes() {
        #expect(AppVersion.compare("v1.10.0-beta.1", "1.9.3") == .orderedDescending)
        #expect(AppVersion.compare("1.2+5", "1.2.0") == .orderedSame)
        #expect(AppVersion.compare("1.2", "1.2.1") == .orderedAscending)
    }

    @Test func metadataClampsDurationsAndIgnoresCommentedSamples() {
        let source = """
        // @duration 12
        // @padding screen
        // @events open, invalid
        // sampleWindow(tex, u, p)
        float4 effect() { return float4(0.0); }
        """
        let meta = EffectMeta.parse(source: source, fallbackName: "test")
        #expect(meta.name == "test")
        #expect(meta.duration == 6)
        #expect(meta.padding == nil)
        #expect(meta.events == [.open])
        #expect(!meta.samplesTexture)
        #expect(EffectMeta.parse(source: source + "\ntex.read(xy);", fallbackName: "test").samplesTexture)
    }

    @Test @MainActor func framesRoundTripOnBothSidesOfPrimaryScreen() {
        for x in [-1500, 0, 1200] {
            for y in [-600, 0, 1400] {
                let rect = CGRect(x: x, y: y, width: 800, height: 570)
                let converted = ScreenGeometry.toAppKit(rect)
                #expect(ScreenGeometry.toGlobal(converted) == rect)
                #expect(converted.maxY == ScreenGeometry.primaryHeight - rect.minY)
            }
        }
    }
}
