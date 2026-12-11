import AppKit
import Metal
import ScreenCaptureKit

/// A window picture ready for the GPU.
final class Snapshot {
    let windowID: CGWindowID
    let texture: MTLTexture
    /// Color space matching the captured texture bytes (Display P3 or sRGB) so Overlay renders bit-for-bit identically.
    let colorSpace: CGColorSpace
    /// Frame at capture time, top-left global points.
    let frame: CGRect
    let time: Date
    /// Taken right before a close/quit/minimize the user just asked for.
    let isIntent: Bool

    init(windowID: CGWindowID, texture: MTLTexture, colorSpace: CGColorSpace, frame: CGRect, time: Date, isIntent: Bool) {
        self.windowID = windowID
        self.texture = texture
        self.colorSpace = colorSpace
        self.frame = frame
        self.time = time
        self.isIntent = isIntent
    }

    /// Approximate GPU memory bytes (RGBA8 + mipmap chain ~1.34x).
    var estimatedBytes: Int {
        Int(Double(texture.width * texture.height * 4) * 1.34)
    }

    var age: TimeInterval { Date().timeIntervalSince(time) }
}

/// Captures single windows with ScreenCaptureKit and keeps a small bounded in-memory cache.
/// Nothing is ever written to disk.
final class SnapshotService {
    static var hasPermission: Bool { CGPreflightScreenCaptureAccess() }

    @discardableResult
    static func requestPermission() -> Bool { CGRequestScreenCaptureAccess() }

    private final class InFlightEntry {
        let token: UUID
        let globalGen: UInt64
        let windowGen: UInt64
        var isIntent: Bool
        let expectedFrame: CGRect?
        let task: Task<Snapshot?, Never>

        init(token: UUID, globalGen: UInt64, windowGen: UInt64, isIntent: Bool,
             expectedFrame: CGRect?, task: Task<Snapshot?, Never>) {
            self.token = token
            self.globalGen = globalGen
            self.windowGen = windowGen
            self.isIntent = isIntent
            self.expectedFrame = expectedFrame
            self.task = task
        }
    }

    private let lock = NSLock()
    private var cache: [CGWindowID: Snapshot] = [:]
    private var order: [CGWindowID] = []
    private let maxCount = 10
    /// Keep GPU snapshot memory modest (~96 MB including mipmaps).
    private let maxBytes = 96 * 1024 * 1024
    private let maxAge: TimeInterval = 90

    /// Cached shareable content + O(1) lookup dictionary by CGWindowID.
    private var content: SCShareableContent?
    private var windowMap: [CGWindowID: SCWindow] = [:]
    private var contentTime = Date.distantPast
    private var inFlightContent: Task<Void, Never>?

    private var inFlight: [CGWindowID: InFlightEntry] = [:]
    /// Monotonic generations prevent in-flight captures from re-populating cache after `forget`/`clearCache`.
    private var globalGeneration: UInt64 = 0
    private var windowGenerations: [CGWindowID: UInt64] = [:]

    /// Cached permission flag, refreshed periodically from the main thread.
    private(set) var permitted = SnapshotService.hasPermission

    func refreshPermission() {
        let p = Self.hasPermission
        lock.withLock { permitted = p }
    }

    func latest(for id: CGWindowID) -> Snapshot? { lock.withLock { cache[id] } }

    func forget(_ id: CGWindowID) {
        lock.withLock {
            windowGenerations[id, default: 0] &+= 1
            cache[id] = nil
            order.removeAll { $0 == id }
        }
    }

    func clearCache() {
        lock.withLock {
            globalGeneration &+= 1
            cache.removeAll()
            order.removeAll()
        }
    }

    /// Live cache statistics for Diagnostics.
    var cacheStats: (count: Int, bytes: Int) {
        lock.withLock {
            (cache.count, cache.values.reduce(0) { $0 + $1.estimatedBytes })
        }
    }

    /// Drops expired textures so idle memory stays low, while keeping active focused windows fresh.
    func pruneExpired(keeping keepIDs: Set<CGWindowID> = []) {
        let now = Date()
        lock.withLock {
            let stale = cache.filter { !keepIDs.contains($0.key) && now.timeIntervalSince($0.value.time) > maxAge }.map(\.key)
            for id in stale {
                cache[id] = nil
                order.removeAll { $0 == id }
            }
        }
    }

