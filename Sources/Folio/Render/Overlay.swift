import AppKit
import Metal
import MetalKit
import QuartzCore

extension MTKView {
    /// A paused MTKView may defer applying drawableSize until its next draw.
    /// Frame zero and auxiliary screens acquire directly from the layer.
    @MainActor func setOverlayDrawableSize(_ size: CGSize) {
        if drawableSize != size { drawableSize = size }
        if let metal = layer as? CAMetalLayer, metal.drawableSize != size {
            metal.drawableSize = size
        }
    }
}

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
    /// First observed disappearance in the same clock domain as presentedTime.
    var eventTime: CFTimeInterval? = nil
    var foregroundQuit = false
}

/// One native-density drawable per participating display. Only the primary
/// surface has a running MTKView, the others are presented by that same clock.
private class OverlaySurface: NSPanel {
    let mtkView: MTKView
    let pass = MTLRenderPassDescriptor()
    var tileOrigin = SIMD2<Float>.zero
    var tileScale: Float = 1
    private(set) var auxiliary: AuxiliaryDrawableSlot?
    private var nativeSize = CGSize.zero
    private var nativeTileScale: Float = 1
    var backingBytes: Int {
        let size = mtkView.drawableSize
        let count = (mtkView.layer as? CAMetalLayer)?.maximumDrawableCount ?? 3
        return Int(size.width * size.height) * 4 * count
    }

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
        contentView = mtkView
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    func configure(_ tile: OverlayLayout.Tile, scale: CGFloat, colorSpace: CGColorSpace, quality: CGFloat) {
        alphaValue = 0
        nativeTileScale = tile.pixelScale
        tileOrigin = tile.origin
        setFrame(tile.frame, display: false)
        mtkView.frame = CGRect(origin: .zero, size: tile.frame.size)
        nativeSize = CGSize(width: tile.frame.width * scale, height: tile.frame.height * scale)
        if let layer = mtkView.layer as? CAMetalLayer {
            layer.colorspace = colorSpace
            layer.contentsScale = scale
            layer.presentsWithTransaction = true
        }
        resizeDrawable(quality)
    }

    func resizeDrawable(_ quality: CGFloat) {
        tileScale = nativeTileScale / Float(quality)
        let size = CGSize(width: max(1, (nativeSize.width * quality).rounded()),
                          height: max(1, (nativeSize.height * quality).rounded()))
        let prefetch = auxiliary != nil
        auxiliary = nil
        mtkView.setOverlayDrawableSize(size)
        if prefetch { startPrefetch() }
    }

    func startPrefetch() {
        guard let layer = mtkView.layer as? CAMetalLayer else { return }
        auxiliary = AuxiliaryDrawableSlot(layer: layer, size: mtkView.drawableSize)
    }

    func releaseBuffers() {
        // Shrink the hidden AppKit backing store too. Releasing only Metal's
        // drawables can leave the last Retina-sized window surface resident.
        auxiliary = nil
        guard !isVisible else { return }
        let tiny = CGSize(width: 4, height: 4)
        if frame.size != tiny { setFrame(CGRect(origin: frame.origin, size: tiny), display: false) }
        mtkView.frame = CGRect(origin: .zero, size: tiny)
        mtkView.setOverlayDrawableSize(tiny)
        mtkView.releaseDrawables()
    }
}

