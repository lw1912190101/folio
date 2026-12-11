import AppKit
import Combine
import Metal

/// Recent playback or skip event shown in Settings → System → Activity Diagnostics.
struct ActivityEntry: Identifiable {
    let id = UUID()
    let time: Date
    let appName: String
    let event: WindowEvent
    let effectName: String?
    let hasSnapshot: Bool
    let skipReason: String?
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
    private var holdAllowed: Set<WindowEvent> = []
    private var excludedBundles: Set<String> = []
    private var buttonCaptureID: UInt64 = 0
    private var buttonPending = false
    private var buttonWaiters: [() -> Void] = []
    private var pendingButtonTarget: (windowID: CGWindowID, intent: Intent, time: Date)?
    private var pendingCloseWindowID: CGWindowID?
    private var pendingQuitWindowIDs: [CGWindowID] = []
    private var quitIntent: (pid: pid_t, time: Date)?
    private var lastTriggerCursor: (point: CGPoint, time: Date)?
    private var lastCloseShortcut: (windowID: CGWindowID, time: Date)?

    /// Multi-tab browsers where `⌘W` usually closes a tab rather than the window (skip pre-staging on `⌘W`,
    /// while still pre-staging cleanly on `⌘Q` and red close-button clicks).
    private static let multiTabBrowsers: Set<String> = [
        "com.apple.Safari", "com.google.Chrome", "com.google.Chrome.canary",
        "company.thebrowser.Browser", "org.mozilla.firefox", "com.microsoft.edgemac",
        "com.brave.Browser", "com.vivaldi.Vivaldi", "com.operasoftware.Opera",
        "com.kagi.kagimacOS", "app.zen-browser.zen", "org.chromium.Chromium",
    ]

    var cornerRadius: CGFloat {
        ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 26 ? 16 : 10
    }

    // MARK: Lifecycle

