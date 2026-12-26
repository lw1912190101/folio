import AppKit
import Combine
import Foundation
import Metal
import MetalKit
import QuartzCore
import Testing
@testable import Folio

struct FrameSchedulingTests {
    @MainActor @Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil))
    func pausedMetalViewAppliesSizesBeforeOffscreenAcquisition() async throws {
        // No window, display link or MTKView.draw() to flush a deferred size.
        let view = MTKView(frame: .zero, device: Renderer.shared.device)
        view.isPaused = true
        view.enableSetNeedsDisplay = false
        view.autoResizeDrawable = false
        let layer = try #require(view.layer as? CAMetalLayer)
        layer.presentsWithTransaction = true
        let queue = OperationQueue()
        let tiny = CGSize(width: 4, height: 4)
        let large = CGSize(width: 512, height: 336)
        for size in [tiny, large, CGSize(width: 160, height: 96), tiny, large, large] {
            view.frame = CGRect(origin: .zero, size: size)
            // Simulate a stale backing layer even when the view reports the target size.
            if view.drawableSize == size { layer.drawableSize = tiny }
            view.setOverlayDrawableSize(size)
            if size == tiny { view.releaseDrawables() }
            #expect(view.drawableSize == size)
            #expect(layer.drawableSize == size)
            // The real prefetch worker accepts only exact texture dimensions.
            let slot = AuxiliaryDrawableSlot(layer: layer, size: size, queue: queue)
            await withCheckedContinuation { continuation in
                queue.addBarrierBlock { continuation.resume() }
            }
            #expect(slot.available)
        }
    }

    @MainActor @Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil))
    func hiddenIdlePoolCanBeReleasedAndRecreated() {
        _ = NSApplication.shared
        let controller = OverlayController()
        for _ in 0..<3 {
            controller.prewarm(count: 1)
            #expect(controller.idleCount == 1)
            controller.discardIdlePanels()
            #expect(controller.activeCount == 0)
            #expect(controller.idleCount == 0)
            #expect(controller.renderBytes == 0)
            controller.discardIdlePanels()
            #expect(controller.renderBytes == 0)
        }
    }

    @Test func fractionalMissesAccumulateAcrossRefreshRates() {
        for actual in [60, 80, 90, 120] {
            var cadence = SubmissionCadence(start: 1)
            var lost = 0
            for n in 1...actual {
                lost += cadence.submit(at: 1 + Double(n) / Double(actual), fps: 120)
            }
            #expect(lost == 120 - actual)
        }
        var jitter = SubmissionCadence(start: 1)
        var missed = 0
        for i in 1...120 {
            let drift = (i % 2 == 0 ? 0.001 : -0.001)
            missed += jitter.submit(at: 1 + Double(i) / 120 + drift, fps: 120)
        }
        #expect(missed == 0)
    }

    @Test func scheduledCallbackDoesNotOutliveItsReservation() {
        var completed = [Bool]()
        let first = FrameZeroHandoff(start: 2, stageTimeout: nil, stillHeld: { true },
                                     complete: { completed.append($0) })
        let next = FrameZeroHandoff(start: 2.1, stageTimeout: nil, stillHeld: { true },
                                    complete: { completed.append($0) })
        first.finish(false)
        #expect(!first.pending(at: 2.12))
        first.finish(true)
        #expect(next.canShow(at: 2.12))
        next.finish(true)
        #expect(completed == [false, true])
        let metrics = WindowRenderMetrics()
        metrics.recordSchedule(start: 3, at: 3.02)
        metrics.recordSchedule(start: 3, at: 3.03)
        #expect(abs((metrics.schedulingP95(at: 3.1) ?? 0) - 30) < 0.001)
        #expect(metrics.schedulingP95(at: 8) == nil)
    }

    @Test func displayIntervalsCountActualPresentationsAndSkipDiscardedDrawables() {
        let metrics = WindowRenderMetrics()
        let tracker = FirstWindowPresentation(observed: 1, effectID: "confetti", metrics: metrics)
        var first = 0, sampled = 0, completed = 0
        let token = metrics.events.sink { event in
            switch event {
            case .first(let id, _, _): if id == "confetti" { first += 1 }
            case .presented(_, _, _, let count): sampled += count
            case .frame(_, _, _, _, let success): if success { completed += 1 }
            }
        }
        for i in 0...7 {
            let t = 1.01 + Double(i) / 90
            tracker.finish(submitted: t, presented: t + 0.01)
            tracker.finish(submitted: t, presented: 0)
        }
        let small = WindowRenderMetrics.Workload(effect: "confetti", windowPixels: 1_000_000,
            surfacePixels: 3_000_000, fps: 60, concurrent: 2, reduced: true)
        metrics.record(gpuMS: 3, missed: 0, targetFPS: 60, workload: small, at: 1.3)
        let report = metrics.snapshot(at: 1.4)
        #expect(first == 1 && sampled == 7 && completed == 1)
        #expect(report.presentationSamples == 7)
        #expect(abs((report.actualFPS ?? 0) - 90) < 0.001)
        #expect(report.reducedCount == 1)
        tracker.finish(submitted: 1.09, presented: 1.11)
        tracker.end()
        tracker.end()
        tracker.finish(submitted: 1.12, presented: 1.13)
        #expect(metrics.snapshot(at: 1.4).presentationSamples == 8)
        #expect(metrics.snapshot(at: 6).actualFPS == nil)
        token.cancel()
    }

    @MainActor
    @Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil))
    func asynchronousTilesAreAdmittedTogetherOrRejected() async throws {
        let root = Paths.builtInEffects
        let url = root.appendingPathComponent("glint.metal")
        let source = try String(contentsOf: url, encoding: .utf8)
        let prelude = try String(contentsOf: root.appendingPathComponent("prelude.metal"), encoding: .utf8)
        let result = EffectLibrary.shared.compile(source: source, fileName: url.lastPathComponent, prelude: prelude)
        let pipeline = try #require(result.pipeline)
        let effect = Effect(id: "glint", url: url, origin: .builtIn,
                            meta: EffectMeta.parse(source: source, fallbackName: "glint"), modified: Date())
        // Independent offscreen layers. No window, presentation or input event.
        func tile(origin: Float, mismatched: Bool = false) -> InitialTile {
            let layer = CAMetalLayer()
            layer.device = Renderer.shared.device
            layer.pixelFormat = .bgra8Unorm
            layer.drawableSize = CGSize(width: 64, height: 64)
            var u = ExitUniforms()
            u.size = SIMD2(128, 64)
            u.win = SIMD4(0, 0, 128, 64)
            u.tileOrigin.x = origin
            u.hasSnapshot = 0
            return InitialTile(layer: layer, size: mismatched ? .zero : layer.drawableSize, uniforms: u)
        }
        func scheduled(_ tiles: [InitialTile], cancelled: Bool = false, held: Bool = true) async -> Int {
            let handoff = FrameZeroHandoff(start: CACurrentMediaTime(), stageTimeout: nil,
                                          stillHeld: { held }, complete: { _ in })
            if cancelled { handoff.finish(false) }
            return await withCheckedContinuation { continuation in
                Renderer.shared.scheduleInitial(tiles, pipeline: pipeline, texture: nil, monitor: effect.monitor,
                                                handoff: handoff) { drawables in
                    continuation.resume(returning: drawables?.count ?? 0)
                }
            }
        }
        let ok = await scheduled([tile(origin: 0), tile(origin: 64)])
        let partial = await scheduled([tile(origin: 0), tile(origin: 64, mismatched: true)])
        let cancelled = await scheduled([tile(origin: 0)], cancelled: true)
        #expect(ok == 2)
        #expect(partial == 0)
        #expect(cancelled == 0)

        // One stale secondary display must never be presented separately.
        let stale = tile(origin: 64)
        stale.layer.drawableSize = CGSize(width: 4, height: 4)
        let repaired = await scheduled([tile(origin: 0), stale])
        #expect(repaired == 2)
        #expect(stale.layer.drawableSize == stale.size)
        let replaced = tile(origin: 64)
        let newSize = CGSize(width: 24, height: 16)
        replaced.layer.drawableSize = newSize
        let expired = await scheduled([tile(origin: 0), replaced], held: false)
        #expect(expired == 0)
        #expect(replaced.layer.drawableSize == newSize)

        // Cancel after admission but before the worker starts encoding.
        // Keeping the handoff alive must not keep its heavy inputs alive.
        let handoff = FrameZeroHandoff(start: CACurrentMediaTime(), stageTimeout: nil,
                                      stillHeld: { true }, complete: { _ in })
        weak var queued: InitialFrameResources?
        do {
            let frame = InitialFrameResources(tiles: [tile(origin: 0)], pipeline: pipeline,
                                              texture: Renderer.shared.transparentTexture, monitor: effect.monitor)
            queued = frame
            #expect(handoff.reserve(frame))
        }
        #expect(queued != nil)
        handoff.finish(false)
        #expect(queued == nil)
        #expect(handoff.tile(at: 0) == nil)
        #expect(handoff.takeResources() == nil)
    }

    @Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil))
    func auxiliaryScreenNeverWaitsForPrefetchAndRejectsStaleSize() throws {
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        queue.isSuspended = true
        let layer = CAMetalLayer()
        layer.device = Renderer.shared.device
        layer.pixelFormat = .bgra8Unorm
        layer.drawableSize = CGSize(width: 64, height: 64)
        weak var retired: AuxiliaryDrawableSlot?
        do {
            let old = AuxiliaryDrawableSlot(layer: layer, size: layer.drawableSize, queue: queue)
            retired = old
            #expect(!old.available)
            #expect(old.take() == nil)
            #expect(queue.operationCount == 1)
        }
        #expect(retired == nil)
        let mismatch = AuxiliaryDrawableSlot(layer: layer, size: .zero, queue: queue)
        let active = AuxiliaryDrawableSlot(layer: layer, size: layer.drawableSize, queue: queue)
        queue.isSuspended = false
        queue.waitUntilAllOperationsAreFinished()
        #expect(!mismatch.available)
        #expect(active.available)
        let first = try #require(active.take())
        #expect(first.texture.width == 64)
        queue.waitUntilAllOperationsAreFinished()
        #expect(active.available)
    }

    @Test func heterogeneousLoadsUseTheCostOfEachWindow() {
        let metrics = WindowRenderMetrics()
        func load(_ effect: String, fps: Int) -> WindowRenderMetrics.Workload {
            .init(effect: effect, windowPixels: 2_000_000, surfacePixels: 4_000_000, fps: fps, concurrent: 2)
        }
        let front = load("confetti", fps: 120)
        let light = load("sparkle", fps: 60)
        let heavy = load("dust", fps: 60)
        for _ in 0..<8 {
            metrics.record(gpuMS: 4, missed: 0, targetFPS: 120, workload: front, at: 1)
            metrics.record(gpuMS: 0.4, missed: 0, targetFPS: 60, workload: light, at: 1)
            metrics.record(gpuMS: 12, missed: 0, targetFPS: 60, workload: heavy, at: 1)
        }
        #expect(!metrics.predictsOverload([front, light], at: 2))
        #expect(metrics.predictsOverload([front, heavy], at: 2))
        #expect(!metrics.predictsOverload([front, heavy], at: 65))
        #expect(!PerformanceBudget.overloaded(metrics.snapshot(at: 2), fps: 120))
    }

    @Test func preserveFrontAndRestoreNativeResolution() {
        func scale(_ bytes: Int, front: Bool = false, predicted: Bool = false) -> CGFloat? {
            RenderSizing.scale(pixels: 1_000_000, available: bytes, foreground: front,
                               mode: .balanced, predicted: predicted, pressured: false)
        }
        #expect(scale(0, front: true, predicted: true) == 1)
        #expect(scale(12_000_000, predicted: true) == 0.75)
        #expect(scale(7_000_000) == 0.75)
        #expect(scale(4_000_000) == 0.5)
        #expect(scale(2_000_000) == nil)
        #expect(scale(12_000_000) == 1)
    }

    @Test func directDeformationsNeverRestartAtAStaticFrame() {
        for duration in [0.1, 0.45, 1.2] {
            let staged = ExitPlayback(duration: duration, lateTexture: false, observed: 5, now: 5.1)
            #expect(staged.phase(at: 0).progress == 0)
            #expect(staged.phase(at: 0).opacity == 1)
            let direct = ExitPlayback(duration: duration, lateTexture: true, observed: 5, now: 5.03)
            let start = direct.phase(at: 0)
            #expect(start.progress > 0 && start.progress <= 0.16)
            #expect(start.opacity > 0 && start.opacity < 0.4)
            #expect(abs(start.time - start.progress * Float(duration)) < 0.0001)
            #expect(direct.phase(at: 1.0 / 120).progress > start.progress)
            #expect(direct.phase(at: duration * 0.25).opacity == 1)
            #expect(direct.phase(at: duration * 0.95).progress < 1)
            #expect(direct.phase(at: duration).progress == 1)
            #expect(direct.phase(at: duration + 1).time == Float(duration))
        }
    }
}
