import AppKit
import QuartzCore
import ApplicationServices

struct WindowInfo: Hashable {
    let windowID: CGWindowID
    let pid: pid_t
    /// Global frame, top-left origin (AX / CGWindow space).
    var frame: CGRect
    var title: String
    let bundleID: String?
    let appName: String
    var hasMultipleTabs = false

    /// Whether this window fills its display (native or borderless full-screen).
    var isFullscreen: Bool {
        let ak = ScreenGeometry.toAppKit(frame)
        guard let screen = ScreenGeometry.screen(for: ak) else { return false }
        return fills(ScreenGeometry.toGlobal(screen.frame))
    }

    func fills(_ sf: CGRect) -> Bool {
        abs(frame.minX - sf.minX) <= 3 && abs(frame.minY - sf.minY) <= 3
            && abs(frame.width - sf.width) <= 3 && abs(frame.height - sf.height) <= 3
    }
}

protocol WindowTrackerDelegate: AnyObject {
    /// Main thread.
    func windowTracker(_ tracker: WindowTracker, observed event: WindowEvent, window: WindowInfo, observedAt: CFTimeInterval?)
    /// Main thread.
    func windowTracker(_ tracker: WindowTracker, focusChangedTo window: WindowInfo?)
    func windowTracker(_ tracker: WindowTracker, geometryChanged window: WindowInfo)
    /// Main thread. `windows` are the app's windows that were visible when it quit.
    func windowTracker(_ tracker: WindowTracker, appTerminated pid: pid_t, windows: [WindowInfo], observedAt: CFTimeInterval)
    func windowTracker(_ tracker: WindowTracker, restored windowID: CGWindowID)
    /// Cancel only the same staged frame that was observed before the asynchronous check.
    func windowTracker(_ tracker: WindowTracker, cancelStage stageID: UUID, windowID: CGWindowID)
}

/// Follows every regular app's windows through Accessibility notifications and reports
/// open / close / minimize, plus focus changes.
final class WindowTracker {
    weak var delegate: WindowTrackerDelegate?

    private final class TrackedWindow {
        let element: AXUIElement
        var info: WindowInfo
        var minimized = false
        var frameUpdatePending = false
        var tabUpdatePending = false
        let created = Date()
        init(element: AXUIElement, info: WindowInfo) { self.element = element; self.info = info }
    }

    private final class App {
        let pid: pid_t
        let element: AXUIElement
        let bundleID: String?
        let name: String
        var observer: AXObserver?
        var windows = WindowIndex<AXUIElement, TrackedWindow>(equal: { CFEqual($0, $1) })
        var pendingAudit = false
        var windowsSinceAudit = 0
        var lastAudit = CACurrentMediaTime()
        init(_ app: NSRunningApplication) {
            pid = app.processIdentifier
            element = AXUIElementCreateApplication(pid)
            bundleID = app.bundleIdentifier
            name = app.localizedName ?? app.bundleIdentifier ?? "App"
            AXUIElementSetMessagingTimeout(element, 1.0)
        }
    }

    private let thread = RunLoopThread(name: "folio.ax")
    private var apps: [pid_t: App] = [:]            // AX thread only
    private var started = false

    // Shared state readable from any thread.
    private let lock = NSLock()
    private var _focused: WindowInfo?
    private var stages: [CGWindowID: UUID] = [:]
    private var _onScreen: [CGWindowID: CGRect] = [:]
    private var cadence = WindowScanCadence()  // protected by lock
    /// Recently visible windows (kept for a few seconds), so a window that took a moment to
    /// destroy after vanishing from screen still counts as visible.
    private var _recentOnScreen: [CGWindowID: (frame: CGRect, seen: Date)] = [:]
    private var _windows: [CGWindowID: WindowInfo] = [:]
    /// Same windows as `_onScreen`, front to back, with their owners.
    typealias StackEntry = (id: CGWindowID, frame: CGRect, pid: pid_t)
    private var _stack: [StackEntry] = []
    private var resumed = ResumeVisibility()
    /// Folio's own key window, if any.
    private var _ownKey: WindowInfo?
    private var _lastSpaceChange = Date.distantPast
    private var _recentHiddenPIDs: [pid_t: Date] = [:]
    private var _minimizedIDs: Set<CGWindowID> = []

    private let screenQueue = DispatchQueue(label: "folio.screen", qos: .utility)
    private var firstCheckMS = 16 // protected by lock, value computed on main
    private var screenRefreshPending: CFTimeInterval?  // protected by lock
    private var screenTimer: DispatchSourceTimer?  // screenQueue only
    private var pollingInterval: TimeInterval = 0  // protected by lock
    private var vanishTimer: DispatchSourceTimer?
    private var vanishTargets: [CGWindowID: (event: WindowEvent, started: CFTimeInterval, deadline: CFTimeInterval, zOrder: Int)] = [:]
    private var pollingActive = false  // protected by lock
    private var workspaceTokens: [NSObjectProtocol] = []
    private var ownTokens: [NSObjectProtocol] = []
    /// Folio's own windows that are open (visible or minimized). Main thread only.
    private var ownOpen: Set<ObjectIdentifier> = []

    static let ignoredBundles: Set<String> = [
        "com.apple.dock", "com.apple.WindowManager", "com.apple.controlcenter",
        "com.apple.notificationcenterui", "com.apple.Spotlight", "com.apple.loginwindow",
        "com.apple.screencaptureui", "com.apple.ScreenContinuity",
    ]

    // MARK: Public, thread-safe

    var focusedWindow: WindowInfo? { lock.withLock { _focused } }

    func info(for id: CGWindowID) -> WindowInfo? { lock.withLock { _windows[id] } }

    func windows(of pid: pid_t) -> [WindowInfo] { lock.withLock { _windows.values.filter { $0.pid == pid } } }

    /// Visible windows on the current Space with their frames (top-left origin).
    func onScreenWindows() -> [CGWindowID: CGRect] { lock.withLock { _onScreen } }

    func isOnScreen(_ id: CGWindowID) -> Bool { lock.withLock { _onScreen[id] != nil } }

    func hasStage(_ id: CGWindowID) -> Bool { lock.withLock { stages[id] != nil } }

    func setStage(_ stageID: UUID?, for windowID: CGWindowID) {
        lock.withLock { stages[windowID] = stageID }
    }

    static func liveStages(_ pending: [CGWindowID: UUID], current: [CGWindowID: UUID],
                           visible: [CGWindowID: CGRect]) -> [CGWindowID: UUID] {
        pending.filter { current[$0.key] == $0.value && visible[$0.key] != nil }
    }

