import AppKit
import ApplicationServices

struct WindowInfo: Hashable {
    let windowID: CGWindowID
    let pid: pid_t
    /// Global frame, top-left origin (AX / CGWindow space).
    var frame: CGRect
    var title: String
    let bundleID: String?
    let appName: String

    /// Whether this window fills its display (native or borderless full-screen).
    var isFullscreen: Bool {
        let ak = ScreenGeometry.toAppKit(frame)
        guard let screen = ScreenGeometry.screen(for: ak) else { return false }
        let sf = screen.frame
        return abs(ak.minX - sf.minX) <= 3 && abs(ak.minY - sf.minY) <= 3
            && abs(ak.width - sf.width) <= 3 && abs(ak.height - sf.height) <= 3
    }
}

protocol WindowTrackerDelegate: AnyObject {
    /// Main thread.
    func windowTracker(_ tracker: WindowTracker, observed event: WindowEvent, window: WindowInfo)
    /// Main thread.
    func windowTracker(_ tracker: WindowTracker, focusChangedTo window: WindowInfo?)
    /// Main thread. `windows` are the app's windows that were visible when it quit.
    func windowTracker(_ tracker: WindowTracker, appTerminated pid: pid_t, windows: [WindowInfo])
    /// Main thread: a tracked window moved or resized (used to cancel any pre-staged panel on a live window).
    func windowTracker(_ tracker: WindowTracker, windowFrameChanged windowID: CGWindowID)
}

/// Follows every regular app's windows through Accessibility notifications and reports
/// open / close / minimize, plus focus changes.
final class WindowTracker {
    weak var delegate: WindowTrackerDelegate?

    private final class TrackedWindow {
        let element: AXUIElement
        var info: WindowInfo
        var minimized = false
        let created = Date()
        init(element: AXUIElement, info: WindowInfo) { self.element = element; self.info = info }
    }

    private final class App {
        let pid: pid_t
        let element: AXUIElement
        let bundleID: String?
        let name: String
        var observer: AXObserver?
        var windows: [TrackedWindow] = []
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
    private var _onScreen: [CGWindowID: CGRect] = [:]
    private var _onScreenUpdated = Date.distantPast
    /// Recently visible windows (kept for a few seconds), so a window that took a moment to
    /// destroy after vanishing from screen still counts as visible.
    private var _recentOnScreen: [CGWindowID: (frame: CGRect, seen: Date)] = [:]
    private var _windows: [CGWindowID: WindowInfo] = [:]
    /// Same windows as `_onScreen`, front to back, with their owners.
    private var _stack: [(id: CGWindowID, frame: CGRect, pid: pid_t)] = []
    /// Exit's own key window, if any.
    private var _ownKey: WindowInfo?
    private var _lastSpaceChange = Date.distantPast
    private var _recentHiddenPIDs: [pid_t: Date] = [:]
    private var _minimizedIDs: Set<CGWindowID> = []

    private let screenQueue = DispatchQueue(label: "folio.screen", qos: .utility)
    private var screenRefreshPending = false
    private var screenTimer: DispatchSourceTimer?
    private var vanishTimer: DispatchSourceTimer?
    private var vanishTargets: [CGWindowID: (event: WindowEvent, deadline: CFAbsoluteTime, zOrder: Int)] = [:]
    private var pollingActive = false
    private var workspaceTokens: [NSObjectProtocol] = []
    private var ownTokens: [NSObjectProtocol] = []
    /// Exit's own windows that are open (visible or minimized). Main thread only.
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

    /// The frontmost ordinary window under a global (top-left origin) point.
    /// Non-blocking so calling from the CGEventTap thread never stalls system input;
    /// triggers an asynchronous background refresh if the cached stack is >250 ms old.
    func topWindow(at point: CGPoint) -> (id: CGWindowID, frame: CGRect, pid: pid_t)? {
        let (hit, stale): ((CGWindowID, CGRect, pid_t)?, Bool) = lock.withLock {
            (_stack.first { $0.frame.contains(point) }, Date().timeIntervalSince(_onScreenUpdated) > 0.25)
        }
        if stale { refreshOnScreenAsync() }
        return hit
    }

