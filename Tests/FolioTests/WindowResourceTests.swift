import CoreGraphics
import Foundation
import Metal
import Testing
@testable import Folio

struct WindowResourceTests {
    @Test func longIdleWakesImmediatelyAndCombinesOnlyFreshScans() {
        for timing in [CaptureTiming.smooth, .balanced, .economy] {
            var cadence = WindowScanCadence()
            let base = timing.polling
            var now = 0.0, count = 0
            while now < 600 {
                cadence.scanned(at: now)
                count += 1
                now += cadence.interval(base: base, at: now)
            }
            #expect(count < Int(600 / base) / 3)
            let awakened = cadence.noteActivity(at: 600)
            #expect(awakened)
            #expect(cadence.interval(base: base, at: 600) == base)
            #expect(cadence.needsScan(notBefore: 600))
            cadence.scanned(at: 600.005)
            #expect(!cadence.needsScan(notBefore: 600.001))
            #expect(cadence.needsScan(notBefore: 600.006))
            let repeated = cadence.noteActivity(at: 601)
            #expect(!repeated)
            print("SIMULATED idle 600s, baseline \(base)s, scans \(count) vs \(Int(ceil(600 / base)))")
        }
        let frame = CGRect(x: -1100, y: 85, width: 900, height: 700)
        #expect(WindowTracker.nearButtons(CGPoint(x: -1082, y: 102), frame: frame))
        #expect(!WindowTracker.nearButtons(CGPoint(x: -600, y: 210), frame: frame))
    }

    @Test func thousandWindowInventoryRetainsValidHiddenWindows() {
        var index = WindowIndex<Int, CGWindowID>()
        for n in 1...1000 { index.insert(CGWindowID(n), for: n, id: CGWindowID(n)) }
        #expect(index.count == 1000)
        #expect(index.candidates(missingFrom: nil).isEmpty)
        // Simulate 900 normal destroy events and 95 missed notifications. Keep
        // three live windows plus two hidden but still valid AX elements.
        for n in 1...900 { index.remove(n, id: CGWindowID(n)) }
        let missing = index.candidates(missingFrom: [998, 999, 1000])
        #expect(missing.count == 97)
        for key in missing where key < 996 { index.remove(key, id: CGWindowID(key)) }
        #expect(index.count == 5)
        #expect(index[996] == 996 && index[997] == 997)
        index.insert(999, for: 1001, id: 999)
        let removed = index.remove(999, id: 999)
        #expect(!removed)
        #expect(index[1001] == 999)
        #expect(index.count == 5)
        print("SIMULATED 1000 tracked, 900 destroyed, 95 invalid, \(index.count) retained including 2 hidden")
    }

    private final class Proxy: Hashable {
        let element: Int
        let token: Int
        var hashCalls = 0
        init(_ element: Int, _ token: Int) { self.element = element; self.token = token }
        static func == (lhs: Proxy, rhs: Proxy) -> Bool { lhs === rhs }
        func hash(into hasher: inout Hasher) { hashCalls += 1; hasher.combine(token) }
    }

    @Test func destroyAcceptsEquivalentProxyButRejectsRecycledNumber() {
        let registered = Proxy(1, 11), notification = Proxy(1, 22), replacement = Proxy(2, 33)
        var index = WindowIndex<Proxy, String>(equal: { $0.element == $1.element })
        index.insert("first", for: registered, id: 7)
        let live: Set<Proxy> = [notification]
        notification.hashCalls = 0
        #expect(index.candidates(missingFrom: live).isEmpty)
        #expect(index[notification] == "first")
        let destroyed = index.remove(notification, id: 7)
        #expect(destroyed && index.count == 0)
        index.insert("first", for: registered, id: 7)
        index.insert("second", for: replacement, id: 7)
        let late = index.remove(notification, id: 7)
        #expect(!late && index[id: 7] == "second")
        #expect(index[registered] == nil)
        #expect(registered.hashCalls == 0 && notification.hashCalls == 0)
    }

