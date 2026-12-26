import Foundation

/// A fixed choice has priority over shuffle. An excluded shader can still be
/// explicitly assigned, and a per-app rule can use an otherwise inactive event.
struct EffectDemand: Equatable {
    enum Priority: Int, Comparable {
        case fixed, shuffle, deferred
        static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
    }

    private var fixed: [String: Set<WindowEvent>] = [:]
    private var random = Set<WindowEvent>()
    private let excluded: Set<String>

    init(enabled: Bool, assignments: [WindowEvent: Assignment], overrides: [String: AppRule],
         shuffleExcluded: Set<String>, excludedApps: [String] = []) {
        excluded = shuffleExcluded
        guard enabled else { return }
        let ignored = Set(excludedApps)
        for event in WindowEvent.allCases {
            include(assignments[event], event)
            for (id, rule) in overrides where !ignored.contains(id) { include(rule[event], event) }
        }
    }

    init(settings: Settings) {
        self.init(enabled: settings.enabled, assignments: settings.assignments, overrides: settings.appOverrides,
                  shuffleExcluded: settings.shuffleExcluded, excludedApps: settings.excludedApps)
    }

    private mutating func include(_ choice: Assignment?, _ event: WindowEvent) {
        switch choice {
        case .effect(let id): fixed[id, default: []].insert(event)
        case .random: random.insert(event)
        case .off, nil: break
        }
    }

    func priority(id: String, events: Set<WindowEvent>) -> Priority {
        if let assigned = fixed[id], !assigned.isDisjoint(with: events) { return .fixed }
        if !excluded.contains(id), !random.isDisjoint(with: events) { return .shuffle }
        return .deferred
    }
}