    /// Coalesced background refresh of on-screen window z-order & frames (never blocks main or tap threads).
    func refreshOnScreenAsync() {
        let shouldSchedule: Bool = lock.withLock {
            guard !screenRefreshPending else { return false }
            screenRefreshPending = true
            return true
        }
        guard shouldSchedule else { return }
        screenQueue.async { [weak self] in
            guard let self else { return }
            self.refreshOnScreen()
            self.lock.withLock { self.screenRefreshPending = false }
        }
    }

    /// Pauses or resumes the background on-screen polling timer (saves CPU when Folio is disabled).
    func setPollingEnabled(_ enabled: Bool) {
        guard started else { return }
        if enabled {
            if screenTimer == nil {
                let timer = DispatchSource.makeTimerSource(queue: screenQueue)
                timer.schedule(deadline: .now(), repeating: .milliseconds(900), leeway: .milliseconds(200))
                timer.setEventHandler { [weak self] in self?.refreshOnScreen() }
                timer.resume()
                screenTimer = timer
            }
            pollingActive = true
        } else {
            screenTimer?.cancel()
            screenTimer = nil
            pollingActive = false
        }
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

    /// Watches specific window IDs at 8 ms intervals on `screenQueue` immediately after a close / quit
    /// input is released, catching both `⌘Q` early window hide and hidden-on-close (`orderOut`) apps
    /// within a single display frame instead of waiting 140–300 ms for timers or process termination.
    func watchWindowsVanish(windowIDs: [CGWindowID], event: WindowEvent, timeout: TimeInterval = 0.45) {
        guard !windowIDs.isEmpty else { return }
        screenQueue.async { [weak self] in
            guard let self else { return }
            let deadline = CFAbsoluteTimeGetCurrent() + timeout
            let zOrderMap: [CGWindowID: Int] = self.lock.withLock {
                // Higher index = further back in `_stack` (0 is frontmost).
                var map: [CGWindowID: Int] = [:]
                for (idx, item) in self._stack.enumerated() { map[item.id] = idx }
                return map
            }
            for id in windowIDs {
                self.vanishTargets[id] = (event: event, deadline: deadline, zOrder: zOrderMap[id] ?? 999)
            }
            self.startVanishTimerIfNeeded()
            self.pollVanishTargets()
        }
    }

    private func startVanishTimerIfNeeded() {
        guard vanishTimer == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: screenQueue)
        timer.schedule(deadline: .now() + .milliseconds(8), repeating: .milliseconds(8), leeway: .milliseconds(2))
        timer.setEventHandler { [weak self] in self?.pollVanishTargets() }
        timer.resume()
        vanishTimer = timer
    }

    private func stopVanishTimer() {
        vanishTimer?.cancel()
        vanishTimer = nil
    }

