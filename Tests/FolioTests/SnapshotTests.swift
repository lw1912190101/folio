import CoreGraphics
import Foundation
import Metal
import Testing
@testable import Folio

struct SnapshotTests {
    private func window(_ id: CGWindowID) -> WindowInfo {
        WindowInfo(windowID: id, pid: 10, frame: CGRect(x: 20, y: 20, width: 128, height: 96),
                   title: "Demo", bundleID: "example.test", appName: "Demo")
    }

    private func image() throws -> CGImage {
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try #require(CGContext(data: nil, width: 128, height: 96, bitsPerComponent: 8,
                                             bytesPerRow: 512, space: space,
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        return try #require(context.makeImage())
    }

    @Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil))
    func accessLossDiscardsCachedAndInFlightFramesEvenAfterRecovery() async throws {
        let image = try image()
        let (started, signal) = AsyncStream<Void>.makeStream()
        let service = SnapshotService(permitted: true) { id, frame in
            if id == 2 {
                signal.yield(())
                try? await Task.sleep(for: .seconds(3))
                // Simulate an OS callback that returns an image despite cancellation.
            }
            return (image, frame ?? .zero)
        }
        let first = await service.capture(1, intent: false)
        let old = try #require(first)
        let late = Task { await service.capture(2, intent: true) }
        var iterator = started.makeAsyncIterator()
        await iterator.next()
        #expect(service.isCapturing(2))
        #expect(service.refreshPermission(false))
        #expect(!service.isCapturing(2))
        #expect(service.cacheStats.count == 0)
        #expect(service.latest(for: 1) == nil)
        let denied = await service.capture(3, intent: true)
        #expect(denied == nil)
        #expect(service.refreshPermission(true))
        #expect(!service.isCurrent(old))
        let result = await late.value
        #expect(result == nil)
        #expect(service.latest(for: 2) == nil)
        let fresh = await service.capture(1, intent: false)
        #expect(fresh != nil)
        #expect(fresh !== old)
    }

    @Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil))
    func quittingOnlyWaitsForFrontWindowAndReusesFreshBackgroundFrames() async throws {
        let image = try image()
        let service = SnapshotService(permitted: true) { id, frame in
            if id == 3 { try? await Task.sleep(for: .seconds(3)) }
            return (image, frame ?? .zero)
        }
        let cached = await service.capture(2, intent: false, expectedFrame: window(2).frame)
        let previous = try #require(cached)
        #expect(!previous.matchesQuitFrame(window(2).frame.offsetBy(dx: 10, dy: 0)))
        let front = await service.captureForShortcut(front: window(1), background: [window(2), window(3)])
        #expect(front?.windowID == 1)
        #expect(front?.isIntent == true)
        #expect(service.latest(for: 2) === previous)
        #expect(service.isCapturing(3))
        service.forget(3)
        #expect(!service.isCapturing(3))
    }

    @Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil))
    func cachePressurePrefersKeepingTheForegroundPicture() async throws {
        let image = try image()
        let service = SnapshotService(permitted: true) { _, frame in (image, frame ?? .zero) }
        let first = await service.capture(1, intent: true)
        let foreground = try #require(first)
        for id in 2...11 { _ = await service.capture(CGWindowID(id), intent: false) }
        #expect(service.cacheStats.count == 10)
        #expect(service.isCurrent(foreground))
        #expect(service.latest(for: 2) == nil)
    }

    @Test func shortcutLatencyUsesLatestHundredSamples() {
        var latency = ShortcutLatency()
        #expect(latency.summary.p95Ms == nil)
        for ms in 1...105 { latency.record(milliseconds: Double(ms)) }
        #expect(latency.summary.count == 100)
        #expect(latency.summary.p95Ms == 100)
    }
}