    @Test func liveWindowLookupsDoNotScanTheInventory() {
        var comparisons = 0
        var index = WindowIndex<Proxy, Int>(equal: { lhs, rhs in
            comparisons += 1
            return lhs.element == rhs.element
        })
        let windows = (1...1000).map { Proxy($0, $0) }
        for proxy in windows { index.insert(proxy.element, for: proxy, id: CGWindowID(proxy.element)) }
        var sum = 0
        for proxy in windows {
            sum += index[proxy] ?? 0
            sum += index[id: CGWindowID(proxy.element)] ?? 0
        }
        #expect(sum == 1_001_000)
        #expect(comparisons == 0)
        #expect(windows.allSatisfy { $0.hashCalls == 0 })
    }

    @Test func deadlinesReactToRecentCaptureAndMetalTimesOnly() {
        let history = InputDeadline()
        for timing in [CaptureTiming.smooth, .balanced, .economy] {
            #expect(history.timeout(.close, timing: timing, schedulingMS: 2, at: 0) == timing.close)
        }
        for i in 0..<12 { history.record(0.004, at: Double(i)) }
        let fast = history.timeout(.close, timing: .balanced, schedulingMS: 2, at: 13)
        let delayed = history.timeout(.close, timing: .balanced, schedulingMS: 20, at: 13)
        #expect(fast < delayed && delayed <= CaptureTiming.balanced.close)
        for _ in 0..<12 { history.record(0.25, at: 14) }
        for timing in [CaptureTiming.smooth, .balanced, .economy] {
            let slow = history.timeout(.close, timing: timing, schedulingMS: 30, at: 15)
            #expect(slow == timing.close / 2)
            #expect(history.timeout(.quit, timing: timing, schedulingMS: 30, at: 15) <= timing.quit)
            #expect(history.timeout(.mouseUp, timing: timing, schedulingMS: 30, at: 15) <= timing.mouseUp)
            #expect(history.timeout(.close, timing: timing, schedulingMS: 30, at: 35) == timing.close)
        }
    }

    @Test func placeholdersFitEvenForVeryLargeWindows() throws {
        let size = CGSize(width: 6400, height: 3200)
        let fore = try #require(CaptureAllocation.placeholder(size: size, scale: 2, available: 20 << 20, background: false))
        let back = try #require(CaptureAllocation.placeholder(size: size, scale: 2, available: 20 << 20, background: true))
        #expect(back.scale < fore.scale)
        #expect(fore.bytes <= 20 << 20)
        #expect(back.bytes <= 6 << 20)
        #expect(back.scale * size.width <= 960)
        #expect(CaptureAllocation.placeholder(size: size, scale: 1, available: 0, background: false) == nil)
        let small = CGSize(width: 300, height: 200)
        #expect(CaptureAllocation.placeholder(size: small, scale: 2, available: 20 << 20, background: false)?.scale == 2)
        print("SIMULATED 6400x3200pt card, foreground \(fore.bytes)B, background \(back.bytes)B")
    }

    @Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil))
    func thousandSyntheticWindowCapturesReclaimIdleAndRespectSharedBudget() async throws {
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try #require(CGContext(data: nil, width: 128, height: 96, bitsPerComponent: 8,
                                             bytesPerRow: 512, space: space,
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let image = try #require(context.makeImage())
        let frame = CGRect(x: 100, y: 100, width: 128, height: 96)
        let resources = ResourceBudget(budget: .resolve(.balanced))
        let service = SnapshotService(permitted: true, resources: resources) { _, _ in (image, frame) }
        resources.report(.render, bytes: resources.snapshot.limit)
        let skipped = await service.capture(1, intent: false, expectedFrame: frame)
        #expect(skipped == nil)
        resources.report(.render, bytes: 0)
        var peak = 0
        for n in 1...1000 {
            let snap = await service.capture(CGWindowID(n), intent: n == 1000, expectedFrame: frame)
            guard snap != nil else { Issue.record("No upload for synthetic window \(n)"); break }
            peak = max(peak, service.cacheStats.bytes)
        }
        #expect(service.cacheStats.count == 10)
        #expect(service.inFlightStats.reservedBytes == 0)
        #expect(resources.snapshot.capture == service.cacheStats.bytes)
        service.trimIdleCache()
        #expect(service.cacheStats.count == 1)
        #expect(service.latest(for: 1000)?.isIntent == true)
        service.forget(1000)
        #expect(resources.snapshot.capture == 0)
        print("SIMULATED 1000 captures (128x96), max resident \(peak)B, remaining \(resources.snapshot.capture)B")
    }
}
