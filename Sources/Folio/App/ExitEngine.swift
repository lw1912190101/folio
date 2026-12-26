import AppKit
import Combine
import Metal
import QuartzCore

/// Recent playback or skip event shown in Settings → System → Activity Diagnostics.
struct ActivityEntry: Identifiable {
    let id = UUID()
    let time: Date
    let appName: String
    let event: WindowEvent
    let effectName: String?
    enum Source {
        case snapshot, effectOnly, lightweight, placeholder

        static func resolve(samplesTexture: Bool, captured: Bool) -> Self {
            guard samplesTexture else { return .effectOnly }
            return captured ? .snapshot : .placeholder
        }
    }
    let source: Source
    var hasSnapshot: Bool { source == .snapshot }
    let skipReason: String?
    var sourceDetail: String? = nil
    var captureDetail: String? = nil
}

/// Wires window tracking, snapshots and overlays together and applies the user's rules.
final class ExitEngine: NSObject, ObservableObject, WindowTrackerDelegate, EventInterceptorDelegate {
    static let shared = ExitEngine()

    let tracker = WindowTracker()
    let interceptor = EventInterceptor()
    let snapshots = SnapshotService()
    let overlay = OverlayController()
    private let settings = Settings.shared
    private let library = EffectLibrary.shared

    @Published private(set) var recentActivity: [ActivityEntry] = []

    private(set) var running = false
    private var cancellables: Set<AnyCancellable> = []
    /// Tracks recent exit animations (close / quit / minimize) to prevent double playback; never polluted by `.open`.
    private var recentlyExited: [CGWindowID: Date] = [:]
    /// Monotonic per-window lifecycle epoch bumped on close/minimize/quit so late `.open` callbacks cannot replay.
    private var windowEpoch: [CGWindowID: UInt64] = [:]
    private var lastEffectID: String?
    private var focusCapture: DispatchWorkItem?
    private var refreshTimer: Timer?
    private var pauseResumeTimer: Timer?

    // State read from the event-tap thread.
    private let stateLock = NSLock()
    private var policy = CapturePolicy()
    private var closeInput = CloseInput()
    private var suspensions: Set<Suspension> = []  // main thread
    private enum Suspension { case sleeping, inactive, locked }
    private var buttonGeneration: UInt64 = 0
    private var buttonCheck: (point: CGPoint, started: Date, windows: [WindowInfo])?
    private struct ButtonTarget {
        let window: WindowInfo
        let point: CGPoint
        let start: Date
        let intent: Intent
        let capture: Task<Snapshot?, Never>?
    }
    private var button: ButtonTarget?
    private var shortcutGeneration: UInt64 = 0
    private var shortcutWindows: [WindowInfo] = []
    private var minimizeIntents: [CGWindowID: Date] = [:]
    private var quitIntent: (pid: pid_t, windowID: CGWindowID, time: Date)?
    private var lastTriggerCursor: (point: CGPoint, time: Date)?
    private var lastCloseShortcut: (windowID: CGWindowID, time: Date)?

    var cornerRadius: CGFloat {
        ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 26 ? 16 : 10
    }

    // MARK: Lifecycle