/// One logical animation. Its tiles share a snapshot, seed, cursor, progress,
/// command buffer, staging token, cancellation timeout and retirement path.
private final class OverlayPanel: OverlaySurface, MTKViewDelegate {
    private var otherSurfaces: [OverlaySurface] = []
    private var surfaces: [OverlaySurface] { [self] + otherSurfaces }
    private(set) var job: OverlayJob?
    private var layout: OverlayLayout?
    private var foregroundQuit = false
    private var cadence = SubmissionCadence(start: 0)
    private var pending: FrameZeroHandoff?
    private var quality: CGFloat = 1
    var onFootprintChange: (() -> Void)?
    var onOrdered: ((OverlayPanel) -> Void)?
    var waitingForStage: Bool { pending?.stageTimeout != nil }
    var drawableBytes: Int { surfaces.reduce(0) { $0 + $1.backingBytes } }
    var preparing: Bool { pending != nil }
    var surfacePixels: Int { layout?.surfacePixels ?? 0 }
    private var firstPresentation: FirstWindowPresentation?
    private var workload: WindowRenderMetrics.Workload?
    // Leave one drawable available for handoff. Never wait on the UI thread
    // for older live frames if the GPU falls behind.
    private let liveFrames = DispatchSemaphore(value: 2)
    private var pipeline: MTLRenderPipelineState?
    private var uniforms = ExitUniforms()
    private var start: CFTimeInterval = 0
    private var playback = ExitPlayback(duration: 1, lateTexture: false, observed: nil, now: 0)
    private var frames = 0
    private var playGeneration: UInt64 = 0
    private(set) var stageID: UUID?
    private(set) var isStaged = false {
        didSet {
            guard isStaged != oldValue, let id = currentWindowID else { return }
            stageID = isStaged ? UUID() : nil
            onStageChange?(id, stageID)
        }
    }
    var onStageChange: ((CGWindowID, UUID?) -> Void)?
    private var stageTimeoutWork: DispatchWorkItem?
    private var idleReclaimWork: DispatchWorkItem?
    private static let debug = ProcessInfo.processInfo.environment["FOLIO_DEBUG"] != nil
        || ProcessInfo.processInfo.environment["EXIT_DEBUG"] != nil
    var onFinish: ((OverlayPanel) -> Void)?

    override init() {
        super.init()
        mtkView.delegate = self
    }

    private func beginPlayback(eventTime: CFTimeInterval?) {
        for surface in surfaces {
            (surface.mtkView.layer as? CAMetalLayer)?.presentsWithTransaction = false
            if surface !== self { surface.startPrefetch() }
        }
        start = CACurrentMediaTime()
        if job?.windowID != nil && firstPresentation == nil {
            firstPresentation = FirstWindowPresentation(observed: job?.event == .open ? nil : eventTime, effectID: job?.effect.id ?? "")
        }
        cadence = SubmissionCadence(start: start)
        frames = 1
        mtkView.isPaused = false
    }

    func proposedLoad(_ budget: PerformanceBudget, foreground: Bool,
                      concurrent: Int) -> WindowRenderMetrics.Workload? {
        guard let layout, let job else { return nil }
        let base = layout.targetFPS(limit: budget.maxFPS)
        let limit = budget.playbackLimit(target: base, foreground: foreground, concurrent: concurrent, predicted: false)
        let target = limit < base ? layout.targetFPS(limit: limit) : base
        return WindowRenderMetrics.Workload(effect: job.effect.id, windowPixels: layout.windowPixels,
                                           surfacePixels: layout.surfacePixels, fps: target, concurrent: concurrent)
    }

    func adapt(_ budget: PerformanceBudget, proposed: WindowRenderMetrics.Workload,
               foreground: Bool, predicted: Bool, resolution: CGFloat) {
        guard let layout else { return }
        // The initial drawables remain immutable until the transaction has
        // presented every tile. Changes in scale never reset animation time.
        if quality != resolution && !isStaged && !preparing {
            quality = resolution
            for surface in surfaces { surface.resizeDrawable(quality) }
        }
        let limit = budget.playbackLimit(target: proposed.fps, foreground: foreground,
                                         concurrent: proposed.concurrent, predicted: predicted)
        let target = limit < proposed.fps ? layout.targetFPS(limit: limit) : proposed.fps
        workload = WindowRenderMetrics.Workload(effect: proposed.effect, windowPixels: layout.windowPixels,
                                                surfacePixels: layout.surfacePixels, fps: target,
                                                concurrent: proposed.concurrent, reduced: quality < 1)
        setFPS(target)
    }

    private func setFPS(_ target: Int) {
        guard mtkView.preferredFramesPerSecond != target else { return }
        mtkView.preferredFramesPerSecond = target
        // A deliberate change of cadence should not be recorded as a dropped frame.
        cadence = SubmissionCadence(start: CACurrentMediaTime())
    }

    var priority: OverlayPriority {
        guard let job else { return .preview }
        if isStaged || waitingForStage { return .staged }
        if foregroundQuit { return .foregroundQuit }
        return OverlayPriority.forPlayback(job)
    }

    var currentWindowID: CGWindowID? { job?.windowID }
    var currentEffectName: String? { job?.effect.meta.displayName }
    var currentHasSnapshot: Bool { job?.hasSnapshot ?? false }

    func restoreFront() {
        guard job != nil, !preparing else { return }
        for surface in surfaces where surface.isVisible { surface.orderFrontRegardless() }
    }

