import AppKit
import Metal
import MetalKit
import QuartzCore

struct OverlayJob {
    let effect: Effect
    let event: WindowEvent
    /// Target window ID (nil for previews), so overlapping effects on the same window replace cleanly.
    var windowID: CGWindowID? = nil
    /// Window frame, top-left global points.
    let frame: CGRect
    let texture: MTLTexture?
    /// Color space matching `texture` (Display P3 or sRGB) so Frame-0 handoff is bit-for-bit identical.
    var colorSpace: CGColorSpace? = nil
    let hasSnapshot: Bool
    /// Cursor position, top-left global points.
    let cursor: CGPoint
    let cornerRadius: CGFloat
    var speed: Double = 1
    /// Fade out a stand-in for the window's drop shadow (real windows only).
    var shadow = false
}

/// A click-through, non-activating panel that plays one effect with:
/// - Optional **Pre-Staging**: commits pixel-identical `progress = 0` Frame 0 atomically BEFORE input release
///   so the real window vanishes underneath without exposing even a single empty desktop frame.
/// - Atomic Frame-0 presentation (`presentsWithTransaction = true`) on direct playback.
/// - Clean transparent end-frame and 10-second delayed VRAM reclamation while idle.
final class OverlayPanel: NSPanel, MTKViewDelegate {
    private let mtkView: MTKView
    private var job: OverlayJob?
    private var pipeline: MTLRenderPipelineState?
    private var uniforms = ExitUniforms()
    private var start: CFTimeInterval = 0
    private var duration: Double = 1
    private var frames = 0
    private var playGeneration: UInt64 = 0
    private(set) var isStaged = false
    private var stageTimeoutWork: DispatchWorkItem?
    private var idleReclaimWork: DispatchWorkItem?
    private static let debug = ProcessInfo.processInfo.environment["FOLIO_DEBUG"] != nil
        || ProcessInfo.processInfo.environment["EXIT_DEBUG"] != nil
    var onFinish: ((OverlayPanel) -> Void)?

