import AppKit
import Metal
import Testing
@testable import Folio

@MainActor
struct PreviewDemandTests {
    private func isolatedLibrary(_ body: (EffectLibrary, Settings) async throws -> Void) async throws {
        let id = UUID().uuidString
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(id)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let defaults = try #require(UserDefaults(suiteName: id))
        defer { defaults.removePersistentDomain(forName: id) }
        let settings = Settings(defaults: defaults)
        settings.enabled = false
        let library = EffectLibrary(userDirectory: directory)
        library.loadForStartup(full: false, settings: settings)
        try await body(library, settings)
    }

    @Test func incompatibleFixedSelectionDoesNotKeepAnUnusedPipeline() {
        let demand = EffectDemand(enabled: true, assignments: [.close: .effect("custom")],
                                  overrides: ["app": AppRule(quit: .effect("custom"))], shuffleExcluded: [])
        #expect(demand.priority(id: "custom", events: [.open]) == .deferred)
        #expect(demand.priority(id: "custom", events: [.quit]) == .fixed)
        #expect(demand.priority(id: "custom", events: [.close]) == .fixed)
    }

    @Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil))
    func browsingChoicesOnlyReadsMetadata() async throws {
        try await isolatedLibrary { library, settings in
            let opening = try #require(library.effect(id: "glint"))
            #expect(!library.selectableEffects(for: .open).isEmpty)
            #expect(library.readyEffects(for: .open).isEmpty)
            #expect(library.shuffleCandidates(for: .open, excluding: []).isEmpty)
            func preview(_ assignment: Assignment, _ event: WindowEvent) -> AssignmentPreview {
                AssignmentPreview(assignment, for: event, settings: settings, library: library)
            }
            #expect(preview(.effect(opening.id), .open).canPlay)
            #expect(!preview(.effect(opening.id), .close).canPlay)
            settings.shuffleExcluded = Set(library.effects.map(\.id)).subtracting([opening.id])
            #expect(preview(.random, .open).shuffle.map(\.id) == [opening.id])
            #expect(!preview(.random, .close).canPlay)
            opening.stoppedByGuard = true
            #expect(!preview(.random, .open).canPlay)
            opening.stoppedByGuard = false
            opening.error = "Invalid"
            #expect(!preview(.effect(opening.id), .open).canPlay)
            #expect(library.effects.allSatisfy { $0.compileSequence == 0 })
        }
    }

    @Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil))
    func previewsShareCompilationAndOnlyReleaseAfterLastConsumer() async throws {
        try await isolatedLibrary { library, settings in
            let effect = try #require(library.effect(id: "bookfall"))
            let card = NSObject(), popover = NSObject()
            effect.display(in: card)
            effect.display(in: popover)
            #expect(effect.compileSequence == 1)
            #expect(library.effects.filter { $0.compileSequence != 0 }.count == 1)
            let ready = await withCheckedContinuation { continuation in
                library.whenReady(effect) { continuation.resume(returning: $0) }
            }
            try #require(ready)
            func trim() {
                library.trimUnusedPipelines(demand: EffectDemand(settings: settings), protected: [],
                                            now: ProcessInfo.processInfo.systemUptime + 10)
            }
            effect.hide(from: card)
            trim()
            #expect(effect.isReady)
            library.beginBenchmark()
            effect.hide(from: popover)
            trim()
            #expect(effect.isReady)
            library.endBenchmark()
            trim()
            #expect(!effect.isReady)
            #expect(effect.isSelectable)
            effect.display(in: popover)
            #expect(effect.compileSequence == 2)
            let again = await withCheckedContinuation { continuation in
                library.whenReady(effect) { continuation.resume(returning: $0) }
            }
            #expect(again)
            effect.hide(from: popover)
        }
    }

    /// Exercise AppKit clipping on a never-ordered test window, independent
    /// of SwiftUI's additional lazy-grid viewport check.
    private final class Window: NSWindow {
        override var occlusionState: NSWindow.OcclusionState { [.visible] }
    }

    @Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil))
    func offscreenRowsDoNotCompileAndReleaseAfterScrollingAway() async throws {
        try await isolatedLibrary { library, settings in
            _ = NSApplication.shared
            let rect = NSRect(x: 0, y: 0, width: 220, height: 124)
            let window = Window(contentRect: rect, styleMask: [.borderless], backing: .buffered, defer: false)
            defer { window.contentView = nil }
            let scroll = NSScrollView(frame: rect)
            let document = NSView(frame: NSRect(x: 0, y: 0, width: 220, height: 600))
            let card = ThumbnailView(frame: rect.offsetBy(dx: 0, dy: 250))
            scroll.documentView = document
            window.contentView = scroll
            document.addSubview(card)
            scroll.layoutSubtreeIfNeeded()
            scroll.contentView.scroll(to: .zero)
            let effect = try #require(library.effect(id: "bookfall"))
            card.configure(effect: effect, replay: 0, width: 0.62, centerX: 0.5, transparent: false,
                           animate: false, speed: 1, params: .zero)
            #expect(!card.inViewport)
            #expect(effect.compileSequence == 0)
            scroll.contentView.scroll(to: NSPoint(x: 0, y: 250))
            #expect(card.inViewport)
            #expect(effect.compileSequence == 1)
            let ready = await withCheckedContinuation { continuation in
                library.whenReady(effect) { continuation.resume(returning: $0) }
            }
            try #require(ready)
            let demand = EffectDemand(settings: settings)
            let now = ProcessInfo.processInfo.systemUptime + 10
            library.trimUnusedPipelines(demand: demand, protected: [], now: now)
            #expect(effect.isReady)
            scroll.contentView.scroll(to: .zero)
            library.trimUnusedPipelines(demand: demand, protected: [], now: now)
            #expect(!effect.isReady)
        }
    }

    @Test func stillsStayWithinBudgetAndEvictOldestUnusedImage() {
        let cache = ThumbnailCache<String, Int>()
        cache.insert(1, for: "a", cost: 4, limit: 10)
        cache.insert(2, for: "b", cost: 6, limit: 10)
        #expect(cache.value(for: "a") == 1)
        cache.insert(3, for: "c", cost: 5, limit: 10)
        #expect(cache.value(for: "b") == nil)
        #expect(cache.bytes == 9)
        cache.insert(4, for: "c", cost: 2, limit: 10)
        #expect(cache.bytes == 6)
        cache.insert(5, for: "large", cost: 11, limit: 10)
        #expect(cache.value(for: "large") == nil)
        cache.trim(to: 2)
        #expect(cache.value(for: "c") == 4)
        #expect(cache.bytes == 2)
        cache.trim(to: -1)
        #expect(cache.bytes == 0)
    }

    @Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil))
    func allDemoFamiliesFitEachCacheTier() throws {
        for mb in [1, 4, 10] {
            let budget = try #require(ThumbnailBudget(bytes: mb * ResourceBudget.mib))
            let sheet = try #require(StudioArtwork.coverSheet(maxSize: Int(1440 * budget.artworkScale)))
            var cost = sheet.bytesPerRow * sheet.height
            for style in StylePreset.allCases {
                let image = try #require(StudioArtwork.window(for: style, scale: budget.artworkScale, sheet: sheet))
                let texture = try #require(Renderer.shared.makeTexture(from: image))
                cost += image.bytesPerRow * image.height + texture.allocatedSize
            }
            #expect(cost < budget.limit)
        }
    }

    @Test func previewResolutionScalesWithAvailableMemory() throws {
        #expect(ThumbnailBudget(bytes: 0) == nil)
        let small = try #require(ThumbnailBudget(bytes: ResourceBudget.mib))
        let normal = try #require(ThumbnailBudget(bytes: 10 * ResourceBudget.mib))
        #expect(small.artworkScale < normal.artworkScale)
        let art = try #require(StudioArtwork.window(for: .vivid, scale: small.artworkScale))
        #expect(art.width == Int((720 * small.artworkScale).rounded()))
        #expect(art.height == Int((460 * small.artworkScale).rounded()))
        let frame = CGSize(width: 240, height: 130)
        let reduced = small.size(for: frame, scale: 2, animated: false)
        #expect(reduced.width * reduced.height * 48 <= CGFloat(small.limit))
        #expect(normal.size(for: frame, scale: 2, animated: false) == CGSize(width: 480, height: 260))
        #expect(small.size(for: frame, scale: 2, animated: true).width > reduced.width)
    }
}
