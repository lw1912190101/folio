import CoreGraphics
import Foundation
import Metal
import Testing
@testable import Folio

struct InputTests {
    private let frame = CGRect(x: 20, y: 20, width: 640, height: 480)

    @Test func emptyShuffleAndWrongEventDoNotInstallATap() {
        let w = WindowInfo(windowID: 12, pid: 3, frame: frame, title: "", bundleID: nil, appName: "")
        var policy = CapturePolicy(active: true, precise: true,
                                   assignments: [.quit: .random, .close: .effect("openOnly")],
                                   readyIDs: [.open: ["openOnly"], .quit: ["excluded"]])
        #expect(!policy.needsTracking)
        #expect(!policy.needsTap)
        #expect(!policy.needsSnapshot(w))
        #expect(policy.action(.closeWindow, for: w) == .pass)
        #expect(policy.action(.quitApp, for: w) == .pass)
        policy.assignments[.open] = .effect("openOnly")
        #expect(policy.needsTracking)
        #expect(!policy.needsExitCapture)
        #expect(!policy.needsTap)
        policy.randomEvents = [.quit]
        #expect(policy.needsTap)
        #expect(policy.action(.quitApp, for: w) == .hold)
    }

    /// Exercise the actual tap run loop and deadline using synthetic input. Never install
    /// a CGEventTap, post a system event or request screen capture in this test.
    @Test func slowCaptureReleasesAtTheDeadline() async throws {
        let thread = RunLoopThread(name: "folio.test.deadlines")
        thread.startAndWait()
        defer {
            thread.cancel()
            CFRunLoopWakeUp(thread.runLoop)
        }
        let service = SnapshotService(permitted: true) { _, _ in
            try? await Task.sleep(for: .milliseconds(250))
            return nil
        }
        var count = 0
        let input = InputHold(enqueue: thread.async) { count += $0.count }
        var id: CGWindowID = 0
        let slowHistory = InputDeadline()
        for _ in 0..<3 { slowHistory.record(0.25) }
        let scenarios: [(String, CaptureTiming, InputDeadline?)] = [
            ("smooth", .smooth, nil), ("balanced", .balanced, nil), ("economy", .economy, nil),
            ("adaptive balanced", .balanced, slowHistory)
        ]
        for (mode, timing, history) in scenarios {
            for (action, kind, ceiling) in [("W", InputDeadline.Action.close, timing.close),
                                            ("Q", .quit, timing.quit), ("mouseUp", .mouseUp, timing.mouseUp)] {
                let limit = history?.timeout(kind, timing: timing, schedulingMS: 30) ?? ceiling
                if history != nil { #expect(limit == ceiling / 2) }
                id += 1
                let event = try #require(CGEvent(source: nil))
                event.type = action == "mouseUp" ? .leftMouseUp : .keyDown
                let elapsed: Double = await withCheckedContinuation { continuation in
                    thread.async { [id] in
                        let started = input.begin(event, timeout: limit, onRelease: { continuation.resume(returning: $0) }) { done in
                            Task {
                                _ = await service.capture(id, intent: true)
                                done()
                            }
                        }
                        if !started { continuation.resume(returning: -1) }
                    }
                }
                print("SIMULATED 250ms capture \(mode) \(action) \(String(format: "%.2f", elapsed))ms")
                #expect(elapsed >= limit * 1000 - 1)
                #expect(elapsed < limit * 1000 + 70)
                #expect(count == Int(id))
            }
        }
        try await Task.sleep(for: .milliseconds(270))
        #expect(count == Int(id))
    }

    @Test func followingInputFlushesInOrderAndLateCompletionCannotReleaseNextHold() async throws {
        let first = try #require(CGEvent(source: nil))
        first.type = .keyDown
        let second = try #require(CGEvent(source: nil))
        second.type = .keyUp
        // Use the same independent run loop as the real input tap. Parallel
        // AppKit/Metal tests can occupy the main actor for hundreds of ms.
        let thread = RunLoopThread(name: "folio.test.following-input")
        thread.startAndWait()
        defer { thread.cancel(); CFRunLoopWakeUp(thread.runLoop) }
        let trace: (Bool, Bool, [CGEventType], Double, Bool, Bool, [CGEventType]) = await withCheckedContinuation { done in
            thread.async {
                var delivered: [CGEventType] = []
                let input = InputHold(enqueue: thread.async,
                                      deliver: { delivered.append(contentsOf: $0.map(\.type)) })
                var late: (() -> Void)?
                var elapsed = -1.0
                let started = input.begin(first, timeout: 0.25, onRelease: { elapsed = $0 }) { late = $0 }
                usleep(2_000)
                let flushed = input.flush(followedBy: second)
                let pair = delivered
                let next = input.begin(first, timeout: 1, onRelease: { _ in }) { _ in }
                late?()
                // This FIFO barrier runs after the stale completion.
                thread.async {
                    let active = input.active
                    input.flush()
                    done.resume(returning: (started, flushed, pair, elapsed, next, active, delivered))
                }
            }
        }
        let (started, flushed, pair, elapsed, next, active, delivered) = trace
        #expect(started)
        #expect(flushed)
        #expect(pair == [.keyDown, .keyUp])
        #expect(elapsed >= 0 && elapsed < 180)
        print("SIMULATED next input at 2ms, pair delivered in \(String(format: "%.2f", elapsed))ms")
        #expect(next)
        #expect(active)
        #expect(delivered == [.keyDown, .keyUp, .keyDown])
    }

    private func image() throws -> CGImage {
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try #require(CGContext(data: nil, width: 640, height: 480, bitsPerComponent: 8,
                                             bytesPerRow: 2560, space: space,
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        return try #require(context.makeImage())
    }

    @Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil))
    func pauseRejectsQueuedAndLateCapturesThenResumesWithFreshSession() async throws {
        let image = try image()
        let (started, signal) = AsyncStream<Void>.makeStream()
        let sourceLock = NSLock()
        var requests: [CGWindowID] = []
        let service = SnapshotService(permitted: true) { id, _ in
            sourceLock.withLock { requests.append(id) }
            if id == 2 {
                signal.yield(())
                try? await Task.sleep(for: .seconds(3))
            }
            return (image, frame)
        }
        let initial = service.session
        let cached = await service.capture(1, intent: false, expectedFrame: frame, session: initial)
        #expect(cached != nil)
        let pending = Task { await service.capture(2, intent: true, expectedFrame: frame, session: initial) }
        var iterator = started.makeAsyncIterator()
        await iterator.next()
        service.setCollectionEnabled(false)
        #expect(service.permitted) // Pausing never changes the OS permission.
        #expect(service.cacheStats.count == 0)
        #expect(!service.isCapturing(2))
        let paused = service.session
        let blocked = await service.capture(3, intent: true, expectedFrame: frame)
        #expect(blocked == nil)
        service.setCollectionEnabled(true)
        let stale = await pending.value
        #expect(stale == nil)
        let front = WindowInfo(windowID: 4, pid: 2, frame: frame, title: "", bundleID: nil, appName: "")
        let queued = await service.captureForShortcut(front: front, background: [], session: initial)
        let whilePaused = await service.capture(5, intent: false, expectedFrame: frame, session: paused)
        #expect(queued == nil && whilePaused == nil)
        let current = service.session
        service.setCollectionEnabled(true)
        #expect(current == service.session)
        let fresh = await service.capture(1, intent: true, expectedFrame: frame, session: current)
        #expect(fresh != nil && fresh !== cached)
        let staleHit = await service.capture(1, intent: false, expectedFrame: frame, reusingWithin: 1, session: initial)
        #expect(staleHit == nil)
        #expect(sourceLock.withLock { requests } == [1, 2, 1])
    }

    @Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil))
    func lateCaptureCannotReplaceMovedWindow() async throws {
        let image = try image()
        let (started, signal) = AsyncStream<Void>.makeStream()
        let service = SnapshotService(permitted: true) { _, requested in
            if requested == frame {
                signal.yield(())
                try? await Task.sleep(for: .seconds(3))
            }
            return (image, requested ?? .zero)
        }
        let late = Task { await service.capture(1, intent: true, expectedFrame: frame) }
        var iterator = started.makeAsyncIterator()
        await iterator.next()
        let moved = frame.offsetBy(dx: 120, dy: -10)
        service.discardMoved(1, frame: moved)
        #expect(!service.isCapturing(1))
        let current = await service.capture(1, intent: false, expectedFrame: moved)
        let stale = await late.value
        #expect(stale == nil)
        #expect(current?.frame == moved)
        #expect(service.latest(for: 1) === current)
    }

    @Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil))
    func cacheHitMovementAgeAndPressure() async throws {
        let image = try image()
        // The cache's age starts when the request begins. Warm the real Metal
        // upload first so a cold driver initialization cannot spend the entire
        // 90 ms reuse period before this cache-hit scenario starts.
        _ = try #require(Renderer.shared.uploadTexture(from: image))
        var captures = 0
        let service = SnapshotService(permitted: true) { id, requested in
            captures += 1
            let frame = requested ?? .zero
            return (image, id == 2 ? frame.offsetBy(dx: 10, dy: 0) : frame)
        }
        let front = WindowInfo(windowID: 1, pid: 2, frame: frame, title: "", bundleID: nil, appName: "")
        let first = await service.capture(1, intent: true, expectedFrame: frame)
        let snapshot = try #require(first)
        let start = ProcessInfo.processInfo.systemUptime
        let hit = await service.captureForShortcut(front: front, background: [], reusingWithin: CaptureTiming.smooth.reuse)
        let duration = 1000 * (ProcessInfo.processInfo.systemUptime - start)
        print("SIMULATED front cache hit \(String(format: "%.3f", duration))ms")
        #expect(hit === snapshot)
        #expect(captures == 1)
        #expect(snapshot.matches(frame.offsetBy(dx: 2, dy: -2), maxAge: 1))
        #expect(!snapshot.matches(frame.insetBy(dx: 2, dy: 0), maxAge: 1))
        let expired = Snapshot(windowID: 1, texture: snapshot.texture, colorSpace: snapshot.colorSpace, frame: frame,
                               time: Date().addingTimeInterval(-7), isIntent: true)
        #expect(!expired.matches(frame, maxAge: SnapshotService.maxAge))
        let moved = frame.offsetBy(dx: 4, dy: 0)
        #expect(service.recent(1, frame: moved, maxAge: SnapshotService.maxAge) == nil)
        service.discardMoved(1, frame: moved)
        #expect(!service.isCurrent(snapshot))
        let new = await service.capture(1, intent: false, expectedFrame: moved, reusingWithin: 1)
        #expect(new?.frame == moved)
        let mismatched = await service.capture(2, intent: true, expectedFrame: moved)
        #expect(mismatched == nil)
        #expect(service.latest(for: 2) == nil)
        #expect(service.cacheStats.count == 1)
        service.setBudget(megabytes: 16, pressured: true)
        #expect(service.cacheStats.bytes == 0)
        service.setBudget(megabytes: 3, pressured: false)
        let regular = await service.capture(1, intent: false, expectedFrame: frame)
        let reused = await service.captureForShortcut(front: front, background: [], reusingWithin: 1)
        #expect(regular != nil && reused === regular)
        for id in 3...6 { _ = await service.capture(CGWindowID(id), intent: false, expectedFrame: frame) }
        #expect(service.latest(for: 1) === reused)
        #expect(service.cacheStats.bytes <= 3 * 1024 * 1024)
        #expect(service.cacheStats.count == 1)
    }
}