    private func pollVanishTargets() {
        let nowMono = CFAbsoluteTimeGetCurrent()
        vanishTargets = vanishTargets.filter { $0.value.deadline > nowMono }
        if vanishTargets.isEmpty {
            stopVanishTimer()
            return
        }
        guard refreshOnScreen() else { return }
        let now = Date()
        var vanished: [(info: WindowInfo, event: WindowEvent, zOrder: Int)] = []
        let aborted: Bool = lock.withLock {
            // Never mistake a Space switch for closed windows.
            if now.timeIntervalSince(_lastSpaceChange) < 0.6 { return true }
            for (id, spec) in vanishTargets {
                if _onScreen[id] != nil { continue }
                if _minimizedIDs.contains(id) { continue }
                guard var info = _windows[id] else { continue }
                if let hiddenAt = _recentHiddenPIDs[info.pid], now.timeIntervalSince(hiddenAt) < 0.8 { continue }
                if let recent = _recentOnScreen[id] { info.frame = recent.frame }
                vanished.append((info, spec.event, spec.zOrder))
            }
            return false
        }
        if aborted {
            vanishTargets.removeAll()
            stopVanishTimer()
            return
        }
        guard !vanished.isEmpty else { return }
        for item in vanished { vanishTargets.removeValue(forKey: item.info.windowID) }
        if vanishTargets.isEmpty { stopVanishTimer() }

        // Dispatch directly to Main Thread (zero blocking AX IPC against a quitting/closing process!).
        let ordered = vanished.sorted { $0.zOrder > $1.zOrder }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            for item in ordered {
                self.delegate?.windowTracker(self, observed: item.event, window: item.info)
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
            self?.thread.async { self?.appTerminated(app.processIdentifier) }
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

        setPollingEnabled(true)
    }

    // MARK: On-screen list (CGWindowList; needs no permission for bounds)

    @discardableResult
    func refreshOnScreen() -> Bool {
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
        lock.withLock {
            _onScreen = map
            _onScreenUpdated = now
            _stack = stack
            for (id, rect) in map {
                _recentOnScreen[id] = (rect, now)
                if _windows[id] != nil { _windows[id]?.frame = rect }
            }
            // Retain recently visible windows for 4 seconds so slow close/save dialogs aren't dropped.
            _recentOnScreen = _recentOnScreen.filter { now.timeIntervalSince($0.value.seen) < 4.0 }
        }
        return true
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
        if let existing = app.windows.first(where: { CFEqual($0.element, el) }) { return existing }
        guard AX.string(el, kAXRoleAttribute) == kAXWindowRole as String else { return nil }
        let subrole = AX.string(el, kAXSubroleAttribute) ?? ""
        let acceptedSubrole = subrole == kAXStandardWindowSubrole as String
            || subrole == kAXDialogSubrole as String
            || subrole == kAXSystemDialogSubrole as String
            || subrole.isEmpty
        guard acceptedSubrole else { return nil }
        guard let id = AX.windowID(el), let frame = AX.frame(el), frame.width > 0, frame.height > 0 else { return nil }
        let info = WindowInfo(windowID: id, pid: app.pid, frame: frame,
                              title: AX.string(el, kAXTitleAttribute) ?? "", bundleID: app.bundleID, appName: app.name)
        let tw = TrackedWindow(element: el, info: info)
        tw.minimized = AX.bool(el, kAXMinimizedAttribute) ?? false
        if let observer = app.observer {
            let refcon = Unmanaged.passUnretained(self).toOpaque()
            for n in [kAXUIElementDestroyedNotification, kAXWindowMiniaturizedNotification,
                      kAXWindowDeminiaturizedNotification, kAXMovedNotification, kAXResizedNotification] {
                AXObserverAddNotification(observer, el, n as CFString, refcon)
            }
        }
        app.windows.append(tw)
        lock.withLock {
            _windows[id] = info
            if tw.minimized { _minimizedIDs.insert(id) } else { _minimizedIDs.remove(id) }
        }
        return tw
    }

    private func find(_ el: AXUIElement) -> (App, TrackedWindow)? {
        if let pid = AX.pid(el), let app = apps[pid], let w = app.windows.first(where: { CFEqual($0.element, el) }) {
            return (app, w)
        }
        for app in apps.values {
            if let w = app.windows.first(where: { CFEqual($0.element, el) }) { return (app, w) }
        }
        return nil
    }

    fileprivate func handle(_ notification: String, element el: AXUIElement) {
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
            guard let (app, w) = find(el) else { return }
            app.windows.removeAll { $0 === w }
            let id = w.info.windowID
            let (visible, resolvedFrame): (Bool, CGRect) = lock.withLock {
                _windows[id] = nil
                _minimizedIDs.remove(id)
                let recent = _onScreen[id] ?? _recentOnScreen[id]?.frame
                let fresh = Date().timeIntervalSince(w.created) < 1.0
                return (!w.minimized && (recent != nil || fresh), recent ?? w.info.frame)
            }
            guard visible else { return }
            var info = w.info
            info.frame = resolvedFrame
            DispatchQueue.main.async { self.delegate?.windowTracker(self, observed: .close, window: info) }

        case kAXWindowMiniaturizedNotification:
            guard let (_, w) = find(el), !w.minimized else { return }
            w.minimized = true
            lock.withLock { _ = _minimizedIDs.insert(w.info.windowID) }
            let info = w.info
            DispatchQueue.main.async { self.delegate?.windowTracker(self, observed: .minimize, window: info) }

        case kAXWindowDeminiaturizedNotification:
            if let (_, w) = find(el) {
                w.minimized = false
                lock.withLock { _ = _minimizedIDs.remove(w.info.windowID) }
            }

        case kAXMovedNotification, kAXResizedNotification:
            guard let (_, w) = find(el), let f = AX.frame(el) else { return }
            updateFrame(w, f)
            let wid = w.info.windowID
            DispatchQueue.main.async { self.delegate?.windowTracker(self, windowFrameChanged: wid) }

        case kAXFocusedWindowChangedNotification:
            guard let pid = AX.pid(el), NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return }
            refreshFocus(pid: pid)

        default:
            break
        }
    }