    private func showInitial(_ drawables: [CAMetalDrawable]?, handoff: FrameZeroHandoff,
                             generation: UInt64) {
        guard playGeneration == generation, pending === handoff else { return }
        guard let job, let drawables, drawables.count == surfaces.count,
              job.effect.pipeline === pipeline, handoff.canShow() else {
            stop(expectedGeneration: generation)
            return
        }
        // A direct exit already has visible motion in its initial drawable.
        // A staged frame is an unchanged photo and is measured only after promotion.
        if handoff.stageTimeout == nil, job.windowID != nil, job.event != .open, let driver = drawables.first {
            let tracker = FirstWindowPresentation(observed: job.eventTime, effectID: job.effect.id)
            firstPresentation = tracker
            tracker.watch(driver, submitted: handoff.submittedAt ?? CACurrentMediaTime())
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (surface, drawable) in zip(surfaces, drawables) {
            drawable.present()
            surface.alphaValue = 1
            surface.orderFrontRegardless()
        }
        onOrdered?(self)
        CATransaction.commit()
        pending = nil
        stageTimeoutWork?.cancel()
        stageTimeoutWork = nil
        if let timeout = handoff.stageTimeout {
            isStaged = true
            let work = DispatchWorkItem { [weak self] in self?.cancelStaged(expectedGeneration: generation) }
            stageTimeoutWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + timeout, execute: work)
        } else {
            beginPlayback(eventTime: job.eventTime)
        }
        handoff.finish(true)
        onFootprintChange?()
    }

    /// Promotes a pre-staged Frame-0 panel into live animation the instant the real window disappears.
    /// Returns `true` if this panel was staged and has now begun animating.
    @discardableResult
    func promoteStaged(event: WindowEvent, shadow: Bool, eventTime: CFTimeInterval?) -> Bool {
        guard isStaged, let job, job.event == event, let pipeline, job.effect.pipeline === pipeline else { return false }
        stageTimeoutWork?.cancel()
        stageTimeoutWork = nil
        isStaged = false
        uniforms.event = Int32(event.rawValue)
        uniforms.shadow = shadow && job.texture != nil && event != .open ? 1 : 0
        // On quit, the background windows may have started playback after
        // this foreground panel was staged. Restore their original stacking.
        if event == .quit {
            foregroundQuit = true
            for surface in surfaces { surface.orderFrontRegardless() }
        }
        beginPlayback(eventTime: eventTime)
        return true
    }

    /// Silently removes a pre-staged panel if the real window stayed open (e.g. Save dialog or canceled click).
    func cancelStaged(expectedGeneration: UInt64? = nil) {
        if let expectedGeneration, expectedGeneration != playGeneration { return }
        guard isStaged || waitingForStage else { return }
        stop(expectedGeneration: playGeneration)
    }

