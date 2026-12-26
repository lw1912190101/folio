import Foundation

/// Small, main-thread LRU. NSCache's cost limit is advisory and does not
/// provide the resident total needed to share space with the demo textures.
final class ThumbnailCache<Key: Hashable, Value> {
    private(set) var bytes = 0
    private var entries: [Key: (value: Value, cost: Int)] = [:]
    private var order: [Key] = []

    func value(for key: Key) -> Value? {
        guard let entry = entries[key] else { return nil }
        order.removeAll { $0 == key }
        order.append(key)
        return entry.value
    }

    func insert(_ value: Value, for key: Key, cost: Int, limit: Int) {
        guard cost > 0, cost <= limit else { return }
        if let old = entries.removeValue(forKey: key) {
            bytes -= old.cost
            order.removeAll { $0 == key }
        }
        trim(to: limit - cost)
        if order.count >= 80 { evictOldest() }
        entries[key] = (value, cost)
        order.append(key)
        bytes += cost
    }

    func trim(to limit: Int) {
        while bytes > max(0, limit) { evictOldest() }
    }

    private func evictOldest() {
        let key = order.removeFirst()
        bytes -= entries.removeValue(forKey: key)?.cost ?? 0
    }
}

struct ThumbnailBudget {
    let limit: Int
    init?(bytes: Int) {
        guard bytes >= 512 * 1024 else { return nil }
        limit = bytes
    }

    /// Reserve room for all four families and a grid of stills. Round to
    /// stable tiers so small changes in the shared budget don't churn textures.
    var artworkScale: CGFloat {
        switch limit {
        case (8 * 1024 * 1024)...: 0.55
        case (3 * 1024 * 1024)...: 0.35
        case (1024 * 1024)...: 0.18
        default: 0.12
        }
    }

    func demoScale(for style: StylePreset) -> CGFloat {
        if style == .tactile && limit >= 8 * 1024 * 1024 { return 1 }
        return artworkScale
    }

    func size(for bounds: CGSize, scale: CGFloat, animated: Bool) -> CGSize {
        let width = max(1, bounds.width * scale)
        let height = max(1, bounds.height * scale)
        let pixels = CGFloat(limit / (animated ? 12 : 48))
        let fraction = min(1, sqrt(pixels / (width * height)))
        return CGSize(width: max(1, (width * fraction).rounded(.down)),
                      height: max(1, (height * fraction).rounded(.down)))
    }
}

/// The final frame is distinct from the gap before an automatic replay.
enum PreviewPosition {
    static func clamped(_ value: Double) -> Double {
        value.isFinite ? min(1, max(0, value)) : 0
    }

    static func advanced(from start: Double, elapsed: TimeInterval, duration: TimeInterval) -> Double {
        guard duration.isFinite, duration > 0 else { return 1 }
        return clamped(start + max(0, elapsed) / duration)
    }
}