    init() {
        mtkView = MTKView(frame: .zero, device: Renderer.shared.device)
        super.init(contentRect: CGRect(x: 0, y: 0, width: 10, height: 10),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = true
        level = .statusBar
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        animationBehavior = .none
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]

        mtkView.colorPixelFormat = .bgra8Unorm
        mtkView.framebufferOnly = true
        mtkView.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        mtkView.layer?.isOpaque = false
        if let metalLayer = mtkView.layer as? CAMetalLayer {
            metalLayer.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
            metalLayer.allowsNextDrawableTimeout = true
        }
        mtkView.autoResizeDrawable = false
        mtkView.isPaused = true
        mtkView.enableSetNeedsDisplay = false
        mtkView.delegate = self
        contentView = mtkView
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    var isBusy: Bool { job != nil }
    var currentWindowID: CGWindowID? { job?.windowID }
    var currentEffectName: String? { job?.effect.meta.displayName }
    var currentHasSnapshot: Bool { job?.hasSnapshot ?? false }

    /// Starts playing `job` immediately from exact `progress = 0`.
    @discardableResult
    func play(_ job: OverlayJob) -> Bool {
        guard presentFrameZero(job, staged: false) else { return false }
        if let metalLayer = mtkView.layer as? CAMetalLayer {
            metalLayer.presentsWithTransaction = false
        }
        start = CACurrentMediaTime()
        frames = 1
        mtkView.isPaused = false
        return true
    }

    /// Pre-stages pixel-identical Frame 0 (`progress = 0, shadow = 0`, paused) BEFORE the real window closes.
    /// Automatically cancels cleanly if the window does not vanish within `timeout`.
    @discardableResult
    func stage(_ job: OverlayJob, autoCancelAfter timeout: TimeInterval) -> Bool {
        guard presentFrameZero(job, staged: true) else { return false }
        isStaged = true
        let gen = playGeneration
        stageTimeoutWork?.cancel()
        let cancelWork = DispatchWorkItem { [weak self] in
            self?.cancelStaged(expectedGeneration: gen)
        }
        stageTimeoutWork = cancelWork
        DispatchQueue.main.asyncAfter(deadline: .now() + timeout, execute: cancelWork)
        return true
    }

    /// Promotes a pre-staged Frame-0 panel into live animation the instant the real window disappears.
    /// Returns `true` if this panel was staged and has now begun animating.
    @discardableResult
    func promoteStaged(event: WindowEvent, shadow: Bool) -> Bool {
        guard isStaged, job != nil, pipeline != nil else { return false }
        stageTimeoutWork?.cancel()
        stageTimeoutWork = nil
        isStaged = false
        uniforms.event = Int32(event.rawValue)
        uniforms.shadow = shadow && event != .open ? 1 : 0
        if let metalLayer = mtkView.layer as? CAMetalLayer {
            metalLayer.presentsWithTransaction = false
        }
        start = CACurrentMediaTime()
        frames = 1
        mtkView.isPaused = false
        return true
    }

    /// Silently removes a pre-staged panel if the real window stayed open (e.g. Save dialog or canceled click).
    func cancelStaged(expectedGeneration: UInt64? = nil) {
        if let expectedGeneration, expectedGeneration != playGeneration { return }
        guard isStaged else { return }
        stop(expectedGeneration: playGeneration)
    }

    /// Shared atomic Frame-0 encoder + CoreAnimation transaction commit.
    private func presentFrameZero(_ job: OverlayJob, staged: Bool) -> Bool {
        guard let pipeline = job.effect.pipeline else { return false }
        let winAK = ScreenGeometry.toAppKit(job.frame)
        guard let screen = ScreenGeometry.screen(for: winAK) else { return false }
        let scale = screen.backingScaleFactor

        var canvas: CGRect
        if let pad = job.effect.meta.padding {
            canvas = winAK.insetBy(dx: -pad, dy: -pad).intersection(screen.frame)
        } else {
            canvas = screen.frame
        }
        canvas = canvas.integral
        guard canvas.width >= 1, canvas.height >= 1 else { return false }

        idleReclaimWork?.cancel()
        idleReclaimWork = nil
        stageTimeoutWork?.cancel()
        stageTimeoutWork = nil

        playGeneration &+= 1
        isStaged = false
        self.job = job
        self.pipeline = pipeline
        duration = max(0.1, job.effect.meta.duration / max(job.speed, 0.1))

        alphaValue = 0
        setFrame(canvas, display: false)
        mtkView.frame = CGRect(origin: .zero, size: canvas.size)
        mtkView.drawableSize = CGSize(width: canvas.width * scale, height: canvas.height * scale)
        mtkView.preferredFramesPerSecond = screen.maximumFramesPerSecond

        var u = ExitUniforms()
        u.size = SIMD2(Float(canvas.width * scale), Float(canvas.height * scale))
        u.win = SIMD4(Float((winAK.minX - canvas.minX) * scale), Float((canvas.maxY - winAK.maxY) * scale),
                      Float(winAK.width * scale), Float(winAK.height * scale))
        let cur = ScreenGeometry.toAppKit(job.cursor)
        u.cursor = SIMD2(Float((cur.x - canvas.minX) * scale), Float((canvas.maxY - cur.y) * scale))
        u.progress = 0
        u.time = 0
        u.duration = Float(duration)
        u.seed = Float.random(in: 0..<1)
        u.scale = Float(scale)
        u.event = Int32(job.event.rawValue)
        u.hasSnapshot = job.hasSnapshot ? 1 : 0
        u.corner = Float(job.cornerRadius * scale)
        // While staged over the still-live real window, keep synthetic shadow off so edges match 100% invisibly.
        u.shadow = (!staged && job.shadow && job.event != .open) ? 1 : 0
        if let accent = NSColor.controlAccentColor.usingColorSpace(.sRGB) {
            u.accent = SIMD4(Float(accent.redComponent), Float(accent.greenComponent), Float(accent.blueComponent), 1)
        }
        uniforms = u

        guard let metalLayer = mtkView.layer as? CAMetalLayer else {
            self.job = nil
            self.pipeline = nil
            return false
        }
        metalLayer.colorspace = job.colorSpace ?? screen.colorSpace?.cgColorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)
        metalLayer.contentsScale = scale
        metalLayer.presentsWithTransaction = true

        guard let drawable = metalLayer.nextDrawable(),
              let cb = Renderer.shared.queue.makeCommandBuffer() else {
            metalLayer.presentsWithTransaction = false
            self.job = nil
            self.pipeline = nil
            return false
        }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = drawable.texture
        guard Renderer.shared.encode(pipeline, uniforms: uniforms, texture: job.texture, pass: pass, commandBuffer: cb) else {
            metalLayer.presentsWithTransaction = false
            self.job = nil
            self.pipeline = nil
            return false
        }
        EffectGuard.watch(cb, effect: job.effect)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        cb.commit()
        cb.waitUntilScheduled()
        drawable.present()
        alphaValue = 1
        orderFrontRegardless()
        CATransaction.commit()
        return true
    }