    /// Starts tracking. Requires Accessibility permission.
    func start() {
        guard !running, AX.isTrusted() else { return }
        running = true
        overlay.onStageChange = { [weak tracker] id, token in tracker?.setStage(token, for: id) }
        overlay.prewarm()
        tracker.delegate = self
        tracker.start()
        interceptor.tracker = tracker
        interceptor.delegate = self
        observeSession()
        applySettings()

        // Subscribe ONLY to settings that actually affect engine state (never re-run on `playCount += 1`).
        let engineChanges = Publishers.MergeMany([
            settings.$enabled.dropFirst().map { _ in () }.eraseToAnyPublisher(),
            settings.$pausedUntil.dropFirst().map { _ in () }.eraseToAnyPublisher(),
            settings.$lightweightEffects.dropFirst().map { _ in () }.eraseToAnyPublisher(),
            settings.$preciseCapture.dropFirst().map { _ in () }.eraseToAnyPublisher(),
            settings.$pauseInLowPowerMode.dropFirst().map { _ in () }.eraseToAnyPublisher(),
            settings.$shuffleExcluded.dropFirst().map { _ in () }.eraseToAnyPublisher(),
            settings.$refreshFocused.dropFirst().map { _ in () }.eraseToAnyPublisher(),
            settings.$assignments.dropFirst().map { _ in () }.eraseToAnyPublisher(),
            settings.$appOverrides.dropFirst().map { _ in () }.eraseToAnyPublisher(),
            settings.$passThroughApps.dropFirst().map { _ in () }.eraseToAnyPublisher(),
            settings.$excludedApps.dropFirst().map { _ in () }.eraseToAnyPublisher(),
            settings.$respectReduceMotion.dropFirst().map { _ in () }.eraseToAnyPublisher(),
            settings.$skipFullscreen.dropFirst().map { _ in () }.eraseToAnyPublisher(),
            settings.$minWindowSize.dropFirst().map { _ in () }.eraseToAnyPublisher(),
            library.objectWillChange.eraseToAnyPublisher(),
            NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification)
                .map { _ in () }.eraseToAnyPublisher()
        ])
        engineChanges
            .debounce(for: .milliseconds(15), scheduler: RunLoop.main)
            .sink { [weak self] _ in self?.applySettings() }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: .folioSceneDidChange)
            .sink { [weak self] _ in self?.applySettings() }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: .folioPerformanceDidChange)
            .sink { [weak self] _ in self?.applySettings() }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: Notification.Name.NSProcessInfoPowerStateDidChange)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.applySettings() }
            .store(in: &cancellables)

        NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didActivateApplicationNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.checkCaptureAccess() }
            .store(in: &cancellables)

        NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.activeSpaceDidChangeNotification)
            .sink { [weak self] _ in
                if Thread.isMainThread { self?.invalidateDisplay() }
                else { DispatchQueue.main.async { self?.invalidateDisplay() } }
            }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self else { return }
                // The old display clock may no longer produce a final frame.
                self.invalidateDisplay()
                self.applySettings()
                self.windowTracker(self.tracker, focusChangedTo: self.tracker.focusedWindow)
            }
            .store(in: &cancellables)

        log.info("engine started")
    }

    // A panel can join all Spaces. Cancel both pending and visible frames
    // before a snapshot from the previous desktop can be presented again.
    private func invalidateDisplay() {
        focusCapture?.cancel()
        stateLock.withLock {
            shortcutGeneration &+= 1
            buttonGeneration &+= 1
            shortcutWindows.removeAll()
            button = nil
            buttonCheck = nil
            quitIntent = nil
            minimizeIntents.removeAll()
            lastCloseShortcut = nil
            lastTriggerCursor = nil
            closeInput = CloseInput()
        }
        overlay.stopAll(releaseBuffers: true)
        snapshots.clearCache()
    }

    private func observeSession() {
        let workspace = NSWorkspace.shared.notificationCenter
        let distributed = DistributedNotificationCenter.default()
        let changes: [(NotificationCenter, Notification.Name, Suspension, Bool)] = [
            (workspace, NSWorkspace.screensDidSleepNotification, .sleeping, true),
            (workspace, NSWorkspace.screensDidWakeNotification, .sleeping, false),
            (workspace, NSWorkspace.sessionDidResignActiveNotification, .inactive, true),
            (workspace, NSWorkspace.sessionDidBecomeActiveNotification, .inactive, false),
            (distributed, Notification.Name("com.apple.screenIsLocked"), .locked, true),
            (distributed, Notification.Name("com.apple.screenIsUnlocked"), .locked, false)
        ]
        for (center, name, reason, suspended) in changes {
            center.publisher(for: name)
                .receive(on: DispatchQueue.main)
                .sink { [weak self] _ in
                    guard let self else { return }
                    if suspended { self.suspensions.insert(reason) } else { self.suspensions.remove(reason) }
                    self.applySettings()
                }
                .store(in: &cancellables)
        }
    }

    /// Catch changes on leaving System Settings and again before displaying a
    /// captured image. The periodic refresh covers a stationary foreground app.
    private func checkCaptureAccess() {
        guard stateLock.withLock({ policy.needsCollection }) else { return }
        let granted = SnapshotService.hasPermission
        if granted != snapshots.permitted { applySettings(captureAccess: granted) }
    }

    private func applySettings(captureAccess: Bool? = nil) {
        let scene = SceneController.shared.current
        let active = suspensions.isEmpty && !scene.pauseEffects && settings.isEffectivelyEnabled
            && !(settings.pauseInLowPowerMode && ProcessInfo.processInfo.isLowPowerModeEnabled)
            && !(settings.respectReduceMotion && NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        let accessChanged = active && snapshots.refreshPermission(captureAccess ?? SnapshotService.hasPermission)
        if accessChanged && !snapshots.permitted {
            focusCapture?.cancel()
            overlay.stopAll(releaseBuffers: true)
        }
        let budget = PerformanceController.shared.current
        if snapshots.setBudget(megabytes: budget.cacheLimitMB, pressured: budget.pressured) {
            focusCapture?.cancel()
            overlay.cancelStaged()
        }
        var ready: [WindowEvent: Set<String>] = [:], images: [WindowEvent: Set<String>] = [:]
        var randomEvents = Set<WindowEvent>(), imageShuffle = Set<WindowEvent>()
        var hybrids = Set<String>(), hybridShuffle = Set<WindowEvent>()
        for event in WindowEvent.allCases {
            let effects = library.readyEffects(for: event)
            let pool = library.shuffleCandidates(for: event, excluding: settings.shuffleExcluded)
            ready[event] = Set(effects.map(\.id))
            let needsImage = Set(effects.filter {
                $0.needsWindowImage(event, lightweight: settings.lightweightEffects, precise: settings.preciseCapture)
            }.map(\.id))
            if event != .open {
                hybrids.formUnion(effects.filter { $0.exitStyle == .hybrid }.map(\.id))
                if !pool.contains(where: { $0.exitStyle == .surface }) { hybridShuffle.insert(event) }
            }
            images[event] = needsImage
            if !pool.isEmpty { randomEvents.insert(event) }
            if pool.contains(where: { needsImage.contains($0.id) }) { imageShuffle.insert(event) }
        }
        let next = CapturePolicy(
            active: active, precise: settings.preciseCapture, reduceCaptures: scene.reduceCaptures,
            assignments: settings.assignments, overrides: settings.appOverrides,
            excluded: Set(settings.excludedApps), passThroughApps: settings.passThroughApps,
            minSide: CGFloat(settings.minWindowSize),
            fullscreenBounds: settings.skipFullscreen ? NSScreen.screens.map { ScreenGeometry.toGlobal($0.frame) } : [],
            readyIDs: ready, randomEvents: randomEvents, imageIDs: images,
            imageShuffle: imageShuffle, stageOnly: hybrids, stageOnlyShuffle: hybridShuffle,
            captureAllowed: snapshots.permitted,
            predictiveRefresh: settings.refreshFocused && !budget.pressured && !budget.adaptiveSaving)
        // Turning the last photographic assignment off invalidates queued
        // captures, releases SCWindow/texture caches and stops refresh work.
        snapshots.setCollectionEnabled(next.needsCollection)
        let needsTap = next.needsTap
        let previous = stateLock.withLock {
            let previous = policy
            policy = next
            if !needsTap || !next.needsExitCapture { closeInput = CloseInput() }
            if !needsTap {
                buttonGeneration &+= 1
                shortcutGeneration &+= 1
                button = nil
                buttonCheck = nil
                shortcutWindows = []
                quitIntent = nil
                minimizeIntents.removeAll()
            }
            return previous
        }
        let timing = CaptureTiming.current
        tracker.setPollingEnabled(next.needsTracking, interval: timing.polling)
        if next.needsTracking {
            if snapshots.permitted && !budget.pressured && !scene.reduceCaptures && next.needsExitCapture && !previous.needsExitCapture {
                Task { [session = snapshots.session] in await snapshots.refreshContent(force: true, session: session) }
            }
            // The first focus event can precede the first compiled pipeline.
            if let focused = tracker.focusedWindow, snapshots.permitted,
               next.needsSnapshot(focused), accessChanged || !previous.needsSnapshot(focused) {
                windowTracker(tracker, focusChangedTo: focused)
            }
            if !next.needsCollection {
                refreshTimer?.invalidate()
                refreshTimer = nil
            } else if refreshTimer?.timeInterval != timing.refresh {
                refreshTimer?.invalidate()
                refreshTimer = Timer.scheduledTimer(withTimeInterval: timing.refresh, repeats: true) { [weak self] _ in
                    self?.periodicRefresh()
                }
                refreshTimer?.tolerance = 0.4
            }
        } else {
            refreshTimer?.invalidate()
            refreshTimer = nil
            overlay.stopAll()
        }
        if !next.needsExitCapture {
            focusCapture?.cancel()
            if previous.needsExitCapture {
                overlay.cancelStaged()
                if next.needsCollection { snapshots.clearCache() }
            }
        }
        interceptor.setApproachEnabled(next.needsApproach)
        if needsTap {
            interceptor.start()
        } else {
            interceptor.stop()
            overlay.cancelStaged()
        }
        schedulePauseResumeTimer()
    }

    private func schedulePauseResumeTimer() {
        pauseResumeTimer?.invalidate()
        pauseResumeTimer = nil
        guard let until = settings.pausedUntil else { return }
        let remaining = until.timeIntervalSinceNow
        if remaining <= 0 {
            settings.pausedUntil = nil
            return
        }
        pauseResumeTimer = Timer.scheduledTimer(withTimeInterval: remaining + 0.1, repeats: false) { [weak self] _ in
            self?.settings.pausedUntil = nil
            self?.applySettings()
        }
    }

    private func periodicRefresh() {
        checkCaptureAccess()
        snapshots.pruneExpired()
        refreshIfNeeded()
    }

    /// Periodic probes catch scroll-only interaction. A delayed, throttled
    /// probe also catches short edits that finish between timer ticks.
    private func refreshIfNeeded(afterInputIn original: WindowInfo? = nil) {
        guard settings.refreshFocused, snapshots.permitted, let focused = tracker.focusedWindow,
              original.map({ $0.windowID == focused.windowID && $0.pid == focused.pid }) ?? true,
              stateLock.withLock({ !policy.reduceCaptures && policy.needsSnapshot(focused) &&
                  (original == nil || (policy.anticipatesClose(focused) && closeInput.quietForProbe(at: CACurrentMediaTime()))) }),
              tracker.isOnScreen(focused.windowID), !tracker.hasStage(focused.windowID),
              !snapshots.isCapturing(focused.windowID) else { return }
        let timing = CaptureTiming.current
        let lastInput = [CGEventType.keyDown, .leftMouseDown, .scrollWheel, .leftMouseDragged].map {
            CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0)
        }.min() ?? .infinity
        let frame = snapshots.recent(focused.windowID, frame: focused.frame, maxAge: SnapshotService.maxAge)
        guard CloseCapture.refreshNeeded(age: frame?.age, lastInput: lastInput,
                                         stable: frame?.isStable == true, timing: timing, afterBurst: original != nil)
        else { return }
        Task { [session = snapshots.session] in
            _ = await snapshots.capture(focused.windowID, intent: false, expectedFrame: focused.frame,
                                        reusingWithin: timing.reuse, session: session)
        }
    }

    // MARK: Choosing effects

    private func candidates(for event: WindowEvent, bundleID: String?) -> [Effect] {
        let assignment = CapturePolicy.assignment(for: event, bundleID: bundleID,
                                                  defaults: settings.assignments, overrides: settings.appOverrides)
        switch assignment {
        case .off: return []
        case .effect(let id):
            return library.readyEffects(for: event).filter { $0.id == id }
        case .random:
            return library.shuffleCandidates(for: event, excluding: settings.shuffleExcluded)
        }
    }

    private func selectEffect(from candidates: [Effect]) -> Effect? {
        guard candidates.count > 1 else { return candidates.first }
        return candidates.filter { $0.id != lastEffectID }.randomElement()
    }

    func chooseEffect(for event: WindowEvent, bundleID: String? = nil) -> Effect? {
        selectEffect(from: candidates(for: event, bundleID: bundleID))
    }

    private func skipReason(for window: WindowInfo) -> String? {
        guard settings.enabled else { return T("Effects are turned off", "特效已关闭") }
        if SceneController.shared.current.pauseEffects { return T("Scene paused effects", "当前场景已暂停特效") }
        if let until = settings.pausedUntil, until > Date() {
            return T("Temporarily paused", "已临时暂停")
        }
        if settings.pauseInLowPowerMode && ProcessInfo.processInfo.isLowPowerModeEnabled {
            return T("Low Power Mode is on", "低电量模式已开启")
        }
        if settings.respectReduceMotion && NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            return T("Reduce Motion is on", "系统“减弱动态效果”已开启")
        }
        if let b = window.bundleID, settings.excludedApps.contains(b) {
            return T("App is excluded", "该 App 已被排除")
        }
        if settings.skipFullscreen && window.isFullscreen {
            return T("Full-screen window skipped", "已跳过全屏窗口")
        }
        let minSide = CGFloat(settings.minWindowSize)
        if window.frame.width < minSide || window.frame.height < minSide * 0.6 {
            return T("Window smaller than \(Int(minSide)) pt", "窗口小于 \(Int(minSide)) pt")
        }
        return nil
    }

    private func shouldPlay(_ window: WindowInfo) -> Bool {
        skipReason(for: window) == nil
    }

    private func recordActivity(appName: String, event: WindowEvent, effectName: String? = nil,
                                source: ActivityEntry.Source = .effectOnly, skipReason: String? = nil, detail: String? = nil,
                                capture: String? = nil) {
        let entry = ActivityEntry(time: Date(), appName: appName, event: event,
                                  effectName: effectName, source: source, skipReason: skipReason, sourceDetail: detail, captureDetail: capture)
        recentActivity.insert(entry, at: 0)
        if recentActivity.count > 64 { recentActivity.removeLast(recentActivity.count - 64) }
    }

    func clearActivity() { recentActivity.removeAll() }

    private func bumpEpoch(for windowID: CGWindowID) {
        windowEpoch[windowID, default: 0] &+= 1
        if windowEpoch.count > 256 {
            // Keep epoch table bounded.
            windowEpoch = windowEpoch.filter { tracker.info(for: $0.key) != nil }
        }
    }

    // MARK: Playing

    private func bestSnapshot(for window: WindowInfo, event: WindowEvent) -> Snapshot? {
        snapshots.recent(window.windowID, frame: window.frame, maxAge: event == .quit ? 2 : SnapshotService.maxAge)
    }

    private func placeholderTexture(for window: WindowInfo, scale: CGFloat, background: Bool, exit: Bool) -> MTLTexture? {
        let budget = ResourceBudget.shared
        let allowance = budget.placeholderAllowance(foregroundExit: exit && !background) {
            overlay.releaseForExit(windowID: window.windowID)
        }
        guard let card = CaptureAllocation.placeholder(size: window.frame.size, scale: scale,
                                                       available: allowance, background: background) else { return nil }
        // Main-thread generation is serialized. Once handed off, the render
        // controller accounts for the live texture and drawables together.
        budget.report(.placeholder, bytes: card.bytes)
        defer { budget.report(.placeholder, bytes: 0) }
        let icon = NSRunningApplication(processIdentifier: window.pid)?.icon
        let radius = window.isFullscreen ? 0 : cornerRadius
        let img = Images.placeholder(size: window.frame.size, scale: card.scale, icon: icon,
                                     title: window.title.isEmpty ? window.appName : window.title, corner: radius)
        return img.flatMap { Renderer.shared.makeTexture(from: $0) }
    }

    private var cursorPosition: CGPoint {
        if let trigger = stateLock.withLock({ lastTriggerCursor }), Date().timeIntervalSince(trigger.time) < 0.6 {
            return trigger.point
        }
        let p = NSEvent.mouseLocation
        return CGPoint(x: p.x, y: ScreenGeometry.primaryHeight - p.y)
    }

    /// Pre-stages pixel-identical Frame 0 over a frontmost unobstructed window BEFORE input is released,
    /// to reduce the visible desktop gap without waiting on the main thread.
    @MainActor
    private func stageWindowIfReady(_ window: WindowInfo, event: WindowEvent, snapshot: Snapshot?,
                                    autoCancelAfter timeout: TimeInterval, stillHeld: @escaping () -> Bool = { true }) async {
        checkCaptureAccess()
        guard event == .close || event == .quit, let snap = snapshot,
              snap.windowID == window.windowID, snap.matches(window.frame, maxAge: 0.5),
              snapshots.isCurrent(snap),
              stateLock.withLock({ policy.precise && policy.needsImage(event, for: window) }),
              skipReason(for: window) == nil,
              tracker.isUnobstructed(window.windowID),
              let effect = chooseEffect(for: event, bundleID: window.bundleID),
              effect.needsWindowImage(event, lightweight: settings.lightweightEffects),
              effect.isReady, stillHeld() else { return }
        let fullscreen = window.isFullscreen
        if await overlay.stage(
            OverlayJob(effect: effect, event: event, windowID: window.windowID, frame: snap.frame,
                       texture: snap.texture, colorSpace: snap.colorSpace, hasSnapshot: true,
                       cursor: cursorPosition, cornerRadius: fullscreen ? 0 : cornerRadius,
                       speed: settings.speed(for: event), shadow: settings.windowShadow && !fullscreen,
                       foregroundQuit: event == .quit),
            autoCancelAfter: timeout, stillHeld: {
                guard stillHeld(), self.suspensions.isEmpty, self.snapshots.isCurrent(snap),
                      let current = self.tracker.info(for: window.windowID), current.pid == window.pid,
                      snap.matches(current.frame, maxAge: 0.5), self.tracker.isUnobstructed(current.windowID),
                      self.stateLock.withLock({ self.policy.precise && self.policy.needsImage(event, for: current) }),
                      self.skipReason(for: current) == nil else { return false }
                return self.candidates(for: event, bundleID: current.bundleID).contains { $0 === effect }
            }
        ) { lastEffectID = effect.id }
    }

    private func play(_ event: WindowEvent, window: WindowInfo, chosenEffect: Effect? = nil,
                      observedAt: CFTimeInterval? = nil, foregroundQuit: Bool = false) {
        defer { if event != .open { snapshots.forget(window.windowID) } }
        guard suspensions.isEmpty else { return }
        if event == .open && tracker.hasStage(window.windowID) { return }
        let assignment = CapturePolicy.assignment(for: event, bundleID: window.bundleID,
                                                  defaults: settings.assignments, overrides: settings.appOverrides)
        if let reason = skipReason(for: window) {
            overlay.cancelStaged(windowID: window.windowID)
            if assignment != .off {
                recordActivity(appName: window.appName, event: event, skipReason: reason)
            }
            return
        }
        let pool = candidates(for: event, bundleID: window.bundleID)
        guard !pool.isEmpty else {
            if event != .open { overlay.cancelStaged(windowID: window.windowID) }
            if assignment != .off {
                let preparing = library.effects.contains { effect in
                    guard effect.isSelectable, effect.meta.events.contains(event) else { return false }
                    return assignment == .random ? !settings.shuffleExcluded.contains(effect.id) : assignment.effectID == effect.id
                }
                let reason = preparing ? T("Effect is preparing", "特效正在准备中")
                    : assignment == .random ? T("Empty shuffle pool", "随机池为空") : T("Effect unavailable", "当前特效不可用")
                recordActivity(appName: window.appName, event: event, skipReason: reason)
            }
            return
        }
        let canUseImage = pool.contains {
            $0.needsWindowImage(event, lightweight: settings.lightweightEffects, precise: settings.preciseCapture)
        }
        if canUseImage { checkCaptureAccess() }
        let available = canUseImage ? bestSnapshot(for: window, event: event) : nil
        let input = stateLock.withLock { closeInput }
        let instant = CACurrentMediaTime()
        let trigger = input.trigger(for: window, at: instant)
        let now = Date()
        recentlyExited = recentlyExited.filter { now.timeIntervalSince($0.value) < 5 }
        if event != .open {
            if let last = recentlyExited[window.windowID], now.timeIntervalSince(last) < 1.5 {
                overlay.cancelStaged(windowID: window.windowID)
                return
            }
            // Frame 0 must still match the assignment, geometry and current cache entry.
            // A slow close dialog, memory pressure or a rule change can invalidate it.
            if let promoted = overlay.promoteStaged(windowID: window.windowID, event: event,
                                                    shadow: settings.windowShadow && !window.isFullscreen,
                                                    eventTime: observedAt, accept: { job in
                return job.event == event && job.effect.needsWindowImage(event, lightweight: self.settings.lightweightEffects)
                    && job.speed == self.settings.speed(for: event) && pool.contains { $0 === job.effect } &&
                    available != nil && available?.texture === job.texture &&
                    Snapshot.sameFrame(job.frame, window.frame)
            }) {
                recentlyExited[window.windowID] = now
                settings.playCount += 1
                let capture = event == .close ? CloseCapture.detail(trigger: trigger, snapshot: available,
                    diagnostics: snapshots.diagnostics(for: window.windowID, frame: window.frame),
                    fallback: nil, limit: 0.5, staged: true) : nil
                if event == .close { log.debug("Window close: staged frame promoted") }
                recordActivity(appName: window.appName, event: event, effectName: promoted.effectName,
                               source: .snapshot, detail: T("Seamless handoff", "预置首帧衔接"), capture: capture)
                return
            }
        }

        // Avoid building and uploading a full-size stand-in if all slots are protected.
        guard overlay.canPlay(windowID: window.windowID, event: event, foregroundQuit: foregroundQuit) else {
            recordActivity(appName: window.appName, event: event,
                           skipReason: T("Other windows have priority", "其他窗口正在优先播放"))
            return
        }
        let chosen = chosenEffect.flatMap { candidate in pool.first { $0 === candidate } }
        guard let effect = chosen ?? selectEffect(from: pool) else { return }
        // A late stand-in has the very same silhouette flash as a late
        // snapshot. Never build an icon/title card for a disappearing window.
        var ageLimit: TimeInterval = 1
        if event == .close, effect.exitStyle == .surface, let available, available.age >= 1 {
            let unchanged = input.unchanged(since: available.age, trigger: trigger, now: instant) {
                CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0)
            }
            ageLimit = CloseCapture.ageLimit(stable: available.isStable, compared: available.hasComparison,
                                             unchanged: unchanged)
        }
        let fallback: ExitStyle.Reason? = event == .open ? nil : effect.exitStyle.fallback(
            forced: settings.lightweightEffects, permitted: snapshots.permitted,
            snapshotAge: available?.age, elapsed: observedAt.map { CACurrentMediaTime() - $0 } ?? 0, ageLimit: ageLimit)
        let reusedQuietFrame = fallback == nil && ageLimit > 1
        let capture = event == .close && canUseImage && effect.exitStyle != .particles
            ? CloseCapture.detail(trigger: trigger, snapshot: available,
                diagnostics: snapshots.diagnostics(for: window.windowID, frame: window.frame),
                fallback: fallback, limit: ageLimit) : nil
        let usesImage = event == .open ? effect.meta.samplesTexture : fallback == nil
        let snap: Snapshot? = usesImage ? available : nil
        var texture = snap?.texture
        if event == .open && usesImage && texture == nil {
            let scale = ScreenGeometry.screen(for: ScreenGeometry.toAppKit(window.frame))?.backingScaleFactor ?? 2
            texture = placeholderTexture(for: window, scale: scale, background: false, exit: false)
            guard texture != nil else {
                recordActivity(appName: window.appName, event: event,
                               skipReason: T("Opening image unavailable", "打开画面不可用"))
                return
            }
        }
        let colorSpace = snap?.colorSpace ?? (texture == nil ? nil : CGColorSpace(name: CGColorSpace.sRGB))
        let fullscreen = window.isFullscreen
        let appName = window.appName, effectName = effect.meta.displayName
        let source: ActivityEntry.Source = fallback == nil
            ? .resolve(samplesTexture: usesImage, captured: snap != nil) : .lightweight
        let id = window.windowID
        let admitted = overlay.play(OverlayJob(effect: effect, event: event, windowID: id, frame: snap?.frame ?? window.frame,
                                texture: texture, colorSpace: colorSpace,
                                hasSnapshot: snap != nil || (event == .open && !usesImage),
                                cursor: cursorPosition, cornerRadius: fullscreen ? 0 : cornerRadius,
                                speed: settings.speed(for: event), shadow: fallback == nil && settings.windowShadow && !fullscreen,
                                eventTime: observedAt, foregroundQuit: foregroundQuit), onPresented: { [weak self] in
            guard let self else { return }
            if event == .close {
                if reusedQuietFrame {
                    log.debug("Window close: reused quiet frame")
                }
                if fallback == .particles { log.debug("Window close: particles presented without capture") }
                else if fallback != nil { log.debug("Window close: lightweight fallback presented") }
                else { log.debug("Window close: surface presented") }
            }
            self.settings.playCount += 1
            self.recordActivity(appName: appName, event: event, effectName: effectName, source: source,
                                detail: fallback?.label, capture: capture)
        }, onFailed: { [weak self] in
            // AX and the disappearance poll may report the same close. Do not
            // suppress the second report when the first frame never appeared.
            guard let self, event != .open, self.recentlyExited[id] == now else { return }
            self.recentlyExited[id] = nil
            self.recordActivity(appName: appName, event: event,
                                skipReason: T("First frame canceled", "首帧已取消"))
        })
        guard admitted else {
            recordActivity(appName: appName, event: event,
                           skipReason: T("First frame unavailable", "无法准备首帧"))
            return
        }
        if event != .open { recentlyExited[id] = now }
        lastEffectID = effect.id
    }

    /// Plays an effect on the demo window in the middle of the screen.
    func preview(_ effect: Effect, event: WindowEvent? = nil) {
        guard NSApp != nil, effect.isReady, let screen = NSScreen.main else { return }
        let size = CGSize(width: 720, height: 460)
        let vf = screen.visibleFrame
        let ak = CGRect(x: vf.midX - size.width / 2, y: vf.midY - size.height / 2, width: size.width, height: size.height)
        let frame = CGRect(x: ak.minX, y: ScreenGeometry.primaryHeight - ak.maxY, width: size.width, height: size.height)
        let ev = event ?? (effect.meta.events.contains(.close) ? .close : effect.meta.events.first ?? .close)
        let image = effect.needsWindowImage(ev, lightweight: settings.lightweightEffects)
        var tex: MTLTexture?
        if image {
            let accent = NSColor.controlAccentColor.withAlphaComponent(0.85).cgColor
            guard let img = Images.demoWindow(size: size, scale: screen.backingScaleFactor,
                                               dark: AppAppearance.systemIsDark, accent: accent),
                  let demo = Renderer.shared.makeTexture(from: img) else { return }
            tex = demo
        }
        overlay.play(OverlayJob(effect: effect, event: ev, windowID: nil, frame: frame, texture: tex,
                                colorSpace: CGColorSpace(name: CGColorSpace.sRGB), hasSnapshot: image || ev == .open,
                                cursor: CGPoint(x: frame.minX + 26, y: frame.minY + 24), cornerRadius: Images.demoCorner,
                                speed: settings.speed(for: ev)))
    }

    // MARK: WindowTrackerDelegate

    func windowTracker(_ tracker: WindowTracker, observed event: WindowEvent, window: WindowInfo,
                       observedAt: CFTimeInterval?) {
        guard suspensions.isEmpty else { return }
        var event = event
        if event == .minimize, let start = stateLock.withLock({ minimizeIntents[window.windowID] }),
           Self.isLateMinimize(after: Date().timeIntervalSince(start)) {
            // The native animation has already had time to play. Never pop the full window back up.
            bumpEpoch(for: window.windowID)
            snapshots.forget(window.windowID)
            return
        }
        let quitting = stateLock.withLock { quitIntent }.flatMap { intent in
            intent.pid == window.pid && Date().timeIntervalSince(intent.time) < 1.5 ? intent.windowID : nil
        }
        if event == .close, quitting != nil { event = .quit }
        switch event {
        case .open:
            guard !tracker.hasStage(window.windowID), shouldPlay(window),
                  let effect = chooseEffect(for: .open, bundleID: window.bundleID) else { return }
            if !effect.meta.samplesTexture {
                play(.open, window: window, chosenEffect: effect)
                return
            }
            let epoch = windowEpoch[window.windowID, default: 0]
            Task { @MainActor [session = snapshots.session] in
                _ = await snapshots.capture(window.windowID, intent: false, expectedFrame: window.frame,
                                            reusingWithin: CaptureTiming.current.reuse, session: session)
                guard session == self.snapshots.session, self.windowEpoch[window.windowID, default: 0] == epoch,
                      let current = tracker.info(for: window.windowID), current.pid == window.pid else { return }
                play(.open, window: current, chosenEffect: effect)
            }
        default:
            // Play immediately with the already-prepared snapshot once the window vanishes —
            // never block post-vanish waiting on a slow ScreenCaptureKit call (which causes a visible desktop flash).
            bumpEpoch(for: window.windowID)
            play(event, window: window, observedAt: observedAt,
                 foregroundQuit: event == .quit && quitting == window.windowID)
        }
    }

    func windowTracker(_ tracker: WindowTracker, focusChangedTo window: WindowInfo?) {
        focusCapture?.cancel()
        tracker.checkStagedWindows(except: window?.windowID)
        if let window {
            let timing = CaptureTiming.current
            let predictive = stateLock.withLock { policy.anticipatesClose(window) }
            scheduleCapture(for: window, delay: predictive ? min(timing.focusDelay, 0.18) : timing.focusDelay)
        }
    }

    func windowTracker(_ tracker: WindowTracker, geometryChanged window: WindowInfo) {
        guard let current = tracker.info(for: window.windowID), current.pid == window.pid else { return }
        snapshots.discardMoved(current.windowID, frame: current.frame)
        guard tracker.focusedWindow?.windowID == current.windowID else { return }
        // Capture only after a drag or resize settles, including when periodic refresh is off.
        focusCapture?.cancel()
        scheduleCapture(for: current, delay: CaptureTiming.current.focusDelay * 0.5)
    }

    private func scheduleCapture(for window: WindowInfo, delay: TimeInterval) {
        guard snapshots.permitted, stateLock.withLock({ policy.needsSnapshot(window) }) else { return }
        let work = DispatchWorkItem { [weak self, session = snapshots.session] in
            guard let self, let current = self.tracker.focusedWindow, current.windowID == window.windowID,
                  current.pid == window.pid, !self.tracker.hasStage(current.windowID),
                  self.stateLock.withLock({ self.policy.needsSnapshot(current) }) else { return }
            let reuse = delay + CaptureTiming.current.reuse
            Task {
                _ = await self.snapshots.capture(current.windowID, intent: false, expectedFrame: current.frame,
                                                 reusingWithin: reuse, session: session)
            }
        }
        focusCapture = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    func windowTracker(_ tracker: WindowTracker, restored windowID: CGWindowID) {
        recentlyExited[windowID] = nil
        stateLock.withLock { minimizeIntents[windowID] = nil }
        if let focused = tracker.focusedWindow, focused.windowID == windowID {
            windowTracker(tracker, focusChangedTo: focused)
        }
    }

    func windowTracker(_ tracker: WindowTracker, cancelStage stageID: UUID, windowID: CGWindowID) {
        overlay.cancelStaged(windowID: windowID, matching: stageID)
    }

    func windowTracker(_ tracker: WindowTracker, appTerminated pid: pid_t, windows: [WindowInfo],
                       observedAt: CFTimeInterval) {
        let foreground = stateLock.withLock { () -> CGWindowID? in
            guard let intent = quitIntent, intent.pid == pid else { return nil }
            quitIntent = nil
            return Date().timeIntervalSince(intent.time) < 1.5 ? intent.windowID : nil
        } ?? windows.last?.windowID
        let now = Date()
        recentlyExited = recentlyExited.filter { now.timeIntervalSince($0.value) < 5 }
        // Preserve back-to-front order among the foremost windows that can actually fit.
        let limit = min(4, PerformanceController.shared.current.maxAnimations)
        for (index, w) in windows.enumerated() {
            bumpEpoch(for: w.windowID)
            guard index >= windows.count - limit else {
                snapshots.forget(w.windowID)
                overlay.cancelStaged(windowID: w.windowID)
                continue
            }
            if let last = recentlyExited[w.windowID], now.timeIntervalSince(last) < 1.5 { continue }
            play(.quit, window: w, observedAt: observedAt, foregroundQuit: w.windowID == foreground)
        }
    }

    // MARK: EventInterceptorDelegate (event-tap thread)

    func interceptorNewInput() {
        tracker.noteActivity()
        tracker.checkStagedWindows()
        let now = CACurrentMediaTime()
        let check = stateLock.withLock {
            closeInput.noteInput(at: now)
            return policy.predictiveRefresh && policy.captureAllowed && !policy.reduceCaptures &&
                closeInput.reserveProbe(at: now, interval: 2)
        }
        guard check, let focused = tracker.focusedWindow,
              stateLock.withLock({ policy.anticipatesClose(focused) }) else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.42) { [weak self] in
            self?.refreshIfNeeded(afterInputIn: focused)
        }
    }

    func interceptorApproachedClose(_ window: WindowInfo) {
        guard window.pid != getpid(),
              stateLock.withLock({ policy.anticipatesClose(window) }) else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, let w = self.tracker.focusedWindow, w.windowID == window.windowID, w.pid == window.pid,
                  self.tracker.isOnScreen(w.windowID), !self.tracker.hasStage(w.windowID),
                  Snapshot.sameFrame(w.frame, window.frame), !self.snapshots.isCapturing(w.windowID),
                  self.stateLock.withLock({ self.policy.anticipatesClose(w) }) else { return }
            self.stateLock.withLock {
                self.closeInput.mark(.approach, for: w, at: CACurrentMediaTime())
            }
            Task { [snapshots = self.snapshots, session = self.snapshots.session] in
                _ = await snapshots.capture(w.windowID, intent: false, expectedFrame: w.frame,
                                            reusingWithin: 0.45, session: session)
            }
        }
    }

    /// A late AX notification can follow the entire native minimize animation.
    /// Ignore it only when we saw a matching recent input on this same window.
    static func isLateMinimize(after elapsed: TimeInterval) -> Bool {
        elapsed >= 0.20 && elapsed < 1.5
    }

    private func watchMinimize(_ id: CGWindowID) {
        let now = Date()
        stateLock.withLock {
            minimizeIntents = minimizeIntents.filter { now.timeIntervalSince($0.value) < 1.5 }
            minimizeIntents[id] = now
        }
        tracker.watchWindowsVanish(windowIDs: [id], event: .minimize, timeout: 0.19)
    }

    func interceptorShouldHold(_ intent: Intent, explicitWindow: Bool) -> Bool {
        guard let focused = tracker.focusedWindow, focused.pid != getpid() else { return false }
        let action = stateLock.withLock {
            // AX may report window destruction before the process exits, even
            // when quit effects are off and this shortcut passes straight through.
            if intent == .quitApp { quitIntent = (focused.pid, focused.windowID, Date()) }
            else if quitIntent?.pid == focused.pid { quitIntent = nil }
            if intent == .closeWindow { closeInput.mark(.shortcut, for: focused, at: CACurrentMediaTime()) }
            return policy.action(intent, for: focused, explicitWindow: explicitWindow)
        }
        switch action {
        case .pass: return false
        case .watch:
            // Watch the real window, never steal its shortcut or wait for a
            // screenshot if this assignment can render directly.
            if intent != .minimize {
                let targets = intent == .quitApp ? tracker.onScreenWindowsBackToFront(of: focused.pid) : []
                let ids = targets.filter { $0.windowID != focused.windowID }.suffix(3).map(\.windowID)
                tracker.watchWindowsVanish(windowIDs: [focused.windowID] + ids, event: intent.event,
                                           timeout: intent == .quitApp ? 0.65 : 0.35)
                return false
            }
            watchMinimize(focused.windowID)
            guard stateLock.withLock({ policy.needsImage(.minimize, for: focused) }) else { return false }
            // Never delay the native minimize. A fresh image may still arrive before vanish.
            Task.detached(priority: .userInitiated) { [snapshots, session = snapshots.session] in
                _ = await snapshots.capture(focused.windowID, intent: true, expectedFrame: focused.frame,
                                            reusingWithin: CaptureTiming.current.reuse, session: session)
            }
            return false
        case .hold: break
        }

        let backgroundLimit = min(4, PerformanceController.shared.current.maxAnimations) - 1
        let targets = intent == .quitApp && backgroundLimit > 0 ? tracker.onScreenWindowsBackToFront(of: focused.pid) : []
        return stateLock.withLock {
            if intent == .closeWindow {
                let now = Date()
                defer { lastCloseShortcut = (focused.windowID, now) }
                if let last = lastCloseShortcut, last.windowID == focused.windowID, now.timeIntervalSince(last.time) < 0.45 {
                    return false
                }
            }
            guard policy.precise, policy.needsImage(intent.event, for: focused) else { return false }
            shortcutWindows = Array(targets.filter {
                $0.windowID != focused.windowID && policy.needsImage(intent.event, for: $0)
            }.suffix(backgroundLimit)) + [focused]
            return true
        }
    }

    func interceptorPrepare(_ intent: Intent, done: @escaping () -> Void) {
        let (generation, targets) = stateLock.withLock {
            shortcutGeneration &+= 1
            return (shortcutGeneration, shortcutWindows)
        }
        guard let front = targets.last else { done(); return }
        Task { @MainActor [weak self, snapshots, session = snapshots.session] in
            defer { done() }
            guard let self, self.stateLock.withLock({ self.shortcutGeneration == generation }) else { return }
            guard self.tracker.focusedWindow?.windowID == front.windowID, self.shouldPlay(front) else { return }
            let rules = self.stateLock.withLock { self.policy }
            guard rules.precise, rules.needsImage(intent.event, for: front) else { return }
            let background = targets.dropLast().filter {
                !rules.reduceCaptures && rules.needsImage(intent.event, for: $0) && self.shouldPlay($0)
            }
            let snap = await snapshots.captureForShortcut(front: front, background: background,
                                                          reusingWithin: CaptureTiming.current.reuse, session: session)
            // A capture can outlive the event tap's fail-open timeout or a focus change.
            guard self.stateLock.withLock({ self.shortcutGeneration == generation }),
                  let current = self.tracker.focusedWindow, current.windowID == front.windowID,
                  current.pid == front.pid else { return }
            await self.stageWindowIfReady(current, event: intent.event, snapshot: snap,
                                    autoCancelAfter: intent == .quitApp ? 0.55 : 0.24) {
                self.stateLock.withLock { self.shortcutGeneration == generation }
            }
        }
    }

    func interceptorDidRelease(_ intent: Intent) {
        let ids = stateLock.withLock {
            shortcutGeneration &+= 1
            defer { shortcutWindows = [] }
            return shortcutWindows.map(\.windowID)
        }
        tracker.watchWindowsVanish(windowIDs: ids, event: intent.event, timeout: intent == .quitApp ? 0.65 : 0.35)
    }

    func interceptorMouseDown(at point: CGPoint, windowID: CGWindowID?) {
        let (generation, rules) = stateLock.withLock {
            buttonGeneration &+= 1
            button = nil
            buttonCheck = nil
            return (buttonGeneration, policy)
        }
        let candidates = tracker.buttonCandidates(at: point, windowID: windowID).filter {
            $0.pid != getpid() && (rules.allows(.close, for: $0) || rules.allows(.minimize, for: $0))
        }
        guard !candidates.isEmpty else { return }
        stateLock.withLock {
            guard buttonGeneration == generation else { return }
            buttonCheck = (point, Date(), Array(candidates.filter { rules.allows(.close, for: $0) }.prefix(4)))
        }

        // Start in parallel with AX. Custom controls and very short clicks
        // can still use this frame even if AX never confirms a close button.
        if let hit = candidates.first, rules.anticipatesClose(hit),
           CloseCapture.closeCorner(point, window: hit), windowID.map({ $0 == hit.windowID }) ?? true,
           tracker.focusedWindow?.windowID == hit.windowID, tracker.isOnScreen(hit.windowID),
           !tracker.hasStage(hit.windowID) {
            stateLock.withLock { closeInput.mark(.corner, for: hit, at: CACurrentMediaTime()) }
            Task.detached(priority: .userInitiated) { [snapshots, session = snapshots.session] in
                _ = await snapshots.capture(hit.windowID, intent: false, expectedFrame: hit.frame,
                                            reusingWithin: CaptureTiming.current.reuse, session: session)
            }
        }

        // Never withhold a mouse-up on the strength of a rectangle alone. If
        // AX is slow, let the click through and use the cached snapshot.
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self, let el = AX.element(at: point) else { return }
            AXUIElementSetMessagingTimeout(el, 0.05)
            guard let win = AX.element(el, kAXWindowAttribute), let id = AX.windowID(win),
                  let info = self.tracker.info(for: id), info.pid != getpid(),
                  self.stateLock.withLock({ self.buttonGeneration == generation }) else { return }
            let intent: Intent
            switch AX.string(el, kAXSubroleAttribute) {
            case kAXCloseButtonSubrole: intent = .closeWindow
            case kAXMinimizeButtonSubrole: intent = .minimize
            default:
                // A custom title bar may expose an image or an ordinary button.
                // Require identity with the owner's AXCloseButton, never text,
                // location, or an inferred role alone.
                AXUIElementSetMessagingTimeout(win, 0.05)
                guard CloseCapture.closeCorner(point, window: info),
                      let control = AX.element(win, kAXCloseButtonAttribute),
                      CFEqual(control, el) || AX.element(el, kAXParentAttribute).map({ CFEqual(control, $0) }) == true
                else { return }
                intent = .closeWindow
            }
            self.stateLock.withLock {
                guard self.buttonGeneration == generation, self.policy.precise,
                      self.policy.allows(intent.event, for: info) else { return }
                if self.quitIntent?.pid == info.pid { self.quitIntent = nil }
                if intent == .closeWindow { self.closeInput.mark(.button, for: info, at: CACurrentMediaTime()) }
                var capture: Task<Snapshot?, Never>?
                if self.policy.needsImage(intent.event, for: info) {
                    capture = Task.detached(priority: .userInitiated) { [snapshots = self.snapshots, session = self.snapshots.session] in
                        await snapshots.capture(id, intent: true, expectedFrame: info.frame,
                                                reusingWithin: CaptureTiming.current.reuse, session: session)
                    }
                }
                self.button = ButtonTarget(window: info, point: point, start: Date(), intent: intent, capture: capture)
            }
        }
    }

    func interceptorShouldHoldMouseUp(at point: CGPoint) -> Bool {
        var check: [WindowInfo] = []
        let target: ButtonTarget? = stateLock.withLock {
            defer { buttonCheck = nil }
            guard let target = button, Date().timeIntervalSince(target.start) < 2.0,
                  hypot(point.x - target.point.x, point.y - target.point.y) <= 24,
                  policy.precise, policy.allows(target.intent.event, for: target.window) else {
                if let last = buttonCheck, Date().timeIntervalSince(last.started) < 2,
                   hypot(point.x - last.point.x, point.y - last.point.y) <= 12 {
                    check = last.windows
                }
                buttonGeneration &+= 1
                button = nil
                return nil
            }
            lastTriggerCursor = (target.point, Date())
            if target.intent == .minimize { button = nil }
            return target
        }
        guard let target else {
            tracker.checkReleasedButton(check)
            return false
        }
        if target.intent == .minimize {
            watchMinimize(target.window.windowID)
            return false
        }
        guard target.capture != nil, stateLock.withLock({ policy.needsImage(.close, for: target.window) }) else {
            interceptorMouseUpReleased()
            return false
        }
        return true
    }

    func interceptorPrepareMouseUp(done: @escaping () -> Void) {
        let (generation, target) = stateLock.withLock { (buttonGeneration, button) }
        guard let target else { done(); return }
        Task { @MainActor [weak self] in
            defer { done() }
            guard let snap = await target.capture?.value, let self,
                  self.stateLock.withLock({ self.buttonGeneration == generation }),
                  let info = self.tracker.info(for: target.window.windowID) else { return }
            await self.stageWindowIfReady(info, event: .close, snapshot: snap, autoCancelAfter: 0.28) {
                self.stateLock.withLock { self.buttonGeneration == generation }
            }
        }
    }

    func interceptorMouseUpReleased() {
        let id = stateLock.withLock {
            buttonGeneration &+= 1
            defer { button = nil }
            return button?.window.windowID
        }
        if let id { tracker.watchWindowsVanish(windowIDs: [id], event: .close, timeout: 0.40) }
    }

    // MARK: Folio's own windows (main thread)

    func prepareOwnWindow(_ window: NSWindow, for event: WindowEvent, then proceed: @escaping () -> Void) {
        guard running, event == .close, window.windowNumber > 0,
              let info = tracker.info(for: CGWindowID(window.windowNumber)),
              stateLock.withLock({ policy.precise && policy.needsImage(event, for: info) }) else { proceed(); return }
        stateLock.withLock { closeInput.mark(.own, for: info, at: CACurrentMediaTime()) }
        var completed = false
        let timing = CaptureTiming.current
        let timeout = timing.inputTimeout(.close)
        let deadline = CACurrentMediaTime() + timeout
        Task { @MainActor [weak self, snapshots, session = snapshots.session] in
            let snap = await snapshots.capture(info.windowID, intent: true, expectedFrame: info.frame,
                                               reusingWithin: timing.reuse, session: session)
            guard !completed else { return }
            if let self, let current = self.tracker.info(for: info.windowID) {
                await self.stageWindowIfReady(current, event: event, snapshot: snap, autoCancelAfter: 0.24) {
                    !completed && CACurrentMediaTime() < deadline
                }
            }
            guard !completed else { return }
            completed = true
            proceed()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + timeout) {
            // Timeout is serialized with completion on the main queue.
            guard !completed else { return }
            completed = true
            proceed()
        }
    }
}
