import AppKit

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
    func interceptorMouseDown(at point: CGPoint)
    /// Tap thread: should this leftMouseUp be held briefly so capture + Frame-0 pre-stage completes before release?
    func interceptorShouldHoldMouseUp(at point: CGPoint) -> Bool
    /// Tap thread: finish any pending button capture + pre-stage Frame 0, then call `done`.
    func interceptorPrepareMouseUp(done: @escaping () -> Void)
    /// Tap thread: called immediately after a held shortcut is re-posted to the target app.
    func interceptorDidRelease(_ intent: Intent)
    /// Tap thread: called immediately when a held leftMouseUp is delivered.
    func interceptorMouseUpReleased()
}

/// A session event tap that briefly holds eligible ⌘W / ⌘Q (and the mouse-up on a close button)
/// so the window can be photographed in its true final state before it disappears.
/// ⌘M is observed without holding it, so macOS can start minimizing immediately.
final class EventInterceptor {
    weak var delegate: EventInterceptorDelegate?

    private let thread = RunLoopThread(name: "folio.tap")
    private var threadStarted = false
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private static let tag: Int64 = 0x4558_4954  // marks events we re-post

    private let lock = NSLock()
    private lazy var input = InputHold(enqueue: thread.async, deliver: Self.repost)
    private var latency = ShortcutLatency()
    var shortcutLatency: (count: Int, p95Ms: Double?) {
        let sample = lock.withLock { latency }
        return sample.summary
    }

    var isRunning: Bool {
        lock.withLock { tap.map { CGEvent.tapIsEnabled(tap: $0) } ?? false }
    }

    @discardableResult
    func start() -> Bool {
        if lock.withLock({ tap != nil }) { return true }
        if !threadStarted { thread.startAndWait(); threadStarted = true }
        let types: [CGEventType] = [.keyDown, .keyUp, .flagsChanged, .leftMouseDown, .leftMouseUp,
                                    .rightMouseDown, .otherMouseDown]
        let mask = types.reduce(CGEventMask(0)) { $0 | (CGEventMask(1) << CGEventMask($1.rawValue)) }
        guard let createdTap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                                 eventsOfInterest: mask, callback: tapCallback,
                                                 userInfo: Unmanaged.passUnretained(self).toOpaque()) else {
            log.error("event tap creation failed (Accessibility not granted?)")
            return false
        }
        let src = CFMachPortCreateRunLoopSource(nil, createdTap, 0)
        lock.withLock {
            self.tap = createdTap
            self.source = src
        }
        thread.async { [thread] in
            CFRunLoopAddSource(thread.runLoop, src, .commonModes)
            CGEvent.tapEnable(tap: createdTap, enable: true)
        }
        return true
    }

    func stop() {
        let pair: (CFMachPort, CFRunLoopSource)? = lock.withLock {
            guard let t = tap, let s = source else { return nil }
            tap = nil
            source = nil
            return (t, s)
        }
        guard let (t, src) = pair else { return }
        CGEvent.tapEnable(tap: t, enable: false)
        thread.async { [weak self, thread] in
            CFRunLoopRemoveSource(thread.runLoop, src, .commonModes)
            self?.input.flush()
        }
        CFMachPortInvalidate(t)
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
            let currentTap = lock.withLock { tap }
            if let currentTap { CGEvent.tapEnable(tap: currentTap, enable: true) }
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
            }) { done in
                delegate.interceptorPrepare(intent, done: done)
            }
            return heldOK ? nil : pass

        case .leftMouseDown:
            delegate.interceptorMouseDown(at: event.location)
            return pass

        case .leftMouseUp:
            if delegate.interceptorShouldHoldMouseUp(at: event.location) {
                let heldOK = input.begin(event, timeout: CaptureTiming.current.inputTimeout(.mouseUp), onRelease: { [weak delegate] _ in
                    delegate?.interceptorMouseUpReleased()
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
