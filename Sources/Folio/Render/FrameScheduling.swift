import Foundation
import Metal
import QuartzCore

/// Keep a single clock for a whole run at one cadence. Rounding each interval
/// independently hides repeated fractional misses (e.g. 90 on a 120 Hz panel).
struct SubmissionCadence {
    private var epoch: TimeInterval
    private var slots = 0

    init(start: TimeInterval) { epoch = start }

    mutating func submit(at time: TimeInterval, fps: Int) -> Int {
        guard time.isFinite, time >= epoch, fps > 0 else { return 0 }
        if time - epoch > 4 {
            let remaining = min(4, max(0, time - epoch - Double(slots) / Double(fps)))
            epoch = time - remaining
            slots = 0
        }
        let expected = Int(((time - epoch) * Double(fps)).rounded())
        let missed = max(0, expected - slots - 1)
        slots += 1 + missed
        return missed
    }
}

/// The input tap can independently release input while a drawable or a Metal
/// scheduler slot is pending. Only the main queue may finalize a presentation.
final class FrameZeroHandoff: @unchecked Sendable {
    private let lock = NSLock()
    private var live = true
    private var resources: InitialFrameResources?
    let started: TimeInterval
    let deadline: TimeInterval
    let stageTimeout: TimeInterval?
    @MainActor fileprivate(set) var submittedAt: TimeInterval?
    private var stillHeld: (() -> Bool)?
    private var complete: ((Bool) -> Void)?

    init(start: TimeInterval, stageTimeout: TimeInterval?, stillHeld: @escaping () -> Bool,
         complete: @escaping (Bool) -> Void) {
        started = start
        deadline = start + min(stageTimeout ?? 0.18, 0.18)
        self.stageTimeout = stageTimeout
        self.stillHeld = stillHeld
        self.complete = complete
    }

    /// Safe on the acquisition queue. Never call an AppKit or input callback here.
    func pending(at time: TimeInterval = CACurrentMediaTime()) -> Bool {
        time < deadline && lock.withLock { live }
    }

    func canShow(at time: TimeInterval = CACurrentMediaTime()) -> Bool {
        pending(at: time) && stillHeld?() == true
    }

    /// A queued operation retains this ticket, never the snapshot itself.
    /// Keep only the current layer borrowed during a blocking nextDrawable().
    func reserve(_ frame: InitialFrameResources) -> Bool {
        lock.withLock {
            guard live, resources == nil else { return false }
            resources = frame
            return true
        }
    }

    func tile(at index: Int) -> InitialTile? {
        lock.withLock { resources?.tiles[index] }
    }

    /// Only a still-live reservation owns these layers. A timed-out request
    /// must never resize a panel that has since been reused for another window.
    @MainActor func resynchronizeTiles(count: Int) -> Bool {
        guard canShow() else { return false }
        for index in 0..<count {
            guard let tile = tile(at: index) else { return false }
            if tile.layer.drawableSize != tile.size { tile.layer.drawableSize = tile.size }
        }
        return pending()
    }

    func takeResources() -> InitialFrameResources? {
        lock.withLock {
            defer { resources = nil }
            return resources
        }
    }

    func finish(_ shown: Bool) {
        let first = lock.withLock {
            guard live else { return false }
            live = false
            resources = nil
            return true
        }
        guard first else { return }
        let callback = complete
        complete = nil
        stillHeld = nil
        callback?(shown)
    }
}

enum RenderSizing {
    /// Three BGRA8 drawables per tile, independent of the shared snapshot.
    static func bytes(pixels: Int, scale: CGFloat) -> Int {
        Int((CGFloat(pixels) * scale * scale * 12).rounded(.up))
    }

    /// The staged handoff and frontmost animation always preserve native
    /// resolution. A background tile goes no lower than half the linear size.
    static func scale(pixels: Int, available: Int, foreground: Bool, mode: PerformanceMode,
                      predicted: Bool, pressured: Bool) -> CGFloat? {
        guard !foreground else { return 1 }
        let ceiling: CGFloat = mode == .balanced && (predicted || pressured) ? 0.75 : 1
        return [CGFloat(1), 0.75, 0.5].first {
            $0 <= ceiling && bytes(pixels: pixels, scale: $0) <= available
        }
    }
}

/// If the desktop is already visible, a clear, static copy of the former
/// window would flash back on screen. Start a little way into the deformation
/// and blend it in. Preserve the entire requested duration even for 100 ms jobs.
struct ExitPlayback {
    let duration: TimeInterval
    let lead: Double

    init(duration: TimeInterval, lateTexture: Bool, observed: TimeInterval?, now: TimeInterval) {
        self.duration = max(0.1, duration)
        let lag = observed.map { max(0, now - $0) } ?? 0
        lead = lateTexture ? min(0.16, max(0.075, lag / self.duration)) : 0
    }

    func phase(at elapsed: TimeInterval) -> (progress: Float, time: Float, opacity: Float) {
        let fraction = min(1, max(0, elapsed / duration))
        let progress = lead + fraction * (1 - lead)
        let ramp = min(1, fraction / 0.22)
        let opacity = lead == 0 ? 1 : 0.20 + 0.80 * ramp * ramp * (3 - 2 * ramp)
        return (Float(progress), Float(progress * duration), Float(opacity))
    }
}

