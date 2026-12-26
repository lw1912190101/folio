import AppKit
import Metal
import QuartzCore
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
    let captureMS: Double?
    let isStable: Bool
    let hasComparison: Bool
    fileprivate let fingerprint: CaptureFingerprint?

    init(windowID: CGWindowID, texture: MTLTexture, colorSpace: CGColorSpace, frame: CGRect, time: Date,
         isIntent: Bool, captureMS: Double? = nil, fingerprint: CaptureFingerprint? = nil,
         comparison: CaptureFingerprint.Comparison = .unknown) {
        self.windowID = windowID
        self.texture = texture
        self.colorSpace = colorSpace
        self.frame = frame
        self.time = time
        self.isIntent = isIntent
        self.captureMS = captureMS
        self.fingerprint = fingerprint
        isStable = comparison == .stable
        hasComparison = comparison != .unknown
    }

    /// Approximate GPU memory bytes (RGBA8 + mipmap chain ~1.34x).
    var estimatedBytes: Int {
        Int(Double(texture.width * texture.height * 4) * 1.34)
    }

    var age: TimeInterval { Date().timeIntervalSince(time) }

    /// Never stretch or relocate a stale window. Allow AX/WindowServer rounding only.
    static func sameFrame(_ a: CGRect, _ b: CGRect) -> Bool {
        a.width > 0 && a.height > 0 && b.width > 0 && b.height > 0
            && abs(a.minX - b.minX) <= 2 && abs(a.minY - b.minY) <= 2
            && abs(a.width - b.width) <= 2 && abs(a.height - b.height) <= 2
    }

    func matches(_ expected: CGRect, maxAge: TimeInterval) -> Bool {
        let elapsed = age
        return elapsed >= 0 && elapsed < maxAge && Self.sameFrame(frame, expected)
    }

    func matchesQuitFrame(_ expected: CGRect) -> Bool { matches(expected, maxAge: 2) }
}

/// Captures single windows with ScreenCaptureKit and keeps a small bounded in-memory cache.
/// Nothing is ever written to disk.
final class SnapshotService {
    static var hasPermission: Bool { CGPreflightScreenCaptureAccess() }

    @discardableResult
    static func requestPermission() -> Bool { CGRequestScreenCaptureAccess() }

    typealias ImageSource = (CGWindowID, CGRect?) async -> (image: CGImage, frame: CGRect)?
    private let imageSource: ImageSource?
    private var permissionGranted: Bool

    private let resources: ResourceBudget?
    init(permitted: Bool = SnapshotService.hasPermission, resources: ResourceBudget? = nil,
         imageSource: ImageSource? = nil) {
        permissionGranted = permitted
        self.imageSource = imageSource
        // Synthetic image sources use an isolated budget unless explicitly supplied.
        self.resources = resources ?? (imageSource == nil ? .shared : nil)
    }

    private struct InFlightEntry {
        let token: UUID
        var isIntent: Bool
        let expectedFrame: CGRect?
        let started: Date
        let startedAt: TimeInterval
        let task: Task<Snapshot?, Never>
    }

    private let lock = NSLock()
    private var history = CaptureHistory()
    private var cache: [CGWindowID: Snapshot] = [:]
    private var order: [CGWindowID] = []
    private var frontShortcut: CGWindowID?
    private let maxCount = 10
    private var maxBytes = 96 * 1024 * 1024
    private var pressured = false
    static let maxAge: TimeInterval = 6

    /// Cached shareable content + O(1) lookup dictionary by CGWindowID.
    private var content: SCShareableContent?
    private var windowMap: [CGWindowID: SCWindow] = [:]
    private var contentTime = Date.distantPast
    private var inFlightContent: Task<Bool, Never>?

    private var inFlight: [CGWindowID: InFlightEntry] = [:]
    // Kept separately so a late OS callback remains charged even after forget/clear.
    private var reservations: [UUID: CaptureAllocation] = [:]

    private var reservedBytes: Int { reservations.values.reduce(0) { $0 + $1.bytes } }
    private var residentBytes: Int { cache.values.reduce(0) { $0 + $1.estimatedBytes } }
    private var captureLimit: Int { min(maxBytes, resources?.available(.capture) ?? maxBytes) }