    /// Reserve all tiles as one logical window before asynchronous acquisition.
    func prepare(_ job: OverlayJob, handoff: FrameZeroHandoff, availableBytes: Int, foreground: Bool) -> Bool {
        let staged = handoff.stageTimeout != nil
        guard let pipeline = job.effect.pipeline else { return false }
        var u = ExitUniforms()
        u.event = Int32(job.event.rawValue)
        u.hasSnapshot = job.hasSnapshot ? 1 : 0
        if job.event != .open && job.texture == nil {
            u.useLightweightExit(for: job.effect)
        }
        if staged && (job.texture == nil || !job.hasSnapshot || job.effect.exitStyle == .particles) {
            return false
        }
        let winAK = ScreenGeometry.toAppKit(job.frame)
        let screens = NSScreen.screens
        let displays = screens.map {
            OverlayLayout.Display(frame: $0.frame, scale: $0.backingScaleFactor, fps: $0.maximumFramesPerSecond)
        }
        let padding = u.hasSnapshot == ExitUniforms.edgeGrains ? 112 : job.effect.meta.padding
        guard let layout = OverlayLayout(window: winAK, padding: padding, displays: displays) else { return false }
        let budget = PerformanceController.shared.current
        guard let initialQuality = RenderSizing.scale(pixels: layout.surfacePixels,
            available: availableBytes - (job.texture?.allocatedSize ?? 0),
            foreground: foreground || staged, mode: budget.mode,
            predicted: false, pressured: budget.adaptiveSaving) else { return false }
        quality = initialQuality
        let canvas = layout.canvas
        let scale = layout.scale

        idleReclaimWork?.cancel()
        idleReclaimWork = nil
        stageTimeoutWork?.cancel()
        stageTimeoutWork = nil

        playGeneration &+= 1
        isStaged = false
        self.job = job
        self.pipeline = pipeline
        self.layout = layout
        foregroundQuit = job.foregroundQuit && job.event == .quit
        let textured = job.texture != nil && job.effect.exitStyle != .particles
        playback = ExitPlayback(duration: job.effect.meta.playbackDuration(speed: job.speed),
                                lateTexture: !staged && job.windowID != nil && job.event != .open && textured,
                                observed: job.eventTime, now: handoff.started)

        let colorSpace = job.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!
        otherSurfaces = layout.tiles.dropFirst().map { _ in OverlaySurface() }
        for (surface, tile) in zip(surfaces, layout.tiles) {
            surface.configure(tile, scale: displays[tile.displayIndex].scale, colorSpace: colorSpace, quality: quality)
        }
        setFPS(layout.targetFPS(limit: PerformanceController.shared.current.maxFPS))

        u.params = EffectParameters.values(for: job.effect)
        u.size = SIMD2(Float(canvas.width * scale), Float(canvas.height * scale))
        u.win = SIMD4(Float((winAK.minX - canvas.minX) * scale), Float((canvas.maxY - winAK.maxY) * scale),
                      Float(winAK.width * scale), Float(winAK.height * scale))
        let cur = ScreenGeometry.toAppKit(job.cursor)
        u.cursor = SIMD2(Float((cur.x - canvas.minX) * scale), Float((canvas.maxY - cur.y) * scale))
        let initial = playback.phase(at: 0)
        u.progress = initial.progress
        u.time = initial.time
        u.duration = Float(playback.duration)
        u.seed = Float.random(in: 0..<1)
        u.scale = Float(scale)
        u.corner = Float(job.cornerRadius * scale)
        // While staged over the still-live real window, keep synthetic shadow off so edges match 100% invisibly.
        u.shadow = (!staged && textured && job.shadow && job.event != .open) ? 1 : 0
        if let accent = NSColor.controlAccentColor.usingColorSpace(.sRGB) {
            u.accent = SIMD4(Float(accent.redComponent), Float(accent.greenComponent), Float(accent.blueComponent), 1)
        }
        uniforms = u

        let tiles = surfaces.compactMap { surface -> InitialTile? in
            guard let layer = surface.mtkView.layer as? CAMetalLayer else { return nil }
            var tile = u
            tile.tileScale = surface.tileScale
            tile.tileOrigin = surface.tileOrigin
            return InitialTile(layer: layer, size: surface.mtkView.drawableSize, uniforms: tile, opacity: initial.opacity)
        }
        guard tiles.count == surfaces.count, handoff.canShow() else {
            stop()
            return false
        }
        let generation = playGeneration
        pending = handoff
        let timeout = DispatchWorkItem { [weak self, weak handoff] in
            guard let self, let handoff, self.pending === handoff else { return }
            self.stop(expectedGeneration: generation)
        }
        stageTimeoutWork = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0, handoff.deadline - CACurrentMediaTime()), execute: timeout)
        Renderer.shared.scheduleInitial(tiles, pipeline: pipeline, texture: job.texture,
                                        monitor: job.effect.monitor, handoff: handoff) { [weak self] drawables in
            self?.showInitial(drawables, handoff: handoff, generation: generation)
        }
        return true
    }

    /// Acquire and encode every tile before committing. A missing drawable
    /// skips the entire frame so adjacent displays never advance independently.
    private func encodeFrame(opacity: Float) -> (MTLCommandBuffer, [CAMetalDrawable])? {
        guard let job, let pipeline, otherSurfaces.allSatisfy({ $0.auxiliary?.available == true }),
              let cb = Renderer.shared.queue.makeCommandBuffer() else { return nil }
        var drawables: [CAMetalDrawable] = []
        drawables.reserveCapacity(1 + otherSurfaces.count)
        for index in 0...otherSurfaces.count {
            let surface = index == 0 ? self : otherSurfaces[index - 1]
            let drawable = surface === self ? mtkView.currentDrawable : surface.auxiliary?.take()
            guard let drawable else { return nil }
            var u = uniforms
            u.tileOrigin = surface.tileOrigin
            u.tileScale = surface.tileScale
            let pass = surface.pass
            pass.colorAttachments[0].texture = drawable.texture
            // The encoder snapshots the descriptor. Reuse it without pinning
            // the drawable through the next frame or through an idle period.
            defer { pass.colorAttachments[0].texture = nil }
            guard Renderer.shared.encode(pipeline, uniforms: u, texture: job.texture, pass: pass,
                                         commandBuffer: cb, opacity: opacity)
            else { return nil }
            drawables.append(drawable)
        }
        EffectGuard.watch(cb, effect: job.effect)
        return (cb, drawables)
    }

    func stop(expectedGeneration: UInt64? = nil) {
        if let expectedGeneration, expectedGeneration != playGeneration { return }
        let wasActive = job != nil || !mtkView.isPaused || isStaged
        if Self.debug, let job, !isStaged, !preparing {
            let elapsed = CACurrentMediaTime() - start
            print(String(format: "[overlay] %@ %d frames in %.2fs (%.0f fps) canvas %.0fx%.0f",
                         job.effect.id, frames, elapsed, Double(frames) / max(elapsed, 0.001), frame.width, frame.height))
        }
        stageTimeoutWork?.cancel()
        stageTimeoutWork = nil
        let cancelled = pending
        pending = nil
        playGeneration &+= 1
        isStaged = false
        mtkView.isPaused = true
        for surface in surfaces {
            surface.alphaValue = 0
            surface.orderOut(nil)
            if surface !== self { surface.releaseBuffers() }
        }
        otherSurfaces.removeAll()
        layout = nil
        workload = nil
        firstPresentation?.end()
        firstPresentation = nil
        job = nil
        pipeline = nil
        if wasActive { onFinish?(self) }
        cancelled?.finish(false)
    }

    func reclaim(after delay: TimeInterval) {
        idleReclaimWork?.cancel()
        guard delay > 0 else {
            idleReclaimWork = nil
            releaseBuffers()
            return
        }
        let genAfterStop = playGeneration
        let reclaim = DispatchWorkItem { [weak self] in
            guard let self, self.playGeneration == genAfterStop, self.job == nil else { return }
            self.releaseBuffers()
            self.onFootprintChange?()
        }
        idleReclaimWork = reclaim
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: reclaim)
    }

    /// A shrunken CAMetalLayer may retain a full-size IOSurface pool until
    /// its next resize. A retired panel will never be handed out again.
    func retire() {
        guard job == nil, !isVisible, mtkView.isPaused else { return }
        reclaim(after: 0)
        mtkView.delegate = nil
        contentView = nil
        close()
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        guard let job, let pipeline, !isStaged, !preparing else { return }
        let gen = playGeneration
        if job.effect.pipeline !== pipeline {
            mtkView.isPaused = true
            DispatchQueue.main.async { [weak self] in self?.stop(expectedGeneration: gen) }
            return
        }
        let elapsed = CACurrentMediaTime() - start
        let phase = playback.phase(at: elapsed)
        let ending = elapsed >= playback.duration
        if ending { mtkView.isPaused = true }
        guard liveFrames.wait(timeout: .now()) == .success else {
            if ending { DispatchQueue.main.async { [weak self] in self?.stop(expectedGeneration: gen) } }
            return
        }
        uniforms.progress = phase.progress
        uniforms.time = phase.time
        guard let (cb, drawables) = encodeFrame(opacity: phase.opacity) else {
            liveFrames.signal()
            if ending { DispatchQueue.main.async { [weak self] in self?.stop(expectedGeneration: gen) } }
            return
        }
        let targetFPS = mtkView.preferredFramesPerSecond
        let missed: Int?
        if ending {
            missed = nil
            drawables.first?.addPresentedHandler { [weak self] _ in
                DispatchQueue.main.async { self?.stop(expectedGeneration: gen) }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.10) { [weak self] in
                self?.stop(expectedGeneration: gen)
            }
        } else if job.windowID != nil {
            let now = CACurrentMediaTime()
            missed = cadence.submit(at: now, fps: targetFPS)
        } else {
            missed = nil
        }
        cb.addCompletedHandler { [liveFrames, workload] command in
            liveFrames.signal()
            if let missed {
                WindowRenderMetrics.shared.record(command: command, missed: missed,
                                                  targetFPS: targetFPS, workload: workload)
            }
        }
        if !ending, let first = drawables.first { firstPresentation?.watch(first) }
        for drawable in drawables { cb.present(drawable) }
        cb.commit()
        frames += 1
    }
}

