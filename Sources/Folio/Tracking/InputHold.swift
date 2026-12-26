import CoreGraphics
import Foundation

/// The event tap never waits for the main run loop. Both a completion and its deadline are
/// serialized on the tap thread. A following physical event flushes both events in order.
final class InputHold {
    typealias Enqueue = (@escaping () -> Void) -> Void
    private let enqueue: Enqueue
    private let deliver: ([CGEvent]) -> Void
    private struct Pending {
        let event: CGEvent
        let started: TimeInterval
        let timeout: DispatchSourceTimer
        let onRelease: (Double) -> Void
    }
    private var pending: Pending?
    private var generation: UInt64 = 0
    var active: Bool { pending != nil }

    init(enqueue: @escaping Enqueue, deliver: @escaping ([CGEvent]) -> Void) {
        self.enqueue = enqueue
        self.deliver = deliver
    }

    func begin(_ event: CGEvent, timeout: TimeInterval, onRelease: @escaping (Double) -> Void,
               prepare: (@escaping () -> Void) -> Void) -> Bool {
        guard pending == nil, let copy = event.copy() else { return false }
        generation &+= 1
        let token = generation
        let finish: () -> Void = { [weak self, enqueue] in
            enqueue { [weak self] in
                guard let self, self.generation == token else { return }
                self.flush()
            }
        }
        // A normal asyncAfter may coalesce this very short deadline with unrelated timers.
        // Only an actively held input needs a strict, one-shot wakeup.
        let deadline = DispatchSource.makeTimerSource(flags: .strict, queue: .global(qos: .userInteractive))
        deadline.setEventHandler(handler: finish)
        pending = Pending(event: copy, started: ProcessInfo.processInfo.systemUptime,
                          timeout: deadline, onRelease: onRelease)
        deadline.schedule(deadline: .now() + timeout)
        deadline.resume()
        prepare(finish)
        return true
    }

    /// True only when the following event was copied and re-posted. A failed copy passes through.
    @discardableResult
    func flush(followedBy next: CGEvent? = nil) -> Bool {
        guard let item = pending else { return false }
        pending = nil
        item.timeout.cancel()
        let copy = next?.copy()
        deliver(copy.map { [item.event, $0] } ?? [item.event])
        item.onRelease((ProcessInfo.processInfo.systemUptime - item.started) * 1000)
        return copy != nil
    }
}