    private func reportLocked() {
        resources?.report(.capture, bytes: residentBytes + reservedBytes)
    }

    var inFlightStats: (count: Int, reservedBytes: Int, backgroundCount: Int) {
        lock.withLock { (reservations.count, reservedBytes, reservations.values.filter(\.background).count) }
    }
    /// A new generation invalidates shareable-content requests. A unique token
    /// per capture also protects a window ID reused after forget or resize.
    private var generation: UInt64 = 0
    private var collectionEnabled = true
    var permitted: Bool { lock.withLock { permissionGranted } }

    /// Capture the session before queueing work. Pausing and immediately resuming
    /// must not let a task from the previous scene start taking screenshots.
    struct Session: Equatable { fileprivate let generation: UInt64 }
    var session: Session { lock.withLock { Session(generation: generation) } }

    private func acceptsLocked(_ session: Session?) -> Bool {
        collectionEnabled && permissionGranted && (session == nil || session?.generation == generation)
    }

    func setCollectionEnabled(_ enabled: Bool) {
        let cancel = lock.withLock { () -> (() -> Void)? in
            guard collectionEnabled != enabled else { return nil }
            collectionEnabled = enabled
            if !enabled { return invalidateLocked() }
            // Requests queued during the pause also belong to a retired session.
            generation &+= 1
            return nil
        }
        cancel?()
    }

    @discardableResult
    func refreshPermission(_ granted: Bool = SnapshotService.hasPermission) -> Bool {
        var cancel: (() -> Void)?
        let changed = lock.withLock {
            guard granted != permissionGranted else { return false }
            permissionGranted = granted
            if !granted { cancel = invalidateLocked() }
            return true
        }
        cancel?()
        return changed
    }

    func latest(for id: CGWindowID) -> Snapshot? {
        lock.withLock { permissionGranted ? cache[id] : nil }
    }

    /// Read before forget(). Cache lookups don't start work, refresh a
    /// timestamp, or turn reuse of an old image into a second measurement.
    func diagnostics(for id: CGWindowID, frame: CGRect? = nil,
                     maxAge: TimeInterval = SnapshotService.maxAge) -> SnapshotDiagnostics {
        lock.withLock {
            let now = CACurrentMediaTime()
            let last = history.entry(id, at: now)
            let pending = inFlight[id]
            let startedAt = pending?.startedAt ?? last?.startedAt
            let completedAt = pending == nil ? last?.completedAt : nil
            let captureMS = startedAt.map { max(0, (completedAt ?? now) - $0) * 1000 }
            let image = cache[id]
            let age = image?.age
            let reason: SnapshotDiagnostics.Failure?
            if !permissionGranted { reason = .denied }
            else if !collectionEnabled { reason = .paused }
            else if pending != nil { reason = .inProgress }
            else if let frame, let image, !Snapshot.sameFrame(image.frame, frame) { reason = .frameChanged }
            else if let failure = last?.failure { reason = failure }
            else if let age { reason = age < 0 || age >= maxAge ? .expired : nil }
            else { reason = .cacheMiss }
            return SnapshotDiagnostics(startedAt: startedAt, completedAt: completedAt, captureMS: captureMS,
                                       cacheAge: age, isStable: reason == nil && image?.isStable == true,
                                       inFlight: pending != nil, failure: reason)
        }
    }

    func recent(_ id: CGWindowID, frame: CGRect, maxAge: TimeInterval, session: Session? = nil) -> Snapshot? {
        lock.withLock {
            guard acceptsLocked(session), let snapshot = cache[id], snapshot.matches(frame, maxAge: maxAge) else { return nil }
            return snapshot
        }
    }

    /// Re-check retained task results just before using them on the main thread.
    func isCurrent(_ snapshot: Snapshot) -> Bool {
        lock.withLock { permissionGranted && cache[snapshot.windowID] === snapshot }
    }

    func forget(_ id: CGWindowID) {
        let removed = lock.withLock {
            cache[id] = nil
            history.forget(id)
            if id == frontShortcut { frontShortcut = nil }
            order.removeAll { $0 == id }
            reportLocked()
            return inFlight.removeValue(forKey: id)
        }
        removed?.task.cancel()
    }