/// Lowest priority first. A background quit callback must not evict the
/// staged front window or replace its animation just after promotion.
enum OverlayPriority: Int {
    case preview, opening, backgroundQuit, exit, foregroundQuit, staged

    static func forPlayback(_ job: OverlayJob) -> Self {
        guard job.windowID != nil else { return .preview }
        return forWindow(job.event, foregroundQuit: job.foregroundQuit)
    }

    static func forWindow(_ event: WindowEvent, foregroundQuit: Bool) -> Self {
        if event == .quit { return foregroundQuit ? .foregroundQuit : .backgroundQuit }
        return event == .open ? .opening : .exit
    }

    static func canAdmit(_ incoming: Self, among active: [Self], limit: Int) -> Bool {
        let protected = active.lazy.filter { $0 == .staged || $0.rawValue > incoming.rawValue }.count
        return protected < limit
    }

    static func victim(in active: [Self], for incoming: Self?) -> Int? {
        guard let index = active.indices.min(by: { active[$0].rawValue < active[$1].rawValue }),
              active[index] != .staged else { return nil }
        if let incoming, incoming.rawValue < active[index].rawValue { return nil }
        return index
    }
}

/// Limits apply to logical windows. A window spanning two displays is always
/// animated or retired as a unit, and consumes just one slot.
final class OverlayController {
    var onStageChange: ((CGWindowID, UUID?) -> Void)?
    private var idle: [OverlayPanel] = []
    private var active: [OverlayPanel] = []
    private var budgetObserver: NSObjectProtocol?
    private var poolExpiry: DispatchWorkItem?
    private var poolEpoch: UInt64 = 0
    private var budget: PerformanceBudget { PerformanceController.shared.current }

