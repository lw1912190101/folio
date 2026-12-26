import CoreGraphics
import Foundation
import Metal
import Testing
@testable import Folio

struct SnapshotDiagnosticsTests {
    private let frame = CGRect(x: 4, y: 5, width: 96, height: 64)

    private func image(width: Int = 96, red: CGFloat = 0.4) throws -> CGImage {
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let flags = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        let ctx = try #require(CGContext(data: nil, width: width, height: 64, bitsPerComponent: 8,
                                         bytesPerRow: width * 4, space: space, bitmapInfo: flags))
        ctx.setFillColor(red: red, green: 0.2, blue: 0.8, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: 64))
        return try #require(ctx.makeImage())
    }

    @Test func onlySeparatedComparableSamplesCanShowStability() throws {
        let source = try image()
        let changed = try image(red: 0.7)
        let resized = try image(width: 100)
        let start = try #require(CaptureFingerprint(source, sampledAt: 1))
        let immediate = try #require(CaptureFingerprint(source, sampledAt: 1.249))
        let later = try #require(CaptureFingerprint(source, sampledAt: 1.25))
        let different = try #require(CaptureFingerprint(changed, sampledAt: 1.01))
        let anotherSize = try #require(CaptureFingerprint(resized, sampledAt: 1.5))
        let stale = try #require(CaptureFingerprint(source, sampledAt: 1 + SnapshotService.maxAge))
        #expect(start.compare(to: nil, sameFrame: true) == .unknown)
        #expect(immediate.compare(to: start, sameFrame: true) == .unknown)
        #expect(later.compare(to: start, sameFrame: true) == .stable)
        #expect(later.compare(to: start, sameFrame: false) == .unknown)
        #expect(different.compare(to: start, sameFrame: true) == .changed)
        #expect(anotherSize.compare(to: start, sameFrame: true) == .unknown)
        #expect(stale.compare(to: start, sameFrame: true) == .unknown)
    }

    @Test func diagnosticRetentionIsBoundedAndExpiresWithoutAnotherCapture() {
        var history = CaptureHistory()
        for index in 0...CaptureHistory.capacity {
            history.record(CGWindowID(index), failure: .screenCapture, at: Double(index) / 100)
        }
        #expect(history.count == CaptureHistory.capacity)
        #expect(history.entry(0, at: 1) == nil)
        #expect(history.entry(1, at: 1)?.failure == .screenCapture)
        #expect(history.entry(1, at: CaptureHistory.lifetime + 1) == nil)
        history.prune(at: CaptureHistory.lifetime + 1)
        #expect(history.count == 0)
    }

    @Test func missingMovedAndOverBudgetAreDistinct() async throws {
        let image = try image()
        let service = SnapshotService(permitted: true) { id, expected in
            guard let expected, id != 1 else { return nil }
            return (image, id == 2 ? expected.offsetBy(dx: 3, dy: 0) : expected)
        }
        #expect(service.diagnostics(for: 1).failure == .cacheMiss)
        _ = await service.capture(1, intent: false, expectedFrame: frame)
        let missing = service.diagnostics(for: 1)
        #expect(missing.failure == .windowMissing)
        #expect(missing.startedAt != nil && missing.completedAt != nil)
        #expect((missing.captureMS ?? -1) >= 0)
        _ = await service.capture(2, intent: true, expectedFrame: frame)
        #expect(service.diagnostics(for: 2).failure == .frameChanged)
        _ = await service.capture(3, intent: false, expectedFrame: CGRect(x: 0, y: 0, width: 12, height: 12))
        #expect(service.diagnostics(for: 3).failure == .budget)
        #expect(service.inFlightStats.reservedBytes == 0)
        service.forget(1)
        #expect(service.diagnostics(for: 1).failure == .cacheMiss)
    }

    @Test func invalidatedCallbacksCannotRepopulateTimings() async {
        let (started, signal) = AsyncStream<Void>.makeStream()
        let service = SnapshotService(permitted: true) { _, _ in
            signal.yield(())
            try? await Task.sleep(for: .seconds(3))
            return nil
        }
        let task = Task { await service.capture(4, intent: true, expectedFrame: frame) }
        var iterator = started.makeAsyncIterator()
        await iterator.next()
        let pending = service.diagnostics(for: 4)
        #expect(pending.failure == .inProgress && pending.inFlight)
        #expect(pending.startedAt != nil && pending.completedAt == nil)
        #expect((pending.captureMS ?? -1) >= 0)
        service.clearCache()
        _ = await task.value
        #expect(service.diagnostics(for: 4).failure == .cleared)
        #expect(service.inFlightStats.reservedBytes == 0)
        service.refreshPermission(false)
        let denied = service.diagnostics(for: 4)
        #expect(denied.failure == .denied && denied.startedAt == nil)
        service.refreshPermission(true)
        #expect(service.diagnostics(for: 4).failure == .cacheMiss)
        service.setCollectionEnabled(false)
        #expect(service.diagnostics(for: 4).failure == .paused)
    }

    @Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil))
    func cacheReuseDoesNotInventSamplesAndPermissionLossErasesHistory() async throws {
        let image = try image()
        let service = SnapshotService(permitted: true) { _, expected in (image, expected ?? .zero) }
        let first = try #require(await service.capture(9, intent: false, expectedFrame: frame))
        #expect(!first.hasComparison && !first.isStable)
        let measured = service.diagnostics(for: 9, frame: frame)
        #expect(measured.failure == nil && measured.captureMS != nil)
        #expect(measured.captureMS == first.captureMS)
        #expect(measured.cacheAge != nil && !measured.inFlight)
        #expect(service.diagnostics(for: 9, frame: frame, maxAge: 0).failure == .expired)
        #expect(service.diagnostics(for: 9, frame: frame.offsetBy(dx: 6, dy: 0)).failure == .frameChanged)
        try await Task.sleep(for: .milliseconds(260))
        let reused = await service.capture(9, intent: true, expectedFrame: frame, reusingWithin: 6)
        #expect(reused === first)
        #expect(service.diagnostics(for: 9).completedAt == measured.completedAt)
        let next = try #require(await service.capture(9, intent: false, expectedFrame: frame))
        #expect(next.hasComparison && next.isStable)
        #expect(service.diagnostics(for: 9).isStable)
        service.refreshPermission(false)
        service.refreshPermission(true)
        let fresh = try #require(await service.capture(9, intent: false, expectedFrame: frame))
        #expect(!fresh.hasComparison && !fresh.isStable)
        service.trimIdleCache()
        #expect(service.diagnostics(for: 9).failure == .cleared)
    }
}
