import CoreGraphics
import Foundation
import Testing
@testable import Folio

struct CaptureSchedulingTests {
    @Test func vanishPollBackoffKeepsEarlySamples() {
        #expect(WindowTracker.vanishIntervalMS(elapsed: 0.079) == 8)
        #expect(WindowTracker.vanishIntervalMS(elapsed: 0.080) == 16)
        #expect(WindowTracker.vanishIntervalMS(elapsed: 0.240) == 32)
        var elapsedMS = 0, probes: [Int] = []
        while elapsedMS < 650 {
            probes.append(elapsedMS)
            elapsedMS += WindowTracker.vanishIntervalMS(elapsed: Double(elapsedMS) / 1000)
        }
        #expect(probes.prefix(11).elementsEqual(stride(from: 0, through: 80, by: 8)))
        #expect(probes.count == 33)
        print("SIMULATED 650ms quit watch at ideal cadence: \(probes.count) samples vs \((649 / 8) + 1)")
    }

    @Test func idleAndSourceLabels() {
        #expect(CaptureTiming.balanced.isRecentInteraction(7.9))
        #expect(!CaptureTiming.balanced.isRecentInteraction(8))
        #expect(!CaptureTiming.economy.isRecentInteraction(10))
        #expect(ActivityEntry.Source.resolve(samplesTexture: false, captured: false) == .effectOnly)
        #expect(ActivityEntry.Source.resolve(samplesTexture: true, captured: true) == .snapshot)
        #expect(ActivityEntry.Source.resolve(samplesTexture: true, captured: false) == .placeholder)
    }

    private func window(_ id: CGWindowID) -> WindowInfo {
        WindowInfo(windowID: id, pid: 8, frame: CGRect(x: 1, y: 2, width: 1920, height: 1080),
                   title: "", bundleID: nil, appName: "Demo")
    }

    @Test func chargedBeforeCaptureAndReleaseAfterCancellation() async throws {
        let service = SnapshotService(permitted: true) { _, _ in
            try? await Task.sleep(for: .seconds(5))
            return nil
        }
        for (mb, count, pressure) in [(96, 2, false), (64, 2, false), (48, 1, false), (32, 1, false), (16, 0, true)] {
            service.setBudget(megabytes: mb, pressured: pressure)
            let task = Task {
                await service.captureForShortcut(front: window(1), background: [window(2), window(3), window(4)])
            }
            for _ in 0..<100 {
                if service.inFlightStats.count == count + 1 { break }
                try await Task.sleep(for: .milliseconds(2))
            }
            let stats = service.inFlightStats
            #expect(service.isCapturing(1))
            #expect(stats.count == count + 1)
            #expect(stats.backgroundCount == count)
            #expect(stats.reservedBytes + service.cacheStats.bytes <= mb * 1024 * 1024)
            if count > 0 { #expect(service.isCapturing(4)) }
            print("SIMULATED \(mb)MiB, reserved \(stats.reservedBytes), foreground + \(stats.backgroundCount) backgrounds")
            service.clearCache()
            _ = await task.value
            for _ in 0..<100 {
                if service.inFlightStats.count == 0 { break }
                try await Task.sleep(for: .milliseconds(2))
            }
            #expect(service.inFlightStats.reservedBytes == 0)
        }
    }

    @Test func productionSizingAndBudget() throws {
        let frame = window(1).frame
        let budget = 64 * 1024 * 1024
        let front = try #require(CaptureAllocation.make(frame: frame, budget: budget, available: budget,
                                                        background: false, multiWindow: true, suppliedImage: false))
        let bg = try #require(CaptureAllocation.make(frame: frame, budget: budget, available: budget - front.bytes,
                                                     background: true, multiWindow: true, suppliedImage: false))
        let big = try #require(front.dimensions(frame: frame, scale: 2))
        let small = try #require(bg.dimensions(frame: frame, scale: 2))
        #expect(big.width > small.width)
        #expect(small.width <= 1280)
        #expect(big.width * big.height * 14 <= front.bytes)
        #expect(small.width * small.height * 14 <= bg.bytes)
        #expect(CaptureAllocation.make(frame: frame, budget: budget, available: 0, background: true,
                                       multiWindow: true, suppliedImage: false) == nil)
    }
}