    init() {
        budgetObserver = NotificationCenter.default.addObserver(forName: .folioPerformanceDidChange,
                                                               object: nil, queue: .main) { [weak self] _ in
            self?.applyBudget()
        }
    }

    deinit {
        if let budgetObserver { NotificationCenter.default.removeObserver(budgetObserver) }
    }

    private var maxIdle: Int {
        let current = budget
        if current.pressured { return 0 }
        if current.adaptiveSaving { return 1 }
        switch current.mode {
        case .smooth: return 3
        case .balanced: return 2
        case .economy: return 1
        }
    }

    private var idleDelay: TimeInterval {
        let current = budget
        if current.pressured || current.adaptiveSaving { return 0 }
        switch current.mode {
        case .smooth: return 10
        case .balanced: return 3
        case .economy: return 0
        }
    }

    private func applyBudget() {
        let current = budget
        _ = trim(to: current.maxAnimations, for: nil)
        updatePlayback()
        let keep = maxIdle
        while idle.count > keep { idle.removeLast().retire() }
        for panel in idle { panel.reclaim(after: idleDelay) }
        report()
    }

    /// Drawable pools are estimates. Count each retained texture once even
    /// when a snapshot is shared by all display tiles or multiple jobs.
    var renderBytes: Int {
        var seen = Set<ObjectIdentifier>()
        var bytes = idle.reduce(0) { $0 + $1.drawableBytes }
        for panel in active {
            bytes += panel.drawableBytes
            if let texture = panel.job?.texture, seen.insert(ObjectIdentifier(texture)).inserted {
                bytes += texture.allocatedSize
            }
        }
        return bytes
    }

    private func report() { ResourceBudget.shared.report(.render, bytes: renderBytes) }

    func releaseIdleBuffers() {
        for panel in idle { panel.reclaim(after: 0) }
        report()
    }

    /// An opening animation can still hold its snapshot and full-size backing
    /// when the same window closes. Preserve staged exits and other windows.
    func releaseForExit(windowID: CGWindowID) {
        for panel in active.filter({ $0.currentWindowID == windowID && $0.job?.event == .open }) {
            panel.stop()
        }
        releaseIdleBuffers()
    }

    /// Leave panels warm between related events, then release the layers
    /// themselves. Keep active, pending and already-promoted jobs untouched.
    func discardIdlePanels() {
        poolEpoch &+= 1
        poolExpiry?.cancel()
        poolExpiry = nil
        let expired = idle
        idle.removeAll()
        for panel in expired { panel.retire() }
        report()
    }

