import Foundation

/// A soft, process-wide graphics budget. Do not call a producer while holding
/// this lock: captures, render completions and thumbnail workers can overlap.
final class ResourceBudget: @unchecked Sendable {
    static let shared = ResourceBudget()
    static let mib = 1_048_576
    enum Category: CaseIterable { case capture, render, thumbnail, placeholder }
    struct Usage: Equatable {
        var capture = 0
        var render = 0
        var thumbnail = 0
        var placeholder = 0
        var total: Int { capture + render + thumbnail + placeholder }
        var limit: Int = 0
        subscript(_ category: Category) -> Int {
            get {
                switch category {
                case .capture: capture
                case .render: render
                case .thumbnail: thumbnail
                case .placeholder: placeholder
                }
            }
            set {
                let value = max(0, min(newValue, 1 << 44))
                switch category {
                case .capture: capture = value
                case .render: render = value
                case .thumbnail: thumbnail = value
                case .placeholder: placeholder = value
                }
            }
        }
    }
    private let lock = NSLock()
    private var usage = Usage()
    private let override: PerformanceBudget?
    init(budget: PerformanceBudget? = nil) { override = budget }
    private var budget: PerformanceBudget { override ?? PerformanceController.shared.current }
    static func limit(_ budget: PerformanceBudget) -> Int {
        // Keep room for the front drawable as well as its snapshot. An already
        // visible foreground panel may temporarily exceed the advisory limit.
        max(48, budget.cacheLimitMB * 2) * mib
    }
    func report(_ category: Category, bytes: Int) {
        lock.withLock { usage[category] = bytes }
    }
    var snapshot: Usage {
        var value = lock.withLock { usage }
        value.limit = Self.limit(budget)
        return value
    }
    /// When an older animation already owns the soft budget, release its
    /// reusable buffers first. Only the foreground exit gets a bounded fallback.
    func placeholderAllowance(foregroundExit: Bool, reclaim: () -> Void) -> Int {
        let availableNow = available(.placeholder)
        let reserve = budget.pressured ? Self.mib / 2 : Self.mib
        guard foregroundExit, availableNow < reserve else { return availableNow }
        reclaim()
        return max(reserve, available(.placeholder))
    }

    func available(_ category: Category) -> Int {
        let policy = budget
        let remaining = lock.withLock { max(0, Self.limit(policy) - (usage.total - usage[category])) }
        switch category {
        case .render: return remaining
        case .capture: return min(remaining, policy.cacheLimitMB * Self.mib)
        case .placeholder: return min(remaining, (policy.pressured ? 4 : policy.adaptiveSaving ? 8 : 20) * Self.mib)
        case .thumbnail: return min(remaining, (policy.pressured ? 1 : policy.adaptiveSaving ? 4 : 10) * Self.mib)
        }
    }
}