    private static func framesCompatible(_ a: CGRect?, _ b: CGRect?) -> Bool {
        guard let a, let b, a.width > 0, a.height > 0, b.width > 0, b.height > 0 else { return true }
        let dw = abs(a.width - b.width) / max(b.width, 1)
        let dh = abs(a.height - b.height) / max(b.height, 1)
        return dw < 0.08 && dh < 0.08
    }

    /// Takes a fresh picture of a window. Compatible concurrent requests share one capture;
    /// intent requests upgrade priority and incompatible resized requests launch fresh.
    func capture(_ id: CGWindowID, intent: Bool, expectedFrame: CGRect? = nil) async -> Snapshot? {
        guard lock.withLock({ permitted }) else { return nil }
        let entry: InFlightEntry = lock.withLock {
            let gGen = globalGeneration
            let wGen = windowGenerations[id, default: 0]
            if let existing = inFlight[id],
               existing.globalGen == gGen,
               existing.windowGen == wGen,
               Self.framesCompatible(existing.expectedFrame, expectedFrame) {
                if intent { existing.isIntent = true }
                return existing
            }
            let token = UUID()
            let t = Task.detached(priority: .userInitiated) { [weak self] () -> Snapshot? in
                guard let self else { return nil }
                let snap = await self.performCapture(id, token: token, globalGen: gGen, windowGen: wGen,
                                                     initialIntent: intent, expectedFrame: expectedFrame)
                self.clearInFlight(id: id, token: token)
                return snap
            }
            let e = InFlightEntry(token: token, globalGen: gGen, windowGen: wGen, isIntent: intent,
                                  expectedFrame: expectedFrame, task: t)
            inFlight[id] = e
            return e
        }
        return await entry.task.value
    }

    private func clearInFlight(id: CGWindowID, token: UUID) {
        lock.withLock {
            if inFlight[id]?.token == token { inFlight[id] = nil }
        }
    }

    func isCapturing(_ id: CGWindowID) -> Bool { lock.withLock { inFlight[id] != nil } }

    private final class ResumeOnce: @unchecked Sendable {
        private let lock = NSLock()
        private var cont: CheckedContinuation<Void, Never>?
        init(_ cont: CheckedContinuation<Void, Never>) { self.cont = cont }
        func resume() {
            let c: CheckedContinuation<Void, Never>? = lock.withLock {
                defer { cont = nil }
                return cont
            }
            c?.resume()
        }
    }