    /// Starts tracking. Requires Accessibility permission.
    func start() {
        guard !running, AX.isTrusted() else { return }
        running = true
        overlay.prewarm()
        tracker.delegate = self
        tracker.start()
        interceptor.delegate = self
        applySettings()

        // Subscribe ONLY to settings that actually affect engine state (never re-run on `playCount += 1`).
        let engineChanges = Publishers.MergeMany([
            settings.$enabled.map { _ in () }.eraseToAnyPublisher(),
            settings.$pausedUntil.map { _ in () }.eraseToAnyPublisher(),
            settings.$preciseCapture.map { _ in () }.eraseToAnyPublisher(),
            settings.$pauseInLowPowerMode.map { _ in () }.eraseToAnyPublisher(),
            settings.$assignments.map { _ in () }.eraseToAnyPublisher(),
            settings.$appOverrides.map { _ in () }.eraseToAnyPublisher(),
            settings.$excludedApps.map { _ in () }.eraseToAnyPublisher(),
        ])
        engineChanges
            .dropFirst(7)
            .debounce(for: .milliseconds(15), scheduler: RunLoop.main)
            .sink { [weak self] _ in self?.applySettings() }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: Notification.Name.NSProcessInfoPowerStateDidChange)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.applySettings() }
            .store(in: &cancellables)

        refreshTimer = Timer.scheduledTimer(withTimeInterval: 4, repeats: true) { [weak self] _ in self?.periodicRefresh() }
        Task { await snapshots.refreshContent(force: true) }
        log.info("engine started")
    }

    private func applySettings() {
        snapshots.refreshPermission()
        let active = settings.isEffectivelyEnabled
            && !(settings.pauseInLowPowerMode && ProcessInfo.processInfo.isLowPowerModeEnabled)
        var allowed: Set<WindowEvent> = []
        if active && settings.preciseCapture && snapshots.permitted {
            for e in [WindowEvent.close, .quit, .minimize] where settings.assignment(for: e) != .off { allowed.insert(e) }
            if !settings.appOverrides.isEmpty { allowed.insert(.close); allowed.insert(.quit); allowed.insert(.minimize) }
        }
        stateLock.withLock {
            holdAllowed = allowed
            excludedBundles = Set(settings.excludedApps)
        }
        if running {
            tracker.setPollingEnabled(active)
            if !active {
                overlay.stopAll()
                snapshots.clearCache()
            }
            if allowed.isEmpty { interceptor.stop() } else { interceptor.start() }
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
        let before = snapshots.permitted
        snapshots.refreshPermission()
        if before != snapshots.permitted { applySettings() }
        let focused = tracker.focusedWindow
        let keep: Set<CGWindowID> = focused.map { [$0.windowID] } ?? []
        snapshots.pruneExpired(keeping: keep)
        guard settings.isEffectivelyEnabled, settings.refreshFocused, snapshots.permitted,
              !(settings.pauseInLowPowerMode && ProcessInfo.processInfo.isLowPowerModeEnabled),
              let focused, tracker.isOnScreen(focused.windowID) else { return }
        if let s = snapshots.latest(for: focused.windowID), s.age < 3.5 { return }
        Task { _ = await snapshots.capture(focused.windowID, intent: false, expectedFrame: focused.frame) }
    }

    // MARK: Choosing effects

    func chooseEffect(for event: WindowEvent, bundleID: String? = nil) -> Effect? {
        let effectiveAssignment: Assignment
        if event != .open, let b = bundleID, let override = settings.appOverrides[b] {
            effectiveAssignment = override
        } else {
            effectiveAssignment = settings.assignment(for: event)
        }
        switch effectiveAssignment {
        case .off:
            return nil
        case .effect(let id):
            if let e = library.effect(id: id), e.isReady { return e }
            return randomEffect(for: event)
        case .random:
            return randomEffect(for: event)
        }
    }

    private func randomEffect(for event: WindowEvent) -> Effect? {
        var pool = library.readyEffects(for: event).filter { !settings.shuffleExcluded.contains($0.id) }
        if pool.isEmpty { pool = library.readyEffects(for: event) }
        if pool.count > 1 { pool.removeAll { $0.id == lastEffectID } }
        return pool.randomElement()
    }

    private func skipReason(for window: WindowInfo) -> String? {
        guard settings.enabled else { return T("Effects are turned off", "特效已关闭") }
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
                                hasSnapshot: Bool = false, skipReason: String? = nil) {
        let entry = ActivityEntry(time: Date(), appName: appName, event: event,
                                  effectName: effectName, hasSnapshot: hasSnapshot, skipReason: skipReason)
        recentActivity.insert(entry, at: 0)
        if recentActivity.count > 25 { recentActivity.removeLast(recentActivity.count - 25) }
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

    private func bestSnapshot(for window: WindowInfo) -> Snapshot? {
        guard let s = snapshots.latest(for: window.windowID) else { return nil }
        let dw = abs(s.frame.width - window.frame.width) / max(window.frame.width, 1)
        let dh = abs(s.frame.height - window.frame.height) / max(window.frame.height, 1)
        return (dw < 0.15 && dh < 0.15) ? s : nil
    }

    private func placeholderTexture(for window: WindowInfo, scale: CGFloat) -> MTLTexture? {
        let icon = NSRunningApplication(processIdentifier: window.pid)?.icon
        let radius = window.isFullscreen ? 0 : cornerRadius
        let img = Images.placeholder(size: window.frame.size, scale: min(scale, 2), icon: icon,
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
    /// eliminating the 1–3 frame empty desktop flash between window disappearance and animation start.
    @MainActor
    private func stageWindowIfReady(_ window: WindowInfo, event: WindowEvent, snapshot: Snapshot?, autoCancelAfter timeout: TimeInterval) {
        guard let snap = snapshot,
              skipReason(for: window) == nil,
              tracker.isUnobstructed(window.windowID),
              let effect = chooseEffect(for: event, bundleID: window.bundleID),
              effect.isReady else { return }
        let dw = abs(snap.frame.width - window.frame.width) / max(window.frame.width, 1)
        let dh = abs(snap.frame.height - window.frame.height) / max(window.frame.height, 1)
        guard dw < 0.08 && dh < 0.08 else { return }
        let fullscreen = window.isFullscreen
        lastEffectID = effect.id
        overlay.stage(
            OverlayJob(effect: effect, event: event, windowID: window.windowID, frame: snap.frame,
                       texture: snap.texture, colorSpace: snap.colorSpace, hasSnapshot: true,
                       cursor: cursorPosition, cornerRadius: fullscreen ? 0 : cornerRadius,
                       speed: settings.speed, shadow: settings.windowShadow && !fullscreen),
            autoCancelAfter: timeout
        )
    }

    func play(_ event: WindowEvent, window: WindowInfo, snapshot: Snapshot? = nil, chosenEffect: Effect? = nil) {
        if let reason = skipReason(for: window) {
            overlay.cancelStaged(windowID: window.windowID)
            if settings.assignment(for: event) != .off {
                recordActivity(appName: window.appName, event: event, skipReason: reason)
            }
            return
        }
        let now = Date()
        recentlyExited = recentlyExited.filter { now.timeIntervalSince($0.value) < 5 }
        if event != .open {
            if let last = recentlyExited[window.windowID], now.timeIntervalSince(last) < 1.5 { return }
            recentlyExited[window.windowID] = now

            // Zero-gap fast path: if Frame 0 was already pre-staged before the window vanished,
            // promote it straight into live motion with ZERO desktop flash!
            if let promoted = overlay.promoteStaged(windowID: window.windowID, event: event,
                                                    shadow: settings.windowShadow && !window.isFullscreen) {
                settings.playCount += 1
                recordActivity(appName: window.appName, event: event, effectName: promoted.effectName,
                               hasSnapshot: promoted.hasSnapshot)
                snapshots.forget(window.windowID)
                return
            }
        }

        guard let effect = chosenEffect ?? chooseEffect(for: event, bundleID: window.bundleID) else { return }
        let needsTexture = event != .open || effect.meta.samplesTexture
        let snap: Snapshot? = needsTexture ? (snapshot ?? bestSnapshot(for: window)) : nil
        let scale = ScreenGeometry.screen(for: ScreenGeometry.toAppKit(window.frame))?.backingScaleFactor ?? 2
        let texture: MTLTexture? = needsTexture ? (snap?.texture ?? placeholderTexture(for: window, scale: scale)) : nil
        let fullscreen = window.isFullscreen
        lastEffectID = effect.id
        overlay.play(OverlayJob(effect: effect, event: event, windowID: window.windowID, frame: snap?.frame ?? window.frame,
                                texture: texture, colorSpace: snap?.colorSpace, hasSnapshot: snap != nil || !needsTexture,
                                cursor: cursorPosition, cornerRadius: fullscreen ? 0 : cornerRadius,
                                speed: settings.speed, shadow: settings.windowShadow && !fullscreen))
        settings.playCount += 1
        recordActivity(appName: window.appName, event: event, effectName: effect.meta.displayName,
                       hasSnapshot: snap != nil || !needsTexture)
        if event != .open { snapshots.forget(window.windowID) }
    }

    /// Plays an effect on the demo window in the middle of the screen.
    func preview(_ effect: Effect, event: WindowEvent? = nil) {
        guard NSApp != nil, effect.isReady, let screen = NSScreen.main else { return }
        let size = CGSize(width: 720, height: 460)
        let vf = screen.visibleFrame
        let ak = CGRect(x: vf.midX - size.width / 2, y: vf.midY - size.height / 2, width: size.width, height: size.height)
        let frame = CGRect(x: ak.minX, y: ScreenGeometry.primaryHeight - ak.maxY, width: size.width, height: size.height)
        let dark = AppAppearance.systemIsDark
        let accent = NSColor.controlAccentColor.withAlphaComponent(0.85).cgColor
        guard let img = Images.demoWindow(size: size, scale: screen.backingScaleFactor, dark: dark, accent: accent),
              let tex = Renderer.shared.makeTexture(from: img) else { return }
        let ev = event ?? (effect.meta.events.contains(.close) ? .close : effect.meta.events.first ?? .close)
        overlay.play(OverlayJob(effect: effect, event: ev, windowID: nil, frame: frame, texture: tex, hasSnapshot: true,
                                cursor: CGPoint(x: frame.minX + 26, y: frame.minY + 24), cornerRadius: Images.demoCorner,
                                speed: settings.speed))
    }

    // MARK: WindowTrackerDelegate

    func windowTracker(_ tracker: WindowTracker, observed event: WindowEvent, window: WindowInfo) {
        var event = event
        if event == .close, let q = stateLock.withLock({ quitIntent }), q.pid == window.pid, Date().timeIntervalSince(q.time) < 1.5 {
            event = .quit
        }
        switch event {
        case .open:
            guard settings.assignment(for: .open) != .off, shouldPlay(window),
                  let effect = chooseEffect(for: .open, bundleID: window.bundleID) else { return }
            if !effect.meta.samplesTexture {
                play(.open, window: window, snapshot: nil, chosenEffect: effect)
                return
            }
            let epoch = windowEpoch[window.windowID, default: 0]
            Task { @MainActor in
                let snap = await snapshots.capture(window.windowID, intent: false, expectedFrame: window.frame)
                guard self.windowEpoch[window.windowID, default: 0] == epoch else { return }
                play(.open, window: window, snapshot: snap, chosenEffect: effect)
            }
        default:
            // Play immediately with the already-prepared snapshot once the window vanishes —
            // never block post-vanish waiting on a slow ScreenCaptureKit call (which causes a visible desktop flash).
            bumpEpoch(for: window.windowID)
            play(event, window: window)
        }
    }

    func windowTracker(_ tracker: WindowTracker, focusChangedTo window: WindowInfo?) {
        focusCapture?.cancel()
        if let window {
            // If focus switched to a different window (e.g. Save dialog sheet), withdraw any staged panel.
            overlay.cancelStaged()
            stateLock.withLock {
                if let q = quitIntent, q.pid != window.pid { quitIntent = nil }
            }
        }
        guard let window, settings.isEffectivelyEnabled, snapshots.permitted,
              !(settings.pauseInLowPowerMode && ProcessInfo.processInfo.isLowPowerModeEnabled) else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.tracker.focusedWindow?.windowID == window.windowID else { return }
            Task { _ = await self.snapshots.capture(window.windowID, intent: false, expectedFrame: window.frame) }
        }
        focusCapture = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45, execute: work)
    }

    func windowTracker(_ tracker: WindowTracker, windowFrameChanged windowID: CGWindowID) {
        overlay.cancelStaged(windowID: windowID)
    }

    func windowTracker(_ tracker: WindowTracker, appTerminated pid: pid_t, windows: [WindowInfo]) {
        stateLock.withLock {
            if quitIntent?.pid == pid { quitIntent = nil }
        }
        let now = Date()
        recentlyExited = recentlyExited.filter { now.timeIntervalSince($0.value) < 5 }
        // `windows` are already ordered back-to-front by CG z-order; play up to 4 preserving visual stacking.
        let targets = windows.suffix(4)
        for w in targets {
            bumpEpoch(for: w.windowID)
            if let last = recentlyExited[w.windowID], now.timeIntervalSince(last) < 1.5 { continue }
            play(.quit, window: w)
        }
    }

    // MARK: EventInterceptorDelegate (event-tap thread)

    func interceptorShouldHold(_ intent: Intent) -> Bool {
        guard let focused = tracker.focusedWindow, focused.pid != getpid() else { return false }
        let now = Date()
        let allowed: Bool = stateLock.withLock {
            guard holdAllowed.contains(intent.event) && !excludedBundles.contains(focused.bundleID ?? "") else { return false }
            if intent == .closeWindow {
                // Rapidly pressing ⌘W (e.g. closing browser tabs) shouldn't stall every single keystroke.
                if let last = lastCloseShortcut, last.windowID == focused.windowID, now.timeIntervalSince(last.time) < 0.45 {
                    lastCloseShortcut = (focused.windowID, now)
                    return false
                }
                lastCloseShortcut = (focused.windowID, now)
            }
            return true
        }
        guard allowed else {
            if intent == .closeWindow { tracker.watchWindowsVanish(windowIDs: [focused.windowID], event: .close, timeout: 0.35) }
            return false
        }
        // For multi-tab browsers, skip holding if a very fresh snapshot exists so tab-closing stays instant.
        if intent == .closeWindow, Self.multiTabBrowsers.contains(focused.bundleID ?? ""),
           let s = snapshots.latest(for: focused.windowID), s.age < 0.8 {
            let dw = abs(s.frame.width - focused.frame.width) / max(focused.frame.width, 1)
            let dh = abs(s.frame.height - focused.frame.height) / max(focused.frame.height, 1)
            if dw < 0.05 && dh < 0.05 {
                tracker.watchWindowsVanish(windowIDs: [focused.windowID], event: .close, timeout: 0.35)
                return false
            }
        }
        return true
    }

    func interceptorPrepare(_ intent: Intent, done: @escaping () -> Void) {
        guard let focused = tracker.focusedWindow else { done(); return }
        switch intent {
        case .closeWindow, .minimize:
            let wid = focused.windowID
            let isMultiTab = intent == .closeWindow && Self.multiTabBrowsers.contains(focused.bundleID ?? "")
            if intent == .closeWindow {
                stateLock.withLock { pendingCloseWindowID = wid }
            }
            Task.detached(priority: .userInitiated) { [weak self, snapshots] in
                let snap = await snapshots.capture(wid, intent: true, expectedFrame: focused.frame)
                if !isMultiTab, let self, let snap {
                    // Pre-stage pixel-identical Frame 0 BEFORE releasing ⌘W / ⌘M so the desktop never blinks!
                    await MainActor.run {
                        self.stageWindowIfReady(focused, event: intent.event, snapshot: snap, autoCancelAfter: 0.24)
                    }
                }
                done()
            }
        case .quitApp:
            let ordered = Array(tracker.onScreenWindowsBackToFront(of: focused.pid).suffix(4))
            let targetIDs = ordered.map(\.windowID)
            stateLock.withLock {
                quitIntent = (focused.pid, Date())
                pendingQuitWindowIDs = targetIDs
            }
            Task.detached(priority: .userInitiated) { [weak self, snapshots] in
                var captured: [CGWindowID: Snapshot] = [:]
                await withTaskGroup(of: (CGWindowID, Snapshot?).self) { group in
                    for w in ordered {
                        group.addTask { (w.windowID, await snapshots.capture(w.windowID, intent: true, expectedFrame: w.frame)) }
                    }
                    for await (id, snap) in group {
                        if let snap { captured[id] = snap }
                    }
                }
                // Pre-stage the frontmost unobstructed window BEFORE releasing ⌘Q for zero-flash quit!
                if let self, let front = ordered.last, let snap = captured[front.windowID] {
                    await MainActor.run {
                        self.stageWindowIfReady(front, event: .quit, snapshot: snap, autoCancelAfter: 0.55)
                    }
                }
                done()
            }
        }
    }

    func interceptorDidRelease(_ intent: Intent) {
        switch intent {
        case .closeWindow:
            if let wid = stateLock.withLock({ let id = pendingCloseWindowID; pendingCloseWindowID = nil; return id }) {
                tracker.watchWindowsVanish(windowIDs: [wid], event: .close, timeout: 0.35)
            }
        case .quitApp:
            let ids = stateLock.withLock { let list = pendingQuitWindowIDs; pendingQuitWindowIDs = []; return list }
            if !ids.isEmpty {
                // Start 8 ms CG vanish watcher the exact instant ⌘Q is delivered (100–250 ms faster than didTerminate).
                tracker.watchWindowsVanish(windowIDs: ids, event: .quit, timeout: 0.65)
            }
        case .minimize:
            break
        }
    }

    func interceptorMouseUpReleased() {
        let target: (CGWindowID, Intent)? = stateLock.withLock {
            guard let t = pendingButtonTarget, Date().timeIntervalSince(t.time) < 2.0 else {
                pendingButtonTarget = nil
                return nil
            }
            pendingButtonTarget = nil
            return (t.windowID, t.intent)
        }
        if let (id, intent) = target, intent == .closeWindow {
            tracker.watchWindowsVanish(windowIDs: [id], event: .close, timeout: 0.40)
        }
    }

    func interceptorMouseDown(at point: CGPoint) {
        let allowed = stateLock.withLock { holdAllowed.contains(.close) || holdAllowed.contains(.minimize) }
        guard allowed else { return }
        // Non-blocking cache lookup on tap thread (triggers async refresh if stale; never stalls the CGEventTap!).
        guard let top = tracker.topWindow(at: point), top.pid != getpid(),
              point.y - top.frame.minY >= 0, point.y - top.frame.minY < 46,
              point.x - top.frame.minX >= 0, point.x - top.frame.minX < 92 else { return }
        let captureID: UInt64 = stateLock.withLock {
            buttonCaptureID &+= 1
            buttonPending = true
            return buttonCaptureID
        }

        DispatchQueue.global(qos: .userInteractive).async { [weak self] in
            guard let self else { return }
            var target: (CGWindowID, Intent, CGRect?)?
            if let el = AX.element(at: point), let subrole = AX.string(el, kAXSubroleAttribute) {
                let intent: Intent? = subrole == kAXCloseButtonSubrole as String ? .closeWindow
                    : subrole == kAXMinimizeButtonSubrole as String ? .minimize : nil
                if let intent, let win = AX.element(el, kAXWindowAttribute), let id = AX.windowID(win) {
                    let info = self.tracker.info(for: id)
                    let excluded = self.stateLock.withLock {
                        !self.holdAllowed.contains(intent.event)
                            || self.excludedBundles.contains(info?.bundleID ?? "")
                    }
                    if !excluded { target = (id, intent, info?.frame) }
                }
            }
            guard let (id, intent, frame) = target else { self.finishButtonCapture(captureID); return }
            self.stateLock.withLock {
                self.lastTriggerCursor = (point, Date())
                self.pendingButtonTarget = (id, intent, Date())
            }
            Task.detached(priority: .userInitiated) {
                _ = await self.snapshots.capture(id, intent: true, expectedFrame: frame)
                self.finishButtonCapture(captureID)
            }
        }
    }

    // MARK: Folio's own windows (main thread)

    func prepareOwnWindow(_ window: NSWindow, for event: WindowEvent, then proceed: @escaping () -> Void) {
        let allowed = stateLock.withLock { holdAllowed.contains(event) }
        guard running, allowed, window.windowNumber > 0 else { proceed(); return }
        let id = CGWindowID(window.windowNumber)
        let frame = ScreenGeometry.toGlobal(window.frame)
        var done = false
        let fire = DispatchWorkItem {
            guard !done else { return }
            done = true
            proceed()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.16, execute: fire)
        Task.detached(priority: .userInitiated) { [weak self, snapshots] in
            let snap = await snapshots.capture(id, intent: true, expectedFrame: frame)
            let engine = self
            await MainActor.run {
                if let engine, let snap, let info = engine.tracker.info(for: id) {
                    engine.stageWindowIfReady(info, event: event, snapshot: snap, autoCancelAfter: 0.24)
                }
                fire.perform()
            }
        }
    }

    private func finishButtonCapture(_ id: UInt64) {
        let waiters: [() -> Void] = stateLock.withLock {
            guard buttonCaptureID == id else { return [] }
            buttonPending = false
            defer { buttonWaiters = [] }
            return buttonWaiters
        }
        waiters.forEach { $0() }
    }

    func interceptorShouldHoldMouseUp(at point: CGPoint) -> Bool {
        stateLock.withLock {
            if buttonPending { return true }
            guard let t = pendingButtonTarget, Date().timeIntervalSince(t.time) < 2.0 else {
                pendingButtonTarget = nil
                return false
            }
            if let down = lastTriggerCursor?.point, hypot(point.x - down.x, point.y - down.y) > 24 {
                // User dragged away from the traffic-light button before releasing -> cancel cleanly.
                pendingButtonTarget = nil
                return false
            }
            return true
        }
    }

    func interceptorPrepareMouseUp(done: @escaping () -> Void) {
        let stageAndRelease: () -> Void = { [weak self] in
            guard let self else { done(); return }
            let target = self.stateLock.withLock { self.pendingButtonTarget }
            guard let target,
                  let info = self.tracker.info(for: target.windowID),
                  let snap = self.snapshots.latest(for: target.windowID), snap.age < 3.0 else {
                done()
                return
            }
            DispatchQueue.main.async {
                self.stageWindowIfReady(info, event: target.intent.event, snapshot: snap, autoCancelAfter: 0.28)
                done()
            }
        }
        let pending: Bool = stateLock.withLock {
            if buttonPending { buttonWaiters.append(stageAndRelease) }
            return buttonPending
        }
        if !pending { stageAndRelease() }
    }
}