    /// Invalidate only obsolete geometry. A delayed movement notification must not
    /// cancel a newer shortcut capture already using the correct frame.
    func discardMoved(_ id: CGWindowID, frame: CGRect) {
        let stale = lock.withLock { () -> InFlightEntry? in
            if let image = cache[id], !Snapshot.sameFrame(image.frame, frame) {
                cache[id] = nil
                history.record(id, failure: .frameChanged)
                order.removeAll { $0 == id }
                reportLocked()
            }
            guard let original = inFlight[id]?.expectedFrame, !Snapshot.sameFrame(original, frame) else { return nil }
            history.record(id, startedAt: inFlight[id]?.startedAt, failure: .frameChanged)
            return inFlight.removeValue(forKey: id)
        }
        stale?.task.cancel()
    }

    /// Returns true when entering memory pressure invalidated every retained frame.
    @discardableResult
    func setBudget(megabytes: Int, pressured: Bool) -> Bool {
        let cancel = lock.withLock { () -> (() -> Void)? in
            maxBytes = max(1, megabytes) * 1024 * 1024
            let release = pressured && !self.pressured
            self.pressured = pressured
            if release { return invalidateLocked(reason: .budget) }
            trimLocked()
            return nil
        }
        cancel?()
        return cancel != nil
    }

    func clearCache() {
        let cancel = lock.withLock { invalidateLocked() }
        cancel()
    }

    private func invalidateLocked(reason: SnapshotDiagnostics.Failure = .cleared) -> () -> Void {
        generation &+= 1
        history = CaptureHistory()
        // Revoke/pause removes all window associations, including diagnostics.
        if collectionEnabled && permissionGranted {
            for id in cache.keys { history.record(id, failure: reason) }
            for (id, entry) in inFlight { history.record(id, startedAt: entry.startedAt, failure: reason) }
        }
        cache.removeAll()
        order.removeAll()
        frontShortcut = nil
        content = nil
        windowMap.removeAll()
        contentTime = .distantPast
        let fetch = inFlightContent, pending = Array(inFlight.values)
        inFlightContent = nil
        inFlight.removeAll()
        reportLocked()
        // A cancellation handler may run synchronously. Never invoke it under lock.
        return {
            fetch?.cancel()
            for entry in pending { entry.task.cancel() }
        }
    }

    /// Live cache statistics for Diagnostics.
    var cacheStats: (count: Int, bytes: Int) {
        lock.withLock {
            (cache.count, residentBytes)
        }
    }

    /// Manual cleanup leaves pending uploads and active close/quit handoffs intact.
    func trimIdleCache() {
        lock.withLock {
            for id in order where inFlight[id] == nil {
                guard let snapshot = cache[id], !snapshot.isIntent,
                      id != frontShortcut || snapshot.age >= 2 else { continue }
                cache[id] = nil
                history.record(id, failure: .cleared)
            }
            order.removeAll { cache[$0] == nil }
            reportLocked()
        }
    }

    /// Expired foreground captures are no more useful than expired background captures.
    func pruneExpired() {
        lock.withLock {
            history.prune()
            // After 15 s the next capture will refresh the window list anyway.
            if inFlight.isEmpty && inFlightContent == nil && Date().timeIntervalSince(contentTime) > 15 && content != nil {
                windowMap.removeAll()
                content = nil
                contentTime = .distantPast
            }
            let stale = cache.filter { $0.value.age >= Self.maxAge || $0.value.age < 0 }.map(\.key)
            guard !stale.isEmpty else { return }
            for id in stale {
                cache[id] = nil
                history.record(id, failure: .expired)
            }
            reportLocked()
            order.removeAll { cache[$0] == nil }
        }
    }

    private static func framesCompatible(_ a: CGRect?, _ b: CGRect?) -> Bool {
        guard let a, let b else { return a == b }
        return Snapshot.sameFrame(a, b)
    }

