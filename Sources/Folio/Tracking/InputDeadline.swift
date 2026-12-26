import Foundation

/// Successful and slow foreground requests inform later deadlines. These
/// timings have no association with apps, window numbers or input contents.
final class InputDeadline: @unchecked Sendable {
    static let shared = InputDeadline()
    enum Action { case close, quit, mouseUp }
    private let lock = NSLock()
    private var captures: [(at: TimeInterval, duration: TimeInterval)] = []

    func record(_ duration: TimeInterval, at now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        guard duration.isFinite, duration > 0 else { return }
        lock.withLock {
            if captures.count == 12 { captures.removeFirst() }
            captures.append((now, duration))
        }
    }

    func timeout(_ action: Action, timing: CaptureTiming, schedulingMS: Double?,
                 at now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> TimeInterval {
        let limit: TimeInterval
        switch action {
        case .close: limit = timing.close
        case .quit: limit = timing.quit
        case .mouseUp: limit = timing.mouseUp
        }
        let samples = lock.withLock { captures }.filter { now - $0.at < 20 && now >= $0.at }.map(\.duration).sorted()
        guard samples.count >= 3 else { return limit }
        let capture = samples[(samples.count * 3 - 1) / 4]
        let schedule = schedulingMS.flatMap { $0.isFinite && $0 >= 0 ? $0 / 1000 : nil } ?? 0.004
        // Mouse-down already launched the capture. Budget primarily for presentation.
        let remaining = action == .mouseUp ? min(0.004, capture / 4) : capture
        let estimate = remaining + schedule + (action == .quit ? 0.006 : 0.004)
        // When recent work consistently misses the deadline, favor immediate
        // input. The original per-mode ceiling always applies.
        if estimate > limit * 1.25 { return limit * 0.5 }
        return min(limit, max(limit * 0.4, estimate))
    }
}