    private func schedulePoolExpiry() {
        poolExpiry?.cancel()
        poolEpoch &+= 1
        let epoch = poolEpoch
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.poolEpoch == epoch else { return }
            self.discardIdlePanels()
        }
        poolExpiry = work
        let delay: TimeInterval = budget.adaptiveSaving ? 6 : budget.mode == .smooth ? 30 : 12
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private var balancing = false

    /// Reconsider only at window or policy transitions. No lookup or sorting
    /// is required on each UI frame. The highest-priority, newest job leads.
    private func updatePlayback() {
        guard !balancing else { return }
        balancing = true
        defer { balancing = false; report() }
        guard !active.isEmpty else { return }
        let current = budget
        let ordered = active.reversed().sorted { $0.priority.rawValue > $1.priority.rawValue }
        let front = ordered.first
        let loads = ordered.compactMap { panel -> (OverlayPanel, WindowRenderMetrics.Workload)? in
            guard let load = panel.proposedLoad(current, foreground: panel === front,
                                                concurrent: active.count) else { return nil }
            return (panel, load)
        }
        let real = loads.compactMap { panel, load in panel.currentWindowID == nil ? nil : load }
        let predicted = current.mode == .balanced && WindowRenderMetrics.shared.predictsOverload(real)
        let capacity = ResourceBudget.shared.available(.render)
        if renderBytes > capacity { releaseIdleBuffers() }
        var remaining = capacity - idle.reduce(0) { $0 + $1.drawableBytes }
        var seen = Set<ObjectIdentifier>()
        var retire: [OverlayPanel] = []
        for (panel, load) in loads {
            let protected = panel.isStaged || panel.waitingForStage ||
                (panel === front && panel.priority != .backgroundQuit)
            let texture = panel.job?.texture
            let textureBytes = texture.flatMap { seen.contains(ObjectIdentifier($0)) ? nil : $0.allocatedSize } ?? 0
            let usable = remaining - textureBytes
            guard let factor = RenderSizing.scale(pixels: panel.surfacePixels, available: usable,
                    foreground: protected, mode: current.mode, predicted: predicted, pressured: current.adaptiveSaving),
                  protected || !panel.preparing || panel.drawableBytes <= usable else {
                retire.append(panel)
                continue
            }
            panel.adapt(current, proposed: load, foreground: protected, predicted: predicted, resolution: factor)
            if let texture { seen.insert(ObjectIdentifier(texture)) }
            remaining -= textureBytes + panel.drawableBytes
        }
        for panel in retire { panel.stop() }
        if !retire.isEmpty { releaseIdleBuffers() }
    }

    func prewarm(count: Int = 2) {
        let limit = min(count, maxIdle)
        while idle.count < limit {
            let p = makePanel()
            p.setFrame(CGRect(x: -20000, y: -20000, width: 4, height: 4), display: false)
            p.alphaValue = 0
            p.orderFrontRegardless()
            p.orderOut(nil)
            idle.append(p)
        }
        report()
    }

    /// Check before drawing and uploading a large placeholder on the main
    /// thread. A matching panel is replaced by play() and needs no extra slot.
    func canPlay(windowID: CGWindowID, event: WindowEvent, foregroundQuit: Bool = false) -> Bool {
        let limit = budget.maxAnimations
        if active.count < limit { return true }
        let occupied = active.filter { $0.currentWindowID != windowID }.map(\.priority)
        return OverlayPriority.canAdmit(.forWindow(event, foregroundQuit: foregroundQuit),
                                        among: occupied, limit: limit)
    }

    /// Return admission synchronously. The activity log and play count are
    /// updated only once all tiles have actually been ordered on screen.
    @discardableResult
    func play(_ job: OverlayJob, onPresented: (() -> Void)? = nil, onFailed: (() -> Void)? = nil) -> Bool {
        // A synchronous rejection is reported only by the return value, even
        // if rebalancing cancels a panel while admit() is still running.
        var admitted = false
        let handoff = FrameZeroHandoff(start: CACurrentMediaTime(), stageTimeout: nil,
                                      stillHeld: { true }) { shown in
            if shown { onPresented?() }
            else if admitted { onFailed?() }
        }
        admitted = admit(job, handoff: handoff)
        return admitted
    }

    @MainActor @discardableResult
    func stage(_ job: OverlayJob, autoCancelAfter timeout: TimeInterval,
               stillHeld: @escaping () -> Bool = { true }) async -> Bool {
        guard !Task.isCancelled, stillHeld() else { return false }
        return await withCheckedContinuation { continuation in
            let handoff = FrameZeroHandoff(start: CACurrentMediaTime(), stageTimeout: timeout,
                                          stillHeld: stillHeld) { continuation.resume(returning: $0) }
            if !admit(job, handoff: handoff) { handoff.finish(false) }
        }
    }