    /// Takes a fresh picture of a window. Compatible concurrent requests share one capture;
    /// intent requests upgrade priority and incompatible resized requests launch fresh.
    func capture(_ id: CGWindowID, intent: Bool, expectedFrame: CGRect? = nil,
                 reusingWithin: TimeInterval = 0, session: Session? = nil) async -> Snapshot? {
        if reusingWithin > 0, let frame = expectedFrame,
           let cached = recent(id, frame: frame, maxAge: reusingWithin, session: session) {
            return cached
        }
        let task = beginCapture(id, intent: intent, expectedFrame: expectedFrame, session: session)
        guard let snapshot = await task?.value, isCurrent(snapshot),
              expectedFrame.map({ snapshot.matches($0, maxAge: Self.maxAge) }) ?? true else { return nil }
        return snapshot
    }

    /// Start the front window first. Use only the front result to release the
    /// shortcut. Background captures are opportunistic and cancelled by forget.
    func captureForShortcut(front: WindowInfo, background: [WindowInfo],
                            reusingWithin: TimeInterval = 0, session: Session? = nil) async -> Snapshot? {
        // Keep the front image protected even when it was a cache hit from a regular focus capture.
        guard lock.withLock({ () -> Bool in
            guard acceptsLocked(session) else { return false }
            frontShortcut = front.windowID
            return true
        }) else { return nil }
        let cached = recent(front.windowID, frame: front.frame, maxAge: reusingWithin, session: session)
        let task = cached == nil ? beginCapture(front.windowID, intent: true, expectedFrame: front.frame,
                                                session: session, multiWindow: !background.isEmpty) : nil
        guard cached != nil || task != nil else { return nil }
        // Spend spare room on the nearest visible windows first. Never queue
        // captures that could start after the shortcut has already been released.
        for other in background.reversed() where latest(for: other.windowID)?.matchesQuitFrame(other.frame) != true {
            _ = beginCapture(other.windowID, intent: false, expectedFrame: other.frame, session: session, background: true)
        }
        if let cached { return cached }
        guard let snapshot = await task?.value, isCurrent(snapshot), snapshot.matchesQuitFrame(front.frame) else { return nil }
        return snapshot
    }

    private func reserveLocked(_ id: CGWindowID, frame: CGRect?, background: Bool, multiWindow: Bool,
                               token: UUID) -> CaptureAllocation? {
        let budget = captureLimit
        if background {
            let limit = CaptureAllocation.backgroundLimit(budget: budget, pressured: pressured)
            guard reservations.values.filter(\.background).count < limit else { return nil }
        }
        var available = budget - reservedBytes
        for (key, image) in cache {
            // Background windows may use spare room only. Keep the foreground
            // fallback if the fresh capture fails, and protect recent intents.
            if background || key == id || ((image.isIntent || key == frontShortcut) && image.age < 2) {
                available -= image.estimatedBytes
            }
        }
        guard let allocation = CaptureAllocation.make(frame: frame, budget: budget, available: available,
                                                       background: background, multiWindow: multiWindow,
                                                       suppliedImage: imageSource != nil) else { return nil }
        reservations[token] = allocation
        trimLocked(protecting: id)
        return allocation
    }