    /// Awaits an in-flight capture with a true hard timeout (returns immediately when either completes).
    func waitForCapture(_ id: CGWindowID, timeout: TimeInterval) async {
        guard let task = lock.withLock({ inFlight[id]?.task }) else { return }
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            let gate = ResumeOnce(cont)
            Task.detached(priority: .userInitiated) {
                _ = await task.value
                gate.resume()
            }
            DispatchQueue.global(qos: .userInteractive).asyncAfter(deadline: .now() + max(timeout, 0.01)) {
                gate.resume()
            }
        }
    }

    private func scWindow(_ id: CGWindowID) -> (window: SCWindow, age: TimeInterval)? {
        lock.withLock {
            guard let w = windowMap[id] else { return nil }
            return (w, Date().timeIntervalSince(contentTime))
        }
    }

    /// Queries the live CGWindow bounds (fast, ~0.2ms, needs no ScreenCaptureKit refresh).
    private static func liveBounds(for id: CGWindowID) -> CGRect? {
        guard let list = CGWindowListCopyWindowInfo([.optionIncludingWindow], id) as? [[String: Any]],
              let first = list.first,
              let dict = first[kCGWindowBounds as String] as? NSDictionary else { return nil }
        return CGRect(dictionaryRepresentation: dict)
    }

    /// Coalesces concurrent `SCShareableContent` refreshes into a single IPC call.
    func refreshContent(force: Bool = false) async {
        let taskToAwait: Task<Void, Never>? = lock.withLock {
            if let existing = inFlightContent { return existing }
            if !force && Date().timeIntervalSince(contentTime) < 0.25 { return nil }
            let t = Task.detached(priority: .userInitiated) { [weak self] in
                do {
                    let c = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
                    var map: [CGWindowID: SCWindow] = [:]
                    map.reserveCapacity(c.windows.count)
                    for w in c.windows { map[w.windowID] = w }
                    self?.lock.withLock {
                        self?.content = c
                        self?.windowMap = map
                        self?.contentTime = Date()
                        self?.inFlightContent = nil
                    }
                } catch {
                    self?.lock.withLock { self?.inFlightContent = nil }
                    log.error("shareable content failed: \(error.localizedDescription, privacy: .public)")
                }
            }
            inFlightContent = t
            return t
        }
        await taskToAwait?.value
    }

    private func performCapture(_ id: CGWindowID, token: UUID, globalGen: UInt64, windowGen: UInt64,
                                initialIntent: Bool, expectedFrame: CGRect?) async -> Snapshot? {
        let liveFrame = Self.liveBounds(for: id) ?? expectedFrame
        var cached = scWindow(id)
        let sizeMismatch: Bool = {
            guard let w = cached?.window, let live = liveFrame, live.width > 0, live.height > 0 else { return false }
            let dw = abs(w.frame.width - live.width) / max(live.width, 1)
            let dh = abs(w.frame.height - live.height) / max(live.height, 1)
            return dw > 0.08 || dh > 0.08
        }()
        if cached == nil || sizeMismatch || (cached?.age ?? 999) > 15 {
            await refreshContent(force: true)
            cached = scWindow(id)
        }
        guard let window = cached?.window else { return nil }

        let filter = SCContentFilter(desktopIndependentWindow: window)
        let config = SCStreamConfiguration()
        let scale = max(CGFloat(filter.pointPixelScale), 1)
        let actualFrame = liveFrame ?? (filter.contentRect.width > 0 ? filter.contentRect : window.frame)
        var w = actualFrame.width * scale
        var h = actualFrame.height * scale
        let maxDim: CGFloat = 3200
        if max(w, h) > maxDim { let k = maxDim / max(w, h); w *= k; h *= k }
        guard w >= 8, h >= 8 else { return nil }
        config.width = Int(w.rounded())
        config.height = Int(h.rounded())
        config.showsCursor = false
        config.ignoreShadowsSingleWindow = true
        config.shouldBeOpaque = false
        config.captureResolution = .best
        // Match wide-gamut Display P3 on Apple Silicon displays to prevent saturation/brightness shifts at handoff.
        let csName: CFString = CGColorSpace.displayP3
        config.colorSpaceName = csName
        config.pixelFormat = kCVPixelFormatType_32BGRA

        do {
            let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
            // Check generation before uploading GPU texture if cache was cleared / window forgotten mid-flight.
            let stillValid: Bool = lock.withLock {
                globalGeneration == globalGen && windowGenerations[id, default: 0] == windowGen
            }
            guard stillValid else { return nil }
            guard let tex = Renderer.shared.makeTexture(from: image) else { return nil }
            let capturedCS = image.colorSpace ?? CGColorSpace(name: csName) ?? CGColorSpace(name: CGColorSpace.sRGB)!
            let finalIntent: Bool = lock.withLock {
                (inFlight[id]?.token == token ? inFlight[id]?.isIntent : nil) ?? initialIntent
            }
            let snap = Snapshot(windowID: id, texture: tex, colorSpace: capturedCS, frame: actualFrame, time: Date(), isIntent: finalIntent)
            return store(snap, globalGen: globalGen, windowGen: windowGen) ? snap : nil
        } catch {
            log.error("capture \(id) failed: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    @discardableResult
    private func store(_ s: Snapshot, globalGen: UInt64, windowGen: UInt64) -> Bool {
        lock.withLock {
            guard globalGeneration == globalGen,
                  windowGenerations[s.windowID, default: 0] == windowGen else { return false }
            // Never let a background refresh replace a fresh intent snapshot.
            if let existing = cache[s.windowID], existing.isIntent, existing.age < 2, !s.isIntent { return false }
            cache[s.windowID] = s
            order.removeAll { $0 == s.windowID }
            order.append(s.windowID)
            var totalBytes = cache.values.reduce(0) { $0 + $1.estimatedBytes }
            while order.count > maxCount || (totalBytes > maxBytes && order.count > 1) {
                let old = order.removeFirst()
                if let removed = cache.removeValue(forKey: old) {
                    totalBytes -= removed.estimatedBytes
                }
            }
            return true
        }
    }
}
