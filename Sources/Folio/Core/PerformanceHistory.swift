import AppKit
import Combine

/// Minute buckets held only in this process. Never store titles, screenshots,
/// app identifiers or individual frame timelines. Sleep leaves gaps.
final class PerformanceHistory: @unchecked Sendable {
    static let shared = PerformanceHistory()
    static let capacity = 24 * 60
    struct Cost: Equatable {
        var ms = 0.0
        var frames = 0
        var mean: Double { frames > 0 ? ms / Double(frames) : 0 }
    }
    struct Minute {
        var stamp: Int = -1
        var cpu: Double?
        var memory: Double?
        var peak: Double?
        var frames = 0
        var missed = 0
        var failures = 0
        var plays = 0
        var effects: [String: Cost] = [:]
        mutating func merge(_ sample: Minute) {
            stamp = sample.stamp
            if let value = sample.cpu { cpu = max(cpu ?? 0, value) }
            if let value = sample.memory { memory = value }
            if let value = sample.peak { peak = max(peak ?? 0, value) }
            frames += sample.frames
            missed += sample.missed
            failures += sample.failures
            plays += sample.plays
        }
    }
    struct Report {
        var series: [Minute] = []
        var ranking: [(id: String, cost: Cost)] = []
        var total = Minute()
        var meanCPU: Double?
        var measuredMinutes = 0
        var dropped: Double? {
            let all = total.frames + total.missed
            return all == 0 ? nil : Double(total.missed) * 100 / Double(all)
        }
    }

    private var minutes = Array(repeating: Minute(), count: capacity)
    private let lock = NSLock()
    private var previous: ProcessMetrics?
    private var clock: Timer?
    private var subscriptions: Set<AnyCancellable> = []
    let changes = PassthroughSubject<Void, Never>()
    private var lastSignal = Date.distantPast
    private var lastCleanup = Date.distantPast
    private var lastActivity = Date.distantPast

    @MainActor func start() {
        guard clock == nil else { return }
        // Wire up production telemetry once, in the menu app only.
        observeFrames()
        let engine = ExitEngine.shared
        engine.$recentActivity.dropFirst().compactMap(\.first).removeDuplicates(by: { $0.id == $1.id })
            .filter { $0.skipReason == nil }.sink { [weak self] _ in self?.play() }
            .store(in: &subscriptions)
        NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didWakeNotification)
            .receive(on: DispatchQueue.main).sink { [weak self] _ in
                self?.previous = nil
                self?.sample()
            }.store(in: &subscriptions)
        lastCleanup = Date()
        sample()
        let timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.sample() }
        }
        timer.tolerance = 6
        clock = timer
    }

    private func observeFrames() {
        WindowRenderMetrics.shared.events.sink { [weak self] event in
            if case let .frame(id, gpu, missed, _, completed) = event {
                self?.frame(id: id, gpuMS: gpu, missed: missed, completed: completed)
            }
        }.store(in: &subscriptions)
    }

    @MainActor private func sample() {
        let data = ProcessMetrics.sample()
        let cpu = data.cpuPercent(since: previous)
        previous = data
        let now = Date()
        process(memory: data.physicalMB, cpu: cpu, at: now)
        let budget = ResourceBudget.shared.snapshot
        let inactive = now.timeIntervalSince(lastActivity) > 45
        let high = budget.total > budget.limit || (data.physicalMB ?? 0) > 120
        if (high || inactive), now.timeIntervalSince(lastCleanup) > (high ? 50 : 240),
           !UpdateChecker.shared.monitoring && !UpdateChecker.shared.installing,
           !NSApp.windows.contains(where: { $0 is FolioWindow && ($0.isVisible || $0.isMiniaturized) }),
           ShaderEditingGuard.shared.editingID == nil, ExitEngine.shared.overlay.activeCount == 0 {
            lastCleanup = now
            Self.releaseIdle()
        }
        changes.send()
    }

    @MainActor static func releaseIdle() {
        guard !UpdateChecker.shared.monitoring, !UpdateChecker.shared.installing else { return }
        ExitEngine.shared.snapshots.trimIdleCache()
        ExitEngine.shared.overlay.discardIdlePanels()
        ThumbnailView.releaseCaches()
        EffectLibrary.shared.trimUnusedPipelines()
    }

    private func edit(_ date: Date, _ body: (inout Minute) -> Void) {
        let minute = Int(date.timeIntervalSince1970 / 60)
        guard minute >= 0 else { return }
        let slot = minute % Self.capacity
        lock.withLock {
            guard minutes[slot].stamp <= minute else { return }
            if minutes[slot].stamp != minute { minutes[slot] = Minute(stamp: minute) }
            body(&minutes[slot])
        }
    }

    func process(memory: Double?, cpu: Double?, at date: Date) {
        edit(date) {
            if let memory, memory.isFinite && memory >= 0 {
                $0.memory = memory
                $0.peak = max($0.peak ?? 0, memory)
            }
            if let cpu, cpu.isFinite && cpu >= 0 { $0.cpu = cpu }
        }
    }

    func play(at date: Date = Date()) {
        lastActivity = date
        edit(date) { $0.plays += 1 }
    }

    func frame(id: String, gpuMS: Double?, missed: Int, completed: Bool, at date: Date = Date()) {
        edit(date) { item in
            item.missed += max(0, missed)
            guard completed else { item.failures += 1; item.missed += 1; return }
            item.frames += 1
            guard let gpuMS, gpuMS.isFinite, gpuMS > 0, id.utf8.count <= 255 else { return }
            // Bound identifier storage even for rapid custom-shader churn.
            guard item.effects.count < 32 || item.effects[id] != nil else { return }
            item.effects[id, default: Cost()].ms += gpuMS
            item.effects[id, default: Cost()].frames += 1
        }
        let send = lock.withLock {
            guard date.timeIntervalSince(lastSignal) >= 1 else { return false }
            lastSignal = date
            return true
        }
        if send { changes.send() }
    }

    func report(hours: Int, at now: Date = Date()) -> Report {
        let size = hours == 1 ? 60 : Self.capacity
        let width = size == 60 ? 1 : 15
        let latest = Int(now.timeIntervalSince1970 / 60)
        let start = latest - size + 1
        let history = lock.withLock { minutes }
        var result = Report(series: Array(repeating: Minute(), count: size / width))
        var totals: [String: Cost] = [:]
        var cpuCount = 0, cpuSum = 0.0
        for stamp in start...latest where stamp >= 0 {
            let item = history[stamp % Self.capacity]
            guard item.stamp == stamp else { continue }
            result.series[(stamp - start) / width].merge(item)
            result.total.merge(item)
            if item.memory != nil { result.measuredMinutes += 1 }
            if let cpu = item.cpu { cpuSum += cpu; cpuCount += 1 }
            for (id, cost) in item.effects {
                totals[id, default: Cost()].ms += cost.ms
                totals[id, default: Cost()].frames += cost.frames
            }
        }
        if cpuCount > 0 { result.meanCPU = cpuSum / Double(cpuCount) }
        result.ranking = totals.map { (id: $0.key, cost: $0.value) }.sorted {
            $0.cost.mean == $1.cost.mean ? $0.id < $1.id : $0.cost.mean > $1.cost.mean
        }
        return result
    }
}
