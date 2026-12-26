import AppKit
import QuartzCore

/// What the user is about to do.
enum Intent {
    case closeWindow, quitApp, minimize

    var event: WindowEvent {
        switch self {
        case .closeWindow: .close
        case .quitApp: .quit
        case .minimize: .minimize
        }
    }
}

/// Session-only, including timeout releases. Never retain key codes or app names.
struct ShortcutLatency {
    private var samples: [Double] = []

    mutating func record(milliseconds: Double) {
        if samples.count == 100 { samples.removeFirst() }
        samples.append(milliseconds)
    }

    var summary: (count: Int, p95Ms: Double?) {
        guard !samples.isEmpty else { return (0, nil) }
        let rank = (samples.count * 95 + 99) / 100
        return (samples.count, samples.sorted()[rank - 1])
    }
}

protocol EventInterceptorDelegate: AnyObject {
    /// Tap thread, must return immediately: should this shortcut be held while we snapshot?
    func interceptorShouldHold(_ intent: Intent, explicitWindow: Bool) -> Bool
    func interceptorNewInput()
    /// Tap thread: start the snapshot (asynchronously) and call `done` from any thread.
    func interceptorPrepare(_ intent: Intent, done: @escaping () -> Void)
    /// Tap thread: a left click happened (never held). Used to detect traffic-light buttons.
    func interceptorMouseDown(at point: CGPoint, windowID: CGWindowID?)
    /// Tap thread: optional cache prefetch only, never evidence of a click or a close.
    func interceptorApproachedClose(_ window: WindowInfo)
    /// Tap thread: should this leftMouseUp be held briefly so capture + Frame-0 pre-stage completes before release?
    func interceptorShouldHoldMouseUp(at point: CGPoint) -> Bool
    /// Tap thread: finish any pending button capture + pre-stage Frame 0, then call `done`.
    func interceptorPrepareMouseUp(done: @escaping () -> Void)
    /// Tap thread: called immediately after a held shortcut is re-posted to the target app.
    func interceptorDidRelease(_ intent: Intent)
    /// Tap thread: called immediately when a held leftMouseUp is delivered.
    func interceptorMouseUpReleased()
}

extension EventInterceptorDelegate {
    func interceptorApproachedClose(_ window: WindowInfo) {}
}

/// A session event tap that briefly holds eligible ⌘W / ⌘Q (and the mouse-up on a close button)
/// so the window can be photographed in its true final state before it disappears.
/// ⌘M is observed without holding it, so macOS can start minimizing immediately.
final class EventInterceptor {
    weak var delegate: EventInterceptorDelegate?
    weak var tracker: WindowTracker?

    private let thread = RunLoopThread(name: "folio.tap")
    private var threadStarted = false
    private struct Tap {
        let port: CFMachPort
        let source: CFRunLoopSource
        let motion: Bool
    }
    private var tap: Tap?
    private var wantsMotion = false
    private var approach = CloseApproach() // tap thread only
    private var changeMaskAfterRelease = false // tap thread only
    private static let tag: Int64 = 0x4558_4954  // marks events we re-post

    private let lock = NSLock()
    private lazy var input = InputHold(enqueue: thread.async, deliver: Self.repost)
    private var latency = ShortcutLatency()
    var shortcutLatency: (count: Int, p95Ms: Double?) {
        let sample = lock.withLock { latency }
        return sample.summary
    }

    var isRunning: Bool {
        lock.withLock { tap.map { CGEvent.tapIsEnabled(tap: $0.port) } ?? false }
    }

    static func eventMask(motion: Bool) -> CGEventMask {
        var types: [CGEventType] = [.keyDown, .keyUp, .flagsChanged, .leftMouseDown, .leftMouseUp,
                                   .rightMouseDown, .otherMouseDown]
        if motion { types.append(.mouseMoved) }
        return types.reduce(CGEventMask(0)) { $0 | (CGEventMask(1) << CGEventMask($1.rawValue)) }
    }