    private func admit(_ job: OverlayJob, handoff: FrameZeroHandoff) -> Bool {
        guard handoff.canShow() else { return false }
        let priority: OverlayPriority = handoff.stageTimeout == nil ? .forPlayback(job) : .staged
        replaceMatching(windowID: job.windowID)
        guard trim(to: budget.maxAnimations - 1, for: priority) else { return false }
        let panel = idle.popLast() ?? makePanel()
        let foreground = priority != .backgroundQuit && !active.contains { $0.priority.rawValue > priority.rawValue }
        if !idle.isEmpty { releaseIdleBuffers() }
        let available = ResourceBudget.shared.available(.render) - renderBytes
        guard panel.prepare(job, handoff: handoff, availableBytes: available, foreground: foreground)
        else { recycle(panel); report(); return false }
        active.append(panel)
        updatePlayback()
        return active.contains { $0 === panel }
    }

    func promoteStaged(windowID: CGWindowID, event: WindowEvent, shadow: Bool, eventTime: CFTimeInterval? = nil,
                       accept: (OverlayJob) -> Bool = { _ in true }) -> (effectName: String?, hasSnapshot: Bool)? {
        guard let panel = active.first(where: { $0.currentWindowID == windowID && $0.isStaged }) else { return nil }
        guard let job = panel.job, accept(job),
              panel.promoteStaged(event: event, shadow: shadow, eventTime: eventTime) else {
            panel.cancelStaged()
            return nil
        }
        updatePlayback()
        return (panel.currentEffectName, panel.currentHasSnapshot)
    }

    func cancelStaged(windowID: CGWindowID? = nil, matching stageID: UUID? = nil) {
        let staged = active.filter { p in
            (p.isStaged || p.waitingForStage) && (windowID == nil || p.currentWindowID == windowID)
                && (stageID == nil || p.stageID == stageID)
        }
        for panel in staged { panel.cancelStaged() }
    }

    var activeCount: Int { active.count }
    var idleCount: Int { idle.count }
    var activeEffectIDs: Set<String> { Set(active.compactMap { $0.job?.effect.id }) }

    func stopAll(releaseBuffers: Bool = false) {
        let running = active
        for panel in running { panel.stop() }
        if releaseBuffers { releaseIdleBuffers() }
    }

    private func replaceMatching(windowID: CGWindowID?) {
        guard let wid = windowID else { return }
        for panel in active.filter({ $0.currentWindowID == wid }) { panel.stop() }
    }

    /// Stop retires synchronously via onFinish. Unconfirmed handoffs are
    /// protected until their short cancellation timer or promotion.
    private func trim(to limit: Int, for incoming: OverlayPriority?) -> Bool {
        guard limit >= 0 else { return false }
        while active.count > limit {
            guard let victim = OverlayPriority.victim(in: active.map(\.priority), for: incoming) else { return false }
            active[victim].stop()
        }
        return true
    }

    private func recycle(_ panel: OverlayPanel) {
        guard !idle.contains(where: { $0 === panel }) else { return }
        guard idle.count < maxIdle else { panel.retire(); return }
        panel.reclaim(after: idleDelay)
        idle.append(panel)
        schedulePoolExpiry()
    }

    private func makePanel() -> OverlayPanel {
        let p = OverlayPanel()
        // Scheduling callbacks can arrive out of order. Keep a late background
        // quit below a foreground window that was staged or already promoted.
        p.onOrdered = { [weak self] panel in
            guard panel.priority == .backgroundQuit else { return }
            for other in self?.active ?? [] where other.priority.rawValue > panel.priority.rawValue {
                other.restoreFront()
            }
        }
        p.onFootprintChange = { [weak self] in
            self?.report()
            DispatchQueue.main.async { [weak self] in self?.updatePlayback() }
        }
        p.onStageChange = { [weak self] in self?.onStageChange?($0, $1) }
        p.onFinish = { [weak self] panel in
            guard let self, let index = self.active.firstIndex(where: { $0 === panel }) else { return }
            self.active.remove(at: index)
            self.recycle(panel)
            self.updatePlayback()
        }
        return p
    }
}
