import AppKit
import Metal
import Testing
@testable import Folio

@MainActor
struct StudioTests {
    @Test func navigationListsEachPageOnce() {
        #expect(SettingsTab.primary == [.overview, .effects, .journal])
        #expect(SettingsTab.primary + SettingsTab.preferences == SettingsTab.allCases)
        #expect(SettingsNavigation().tab == .overview)
    }

    @Test func artworkCanUseTheDirectTextureUploadPath() throws {
        for style in StylePreset.allCases {
            let image = try #require(StudioArtwork.window(for: style))
            #expect(image.alphaInfo == .premultipliedFirst)
            #expect(image.byteOrderInfo == .order32Little)
            #expect(image.bitsPerPixel == 32)
            #expect(image.colorSpace?.name == CGColorSpace.sRGB)
        }
    }

    @Test func staticPreviewCacheTracksShaderAndGeometry() {
        let effect = Effect(id: "demo", url: URL(fileURLWithPath: "/demo.metal"), origin: .user,
                            meta: EffectMeta(name: "Demo"), modified: .distantPast)
        var u = ExitUniforms()
        u.size = SIMD2(260, 124)
        u.win = SIMD4(60, 18, 140, 88)
        let key = ThumbnailView.stillCacheKey(effect, uniforms: u)
        #expect(key == ThumbnailView.stillCacheKey(effect, uniforms: u))
        effect.revision += 1
        #expect(key != ThumbnailView.stillCacheKey(effect, uniforms: u))
        effect.revision -= 1
        effect.sourceHash = "replacement"
        #expect(key != ThumbnailView.stillCacheKey(effect, uniforms: u))
        effect.sourceHash = nil
        u.size *= 2
        #expect(key != ThumbnailView.stillCacheKey(effect, uniforms: u))
        u.size /= 2
        u.win.x += 1
        #expect(key != ThumbnailView.stillCacheKey(effect, uniforms: u))
    }

    // Emulate occlusion without ever bringing a test window on screen.
    private final class Window: NSWindow {
        var occluded = false
        override var occlusionState: NSWindow.OcclusionState { occluded ? [] : [.visible] }
    }

    @Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil))
    func liveLayerOnlyExistsDuringVisiblePlayback() async throws {
        _ = NSApplication.shared
        let url = Paths.builtInEffects.appendingPathComponent("glint.metal")
        let src = try String(contentsOf: url, encoding: .utf8)
        let pre = try String(contentsOf: Paths.builtInEffects.appendingPathComponent("prelude.metal"), encoding: .utf8)
        let result = EffectLibrary.shared.compile(source: src, fileName: "glint.metal", prelude: pre)
        let e = Effect(id: "glint", url: url, origin: .builtIn, meta: EffectMeta.parse(source: src, fallbackName: "Glint"),
                       modified: .distantPast)
        let pipeline = try #require(result.pipeline)
        e.pipeline = pipeline
        let rect = NSRect(x: 0, y: 0, width: 220, height: 124)
        let window = Window(contentRect: rect, styleMask: [.borderless], backing: .buffered, defer: false)
        let thumb = ThumbnailView(frame: rect)
        window.contentView = thumb
        thumb.layoutSubtreeIfNeeded()
        func set(_ animate: Bool) {
            thumb.configure(effect: e, replay: 0, width: 0.62, centerX: 0.5, transparent: false,
                            animate: animate, speed: 1)
        }
        func live() -> Bool {
            thumb.layer?.sublayers?.contains { $0 is CAMetalLayer } == true
        }
        set(false)
        // Wait for the first asynchronous still. Leaving the live preview
        // should restore the exact same cached frame immediately.
        for _ in 0..<200 {
            if thumb.layer?.sublayers?.last?.contents != nil { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(!live())
        let still = try #require(thumb.layer?.sublayers?.last?.contents)
        set(true)
        #expect(live())
        set(false)
        #expect(!live())
        let restored = try #require(thumb.layer?.sublayers?.last?.contents)
        #expect((restored as AnyObject) === (still as AnyObject))
        set(true)
        #expect(live())
        window.occluded = true
        NotificationCenter.default.post(name: NSWindow.didChangeOcclusionStateNotification, object: window)
        #expect(!live())
        window.occluded = false
        NotificationCenter.default.post(name: NSWindow.didChangeOcclusionStateNotification, object: window)
        #expect(live())
        window.contentView = nil
        #expect(!live())
    }
}