    private func makeTap(motion: Bool) -> Tap? {
        guard let port = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                           eventsOfInterest: Self.eventMask(motion: motion), callback: tapCallback,
                                           userInfo: Unmanaged.passUnretained(self).toOpaque()),
              let source = CFMachPortCreateRunLoopSource(nil, port, 0) else { return nil }
        return Tap(port: port, source: source, motion: motion)
    }

    /// Main thread. A disabled hint must not wake the tap for pointer motion.
    /// Changing the setting never starts a stopped interceptor.
    func setApproachEnabled(_ enabled: Bool) {
        let update = lock.withLock {
            wantsMotion = enabled
            return tap.map { $0.motion != enabled } ?? false
        }
        if update { thread.async { [weak self] in self?.updateMask() } }
    }

    /// Quartz masks are immutable. Swap the source on the same run loop, after
    /// any held event has been posted. No independent motion listener or timer.
    private func updateMask() {
        changeMaskAfterRelease = input.active
        guard !changeMaskAfterRelease else { return }
        lock.withLock {
            guard let old = tap, old.motion != wantsMotion else { return }
            guard let next = makeTap(motion: wantsMotion) else {
                // Keep normal shortcuts and clicks functional if Quartz refuses a replacement.
                log.error("event tap mask update failed")
                return
            }
            CGEvent.tapEnable(tap: old.port, enable: false)
            CFRunLoopRemoveSource(thread.runLoop, old.source, .commonModes)
            CFMachPortInvalidate(old.port)
            tap = next
            approach = CloseApproach()
            CFRunLoopAddSource(thread.runLoop, next.source, .commonModes)
            CGEvent.tapEnable(tap: next.port, enable: true)
        }
    }

    private func inputReleased() {
        if changeMaskAfterRelease { thread.async { [weak self] in self?.updateMask() } }
    }

    @discardableResult
    func start() -> Bool {
        if lock.withLock({ tap != nil }) { return true }
        if !threadStarted { thread.startAndWait(); threadStarted = true }
        let motion = lock.withLock { wantsMotion }
        guard let created = makeTap(motion: motion) ?? (motion ? makeTap(motion: false) : nil) else {
            log.error("event tap creation failed (Accessibility not granted?)")
            return false
        }
        lock.withLock { tap = created }
        thread.async { [weak self] in
            guard let self else { return }
            self.lock.withLock {
                guard self.tap?.port === created.port else { return }
                self.approach = CloseApproach()
                CFRunLoopAddSource(self.thread.runLoop, created.source, .commonModes)
                CGEvent.tapEnable(tap: created.port, enable: true)
            }
        }
        return true
    }

    func stop() {
        let old = lock.withLock {
            defer { tap = nil }
            return tap
        }
        guard let old else { return }
        CGEvent.tapEnable(tap: old.port, enable: false)
        thread.async { [weak self, thread] in
            CFRunLoopRemoveSource(thread.runLoop, old.source, .commonModes)
            self?.changeMaskAfterRelease = false
            self?.approach = CloseApproach()
            self?.input.flush()
        }
        CFMachPortInvalidate(old.port)
    }

    /// WindowServer may not have annotated the event at the session tap yet.
    /// The number is only a candidate hint; it does not authorize a hold.
    static func pointerWindow(_ event: CGEvent) -> CGWindowID? {
        let raw = event.getIntegerValueField(.mouseEventWindowUnderMousePointer)
        guard let id = CGWindowID(exactly: raw), id > 0, id != .max else { return nil }
        return id
    }

    /// Maps the key event to a lowercase ASCII letter (supporting Dvorak/Colemak/AZERTY),
    /// falling back to standard macOS hardware keycodes when using non-Latin IMEs.
    private static func shortcutLetter(for event: CGEvent) -> Character? {
        var chars = [UniChar](repeating: 0, count: 4)
        var length = 0
        event.keyboardGetUnicodeString(maxStringLength: chars.count, actualStringLength: &length, unicodeString: &chars)
        if length == 1, let scalar = UnicodeScalar(chars[0]), scalar.isASCII {
            let lower = Character(scalar).lowercased()
            if let ch = lower.first, ch >= "a" && ch <= "z" { return ch }
        }
        switch event.getIntegerValueField(.keyboardEventKeycode) {
        case 13: return "w"
        case 12: return "q"
        case 46: return "m"
        default: return nil
        }
    }

    fileprivate func handle(_ type: CGEventType, _ event: CGEvent) -> Unmanaged<CGEvent>? {
        let pass = Unmanaged.passUnretained(event)
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            input.flush()
            let currentTap = lock.withLock { tap?.port }
            if let currentTap { CGEvent.tapEnable(tap: currentTap, enable: true) }
            return pass
        }
        // Motion is never input to InputHold. In particular it cannot flush,
        // delay, consume or re-post a key or mouse-up already awaiting capture.
        if type == .mouseMoved {
            let now = CACurrentMediaTime()
            guard !input.active, approach.shouldSample(at: now), lock.withLock({ wantsMotion }),
                  let tracker else { return pass }
            let window = tracker.closeApproachCandidate(at: event.location, windowID: Self.pointerWindow(event))
            if approach.entered(window, at: now), let window { delegate?.interceptorApproachedClose(window) }
            return pass
        }
        if event.getIntegerValueField(.eventSourceUserData) == Self.tag { return pass }

        let newInput = type == .keyDown || type == .leftMouseDown || type == .rightMouseDown || type == .otherMouseDown
        if input.active {
            let reposted = input.flush(followedBy: event)
            if newInput { delegate?.interceptorNewInput() }
            return reposted ? nil : pass
        }

        guard let delegate else { return pass }
        if newInput { delegate.interceptorNewInput() }
        switch type {
        case .keyDown:
            guard event.getIntegerValueField(.keyboardEventAutorepeat) == 0 else { return pass }
            let flags = event.flags
            guard flags.contains(.maskCommand), !flags.contains(.maskControl), !flags.contains(.maskAlternate) else { return pass }
            let intent: Intent?
            switch Self.shortcutLetter(for: event) {
            case "w": intent = .closeWindow                                   // W (⇧⌘W closes windows in browsers)
            case "q": intent = flags.contains(.maskShift) ? nil : .quitApp    // Q (⇧⌘Q is Log Out)
            case "m": intent = flags.contains(.maskShift) ? nil : .minimize   // M
            default: intent = nil
            }
            guard let intent, delegate.interceptorShouldHold(intent, explicitWindow: flags.contains(.maskShift)) else { return pass }
            let timing = CaptureTiming.current
            let timeout = timing.inputTimeout(intent == .quitApp ? .quit : .close)
            let heldOK = input.begin(event, timeout: timeout, onRelease: { [weak self, weak delegate] ms in
                self?.recordHold(ms)
                delegate?.interceptorDidRelease(intent)
                self?.inputReleased()
            }) { done in
                delegate.interceptorPrepare(intent, done: done)
            }
            return heldOK ? nil : pass

        case .leftMouseDown:
            delegate.interceptorMouseDown(at: event.location, windowID: Self.pointerWindow(event))
            return pass

        case .leftMouseUp:
            if delegate.interceptorShouldHoldMouseUp(at: event.location) {
                let heldOK = input.begin(event, timeout: CaptureTiming.current.inputTimeout(.mouseUp), onRelease: { [weak self, weak delegate] _ in
                    delegate?.interceptorMouseUpReleased()
                    self?.inputReleased()
                }) { done in
                    delegate.interceptorPrepareMouseUp(done: done)
                }
                return heldOK ? nil : pass
            }
            return pass

        default:
            return pass
        }
    }

    private func recordHold(_ milliseconds: Double) {
        lock.withLock { latency.record(milliseconds: milliseconds) }
    }

    private static func repost(_ events: [CGEvent]) {
        for e in events {
            e.setIntegerValueField(.eventSourceUserData, value: Self.tag)
            e.post(tap: .cgSessionEventTap)
        }
    }
}

private func tapCallback(_ proxy: CGEventTapProxy, _ type: CGEventType, _ event: CGEvent, _ refcon: UnsafeMutableRawPointer?) -> Unmanaged<CGEvent>? {
    guard let refcon else { return Unmanaged.passUnretained(event) }
    return Unmanaged<EventInterceptor>.fromOpaque(refcon).takeUnretainedValue().handle(type, event)
}