    /// Focus can change before the close notification. Give the WindowServer one
    /// frame, then cancel only *live* windows. A disappeared window is left for
    /// the normal ordered vanish/AX path, with its original Frame 0 still present.
    func checkStagedWindows(except focused: CGWindowID? = nil, only id: CGWindowID? = nil) {
        let pending: [CGWindowID: UUID] = lock.withLock {
            guard !stages.isEmpty else { return [:] }
            return stages.filter { $0.key != focused && (id == nil || $0.key == id) }
        }
        guard !pending.isEmpty else { return }
        let earliest = CACurrentMediaTime() + 0.016
        screenQueue.asyncAfter(deadline: .now() + .milliseconds(18)) { [weak self] in
            guard let self, self.lock.withLock({ pending.contains { self.stages[$0.key] == $0.value } }),
                  self.refreshOnScreen(notBefore: earliest) else { return }
            let live = self.lock.withLock {
                Self.liveStages(pending, current: self.stages, visible: self._onScreen)
            }
            guard !live.isEmpty else { return }
            DispatchQueue.main.async {
                for (wid, token) in live {
                    self.delegate?.windowTracker(self, cancelStage: token, windowID: wid)
                }
            }
        }
    }

    /// Movement only probes the last visible stack. No AX reads, CG scans,
    /// focus changes, activity wakeups or disappearance checks on this path.
    func closeApproachCandidate(at point: CGPoint, windowID: CGWindowID?) -> WindowInfo? {
        lock.withLock {
            guard pollingActive, cadence.lastScan >= resumed.start, let focused = _focused,
                  focused.pid != getpid(), windowID == nil || windowID == focused.windowID,
                  Self.nearButtons(point, frame: focused.frame),
                  let info = Self.closeApproachCandidate(at: point, windowID: windowID,
                      stack: _stack, windows: _windows, minimized: _minimizedIDs),
                  info.windowID == focused.windowID, info.pid == focused.pid,
                  stages[info.windowID] == nil else { return nil }
            let now = Date()
            guard now.timeIntervalSince(_lastSpaceChange) >= 0.6,
                  now.timeIntervalSince(_recentHiddenPIDs[info.pid] ?? .distantPast) >= 0.8 else { return nil }
            return info
        }
    }

    static func closeApproachCandidate(at point: CGPoint, windowID: CGWindowID?,
                                       stack: [StackEntry], windows: [CGWindowID: WindowInfo],
                                       minimized: Set<CGWindowID>) -> WindowInfo? {
        guard let hit = stack.first(where: { $0.frame.contains(point) }),
              windowID == nil || windowID == hit.id,
              point.x - hit.frame.minX < 104, point.y - hit.frame.minY < 60,
              !minimized.contains(hit.id), let info = windows[hit.id], info.pid == hit.pid,
              Snapshot.sameFrame(info.frame, hit.frame) else { return nil }
        return info
    }

    /// These rectangles are only a prefilter. The tap never waits for a scan.
    /// The asynchronous AX hit test must confirm the actual button and owner.
    func buttonCandidates(at point: CGPoint, windowID: CGWindowID? = nil) -> [WindowInfo] {
        let (hits, stale): ([WindowInfo], Bool) = lock.withLock {
            guard pollingActive else { return ([], false) }
            let stale = cadence.lastScan < resumed.start || CACurrentMediaTime() - cadence.lastScan > 0.25
            return (Self.buttonCandidates(at: point, stack: _stack, windows: _windows,
                                          minimized: _minimizedIDs, stale: stale, windowID: windowID), stale)
        }
        if stale && !hits.isEmpty { refreshOnScreenAsync() }
        return hits
    }

    static func buttonCandidates(at point: CGPoint, stack: [StackEntry], windows: [CGWindowID: WindowInfo],
                                 minimized: Set<CGWindowID>, stale: Bool, windowID: CGWindowID? = nil) -> [WindowInfo] {
        // An annotated click can identify a newly raised window before the
        // next stack scan. Reject recycled IDs and minimized targets.
        if let id = windowID, let info = windows[id] {
            guard !minimized.contains(id), nearButtons(point, frame: info.frame) else { return [] }
            if let entry = stack.first(where: { $0.id == id }), entry.pid != info.pid { return [] }
            return [info]
        }
        if stale {
            // A window behind the old topmost rectangle can now be in front.
            // Keep visible candidates in z-order ahead of windows absent from
            // the last scan; the caller only verifies a bounded prefix.
            var matches = windows.filter { id, info in
                !minimized.contains(id) && nearButtons(point, frame: info.frame)
            }
            guard !matches.isEmpty else { return [] }
            var hits: [WindowInfo] = []
            for entry in stack {
                if let info = matches.removeValue(forKey: entry.id), info.pid == entry.pid { hits.append(info) }
                if matches.isEmpty { return hits }
            }
            hits.append(contentsOf: matches.values.sorted { $0.windowID > $1.windowID })
            return hits
        }
        guard let hit = stack.first(where: { $0.frame.contains(point) }),
              nearButtons(point, frame: hit.frame), !minimized.contains(hit.id),
              let info = windows[hit.id], info.pid == hit.pid else { return [] }
        return [info]
    }

    static func nearButtons(_ point: CGPoint, frame: CGRect) -> Bool {
        // Custom title bars can inset the controls below a tab strip. A
        // click gets a wider search area than a speculative approach.
        frame.contains(point) && point.y - frame.minY < 72 && point.x - frame.minX < 144
    }

    /// Wake immediately on the first event after idle. Never inspect input content.
    func noteActivity() {
        let wake = lock.withLock { pollingActive && cadence.noteActivity(at: CACurrentMediaTime()) }
        if wake { refreshOnScreenAsync() }
    }

    /// A burst of lifecycle/focus events shares one refresh. If a newer watch
    /// has already scanned since the request, its result also satisfies this one.
    private func refreshOnScreenAsync() {
        let shouldSchedule: Bool = lock.withLock {
            guard pollingActive else { return false }
            let now = CACurrentMediaTime()
            cadence.noteActivity(at: now)
            defer { screenRefreshPending = now }
            return screenRefreshPending == nil
        }
        guard shouldSchedule else { return }
        screenQueue.asyncAfter(deadline: .now() + .milliseconds(2)) { [weak self] in
            guard let self else { return }
            let request = self.lock.withLock {
                defer { self.screenRefreshPending = nil }
                return self.screenRefreshPending
            }
            if let request { self.refreshOnScreen(notBefore: request) }
            self.armScreenTimer()
        }
    }

