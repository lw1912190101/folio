import CoreGraphics
import Foundation

/// Tap-thread only. No positions, window contents or movement history are kept.
/// A visit produces at most one hint, even if the cursor rests on the button.
struct CloseApproach {
    private struct Owner: Hashable {
        let id: CGWindowID
        let pid: pid_t
    }

    private var nextSample: TimeInterval = 0
    private var nextSignal: TimeInterval = 0
    private var inside: Owner?
    private var cooldowns: [Owner: TimeInterval] = [:]

    /// Run before reading the cursor location or taking the tracker's lock.
    mutating func shouldSample(at now: TimeInterval) -> Bool {
        guard now >= nextSample else { return false }
        nextSample = now + 0.030
        return true
    }

    mutating func entered(_ window: WindowInfo?, at now: TimeInterval) -> Bool {
        guard let window else { inside = nil; return false }
        let owner = Owner(id: window.windowID, pid: window.pid)
        guard owner != inside, now >= nextSignal else { return false }
        inside = owner
        guard now >= cooldowns[owner, default: 0] else { return false }
        nextSignal = now + 0.20
        // The global cooldown bounds this table to at most six live entries.
        cooldowns = cooldowns.filter { $0.value > now }
        cooldowns[owner] = now + 1.0
        return true
    }
}
