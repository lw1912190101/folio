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

protocol EventInterceptorDelegate: AnyObject {
    /// Tap thread, must return immediately: should this shortcut be held while we snapshot?
    func interceptorShouldHold(_ intent: Intent) -> Bool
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

/// A session event tap that briefly holds ⌘W / ⌘Q / ⌘M (and the mouse-up on a close button)
/// so the window can be photographed in its true final state before it disappears.
/// Only those shortcuts are ever looked at; every other event passes straight through.
final class EventInterceptor {
    weak var delegate: EventInterceptorDelegate?

    private let thread = RunLoopThread(name: "folio.tap")
    private var threadStarted = false
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private static let tag: Int64 = 0x4558_4954  // marks events we re-post

    private let lock = NSLock()
    // Accessed strictly on `thread` (serialized with tap callbacks) except during `stop()`.
    private var holding = false
    private var held: [CGEvent] = []
    private var holdStarted: CFAbsoluteTime = 0
    private var generation = 0
    private var onHoldReleased: (() -> Void)?

    var isRunning: Bool {
        lock.withLock { tap.map { CGEvent.tapIsEnabled(tap: $0) } ?? false }
    }

    @discardableResult
    func start() -> Bool {
        if lock.withLock({ tap != nil }) { return true }
        if !threadStarted { thread.startAndWait(); threadStarted = true }
        let types: [CGEventType] = [.keyDown, .keyUp, .flagsChanged, .leftMouseDown, .leftMouseUp]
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
            self?.releaseAllOnTapThread()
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
            let currentTap = lock.withLock { tap }
            if let currentTap { CGEvent.tapEnable(tap: currentTap, enable: true) }
            return pass
        }
        if event.getIntegerValueField(.eventSourceUserData) == Self.tag { return pass }

        // While something is held, queue everything after it on the tap thread so ordering is strictly preserved.
        if holding {
            if CFAbsoluteTimeGetCurrent() - holdStarted > 0.35 {
                releaseAllOnTapThread()
                return pass
            }
            if let copy = event.copy() {
                held.append(copy)
                return nil
            }
            // Copy failed: flush queued events first and pass this event through rather than swallowing input.
            releaseAllOnTapThread()
            return pass
        }

        guard let delegate else { return pass }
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
            guard let intent, delegate.interceptorShouldHold(intent) else { return pass }
            let timeout = intent == .quitApp ? 0.20 : 0.14
            let heldOK = hold(event, timeout: timeout, onRelease: { [weak delegate] in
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
                let heldOK = hold(event, timeout: 0.14, onRelease: { [weak delegate] in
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

    /// Holds `event` on the tap thread. Returns `false` if `event.copy()` fails so the caller passes it through.
    private func hold(_ event: CGEvent, timeout: Double, onRelease: @escaping () -> Void, work: (@escaping () -> Void) -> Void) -> Bool {
        guard let copy = event.copy() else { return false }
        holding = true
        held = [copy]
        onHoldReleased = onRelease
        holdStarted = CFAbsoluteTimeGetCurrent()
        generation &+= 1
        let gen = generation

        // Route completion back to the tap thread so releasing & reposting never interleaves with live callbacks.
        let release: () -> Void = { [weak self] in
            self?.thread.async { self?.releaseOnTapThread(generation: gen) }
        }
        DispatchQueue.global(qos: .userInteractive).asyncAfter(deadline: .now() + timeout, execute: release)
        work(release)
        return true
    }

    private func releaseOnTapThread(generation gen: Int) {
        guard holding, generation == gen else { return }
        releaseAllOnTapThread()
    }

    private func releaseAllOnTapThread() {
        guard holding || !held.isEmpty else { return }
        let events = held
        let callback = onHoldReleased
        held = []
        onHoldReleased = nil
        holding = false
        repost(events)
        callback?()
    }

    private func repost(_ events: [CGEvent]) {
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