    /// A confirmed AX destroy may beat the first CG sample, or arrive just
    /// after that sample has already omitted the closed window. Do not carry
    /// a previous desktop's visible stack through a pause.
    struct ResumeVisibility {
        private(set) var start: CFTimeInterval = -.infinity
        private var focused: (CGWindowID, pid_t)?
        private var target: (CGWindowID, pid_t)?

        init() {}
        init(at time: CFTimeInterval, focused window: WindowInfo?, frontmostPID: pid_t?) {
            start = time
            if let window, window.pid == frontmostPID { focused = (window.windowID, window.pid) }
        }

        mutating func noteClose(_ window: WindowInfo) { target = (window.windowID, window.pid) }

        func permits(_ window: WindowInfo, at time: CFTimeInterval, minimized: Bool,
                     spaceChanged: Bool, hidden: Bool) -> Bool {
            guard !minimized, !spaceChanged, !hidden, time >= start, time - start < 0.45 else { return false }
            return (focused?.0 == window.windowID && focused?.1 == window.pid)
                || (target?.0 == window.windowID && target?.1 == window.pid)
        }
    }

    /// Main thread. All changes to the timer itself are serialized on screenQueue.
    func setPollingEnabled(_ enabled: Bool, interval: TimeInterval) {
        guard started else { return }
        let fps = enabled ? NSScreen.screens.map(\.maximumFramesPerSecond).max() ?? 60 : 60
        let resuming = enabled && !lock.withLock { pollingActive }
        let front = resuming ? NSWorkspace.shared.frontmostApplication?.processIdentifier : nil
        let changed = lock.withLock {
            firstCheckMS = Self.firstVerificationMS(fps: fps)
            guard pollingActive != enabled || (enabled && pollingInterval != interval) else { return false }
            if resuming {
                let now = CACurrentMediaTime()
                cadence.noteActivity(at: now)
                resumed = ResumeVisibility(at: now, focused: _focused, frontmostPID: front)
            }
            pollingActive = enabled
            pollingInterval = interval
            if !enabled {
                resumed = ResumeVisibility()
                _onScreen.removeAll()
                _recentOnScreen.removeAll()
                _stack.removeAll()
                screenRefreshPending = nil
            }
            return true
        }
        guard changed else { return }
        let start = CACurrentMediaTime()
        screenQueue.async { [weak self] in
            guard let self else { return }
            if enabled {
                self.refreshOnScreen(notBefore: start)
                self.armScreenTimer()
            } else {
                self.screenTimer?.cancel()
                self.screenTimer = nil
                self.vanishTargets.removeAll()
                self.stopVanishTimer()
            }
        }
    }

    private func armScreenTimer() {
        let delay = lock.withLock {
            pollingActive ? cadence.interval(base: pollingInterval, at: CACurrentMediaTime()) : 0
        }
        guard delay > 0 else { return }
        if screenTimer == nil {
            let timer = DispatchSource.makeTimerSource(queue: screenQueue)
            timer.setEventHandler { [weak self] in
                guard let self else { return }
                if self.vanishTimer == nil { self.refreshOnScreen(notBefore: CACurrentMediaTime() - 0.25) }
                self.armScreenTimer()
            }
            timer.resume()
            screenTimer = timer
        }
        screenTimer?.schedule(deadline: .now() + delay, leeway: .milliseconds(delay >= 4 ? 500 : 150))
    }

    /// True if no ordinary window ordered in front of `id` overlaps its frame.
    /// Used before Pre-Staging so an overlay never pops a covered window above a covering window.
    func isUnobstructed(_ id: CGWindowID) -> Bool {
        lock.withLock {
            guard let idx = _stack.firstIndex(where: { $0.id == id }) else { return false }
            let target = _stack[idx].frame
            for i in 0..<idx {
                if _stack[i].frame.intersects(target) { return false }
            }
            return true
        }
    }

    /// Visible windows of `pid` ordered back-to-front matching their actual CG z-order.
    func onScreenWindowsBackToFront(of pid: pid_t) -> [WindowInfo] {
        lock.withLock {
            // `_stack` is front-to-back; reversing preserves exact back-to-front occlusion order.
            var out: [WindowInfo] = []
            for entry in _stack.reversed() where entry.pid == pid {
                if var info = _windows[entry.id] {
                    info.frame = entry.frame
                    out.append(info)
                }
            }
            return out
        }
    }

    /// Stay responsive during the normal animation handoff. A save dialog can keep a
    /// window alive for the entire watch, so back off while AX remains subscribed.
    static func vanishIntervalMS(elapsed: TimeInterval) -> Int {
        elapsed < 0.080 ? 8 : elapsed < 0.240 ? 16 : 32
    }

    func watchWindowsVanish(windowIDs: [CGWindowID], event: WindowEvent, timeout: TimeInterval = 0.45) {
        guard !windowIDs.isEmpty else { return }
        let requested = CACurrentMediaTime()
        if event == .close, let id = windowIDs.first {
            lock.withLock {
                if pollingActive, requested - resumed.start < 0.45, let window = _windows[id] {
                    resumed.noteClose(window)
                }
            }
        }
        screenQueue.async { [weak self] in
            guard let self, self.lock.withLock({ self.pollingActive && requested >= self.resumed.start }) else { return }
            let started = CACurrentMediaTime()
            self.noteActivity()
            let zOrderMap: [CGWindowID: Int] = self.lock.withLock {
                // Higher index = further back in `_stack` (0 is frontmost).
                var map: [CGWindowID: Int] = [:]
                for (idx, item) in self._stack.enumerated() { map[item.id] = idx }
                return map
            }
            for id in windowIDs {
                self.vanishTargets[id] = (event, started, started + timeout, zOrderMap[id] ?? 999)
            }
            self.pollVanishTargets()
        }
    }

    private func scheduleVanishPoll(after sample: CFTimeInterval) {
        guard let newest = vanishTargets.values.map(\.started).max() else {
            stopVanishTimer()
            return
        }
        if vanishTimer == nil {
            let timer = DispatchSource.makeTimerSource(queue: screenQueue)
            timer.setEventHandler { [weak self] in self?.pollVanishTargets() }
            timer.resume()
            vanishTimer = timer
        }
        // A newly released shortcut resets the fast phase, even when another watch is active.
        let interval = Double(Self.vanishIntervalMS(elapsed: sample - newest)) / 1000
        let delay = max(0.001, interval - (CACurrentMediaTime() - sample))
        vanishTimer?.schedule(deadline: .now() + delay, leeway: .milliseconds(1))
    }

