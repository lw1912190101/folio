import CoreGraphics
import Foundation
import Testing
@testable import Folio

struct RenderBudgetTests {
    @Test func stableFrameLimits() throws {
        let frame = CGRect(x: 0, y: 0, width: 100, height: 100)
        let second = frame.offsetBy(dx: frame.width, dy: 0)
        let layout = try #require(OverlayLayout(window: frame, padding: 0,
                                                displays: [.init(frame: frame, scale: 2, fps: 120)]))
        #expect(layout.targetFPS(limit: 0) == 120)
        #expect(layout.targetFPS(limit: 90) == 60)
        #expect(layout.targetFPS(limit: 60) == 60)
        let mixed = try #require(OverlayLayout(window: frame.offsetBy(dx: 10, dy: 0), padding: 0,
                                              displays: [.init(frame: frame, scale: 1, fps: 144),
                                                         .init(frame: second, scale: 2, fps: 60)]))
        #expect(mixed.tiles.count == 2)
        #expect(mixed.targetFPS(limit: 0) == 48)
        #expect(mixed.targetFPS(limit: 60) == 48)
    }

    @Test func preservePendingHandoffsAndForeground() {
        typealias P = OverlayPriority
        #expect(P.victim(in: [.staged, .foregroundQuit, .exit, .preview], for: .opening) == 3)
        #expect(P.victim(in: [.staged, .foregroundQuit, .exit, .exit], for: .exit) == 2)
        #expect(P.victim(in: [.staged, .foregroundQuit, .exit], for: .preview) == nil)
        #expect(P.victim(in: [.staged, .foregroundQuit], for: .exit) == nil)
        #expect(P.victim(in: [.staged, .staged], for: .staged) == nil)
        #expect(P.victim(in: [.staged, .foregroundQuit, .exit], for: nil) == 2)
        #expect(!P.canAdmit(.exit, among: [.staged, .foregroundQuit], limit: 2))
        #expect(!P.canAdmit(.opening, among: [.exit, .opening, .exit], limit: 2))
        #expect(P.canAdmit(.exit, among: [.staged, .exit], limit: 2))
        #expect(P.canAdmit(.opening, among: [.staged], limit: 2))
    }

    @Test func capIsNotCountedAsDroppedFrames() {
        var clock = SubmissionCadence(start: 0)
        #expect(clock.submit(at: 1 / 60, fps: 60) == 0)
        #expect(clock.submit(at: 4 / 60, fps: 60) == 2)
        #expect(clock.submit(at: .nan, fps: 120) == 0)
        var fast = SubmissionCadence(start: 0)
        #expect(fast.submit(at: 1 / 60, fps: 120) == 1)
    }

    @Test func rollingGPUStatisticsExpireAndRateLimit() {
        var notifications = 0
        let metrics = WindowRenderMetrics { notifications += 1 }
        metrics.record(gpuMS: 2, missed: 0, targetFPS: 120, at: 1)
        metrics.record(gpuMS: 4, missed: 1, targetFPS: 60, at: 1.1)
        metrics.record(gpuMS: 6, missed: 0, targetFPS: 60, at: 1.6)
        #expect(notifications == 0)
        let report = metrics.snapshot(at: 1.8)
        #expect(report.frameCount == 3)
        #expect(report.gpuMS == 4)
        #expect(report.gpuP95MS == 6)
        #expect(report.droppedPercent == 25)
        #expect(report.targetFPS == 80)
        #expect(metrics.snapshot(at: 5.2).gpuMS == 6)
        #expect(metrics.snapshot(at: 5.2).targetFPS == 60)
        let idle = metrics.snapshot(at: 6)
        #expect(idle.frameCount == 0)
        #expect(idle.droppedPercent == nil)
        #expect(idle.gpuMS == nil)
        #expect(idle.gpuP95MS == nil)
        #expect(idle.targetFPS == nil)
    }

    @Test func unavailableTimestampsAndFailedSubmissions() {
        let metrics = WindowRenderMetrics()
        metrics.record(gpuMS: 0, missed: 0, at: 1)
        metrics.record(gpuMS: 25, missed: 0, completed: false, at: 1.1)
        let report = metrics.snapshot(at: 1.2)
        #expect(report.frameCount == 1)
        #expect(report.gpuMS == nil)
        #expect(report.droppedPercent == 50)
    }
}
