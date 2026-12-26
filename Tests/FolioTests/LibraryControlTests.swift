import AppKit
import Metal
import QuartzCore
import Testing
@testable import Folio

@MainActor struct LibraryControlTests {
    private func effect(_ id: String, events: Set<WindowEvent>, origin: EffectOrigin = .builtIn) -> Effect {
        var meta = EffectMeta(name: "Paper Crane")
        meta.nameZh = "纸鹤"
        meta.author = "Folio"
        meta.descriptionZh = "彩纸飞舞"
        meta.events = events
        return Effect(id: id, url: URL(fileURLWithPath: "/\(id).metal"), origin: origin,
                      meta: meta, modified: .distantPast)
    }

    @Test func searchCombinesBilingualMetadataAndFiltersWithoutCompilation() {
        let item = effect("origami-fold", events: [.open, .close])
        #expect(LibraryQuery("  CRANE  彩纸 folio ").matches(item))
        #expect(LibraryQuery("oriGami 纸鹤").matches(item))
        #expect(!LibraryQuery("Crane Sunset").matches(item))
        #expect(!LibraryQuery("", filter: .favorites).matches(item))
        #expect(LibraryQuery("纸", filter: .favorites, favorites: [item.id]).matches(item))
        #expect(LibraryQuery("", filter: .open).matches(item))
        #expect(LibraryQuery("", filter: .exit).matches(item))
        #expect(!LibraryQuery("", filter: .custom).matches(item))
        #expect(LibraryQuery("", filter: .custom).matches(effect("custom", events: [.open], origin: .user)))
        #expect(item.compileSequence == 0)
    }

    @Test func featuredPrintsLeadTheGalleryWithoutDuplicatesOrLostCustomEffects() {
        let curated = ["confetti", "origami-fold", "pixel-dissolve", "venetian",
                       "sparkle", "bloom", "gilded-edge", "fireflies"]
        let order = curated.reversed() + ["melt", "burn", "glitch", "dust", "glint", "morning-dew"]
        let items = order.map { effect($0, events: [.close]) }
        let custom = effect("handmade", events: [.open], origin: .user)
        let gallery = LibraryQuery("").gallery(items + [custom])
        #expect(gallery.first === custom)
        #expect(gallery.dropFirst().prefix(8).map(\.id) == curated)
        #expect(Set(gallery.map(\.id)) == Set(order + ["handmade"]))
        #expect(gallery.count == items.count + 1)
    }

    @Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil))
    func overviewCraneSharesTheThumbnailBudget() throws {
        let budget = try #require(ThumbnailBudget(bytes: 8 * ResourceBudget.mib))
        let sheet = try #require(StudioArtwork.coverSheet(maxSize: Int(1440 * budget.artworkScale)))
        var cost = sheet.height * sheet.bytesPerRow
        for style in StylePreset.allCases {
            let scale = budget.demoScale(for: style)
            let image = try #require(StudioArtwork.window(for: style, scale: scale,
                                                         sheet: scale == budget.artworkScale ? sheet : nil))
            let texture = try #require(Renderer.shared.makeTexture(from: image))
            cost += image.bytesPerRow * image.height + texture.allocatedSize
            if style == .tactile { #expect(image.width == 720) }
        }
        #expect(cost <= budget.limit)
    }

    @Test func libraryChoosesOnlyCompatibleDefaultEvents() {
        let all = LibraryQuery("")
        #expect(all.target(for: [.close, .quit, .minimize], preferred: .minimize) == .minimize)
        #expect(all.target(for: [.close, .quit], preferred: .open) == .close)
        #expect(all.target(for: [.open], preferred: .close) == .open)
        #expect(all.target(for: [], preferred: .close) == nil)
        let opening = LibraryQuery("", filter: .open)
        #expect(opening.target(for: [.open, .quit], preferred: .quit) == .open)
        let exit = LibraryQuery("", filter: .exit)
        #expect(exit.target(for: [.open, .quit], preferred: .open) == .quit)
    }

    private final class PreviewWindow: NSWindow {
        override var occlusionState: NSWindow.OcclusionState { [.visible] }
    }

    /// Never order the synthetic window on screen. Exercise the same transitions
    /// as the overview slider, including scrubbing faster than Metal can respond.
    @Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil))
    func scrubbingReusesOneLayerAndNeverStartsTheLoopClock() throws {
        _ = NSApplication.shared
        let folder = Paths.builtInEffects
        let source = try String(contentsOf: folder.appendingPathComponent("glint.metal"), encoding: .utf8)
        let prelude = try String(contentsOf: folder.appendingPathComponent("prelude.metal"), encoding: .utf8)
        let compiled = EffectLibrary.shared.compile(source: source, fileName: "glint.metal", prelude: prelude)
        let item = effect("glint", events: [.open])
        let pipeline = try #require(compiled.pipeline)
        item.pipeline = pipeline
        let size = CGRect(x: 0, y: 0, width: 300, height: 160)
        let window = PreviewWindow(contentRect: size, styleMask: .borderless, backing: .buffered, defer: false)
        let view = ThumbnailView(frame: size)
        window.contentView = view
        defer { window.contentView = nil }
        func set(_ progress: Double?) {
            view.configure(effect: item, replay: 0, width: 0.6, centerX: 0.5, transparent: true,
                           animate: true, speed: 1, params: .zero, event: .open, progress: progress)
        }
        set(0)
        let layer = try #require(view.layer?.sublayers?.last as? CAMetalLayer)
        for i in 1...100 { set(Double(i) / 100) }
        #expect(!view.clockRunning)
        #expect(view.layer?.sublayers?.last === layer)
        set(nil)
        #expect(view.clockRunning)
        set(0.5)
        #expect(!view.clockRunning)
        view.detach()
        #expect(view.layer?.sublayers?.contains(where: { $0 is CAMetalLayer }) == false)
    }

    @Test func exactFinalFrameAndLightweightModeDoNotAliasPosterFrames() {
        let item = effect("origami-fold", events: [.close])
        #expect(PreviewPosition.clamped(.nan) == 0)
        #expect(PreviewPosition.clamped(-0.5) == 0)
        #expect(PreviewPosition.clamped(1.5) == 1)
        #expect(PreviewPosition.advanced(from: 0.25, elapsed: 0.5, duration: 2) == 0.5)
        #expect(PreviewPosition.advanced(from: 0.75, elapsed: 0.5, duration: 1) == 1)
        var uniforms = ExitUniforms()
        uniforms.progress = 0.45
        let poster = ThumbnailView.stillCacheKey(item, uniforms: uniforms)
        uniforms.progress = 1
        let end = ThumbnailView.stillCacheKey(item, uniforms: uniforms)
        #expect(poster != end)
        uniforms.useLightweightExit(for: item)
        #expect(end != ThumbnailView.stillCacheKey(item, uniforms: uniforms))
    }
}