    private func beginCapture(_ id: CGWindowID, intent: Bool, expectedFrame: CGRect?, session: Session?,
                              background: Bool = false, multiWindow: Bool = false) -> Task<Snapshot?, Never>? {
        var superseded: Task<Snapshot?, Never>?
        let task = lock.withLock { () -> Task<Snapshot?, Never>? in
            guard acceptsLocked(session), !Task.isCancelled else { return nil }
            let now = Date()
            if let existing = inFlight[id], Self.framesCompatible(existing.expectedFrame, expectedFrame),
               now.timeIntervalSince(existing.started) < (intent ? 0.25 : 1.0) {
                if intent { inFlight[id]?.isIntent = true }
                return existing.task
            }
            let token = UUID()
            guard let allocation = reserveLocked(id, frame: expectedFrame, background: background,
                                                 multiWindow: multiWindow, token: token) else {
                history.record(id, failure: .budget)
                return nil
            }
            superseded = inFlight[id]?.task
            let start = CACurrentMediaTime()
            let captureSession = Session(generation: generation)
            let task = Task.detached(priority: background ? .utility : .userInitiated) { [weak self] () -> Snapshot? in
                guard let self else { return nil }
                var failure: SnapshotDiagnostics.Failure? = .cancelled
                defer {
                    let finish = CACurrentMediaTime()
                    self.lock.withLock {
                        if self.reservations.removeValue(forKey: token) != nil { self.reportLocked() }
                        if self.inFlight[id]?.token == token {
                            if let failure { self.history.record(id, startedAt: start, failure: failure, at: finish) }
                            self.inFlight[id] = nil
                        }
                    }
                    if !background && self.imageSource == nil {
                        let elapsed = finish - start
                        if failure == nil || elapsed >= 0.020 { InputDeadline.shared.record(elapsed) }
                    }
                }
                guard !Task.isCancelled else { return nil }
                let result: (image: CGImage, frame: CGRect)
                if let source = self.imageSource {
                    guard let supplied = await source(id, expectedFrame) else {
                        failure = .windowMissing
                        return nil
                    }
                    result = supplied
                } else {
                    do {
                        result = try await self.captureImage(id, expectedFrame: expectedFrame, allocation: allocation,
                                                             token: token, session: captureSession)
                    } catch {
                        failure = (error as? SnapshotDiagnostics.Failure) ?? .screenCapture
                        return nil
                    }
                }
                let sampledAt = CACurrentMediaTime()
                guard !Task.isCancelled,
                      self.lock.withLock({ self.acceptsLocked(captureSession) && self.inFlight[id]?.token == token })
                else { return nil }
                guard allocation.fits(result.image) else { failure = .budget; return nil }
                guard sampledAt - start < Self.maxAge, Date().timeIntervalSince(now) < Self.maxAge else {
                    failure = .expired
                    return nil
                }
                if let expectedFrame, !Snapshot.sameFrame(result.frame, expectedFrame) {
                    failure = .frameChanged
                    return nil
                }
                let fingerprint = CaptureFingerprint(result.image, sampledAt: sampledAt)
                guard !Task.isCancelled else { return nil }
                guard let upload = Renderer.shared.uploadTexture(from: result.image) else {
                    failure = .upload
                    return nil
                }
                let snapshot = self.store(id, upload: upload, frame: result.frame, fingerprint: fingerprint, token: token)
                failure = snapshot == nil ? .budget : nil
                return snapshot
            }
            inFlight[id] = InFlightEntry(token: token, isIntent: intent, expectedFrame: expectedFrame,
                                         started: now, startedAt: start, task: task)
            return task
        }
        superseded?.cancel()
        return task
    }

    func isCapturing(_ id: CGWindowID) -> Bool { lock.withLock { inFlight[id] != nil } }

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
    @discardableResult
    func refreshContent(force: Bool = false, session: Session? = nil) async -> Bool {
        let taskToAwait = lock.withLock { () -> Task<Bool, Never>? in
            guard acceptsLocked(session), !Task.isCancelled else { return nil }
            if let existing = inFlightContent { return existing }
            let requested = generation
            if !force && Date().timeIntervalSince(contentTime) < 0.25 { return nil }
            let t = Task.detached(priority: .userInitiated) { [weak self] () -> Bool in
                do {
                    try Task.checkCancellation()
                    let c = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
                    var map: [CGWindowID: SCWindow] = [:]
                    map.reserveCapacity(c.windows.count)
                    for w in c.windows { map[w.windowID] = w }
                    guard let self else { return false }
                    return self.lock.withLock {
                        guard self.generation == requested, self.permissionGranted else { return false }
                        self.content = c
                        self.windowMap = map
                        self.contentTime = Date()
                        self.inFlightContent = nil
                        return true
                    }
                } catch {
                    self?.lock.withLock {
                        if self?.generation == requested { self?.inFlightContent = nil }
                    }
                    if !Task.isCancelled { log.error("ScreenCaptureKit window list unavailable") }
                    return false
                }
            }
            inFlightContent = t
            return t
        }
        return await taskToAwait?.value ?? false
    }

