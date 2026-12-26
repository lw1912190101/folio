import CoreGraphics
import Foundation
import Testing
@testable import Folio

struct RenderFeedbackTests {
    @Test func expiredHandoffCannotOrderPanels() {
        var held = true
        var callbacks: [Bool] = []
        let handoff = FrameZeroHandoff(start: 1, stageTimeout: 0.1, stillHeld: { held },
                                       complete: { callbacks.append($0) })
        #expect(handoff.canShow(at: 1.02))
        held = false
        #expect(!handoff.canShow(at: 1.04))
        held = true
        #expect(!handoff.canShow(at: 1.11))
        handoff.finish(false)
        handoff.finish(true)
        #expect(!handoff.canShow(at: 1.06))
        #expect(callbacks == [false])
    }

    @Test func eighthFrameTriggersFastAnimationAssessment() {
        var notifications = 0
        let metrics = WindowRenderMetrics { notifications += 1 }
        for i in 1...7 { metrics.record(gpuMS: 19, missed: 0, targetFPS: 60, at: Double(i) / 60) }
        #expect(notifications == 0)
        metrics.record(gpuMS: 19, missed: 0, targetFPS: 60, at: 8.0 / 60)
        #expect(notifications == 1)
        #expect(PerformanceBudget.overloaded(metrics.snapshot(at: 0.15), fps: 60))
        for i in 9...18 { metrics.record(gpuMS: 19, missed: 0, targetFPS: 60, at: Double(i) / 60) }
        #expect(notifications == 1)
        metrics.record(gpuMS: 19, missed: 0, targetFPS: 60, at: 0.55)
        #expect(notifications == 2)
        for i in 1...7 { metrics.record(gpuMS: 19, missed: 0, targetFPS: 60, at: 10 + Double(i) / 60) }
        #expect(notifications == 2)
        metrics.record(gpuMS: 19, missed: 0, targetFPS: 60, at: 10 + 8.0 / 60)
        #expect(notifications == 3)
    }

    @Test func firstValidPresentationWinsOncePerPlayback() throws {
        let metrics = WindowRenderMetrics()
        let first = FirstWindowPresentation(observed: 1.0, metrics: metrics)
        first.finish(submitted: 1.05, presented: 0)
        first.finish(submitted: 1.05, presented: .nan)
        #expect(metrics.snapshot(at: 1.1).presentationMS == nil)
        first.finish(submitted: 1.05, presented: 1.06)
        first.finish(submitted: 1.05, presented: 1.25)
        let second = FirstWindowPresentation(observed: nil, metrics: metrics)
        second.finish(submitted: 1.12, presented: 1.14)
        let snapshot = metrics.snapshot(at: 1.3)
        let mean = try #require(snapshot.presentationMS)
        let p95 = try #require(snapshot.presentationP95MS)
        let handoff = try #require(snapshot.handoffMS)
        #expect(abs(mean - 15) < 0.0001)
        #expect(abs(p95 - 20) < 0.0001)
        #expect(abs(handoff - 60) < 0.0001)
        #expect(snapshot.handoffP95MS == handoff)
        #expect(snapshot.frameCount == 0)
        #expect(metrics.snapshot(at: 5.5).handoffMS == nil)
    }

    @Test func minuteHistoryOmitsIdleSecondsAndReusesSlots() throws {
        let metrics = WindowRenderMetrics()
        metrics.record(gpuMS: 2, missed: 1, at: 1.1)
        metrics.record(gpuMS: 4, missed: 0, at: 1.2)
        metrics.record(gpuMS: 20, missed: 0, completed: false, at: 1.3)
        metrics.record(gpuMS: 5, missed: 0, at: 58)
        let history = metrics.history(at: 60)
        #expect(history.map(\.ageSeconds) == [59, 2])
        let old = try #require(history.first)
        #expect(old.frameCount == 2)
        #expect(old.gpuMS == 3)
        #expect(old.droppedPercent == 50)
        metrics.record(gpuMS: 8, missed: 0, at: 61.1)
        let recycled = metrics.history(at: 61.2)
        #expect(recycled.map(\.ageSeconds) == [3, 0])
        #expect(recycled.last?.gpuMS == 8)
        #expect(metrics.history(at: 122).isEmpty)
    }

    @Test func historicalPredictionUsesMatchingShapeAndExpires() {
        let metrics = WindowRenderMetrics()
        func load(_ id: String = "confetti", size: Int = 2_500_000,
                  surface: Int = 5_000_000, fps: Int = 120, count: Int = 2) -> WindowRenderMetrics.Workload {
            .init(effect: id, windowPixels: size, surfacePixels: surface, fps: fps, concurrent: count)
        }
        for i in 1...7 { metrics.record(gpuMS: 4.5, missed: 0, workload: load(), at: Double(i) / 120) }
        #expect(!metrics.predictsOverload([load(), load()], at: 1))
        metrics.record(gpuMS: 4.5, missed: 0, workload: load(), at: 1.1)
        #expect(metrics.predictsOverload([load(size: 2_900_000), load(size: 2_900_000)], at: 2))
        #expect(!metrics.predictsOverload([load("sparkle"), load("sparkle")], at: 2))
        #expect(!metrics.predictsOverload([load(size: 800_000), load(size: 800_000)], at: 2))
        #expect(!metrics.predictsOverload([load(surface: 3_000_000), load(surface: 3_000_000)], at: 2))
        #expect(!metrics.predictsOverload([load(fps: 60), load(fps: 60)], at: 2))
        #expect(!metrics.predictsOverload([load(count: 1), load(count: 1)], at: 2))
        #expect(!metrics.predictsOverload([load(), load()], at: 62))
    }

    @Test func saveBackgroundWorkBeforeForeground() {
        let balanced = PerformanceBudget.resolve(.balanced)
        #expect(balanced.playbackLimit(target: 120, foreground: true, concurrent: 3, predicted: true) == 120)
        #expect(balanced.playbackLimit(target: 120, foreground: false, concurrent: 3, predicted: true) == 30)
        #expect(balanced.playbackLimit(target: 120, foreground: false, concurrent: 3, predicted: false) == 60)
        #expect(balanced.playbackLimit(target: 120, foreground: true, concurrent: 1, predicted: true) == 60)
        let smooth = PerformanceBudget.resolve(.smooth)
        #expect(smooth.playbackLimit(target: 120, foreground: false, concurrent: 2, predicted: true) == 120)
        #expect(OverlayPriority.forWindow(.quit, foregroundQuit: true) == .foregroundQuit)
        #expect(OverlayPriority.victim(in: [.foregroundQuit, .exit], for: .backgroundQuit) == nil)
        #expect(OverlayPriority.victim(in: [.exit, .backgroundQuit], for: .foregroundQuit) == 1)
    }

    @Test func mixedDisplaysUseNativeTileAreas() throws {
        let left = CGRect(x: 0, y: 0, width: 1000, height: 800)
        let window = CGRect(x: 800, y: 100, width: 400, height: 500)
        let layout = try #require(OverlayLayout(window: window, padding: 50,
            displays: [.init(frame: left, scale: 1, fps: 60),
                       .init(frame: left.offsetBy(dx: 1000, dy: 0), scale: 2, fps: 120)]))
        #expect(layout.windowPixels == 500_000)
        #expect(layout.surfacePixels == 750_000)
    }
}
