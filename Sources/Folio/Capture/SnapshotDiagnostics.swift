import CoreGraphics
import Foundation
import QuartzCore

/// A value snapshot for a single window. Times share the display clock. No
/// image, fingerprint, title, PID or window identifier escapes through it.
struct SnapshotDiagnostics: Equatable {
    enum Failure: Error, Equatable {
        case cacheMiss, windowMissing, frameChanged, budget, screenCapture, upload
        case inProgress, cleared, expired, cancelled, denied, paused

        var label: String {
            switch self {
            case .cacheMiss: T("No cached image", "未命中截图缓存")
            case .windowMissing: T("Window unavailable", "未找到可截取的窗口")
            case .frameChanged: T("Window moved or resized", "窗口位置或尺寸已改变")
            case .budget: T("Capture budget reached", "截图预算不足")
            case .screenCapture: T("ScreenCaptureKit failed", "系统截图失败")
            case .upload: T("Texture upload failed", "截图上传失败")
            case .inProgress: T("Capture still running", "截图仍在进行")
            case .cleared: T("Image cache cleared", "截图缓存已清理")
            case .expired: T("Image expired", "截图已过期")
            case .cancelled: T("Capture cancelled", "截图已取消")
            case .denied: T("Screen capture not authorized", "未授权屏幕录制")
            case .paused: T("Capture paused", "截图已暂停")
            }
        }
    }

    let startedAt: TimeInterval?
    let completedAt: TimeInterval?
    /// End-to-end time including the upload. A pending request reports time
    /// elapsed so far, never the duration of a previous successful request.
    let captureMS: Double?
    let cacheAge: TimeInterval?
    let isStable: Bool
    let inFlight: Bool
    let failure: Failure?
}

/// Access only under SnapshotService.lock. The cache owns the fingerprints,
/// so this separate history can retain brief reasons for discarded images.
struct CaptureHistory {
    struct Entry {
        let startedAt: TimeInterval?
        let completedAt: TimeInterval?
        let failure: SnapshotDiagnostics.Failure?
        let recordedAt: TimeInterval
    }
    static let capacity = 64
    static let lifetime: TimeInterval = 15
    private var entries: [CGWindowID: Entry] = [:]
    var count: Int { entries.count }

    func entry(_ id: CGWindowID, at now: TimeInterval) -> Entry? {
        guard let item = entries[id], now >= item.recordedAt,
              now - item.recordedAt < Self.lifetime else { return nil }
        return item
    }

    mutating func record(_ id: CGWindowID, startedAt: TimeInterval? = nil,
                         failure: SnapshotDiagnostics.Failure?, at now: TimeInterval = CACurrentMediaTime()) {
        if entries[id] == nil && entries.count >= Self.capacity {
            prune(at: now)
            if entries.count >= Self.capacity,
               let oldest = entries.min(by: { $0.value.recordedAt < $1.value.recordedAt })?.key {
                entries[oldest] = nil
            }
        }
        entries[id] = Entry(startedAt: startedAt, completedAt: startedAt == nil ? nil : now,
                            failure: failure, recordedAt: now)
    }

    mutating func forget(_ id: CGWindowID) { entries[id] = nil }

    mutating func prune(at now: TimeInterval = CACurrentMediaTime()) {
        entries = entries.filter { now >= $0.value.recordedAt && now - $0.value.recordedAt < Self.lifetime }
    }
}

/// A process-local digest of nearest-neighbor samples. This is a freshness
/// hint only. Permission, session, frame and lifetime checks still apply.
struct CaptureFingerprint {
    enum Comparison { case unknown, changed, stable }

    private let pixels: Int
    private let width: Int
    private let height: Int
    private let space: String?
    private let sampledAt: TimeInterval

    init?(_ image: CGImage, sampledAt: TimeInterval) {
        guard image.bitsPerComponent == 8, image.bitsPerPixel == 32,
              let color = image.colorSpace, color.model == .rgb else { return nil }

        // Avoid CGDataProvider.data, which may copy the entire Retina image.
        // Copy 640 samples into a 2.5 KiB scratch buffer in the source space.
        let flags = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        guard let context = CGContext(data: nil, width: 32, height: 20, bitsPerComponent: 8,
                                      bytesPerRow: 128, space: color, bitmapInfo: flags),
              let data = context.data else { return nil }
        context.interpolationQuality = .none
        context.setBlendMode(.copy)
        context.draw(image, in: CGRect(x: 0, y: 0, width: 32, height: 20))
        var hasher = Hasher()
        withExtendedLifetime(context) {
            hasher.combine(bytes: UnsafeRawBufferPointer(start: data, count: 128 * 20))
        }
        pixels = hasher.finalize()
        width = image.width
        height = image.height
        space = color.name as String?
        self.sampledAt = sampledAt
    }

    func compare(to previous: Self?, sameFrame: Bool) -> Comparison {
        guard sameFrame, let previous, width == previous.width, height == previous.height,
              space == previous.space else { return .unknown }
        let gap = sampledAt - previous.sampledAt
        guard gap >= 0, gap < SnapshotService.maxAge else { return .unknown }
        if pixels != previous.pixels { return .changed }
        // Two close-together requests may have received the same video frame.
        return gap >= 0.25 ? .stable : .unknown
    }
}