    private func captureImage(_ id: CGWindowID, expectedFrame: CGRect?, allocation: CaptureAllocation,
                              token: UUID, session: Session) async throws -> (image: CGImage, frame: CGRect) {
        guard let liveFrame = Self.liveBounds(for: id) else { throw SnapshotDiagnostics.Failure.windowMissing }
        if let expectedFrame, !Snapshot.sameFrame(liveFrame, expectedFrame) {
            // A move may have happened before AX delivered its coalesced frame update.
            lock.withLock {
                if inFlight[id]?.token == token, let item = cache[id], !Snapshot.sameFrame(item.frame, liveFrame) {
                    cache[id] = nil
                    order.removeAll { $0 == id }
                    reportLocked()
                }
            }
            throw SnapshotDiagnostics.Failure.frameChanged
        }
        var cached = scWindow(id)
        let geometryChanged = cached.map { !Self.framesCompatible($0.window.frame, liveFrame) } ?? true
        if geometryChanged || (cached?.age ?? 999) > 15 {
            let refreshed = await refreshContent(force: true, session: session)
            cached = scWindow(id)
            if !refreshed && cached == nil { throw SnapshotDiagnostics.Failure.screenCapture }
        }
        guard !Task.isCancelled,
              lock.withLock({ acceptsLocked(session) && inFlight[id]?.token == token })
        else { throw SnapshotDiagnostics.Failure.cancelled }
        guard let window = cached?.window else { throw SnapshotDiagnostics.Failure.windowMissing }

        let filter = SCContentFilter(desktopIndependentWindow: window)
        let config = SCStreamConfiguration()
        let scale = max(CGFloat(filter.pointPixelScale), 1)
        guard let size = allocation.dimensions(frame: liveFrame, scale: scale) else {
            throw SnapshotDiagnostics.Failure.budget
        }
        config.width = size.width
        config.height = size.height
        config.showsCursor = false
        config.ignoreShadowsSingleWindow = true
        config.shouldBeOpaque = false
        config.captureResolution = .best
        // Match wide-gamut Display P3 on Apple Silicon displays to prevent saturation/brightness shifts at handoff.
        config.colorSpaceName = CGColorSpace.displayP3
        config.pixelFormat = kCVPixelFormatType_32BGRA

        do {
            let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
            return (image, liveFrame)
        } catch {
            guard !Task.isCancelled else { throw SnapshotDiagnostics.Failure.cancelled }
            log.error("ScreenCaptureKit window capture failed")
            throw SnapshotDiagnostics.Failure.screenCapture
        }
    }

    private func store(_ id: CGWindowID, upload: (texture: MTLTexture, colorSpace: CGColorSpace),
                       frame: CGRect, fingerprint: CaptureFingerprint?, token: UUID) -> Snapshot? {
        lock.withLock {
            guard permissionGranted, collectionEnabled, let request = inFlight[id], request.token == token else { return nil }
            let finish = CACurrentMediaTime()
            history.record(id, startedAt: request.startedAt, failure: nil, at: finish)
            // Never let a background refresh replace a fresh intent snapshot.
            if let existing = cache[id], existing.isIntent, !request.isIntent, existing.matches(frame, maxAge: 2) {
                return existing
            }
            let previous = cache[id]
            let comparable = previous?.matches(frame, maxAge: Self.maxAge) == true
            let comparison = fingerprint?.compare(to: previous?.fingerprint, sameFrame: comparable) ?? .unknown
            let snapshot = Snapshot(windowID: id, texture: upload.texture, colorSpace: upload.colorSpace,
                                    frame: frame, time: request.started, isIntent: request.isIntent,
                                    captureMS: (finish - request.startedAt) * 1000,
                                    fingerprint: fingerprint, comparison: comparison)
            reservations[token] = nil // transfer this charge to the resident texture atomically
            cache[id] = snapshot
            order.removeAll { $0 == id }
            order.append(id)
            trimLocked()
            return cache[id]
        }
    }

    private func trimLocked(protecting id: CGWindowID? = nil) {
        defer { reportLocked() }
        var total = reservedBytes + residentBytes
        let budget = captureLimit
        while !order.isEmpty && (order.count > maxCount || total > budget) {
            // Background quit captures must not evict the front window while its key is held.
            let victim = order.firstIndex {
                guard let entry = cache[$0] else { return true }
                return $0 != id && ((!entry.isIntent && frontShortcut != $0) || entry.age >= 2)
            } ?? order.firstIndex { $0 != frontShortcut } ?? 0
            let old = order.remove(at: victim)
            if let removed = cache.removeValue(forKey: old) {
                total -= removed.estimatedBytes
                history.record(old, failure: .budget)
            }
        }
    }
}