    private func stopVanishTimer() {
        vanishTimer?.cancel()
        vanishTimer = nil
    }

    private func pollVanishTargets() {
        let nowMono = CACurrentMediaTime()
        defer { scheduleVanishPoll(after: nowMono) }
        // Once AX has handled the disappearance there is no need to sample the full
        // WindowServer list another 40–80 times before this watch expires.
        vanishTargets = lock.withLock {
            vanishTargets.filter { id, target in
                target.deadline > nowMono && _windows[id] != nil && !_minimizedIDs.contains(id)
            }
        }
        guard let released = vanishTargets.values.map(\.started).max(),
              refreshOnScreen(notBefore: max(released, nowMono - 0.003)) else { return }
        let observedAt = CACurrentMediaTime()
        let now = Date()
        var vanished: [(info: WindowInfo, event: WindowEvent, zOrder: Int)] = []
        let aborted: Bool = lock.withLock {
            // Never mistake a Space switch for closed windows.
            if now.timeIntervalSince(_lastSpaceChange) < 0.6 { return true }
            for (id, spec) in vanishTargets {
                if _onScreen[id] != nil { continue }
                if _minimizedIDs.contains(id) { continue }
                guard let info = _windows[id] else { continue }
                if let hiddenAt = _recentHiddenPIDs[info.pid], now.timeIntervalSince(hiddenAt) < 0.8 { continue }
                vanished.append((info, spec.event, spec.zOrder))
            }
            return false
        }
        if aborted {
            vanishTargets.removeAll()
            return
        }
        guard !vanished.isEmpty else { return }
        for item in vanished { vanishTargets.removeValue(forKey: item.info.windowID) }

        // Dispatch directly to Main Thread (zero blocking AX IPC against a quitting/closing process!).
        let ordered = vanished.sorted { $0.zOrder > $1.zOrder }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            for item in ordered {
                self.delegate?.windowTracker(self, observed: item.event, window: item.info, observedAt: observedAt)
            }
        }
    }

    // MARK: Lifecycle

    func start() {
        guard !started else { return }
        started = true
        thread.startAndWait()

        let nc = NSWorkspace.shared.notificationCenter
        workspaceTokens.append(nc.addObserver(forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main) { [weak self] n in
            guard let app = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            self?.thread.async { self?.observe(app, attempt: 0) }
        })
        workspaceTokens.append(nc.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) { [weak self] n in
            guard let app = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            let observedAt = CACurrentMediaTime()
            self?.thread.async { self?.appTerminated(app.processIdentifier, observedAt: observedAt) }
        })
        workspaceTokens.append(nc.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] n in
            guard let app = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            self?.refreshOnScreenAsync()
            self?.thread.async { self?.refreshFocus(pid: app.processIdentifier) }
        })
        workspaceTokens.append(nc.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            self.lock.withLock { self._lastSpaceChange = Date() }
            self.refreshOnScreenAsync()
        })
        workspaceTokens.append(nc.addObserver(forName: NSWorkspace.didHideApplicationNotification, object: nil, queue: .main) { [weak self] n in
            guard let self, let app = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            let now = Date()
            self.lock.withLock {
                self._recentHiddenPIDs[app.processIdentifier] = now
                self._recentHiddenPIDs = self._recentHiddenPIDs.filter { now.timeIntervalSince($0.value) < 5 }
            }
        })
        startOwnWindows()

        let running = NSWorkspace.shared.runningApplications
        thread.async { [weak self] in
            guard let self else { return }
            for app in running { self.observe(app, attempt: 0) }
            if let front = NSWorkspace.shared.frontmostApplication { self.refreshFocus(pid: front.processIdentifier) }
        }
    }

    // MARK: On-screen list (CGWindowList; needs no permission for bounds)

    @discardableResult
    private func refreshOnScreen(notBefore earliest: CFTimeInterval) -> Bool {
        let (active, needsScan) = lock.withLock {
            (pollingActive, cadence.needsScan(notBefore: max(earliest, resumed.start)))
        }
        guard active else { return false }
        if !needsScan { return true }
        let start = CACurrentMediaTime()
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return false }
        var map: [CGWindowID: CGRect] = [:]
        var stack: [(id: CGWindowID, frame: CGRect, pid: pid_t)] = []
        for w in list {
            guard (w[kCGWindowLayer as String] as? Int) == 0,
                  let id = w[kCGWindowNumber as String] as? CGWindowID,
                  let b = w[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: b) else { continue }
            map[id] = rect
            stack.append((id, rect, (w[kCGWindowOwnerPID as String] as? pid_t) ?? 0))
        }
        let now = Date()
        var moved: WindowInfo?
        var auditPIDs = Set<pid_t>()
        var disappearances: [WindowInfo] = []
        let accepted = lock.withLock {
            guard pollingActive, start >= resumed.start else { return false }
            // After a long idle interval the last sighting can be older than
            // four seconds. Start the grace period when absence is observed.
            for (id, frame) in _onScreen where map[id] == nil && _windows[id] != nil {
                _recentOnScreen[id] = (frame, now)
                // Only reconcile fresh changes. A stale idle scan must never
                // replay an old closure. Focus loss has its own one-shot check.
                if start - cadence.lastScan < 0.35, disappearances.count < 4,
                   let info = _windows[id], info.pid != getpid(), vanishTargets[id] == nil {
                    disappearances.append(info)
                }
            }
            _onScreen = map
            cadence.scanned(at: start)
            _stack = stack
            for (id, rect) in map {
                _recentOnScreen[id] = (rect, now)
                if _windows[id] != nil { _windows[id]?.frame = rect }
                if _focused?.windowID == id, _focused?.frame != rect {
                    _focused?.frame = rect
                    moved = _focused
                }
            }
            // A missed AX destroy can leave an entry behind even when the
            // subscription succeeded. Check it once, after the grace period.
            _recentOnScreen = _recentOnScreen.filter { id, entry in
                guard now.timeIntervalSince(entry.seen) >= 4 else { return true }
                if let owner = _windows[id]?.pid, owner != getpid(), !_minimizedIDs.contains(id) {
                    auditPIDs.insert(owner)
                }
                return false
            }
            return true
        }
        guard accepted else { return false }
        for info in disappearances { verifyDisappearance(info, since: start) }
        if !auditPIDs.isEmpty {
            thread.async { [weak self, auditPIDs] in
                guard let self else { return }
                for pid in auditPIDs {
                    if let app = self.apps[pid] { self.scheduleAudit(app) }
                }
            }
        }
        if let moved { notifyMovement(moved) }
        return true
    }

    private func notifyMovement(_ window: WindowInfo) {
        noteActivity()
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.delegate?.windowTracker(self, geometryChanged: window)
        }
    }

    // MARK: AX thread

    private func observe(_ running: NSRunningApplication, attempt: Int) {
        let pid = running.processIdentifier
        guard apps[pid] == nil, pid != getpid(), !running.isTerminated,
              !Self.ignoredBundles.contains(running.bundleIdentifier ?? "") else { return }
        // Some apps briefly report `.prohibited` / `.accessory` right as they launch before becoming `.regular`.
        if running.activationPolicy != .regular {
            if attempt < 3 {
                DispatchQueue.global().asyncAfter(deadline: .now() + 0.5) { [weak self] in
                    self?.thread.async { self?.observe(running, attempt: attempt + 1) }
                }
            }
            return
        }

        let app = App(running)
        var observer: AXObserver?
        guard AXObserverCreate(pid, axCallback, &observer) == .success, let observer else { return }
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        let r1 = AXObserverAddNotification(observer, app.element, kAXWindowCreatedNotification as CFString, refcon)
        _ = AXObserverAddNotification(observer, app.element, kAXFocusedWindowChangedNotification as CFString, refcon)
        if r1 != .success && r1 != .notificationAlreadyRegistered {
            // Freshly launched apps are often not ready yet; retry a few times.
            if attempt < 6 {
                let delay = [0.3, 0.6, 1.0, 2.0, 4.0, 8.0][attempt]
                DispatchQueue.global().asyncAfter(deadline: .now() + delay) { [weak self] in
                    self?.thread.async { self?.observe(running, attempt: attempt + 1) }
                }
            }
            return
        }
        CFRunLoopAddSource(thread.runLoop, AXObserverGetRunLoopSource(observer), .defaultMode)
        app.observer = observer
        apps[pid] = app
        for w in AX.elements(app.element, kAXWindowsAttribute) { track(w, in: app) }
    }

    @discardableResult
    private func track(_ el: AXUIElement, in app: App) -> TrackedWindow? {
        guard let id = AX.windowID(el) else { return nil }
        if let existing = app.windows[id: id], CFEqual(existing.element, el) { return existing }
        guard AX.string(el, kAXRoleAttribute) == kAXWindowRole as String else { return nil }
        let subrole = AX.string(el, kAXSubroleAttribute) ?? ""
        let acceptedSubrole = subrole == kAXStandardWindowSubrole as String
            || subrole == kAXDialogSubrole as String
            || subrole == kAXSystemDialogSubrole as String
            || subrole.isEmpty
        guard acceptedSubrole else { return nil }
        guard let frame = AX.frame(el), frame.width > 0, frame.height > 0 else { return nil }
        let info = WindowInfo(windowID: id, pid: app.pid, frame: frame,
                              title: AX.string(el, kAXTitleAttribute) ?? "", bundleID: app.bundleID, appName: app.name)
        let tw = TrackedWindow(element: el, info: info)
        tw.minimized = AX.bool(el, kAXMinimizedAttribute) ?? false
        var observesDestroy = false
        if let observer = app.observer {
            let refcon = Unmanaged.passUnretained(self).toOpaque()
            for n in [kAXUIElementDestroyedNotification, kAXWindowMiniaturizedNotification,
                      kAXWindowDeminiaturizedNotification, kAXMovedNotification, kAXResizedNotification,
                      kAXTitleChangedNotification] {
                let result = AXObserverAddNotification(observer, el, n as CFString, refcon)
                if n == kAXUIElementDestroyedNotification {
                    observesDestroy = result == .success || result == .notificationAlreadyRegistered
                }
            }
        }
        app.windows.insert(tw, for: el, id: id)
        app.windowsSinceAudit += 1
        if !observesDestroy || app.windowsSinceAudit >= 32 { scheduleAudit(app) }
        lock.withLock {
            _windows[id] = info
            if tw.minimized { _minimizedIDs.insert(id) } else { _minimizedIDs.remove(id) }
        }
        return tw
    }

    /// Audit high churn or a failed destroy subscription away from the input path.
    /// Never infer destruction solely from absence in the visible CG window list.
    private func scheduleAudit(_ app: App) {
        guard !app.pendingAudit, app.windows.count > 0 else { return }
        app.pendingAudit = true
        screenQueue.asyncAfter(deadline: .now() + 2) { [weak self, weak app] in
            self?.thread.async { [weak self, weak app] in
                guard let self, let app, self.apps[app.pid] === app else { return }
                app.lastAudit = CACurrentMediaTime()
                app.windowsSinceAudit = 0
                guard app.windows.count > 0 else { app.pendingAudit = false; return }
                let live = AX.checkedElements(app.element, kAXWindowsAttribute).map(Set.init)
                let missing = app.windows.candidates(missingFrom: live)
                self.audit(missing[...], in: app)
            }
        }
    }

    private func audit(_ missing: ArraySlice<AXUIElement>, in app: App) {
        for element in missing.prefix(8) {
            guard let window = app.windows[element] else { continue }
            let status = AX.roleStatus(element)
            // An unresponsive app is not evidence of a closed window.
            if status == .cannotComplete { app.pendingAudit = false; return }
            let id = window.info.windowID
            guard status == .invalidUIElement, app.windows.remove(element, id: id) else { continue }
            lock.withLock {
                guard _windows[id]?.pid == app.pid else { return }
                _windows[id] = nil
                _minimizedIDs.remove(id)
                if _focused?.windowID == id { _focused = nil }
            }
        }
        let rest = missing.dropFirst(8)
        guard !rest.isEmpty else {
            app.pendingAudit = false
            if app.windowsSinceAudit >= 32 { scheduleAudit(app) }
            return
        }
        // Yield to real close and focus notifications between batches.
        screenQueue.asyncAfter(deadline: .now() + .milliseconds(30)) { [weak self, weak app] in
            self?.thread.async { [weak self, weak app] in
                guard let self, let app, self.apps[app.pid] === app else { return }
                self.audit(rest, in: app)
            }
        }
    }

    private func find(_ el: AXUIElement) -> (App, TrackedWindow)? {
        if let pid = AX.pid(el), let app = apps[pid], let w = app.windows[el] {
            return (app, w)
        }
        for app in apps.values {
            if let w = app.windows[el] { return (app, w) }
        }
        return nil
    }

    /// Both notification and recovery must retire exactly the same registration.
    /// Removing it on the AX run loop prevents a late callback from playing twice.
    private func finishClose(_ w: TrackedWindow, in app: App, observedAt: CFTimeInterval) {
        let id = w.info.windowID
        guard app.windows[id: id] === w, app.windows.remove(w.element, id: id) else { return }
        let (visible, resolvedFrame): (Bool, CGRect) = lock.withLock {
            guard _windows[id]?.pid == app.pid else { return (false, w.info.frame) }
            let currentFrame = _windows.removeValue(forKey: id)?.frame
            if _focused?.windowID == id { _focused = nil }
            _minimizedIDs.remove(id)
            let recent = _onScreen[id] ?? _recentOnScreen[id]?.frame
            let now = Date()
            let fresh = now.timeIntervalSince(w.created) < 1.0
            let confirmed = pollingActive && resumed.permits(w.info, at: observedAt, minimized: w.minimized,
                spaceChanged: now.timeIntervalSince(_lastSpaceChange) < 0.6,
                hidden: now.timeIntervalSince(_recentHiddenPIDs[app.pid] ?? .distantPast) < 0.8)
            let visible = !w.minimized && (recent != nil || fresh || confirmed)
            return (visible, currentFrame ?? recent ?? w.info.frame)
        }
        guard visible else { return }
        var info = w.info
        info.frame = resolvedFrame
        DispatchQueue.main.async { self.delegate?.windowTracker(self, observed: .close, window: info, observedAt: observedAt) }
    }

    fileprivate func handle(_ notification: String, element el: AXUIElement, observer: AXObserver) {
        switch notification {
        case kAXWindowCreatedNotification:
            guard let pid = AX.pid(el), let app = apps[pid] else { return }
            if let tw = track(el, in: app) {
                scheduleOpenCheck(el: el, windowID: tw.info.windowID)
            } else {
                // Electron / SwiftUI windows sometimes fire AXWindowCreated before CGWindowID or frame is populated.
                DispatchQueue.global().asyncAfter(deadline: .now() + 0.08) { [weak self] in
                    self?.thread.async {
                        guard let self, let app = self.apps[pid], let tw = self.track(el, in: app) else { return }
                        self.scheduleOpenCheck(el: el, windowID: tw.info.windowID)
                    }
                }
            }

        case kAXUIElementDestroyedNotification:
            let observedAt = CACurrentMediaTime()
            // The AX reference in this callback is invalid. Resolve it locally
            // through its observer. Never query its PID, role, or window number.
            guard let app = apps.values.first(where: { $0.observer === observer }),
                  let w = app.windows[el] else {
                log.debug("Window close: no matching registration")
                return
            }
            log.debug("Window close: matched AX destruction")
            finishClose(w, in: app, observedAt: observedAt)

        case kAXWindowMiniaturizedNotification:
            let observedAt = CACurrentMediaTime()
            guard let (_, w) = find(el), !w.minimized else { return }
            w.minimized = true
            let info = lock.withLock {
                _minimizedIDs.insert(w.info.windowID)
                return _windows[w.info.windowID] ?? w.info
            }
            DispatchQueue.main.async { self.delegate?.windowTracker(self, observed: .minimize, window: info, observedAt: observedAt) }

        case kAXWindowDeminiaturizedNotification:
            if let (_, w) = find(el) {
                w.minimized = false
                let id = w.info.windowID
                lock.withLock { _ = _minimizedIDs.remove(id) }
                DispatchQueue.main.async { self.restored(id) }
            }

        case kAXMovedNotification, kAXResizedNotification:
            guard let (_, w) = find(el), lock.withLock({ pollingActive }) else { return }
            guard !w.frameUpdatePending else { return }
            checkStagedWindows(only: w.info.windowID)
            // Coalesce continuous drag/resize notifications and always read the trailing frame.
            w.frameUpdatePending = true
            screenQueue.asyncAfter(deadline: .now() + .milliseconds(32)) { [weak self, weak w] in
                self?.thread.async {
                    guard let self, let w else { return }
                    w.frameUpdatePending = false
                    guard self.lock.withLock({ self.pollingActive }), let frame = AX.frame(w.element) else { return }
                    self.updateFrame(w, frame)
                }
            }

        case kAXTitleChangedNotification:
            guard let (_, w) = find(el) else { return }
            let id = w.info.windowID
            checkStagedWindows(only: id)
            guard !w.tabUpdatePending, focusedWindow?.windowID == id,
                  !CapturePolicy.knownTabbedApp(w.info.bundleID), lock.withLock({ pollingActive }) else { return }
            w.tabUpdatePending = true
            screenQueue.asyncAfter(deadline: .now() + .milliseconds(100)) { [weak self, weak w] in
                self?.thread.async {
                    guard let self, let w else { return }
                    w.tabUpdatePending = false
                    guard self.focusedWindow?.windowID == id, self.lock.withLock({ self.pollingActive }) else { return }
                    w.info.hasMultipleTabs = AX.hasMultipleTabs(w.element)
                    self.lock.withLock {
                        if self._focused?.windowID == id { self._focused?.hasMultipleTabs = w.info.hasMultipleTabs }
                        self._windows[id]?.hasMultipleTabs = w.info.hasMultipleTabs
                    }
                }
            }

        case kAXFocusedWindowChangedNotification:
            guard let pid = AX.pid(el), NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return }
            refreshFocus(pid: pid)

        default:
            break
        }
    }

    private func scheduleOpenCheck(el: AXUIElement, windowID id: CGWindowID) {
        noteActivity()
        // Give the window a moment to appear on screen before decorating it.
        screenQueue.asyncAfter(deadline: .now() + 0.12) { [weak self] in
            guard let self, self.refreshOnScreen(notBefore: CACurrentMediaTime() - 0.010),
                  !self.hasStage(id) else { return }
            self.thread.async {
                guard let (_, w) = self.find(el), !w.minimized, self.isOnScreen(id) else { return }
                if let f = AX.frame(el) { self.updateFrame(w, f) }
                let info = w.info
                DispatchQueue.main.async { self.delegate?.windowTracker(self, observed: .open, window: info, observedAt: nil) }
            }
        }
    }

    private func updateFrame(_ w: TrackedWindow, _ f: CGRect) {
        w.info.frame = f
        publishFrame(w.info)
    }

    /// AX often reports a moved window before the next CG poll. Keep the front-to-back
    /// list and last visible bounds in sync, including during a close or minimize.
    private func publishFrame(_ info: WindowInfo) {
        let id = info.windowID
        let changed = lock.withLock {
            guard let old = _windows[id], old.pid == info.pid, old.frame != info.frame else { return false }
            _windows[id]?.frame = info.frame
            if _focused?.windowID == id { _focused?.frame = info.frame }
            if _ownKey?.windowID == id { _ownKey?.frame = info.frame }
            if _onScreen[id] != nil {
                _onScreen[id] = info.frame
                _recentOnScreen[id] = (info.frame, Date())
                if let index = _stack.firstIndex(where: { $0.id == id }) { _stack[index].frame = info.frame }
            }
            return pollingActive
        }
        if changed { notifyMovement(info) }
    }

    /// Only consider a transition from a recently visible, registered window.
    /// A hidden/minimized window, a Stage Manager switch or a slow AX request
    /// alone is never proof of closure.
    static func confirmedMissing(role: AXError, listed: Bool?, serverWindow: Bool?) -> Bool {
        if role == .invalidUIElement { return true }
        return role == .success && listed == false && serverWindow == false
    }

    static func canRecoverClose(elapsed: TimeInterval, onScreen: Bool, minimized: Bool,
                                hidden: Bool, spaceChanged: Bool) -> Bool {
        elapsed >= 0 && elapsed < 0.35 && !onScreen && !minimized && !hidden && !spaceChanged
    }

    private func canRecover(_ info: WindowInfo, since start: CFTimeInterval) -> Bool {
        let id = info.windowID, now = Date()
        return lock.withLock {
            guard pollingActive, start >= resumed.start, _windows[id]?.pid == info.pid,
                  let recent = _recentOnScreen[id], now.timeIntervalSince(recent.seen) < 0.45 else { return false }
            return Self.canRecoverClose(elapsed: CACurrentMediaTime() - start,
                onScreen: _onScreen[id] != nil, minimized: _minimizedIDs.contains(id),
                hidden: now.timeIntervalSince(_recentHiddenPIDs[info.pid] ?? .distantPast) < 0.8,
                spaceChanged: now.timeIntervalSince(_lastSpaceChange) < 0.6)
        }
    }

    /// AXPress and some custom title bars do not generate a physical mouse-up.
    /// Check just the affected window off the main thread, with no idle timer.
    private func verifyDisappearance(_ info: WindowInfo, since start: CFTimeInterval) {
        let id = info.windowID, owner = info.pid
        guard canRecover(info, since: start) else { return }
        thread.async { [weak self] in
            guard let self, let app = self.apps[owner], let w = app.windows[id: id],
                  !w.minimized, self.canRecover(info, since: start) else { return }
            let status = AX.roleStatus(w.element)
            var listed: Bool?, exists: Bool?
            if status == .success {
                // A live server window can be on another Space, hidden or
                // minimized. Do not ask the app for every window in that case.
                let server = CGWindowListCopyWindowInfo(.optionIncludingWindow, id) as? [[String: Any]]
                exists = server.map { !$0.isEmpty }
                if exists == false {
                    listed = AX.checkedElements(app.element, kAXWindowsAttribute)?.contains {
                        CFEqual($0, w.element) || AX.windowID($0) == id
                    }
                }
            }
            guard Self.confirmedMissing(role: status, listed: listed, serverWindow: exists),
                  self.canRecover(info, since: start),
                  let running = NSRunningApplication(processIdentifier: owner),
                  !running.isTerminated, !running.isHidden else { return }
            log.debug("Window close: confirmed missing after focus change")
            self.finishClose(w, in: app, observedAt: start)
        }
    }

    /// Follow the display cadence once, capped between 8 and 16 ms.
    /// On focus changes the normal two-ms CG scan is reused if possible.
    static func firstVerificationMS(fps: Int) -> Int {
        max(8, min(16, 1000 / max(1, fps)))
    }

    /// A very short click may finish before the AX hit test. A location
    /// alone never authorizes a hold or an animation. Confirm real removal.
    func checkReleasedButton(_ candidates: [WindowInfo]) {
        scheduleCloseVerification(candidates, lostFocus: false)
    }

    private func scheduleCloseVerification(_ candidates: [WindowInfo], lostFocus: Bool) {
        guard !candidates.isEmpty else { return }
        let start = CACurrentMediaTime()
        let delay = lock.withLock { pollingActive ? firstCheckMS : 0 }
        guard delay > 0 else { return }
        screenQueue.asyncAfter(deadline: .now() + .milliseconds(delay)) { [weak self] in
            guard let self else { return }
            let remaining = candidates.filter {
                self.info(for: $0.windowID)?.pid == $0.pid &&
                (!lostFocus || self.focusedWindow?.windowID != $0.windowID) &&
                self.vanishTargets[$0.windowID] == nil
            }
            guard !remaining.isEmpty else { return }
            // A focus notification already scheduled a scan. Do not add
            // another immediate full WindowServer pass on every app switch.
            if !lostFocus { _ = self.refreshOnScreen(notBefore: start + Double(delay) * 0.0005) }
            for info in remaining { self.verifyDisappearance(info, since: start) }

            // Keep the former confirmation point for clients whose order-out
            // happens after the next refresh or whose first AX read was early.
            let remainingMS = max(1, 32 - Int((CACurrentMediaTime() - start) * 1000))
            self.screenQueue.asyncAfter(deadline: .now() + .milliseconds(remainingMS)) { [weak self] in
                guard let self, CACurrentMediaTime() - start < 0.35 else { return }
                let pending = remaining.filter {
                    self.info(for: $0.windowID)?.pid == $0.pid &&
                    (!lostFocus || self.focusedWindow?.windowID != $0.windowID) &&
                    self.vanishTargets[$0.windowID] == nil
                }
                guard !pending.isEmpty else { return }
                if pending.contains(where: { self.isOnScreen($0.windowID) }) {
                    guard self.refreshOnScreen(notBefore: start + 0.018) else { return }
                }
                for info in pending { self.verifyDisappearance(info, since: start) }
            }
        }
    }

    private func refreshFocus(pid: pid_t) {
        var info: WindowInfo?
        if pid == getpid() {
            info = lock.withLock { _ownKey }
        } else if apps[pid] == nil, let running = NSRunningApplication(processIdentifier: pid) {
            observe(running, attempt: 0)
        }
        if let app = apps[pid], CACurrentMediaTime() - app.lastAudit > 60 { scheduleAudit(app) }
        if pid != getpid(), let app = apps[pid], let el = AX.element(app.element, kAXFocusedWindowAttribute), let tw = track(el, in: app) {
            if let f = AX.frame(el) { updateFrame(tw, f) }
            tw.info.title = AX.string(el, kAXTitleAttribute) ?? tw.info.title
            tw.info.hasMultipleTabs = !CapturePolicy.knownTabbedApp(tw.info.bundleID) && AX.hasMultipleTabs(el)
            info = tw.info
        }
        let previous: WindowInfo? = lock.withLock {
            let old = _focused
            _focused = info
            if let info { _windows[info.windowID] = info }
            return old
        }
        if previous?.windowID != info?.windowID {
            refreshOnScreenAsync()
            if let previous, previous.pid != getpid() {
                scheduleCloseVerification([previous], lostFocus: true)
            }
            DispatchQueue.main.async { self.delegate?.windowTracker(self, focusChangedTo: info) }
        }
    }

    // MARK: Folio's own windows (main thread)
    //
    // Folio isn't watched through Accessibility like other apps (that would mean asking its own
    // main thread for answers), so its Settings window is followed through AppKit instead.

    private static func isOwnTracked(_ w: NSWindow) -> Bool {
        !(w is NSPanel) && w.styleMask.contains(.titled)
    }

    private func ownInfo(_ w: NSWindow) -> WindowInfo? {
        guard w.windowNumber > 0 else { return nil }
        return WindowInfo(windowID: CGWindowID(w.windowNumber), pid: getpid(), frame: ScreenGeometry.toGlobal(w.frame),
                          title: w.title, bundleID: Bundle.main.bundleIdentifier, appName: "Folio")
    }

    private func startOwnWindows() {
        let handlers: [(Notification.Name, (WindowTracker, NSWindow) -> Void)] = [
            (NSWindow.didChangeOcclusionStateNotification, { $0.ownWindowMaybeOpened($1) }),
            (NSWindow.didBecomeKeyNotification, { $0.ownWindowMaybeOpened($1); $0.ownFocusChanged() }),
            (NSWindow.didResignKeyNotification, { t, _ in t.ownFocusChanged() }),
            (NSWindow.didMoveNotification, { $0.ownWindowFrameChanged($1) }),
            (NSWindow.didResizeNotification, { $0.ownWindowFrameChanged($1) }),
            (NSWindow.willMiniaturizeNotification, { $0.ownWindowWillMiniaturize($1) }),
            (NSWindow.didDeminiaturizeNotification, { t, w in
                if w.windowNumber > 0 { t.restored(CGWindowID(w.windowNumber)) }
            }),
            (NSWindow.willCloseNotification, { $0.ownWindowWillClose($1) }),
        ]
        for (name, handler) in handlers {
            ownTokens.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] n in
                guard let self, let w = n.object as? NSWindow, Self.isOwnTracked(w) else { return }
                handler(self, w)
            })
        }
        // Settings may already be up: it asks for permissions before tracking can start.
        for w in NSApp.windows where Self.isOwnTracked(w) && w.isVisible { ownWindowMaybeOpened(w, announce: false) }
        ownFocusChanged()
    }

    private func ownWindowMaybeOpened(_ w: NSWindow, announce: Bool = true) {
        let key = ObjectIdentifier(w)
        guard !ownOpen.contains(key), w.isVisible, !w.isMiniaturized, let info = ownInfo(w) else { return }
        ownOpen.insert(key)
        lock.withLock { _windows[info.windowID] = info }
        guard announce else { return }
        // Let it reach the screen and draw first, as with other apps' new windows.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self, weak w] in
            guard let self, let w, w.isVisible, let info = self.ownInfo(w) else { return }
            self.refreshOnScreenAsync()
            self.delegate?.windowTracker(self, observed: .open, window: info, observedAt: nil)
        }
    }

    private func ownWindowFrameChanged(_ w: NSWindow) {
        guard let info = ownInfo(w) else { return }
        publishFrame(info)
    }

    private func restored(_ id: CGWindowID) {
        screenQueue.async { [weak self] in
            guard let self, self.vanishTargets[id]?.event == .minimize else { return }
            self.vanishTargets[id] = nil
            if self.vanishTargets.isEmpty { self.stopVanishTimer() }
        }
        delegate?.windowTracker(self, restored: id)
    }

    private func ownWindowWillMiniaturize(_ w: NSWindow) {
        guard ownOpen.contains(ObjectIdentifier(w)), let info = ownInfo(w) else { return }
        delegate?.windowTracker(self, observed: .minimize, window: info, observedAt: nil)
    }

    private func ownWindowWillClose(_ w: NSWindow) {
        guard ownOpen.remove(ObjectIdentifier(w)) != nil, let info = ownInfo(w) else { return }
        lock.withLock { _windows[info.windowID] = nil }
        if !w.isMiniaturized { delegate?.windowTracker(self, observed: .close, window: info, observedAt: nil) }
    }

    private func ownFocusChanged() {
        let key = NSApp.keyWindow.flatMap { Self.isOwnTracked($0) ? ownInfo($0) : nil }
        let active = NSApp.isActive
        let changed: Bool = lock.withLock {
            _ownKey = key
            if let key { _windows[key.windowID] = key }
            guard active else { return false }
            let old = _focused
            _focused = key
            return old?.windowID != key?.windowID
        }
        if changed { delegate?.windowTracker(self, focusChangedTo: key) }
    }

    private func appTerminated(_ pid: pid_t, observedAt: CFTimeInterval) {
        guard let app = apps.removeValue(forKey: pid) else { return }
        let visible: [WindowInfo] = lock.withLock {
            // Preserve exact back-to-front z-order using `_stack` indices.
            var zOrder: [CGWindowID: Int] = [:]
            for (idx, item) in _stack.enumerated() { zOrder[item.id] = idx }
            var out: [(WindowInfo, Int)] = []
            for w in app.windows.values {
                let id = w.info.windowID
                guard _windows[id]?.pid == pid else { continue }
                if !w.minimized, _onScreen[id] != nil || _recentOnScreen[id] != nil {
                    out.append((_windows[id] ?? w.info, zOrder[id] ?? 999))
                }
                _windows[id] = nil
                _minimizedIDs.remove(id)
            }
            if _focused?.pid == pid { _focused = nil }
            return out.sorted { $0.1 > $1.1 }.map(\.0)
        }
        if let observer = app.observer {
            CFRunLoopRemoveSource(thread.runLoop, AXObserverGetRunLoopSource(observer), .defaultMode)
        }
        DispatchQueue.main.async { self.delegate?.windowTracker(self, appTerminated: pid, windows: visible, observedAt: observedAt) }
    }
}

private func axCallback(_ observer: AXObserver, _ element: AXUIElement, _ notification: CFString, _ refcon: UnsafeMutableRawPointer?) {
    guard let refcon else { return }
    let tracker = Unmanaged<WindowTracker>.fromOpaque(refcon).takeUnretainedValue()
    tracker.handle(notification as String, element: element, observer: observer)
}