    func stop(expectedGeneration: UInt64? = nil) {
        if let expectedGeneration, expectedGeneration != playGeneration { return }
        let wasActive = job != nil || !mtkView.isPaused || isStaged
        if Self.debug, let job, !isStaged {
            let elapsed = CACurrentMediaTime() - start
            print(String(format: "[overlay] %@ %d frames in %.2fs (%.0f fps) canvas %.0fx%.0f",
                         job.effect.id, frames, elapsed, Double(frames) / max(elapsed, 0.001), frame.width, frame.height))
        }
        stageTimeoutWork?.cancel()
        stageTimeoutWork = nil
        playGeneration &+= 1
        let genAfterStop = playGeneration
        isStaged = false
        mtkView.isPaused = true
        alphaValue = 0
        orderOut(nil)
        job = nil
        pipeline = nil

        idleReclaimWork?.cancel()
        let reclaim = DispatchWorkItem { [weak self] in
            guard let self, self.playGeneration == genAfterStop, self.job == nil else { return }
            self.mtkView.drawableSize = CGSize(width: 4, height: 4)
            self.mtkView.releaseDrawables()
        }
        idleReclaimWork = reclaim
        DispatchQueue.main.asyncAfter(deadline: .now() + 10.0, execute: reclaim)

        if wasActive {
            onFinish?(self)
        }
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        guard let job, let pipeline, !isStaged else { return }
        let gen = playGeneration
        if !job.effect.isReady {
            mtkView.isPaused = true
            DispatchQueue.main.async { [weak self] in self?.stop(expectedGeneration: gen) }
            return
        }
        let elapsed = CACurrentMediaTime() - start
        let progress = elapsed / duration

        if progress >= 1.0 {
            mtkView.isPaused = true
            if let pass = view.currentRenderPassDescriptor,
               let drawable = view.currentDrawable,
               let cb = Renderer.shared.queue.makeCommandBuffer() {
                uniforms.progress = 1.0
                uniforms.time = Float(duration)
                if Renderer.shared.encode(pipeline, uniforms: uniforms, texture: job.texture, pass: pass, commandBuffer: cb) {
                    drawable.addPresentedHandler { [weak self] _ in
                        DispatchQueue.main.async { self?.stop(expectedGeneration: gen) }
                    }
                    cb.present(drawable)
                    cb.commit()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.10) { [weak self] in
                        self?.stop(expectedGeneration: gen)
                    }
                    return
                }
            }
            alphaValue = 0
            DispatchQueue.main.async { [weak self] in self?.stop(expectedGeneration: gen) }
            return
        }

        guard let pass = view.currentRenderPassDescriptor,
              let drawable = view.currentDrawable,
              let cb = Renderer.shared.queue.makeCommandBuffer() else { return }
        uniforms.progress = Float(progress)
        uniforms.time = Float(elapsed)
        guard Renderer.shared.encode(pipeline, uniforms: uniforms, texture: job.texture, pass: pass, commandBuffer: cb) else { return }
        EffectGuard.watch(cb, effect: job.effect)
        cb.present(drawable)
        cb.commit()
        frames += 1
    }
}

/// Keeps a small pool of overlay panels supporting both direct playback and zero-gap Pre-Staging.
final class OverlayController {
    private var idle: [OverlayPanel] = []
    private var active: [OverlayPanel] = []
    private let maxConcurrent = 6
    private let maxIdle = 3

    func prewarm(count: Int = 2) {
        while idle.count < min(count, maxIdle) {
            let p = makePanel()
            p.setFrame(CGRect(x: -20000, y: -20000, width: 4, height: 4), display: false)
            p.alphaValue = 0
            p.orderFrontRegardless()
            p.orderOut(nil)
            idle.append(p)
        }
    }

    func play(_ job: OverlayJob) {
        replaceMatching(windowID: job.windowID)
        evictIfFull()
        let panel = idle.popLast() ?? makePanel()
        if panel.play(job) {
            active.append(panel)
        } else {
            recycle(panel)
        }
    }

    @discardableResult
    func stage(_ job: OverlayJob, autoCancelAfter timeout: TimeInterval) -> Bool {
        replaceMatching(windowID: job.windowID)
        evictIfFull()
        let panel = idle.popLast() ?? makePanel()
        if panel.stage(job, autoCancelAfter: timeout) {
            active.append(panel)
            return true
        } else {
            recycle(panel)
            return false
        }
    }

    /// Promotes a staged panel for `windowID` into live playback. Returns `(effectName, hasSnapshot)` on success.
    func promoteStaged(windowID: CGWindowID, event: WindowEvent, shadow: Bool) -> (effectName: String?, hasSnapshot: Bool)? {
        guard let panel = active.first(where: { $0.currentWindowID == windowID && $0.isStaged }) else { return nil }
        let name = panel.currentEffectName
        let hasSnap = panel.currentHasSnapshot
        return panel.promoteStaged(event: event, shadow: shadow) ? (name, hasSnap) : nil
    }

    func cancelStaged(windowID: CGWindowID? = nil) {
        let staged = active.filter { p in
            p.isStaged && (windowID == nil || p.currentWindowID == windowID)
        }
        for p in staged {
            active.removeAll { $0 === p }
            p.cancelStaged()
            recycle(p)
        }
    }

    var activeCount: Int { active.count }

    func stopAll() {
        let running = active
        active.removeAll()
        for p in running {
            p.stop()
            recycle(p)
        }
    }

    private func replaceMatching(windowID: CGWindowID?) {
        guard let wid = windowID else { return }
        let matching = active.filter { $0.currentWindowID == wid }
        for existing in matching {
            active.removeAll { $0 === existing }
            existing.stop()
            recycle(existing)
        }
    }

    private func evictIfFull() {
        while active.count >= maxConcurrent {
            let oldest = active.removeFirst()
            oldest.stop()
            recycle(oldest)
        }
    }

    private func recycle(_ panel: OverlayPanel) {
        if idle.count < maxIdle && !idle.contains(where: { $0 === panel }) {
            idle.append(panel)
        }
    }

    private func makePanel() -> OverlayPanel {
        let p = OverlayPanel()
        p.onFinish = { [weak self] panel in
            guard let self else { return }
            self.active.removeAll { $0 === panel }
            self.recycle(panel)
        }
        return p
    }
}