    private func scheduleOpenCheck(el: AXUIElement, windowID id: CGWindowID) {
        // Give the window a moment to appear on screen before decorating it.
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.12) { [weak self] in
            self?.refreshOnScreen()
            self?.thread.async {
                guard let self, let (_, w) = self.find(el), !w.minimized, self.isOnScreen(id) else { return }
                if let f = AX.frame(el) { self.updateFrame(w, f) }
                let info = w.info
                DispatchQueue.main.async { self.delegate?.windowTracker(self, observed: .open, window: info) }
            }
        }
    }

    private func updateFrame(_ w: TrackedWindow, _ f: CGRect) {
        w.info.frame = f
        let id = w.info.windowID
        lock.withLock { _windows[id]?.frame = f }
    }

    private func refreshFocus(pid: pid_t) {
        var info: WindowInfo?
        if pid == getpid() {
            info = lock.withLock { _ownKey }
        } else if apps[pid] == nil, let running = NSRunningApplication(processIdentifier: pid) {
            observe(running, attempt: 0)
        }
        if pid != getpid(), let app = apps[pid], let el = AX.element(app.element, kAXFocusedWindowAttribute), let tw = track(el, in: app) {
            if let f = AX.frame(el) { updateFrame(tw, f) }
            tw.info.title = AX.string(el, kAXTitleAttribute) ?? tw.info.title
            info = tw.info
        }
        let changed: Bool = lock.withLock {
            let old = _focused
            _focused = info
            if let info { _windows[info.windowID] = info }
            return old?.windowID != info?.windowID
        }
        if changed {
            refreshOnScreenAsync()
            DispatchQueue.main.async { self.delegate?.windowTracker(self, focusChangedTo: info) }
        }
    }

    // MARK: Exit's own windows (main thread)
    //
    // Exit isn't watched through Accessibility like other apps (that would mean asking its own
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
            self.delegate?.windowTracker(self, observed: .open, window: info)
        }
    }

    private func ownWindowFrameChanged(_ w: NSWindow) {
        guard let info = ownInfo(w) else { return }
        lock.withLock {
            if _windows[info.windowID] != nil { _windows[info.windowID] = info }
            if _ownKey?.windowID == info.windowID { _ownKey = info }
            if _focused?.windowID == info.windowID { _focused = info }
        }
    }

    private func ownWindowWillMiniaturize(_ w: NSWindow) {
        guard ownOpen.contains(ObjectIdentifier(w)), let info = ownInfo(w) else { return }
        delegate?.windowTracker(self, observed: .minimize, window: info)
    }

    private func ownWindowWillClose(_ w: NSWindow) {
        guard ownOpen.remove(ObjectIdentifier(w)) != nil, let info = ownInfo(w) else { return }
        lock.withLock { _windows[info.windowID] = nil }
        if !w.isMiniaturized { delegate?.windowTracker(self, observed: .close, window: info) }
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

    private func appTerminated(_ pid: pid_t) {
        guard let app = apps.removeValue(forKey: pid) else { return }
        let visible: [WindowInfo] = lock.withLock {
            // Preserve exact back-to-front z-order using `_stack` indices.
            var zOrder: [CGWindowID: Int] = [:]
            for (idx, item) in _stack.enumerated() { zOrder[item.id] = idx }
            var out: [(WindowInfo, Int)] = []
            for w in app.windows {
                let id = w.info.windowID
                if !w.minimized, let f = _onScreen[id] ?? _recentOnScreen[id]?.frame {
                    var i = w.info
                    i.frame = f
                    out.append((i, zOrder[id] ?? 999))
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
        DispatchQueue.main.async { self.delegate?.windowTracker(self, appTerminated: pid, windows: visible) }
    }
}

private func axCallback(_ observer: AXObserver, _ element: AXUIElement, _ notification: CFString, _ refcon: UnsafeMutableRawPointer?) {
    guard let refcon else { return }
    let tracker = Unmanaged<WindowTracker>.fromOpaque(refcon).takeUnretainedValue()
    tracker.handle(notification as String, element: element)
}
