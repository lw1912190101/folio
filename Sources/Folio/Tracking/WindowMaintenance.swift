import CoreGraphics
import Foundation

/// The fallback CG scan backs off during a quiet desktop. AX, workspace,
/// input and short vanish watches are independent of this idle cadence.
struct WindowScanCadence {
    private(set) var lastActivity: TimeInterval = 0
    private(set) var lastScan: TimeInterval = -.infinity

    @discardableResult
    mutating func noteActivity(at now: TimeInterval) -> Bool {
        defer { lastActivity = now }
        return now - lastActivity >= 12
    }

    func interval(base: TimeInterval, at now: TimeInterval) -> TimeInterval {
        switch now - lastActivity {
        case 60...: return min(30, base * 10)
        case 12...: return max(4, base * 3)
        default: return base
        }
    }

    func needsScan(notBefore: TimeInterval) -> Bool { lastScan < notBefore }
    mutating func scanned(at start: TimeInterval) { lastScan = start }
}

/// Window numbers own the records. An AX destroy callback can carry a
/// different, already invalid proxy, so never hash an AX object to find it.
struct WindowIndex<Key: Hashable, Value> {
    private enum Identity: Hashable {
        case object(ObjectIdentifier)
        case value(Key)

        init(_ key: Key) {
            if Key.self is AnyObject.Type { self = .object(ObjectIdentifier(key as AnyObject)) }
            else { self = .value(key) }
        }
    }

    private var entries: [CGWindowID: Value] = [:]
    private var keys: [CGWindowID: Key] = [:]
    private var ids: [Identity: CGWindowID] = [:]
    private let equal: (Key, Key) -> Bool

    init(equal: @escaping (Key, Key) -> Bool = (==)) { self.equal = equal }

    var count: Int { entries.count }
    var values: Dictionary<CGWindowID, Value>.Values { entries.values }
    subscript(id id: CGWindowID) -> Value? { entries[id] }
    subscript(_ element: Key) -> Value? { windowID(for: element).flatMap { entries[$0] } }

    private func windowID(for key: Key) -> CGWindowID? {
        if let id = ids[Identity(key)] { return id }
        // Only distinct proxies need the caller's local equality check (CFEqual).
        return keys.first { equal($0.value, key) }?.key
    }

    mutating func insert(_ value: Value, for key: Key, id: CGWindowID) {
        let identity = Identity(key)
        if let old = keys.updateValue(key, forKey: id) { ids[Identity(old)] = nil }
        if let previous = ids.updateValue(id, forKey: identity), previous != id {
            entries[previous] = nil
            keys[previous] = nil
        }
        entries[id] = value
    }

    @discardableResult
    mutating func remove(_ key: Key, id: CGWindowID) -> Bool {
        // Reject a delayed notification when the number has been recycled.
        guard let current = keys[id], equal(current, key) else { return false }
        ids[Identity(current)] = nil
        keys[id] = nil
        entries[id] = nil
        return true
    }

    /// Other Spaces, hidden applications and minimized windows may be absent
    /// from a successful enumeration. Only an invalid element confirms removal.
    func candidates(missingFrom live: Set<Key>?) -> [Key] {
        guard let live else { return [] }
        let present = Set(live.compactMap { windowID(for: $0) })
        return keys.compactMap { present.contains($0.key) ? nil : $0.value }
    }
}