/// Capture immutable geometry on the main thread. Only CAMetalLayer acquisition
/// and Metal encoding run on this queue. Never read MTKView or NSPanel here.
struct InitialTile {
    let layer: CAMetalLayer
    let size: CGSize
    let uniforms: ExitUniforms
    var opacity: Float = 1
}

final class InitialFrameResources {
    let tiles: [InitialTile]
    let pipeline: MTLRenderPipelineState
    let texture: MTLTexture?
    let monitor: EffectGuard.Monitor

    init(tiles: [InitialTile], pipeline: MTLRenderPipelineState, texture: MTLTexture?,
         monitor: EffectGuard.Monitor) {
        self.tiles = tiles
        self.pipeline = pipeline
        self.texture = texture
        self.monitor = monitor
    }
}

/// Only an auxiliary screen needs its own drawable acquisition. Request one
/// ahead on a separate queue, leaving the first-frame queue free. Replacing
/// this slot invalidates a pending result on resize, cancellation or reuse.
final class AuxiliaryDrawableSlot: @unchecked Sendable {
    private static let workers: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "folio.auxiliary-drawable"
        queue.qualityOfService = .userInteractive
        queue.maxConcurrentOperationCount = 4
        return queue
    }()

    private let queue: OperationQueue
    private let layer: CAMetalLayer
    private let size: CGSize
    private let lock = NSLock()
    private var next: CAMetalDrawable?
    private var acquiring = false

    init(layer: CAMetalLayer, size: CGSize, queue: OperationQueue? = nil) {
        self.layer = layer
        self.size = size
        self.queue = queue ?? Self.workers
        request()
    }

    var available: Bool {
        if lock.withLock({ next != nil }) { return true }
        request()
        return false
    }

    func take() -> CAMetalDrawable? {
        let result = lock.withLock { () -> CAMetalDrawable? in
            defer { next = nil }
            return next
        }
        request()
        return result
    }

    private func request() {
        let submit = lock.withLock {
            guard !acquiring, next == nil else { return false }
            acquiring = true
            return true
        }
        guard submit else { return }
        queue.addOperation { [weak self] in
            guard let layer = self?.layer else { return }
            let drawable = layer.nextDrawable()
            guard let self else { return }
            let matches = drawable?.texture.width == Int(size.width) && drawable?.texture.height == Int(size.height)
            lock.withLock {
                self.next = matches ? drawable : nil
                self.acquiring = false
            }
        }
    }
}

extension Renderer {
    private static let acquisitionQueue: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "folio.frame-zero"
        queue.qualityOfService = .userInteractive
        queue.maxConcurrentOperationCount = 3
        return queue
    }()

    func scheduleInitial(_ tiles: [InitialTile], pipeline: MTLRenderPipelineState, texture: MTLTexture?,
                         monitor: EffectGuard.Monitor, handoff: FrameZeroHandoff,
                         completion: @escaping @MainActor ([CAMetalDrawable]?) -> Void) {
        let count = tiles.count
        guard count > 0, tiles.allSatisfy({ $0.size.width > 0 && $0.size.height > 0 }),
              handoff.reserve(InitialFrameResources(tiles: tiles, pipeline: pipeline,
                                                    texture: texture, monitor: monitor)) else {
            DispatchQueue.main.async { completion(nil) }
            return
        }
        acquireInitial(count: count, handoff: handoff, mayRetry: true, completion: completion)
    }

    private func acquireInitial(count: Int, handoff: FrameZeroHandoff, mayRetry: Bool,
                                completion: @escaping @MainActor ([CAMetalDrawable]?) -> Void) {
        Self.acquisitionQueue.addOperation { [self] in
            func fail() { DispatchQueue.main.async { completion(nil) } }
            var drawables: [CAMetalDrawable] = []
            for index in 0..<count {
                guard handoff.pending(), let tile = handoff.tile(at: index),
                      let drawable = tile.layer.nextDrawable(), handoff.pending() else { fail(); return }
                guard drawable.texture.width == Int(tile.size.width),
                      drawable.texture.height == Int(tile.size.height) else {
                    // Discard the entire set. Retry once on the worker queue
                    // under the original deadline, without blocking AppKit.
                    guard mayRetry else { fail(); return }
                    DispatchQueue.main.async { [self] in
                        guard handoff.resynchronizeTiles(count: count) else { completion(nil); return }
                        acquireInitial(count: count, handoff: handoff, mayRetry: false, completion: completion)
                    }
                    return
                }
                drawables.append(drawable)
            }
            guard handoff.pending(), let buffer = queue.makeCommandBuffer(),
                  let frame = handoff.takeResources() else { fail(); return }
            for (tile, drawable) in zip(frame.tiles, drawables) {
                let pass = MTLRenderPassDescriptor()
                pass.colorAttachments[0].texture = drawable.texture
                guard encode(frame.pipeline, uniforms: tile.uniforms, texture: frame.texture, pass: pass,
                             commandBuffer: buffer, opacity: tile.opacity)
                else { fail(); return }
            }
            guard handoff.pending() else { fail(); return }
            frame.monitor.watch(buffer)
            let submission = CACurrentMediaTime()
            buffer.addScheduledHandler { [drawables] command in
                DispatchQueue.main.async {
                    handoff.submittedAt = submission
                    if handoff.stageTimeout != nil && handoff.pending() {
                        WindowRenderMetrics.shared.recordSchedule(start: handoff.started)
                    }
                    completion(command.status == .error ? nil : drawables)
                }
            }
            buffer.commit()
        }
    }
}
