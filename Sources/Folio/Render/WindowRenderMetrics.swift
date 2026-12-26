import Combine
import Foundation
import Metal
import QuartzCore

/// One sample per logical frame, including all display tiles in one command buffer.
/// Only live window animations call this. Previews and held Frame 0 do not count.
final class WindowRenderMetrics: @unchecked Sendable {
    static let shared = WindowRenderMetrics { PerformanceController.shared.renderActivity() }
    /// Coarse event pulses for an open diagnostics pane. No timer runs at idle.
    let changes = PassthroughSubject<Void, Never>()

    enum Event {
        case frame(effectID: String, gpuMS: Double?, missed: Int, targetFPS: Int, completed: Bool)
        case presented(effectID: String, intervalMS: Double, actualFPS: Double, sampledFrames: Int)
        case first(effectID: String, presentationMS: Double, handoffMS: Double?)
    }
    let events = PassthroughSubject<Event, Never>()

    struct Snapshot {
        let frameCount: Int
        let gpuMS: Double?
        let gpuP95MS: Double?
        let droppedPercent: Double?
        var targetFPS: Int? = nil
        var presentationMS: Double? = nil
        var presentationP95MS: Double? = nil
        var handoffMS: Double? = nil
        var handoffP95MS: Double? = nil
        var presentationCount = 0
        var handoffCount = 0
        var actualFPS: Double? = nil
        var presentationSamples = 0
        var reducedCount = 0
        var meanLoad: Double? = nil
        var p95Load: Double? = nil
    }

    struct Point {
        let ageSeconds: Int
        let frameCount: Int
        let gpuMS: Double?
        let droppedPercent: Double?
    }

    /// Only the effect identifier and coarse workload are retained. No application,
    /// window identifiers, titles, screen positions or images are stored.
    struct Workload: Hashable {
        let effect: String
        let windowBand: Int
        let surfaceBand: Int
        let fps: Int
        let concurrent: Int
        let reduced: Bool

        init(effect: String, windowPixels: Int, surfacePixels: Int, fps: Int, concurrent: Int, reduced: Bool = false) {
            self.effect = effect
            self.reduced = reduced
            windowBand = Self.band(windowPixels)
            surfaceBand = Self.band(surfacePixels)
            self.fps = fps
            self.concurrent = min(4, max(concurrent, 1))
        }

        private static func band(_ pixels: Int) -> Int {
            switch pixels {
            case ..<1_000_000: 0
            case ..<2_000_000: 1
            case ..<4_000_000: 2
            case ..<8_000_000: 3
            default: 4
            }
        }
    }

    private struct Frame {
        let time: TimeInterval
        let gpuMS: Double
        let targetFPS: Int
        let missed: Int
        let completed: Bool
        let reduced: Bool
        var validGPU: Bool { completed && gpuMS.isFinite && gpuMS > 0 }
    }

    private struct Bucket {
        var second = -1
        var completed = 0
        var missed = 0
        var gpuTotal = 0.0
        var validGPU = 0

        mutating func add(_ frame: Frame) {
            missed += frame.missed
            if frame.completed { completed += 1 }
            if frame.validGPU { gpuTotal += frame.gpuMS; validGPU += 1 }
        }
    }

    /// Keep a short moving average per shape. The cold start needs eight good
    /// measurements so that a single slow GPU wake-up cannot set a lasting cap.
    private struct Profile {
        var lastTime: TimeInterval = 0
        var count = 0
        var gpuMS = 0.0
        var missed = 0.0

        mutating func add(_ frame: Frame) {
            if frame.time - lastTime >= 60 { self = Profile() }
            lastTime = frame.time
            count = min(32, count + 1)
            gpuMS += (frame.gpuMS - gpuMS) / Double(count)
            missed += (Double(frame.missed) - missed) / Double(count)
        }
    }

    private struct Presentation {
        let time: TimeInterval
        let submissionMS: Double
        let handoffMS: Double?
    }

    private struct DisplaySample {
        let time: TimeInterval
        let intervals: Int
        let duration: TimeInterval
    }
    private var displaySamples: [DisplaySample] = []
    private var nextSample = 0
    private var schedules: [(time: TimeInterval, ms: Double)] = []
    private var nextSchedule = 0
    private let lock = NSLock()
    private let notify: () -> Void
    private var lastNotification = -Double.infinity
    private var lastFrame = -Double.infinity
    private var burstCount = 0
    private var frames: [Frame] = []
    private var next = 0
    private let capacity = 4096
    private var buckets = Array(repeating: Bucket(), count: 60)
    private var profiles: [Workload: Profile] = [:]
    private var presentations: [Presentation] = []
    private var nextPresentation = 0

    init(notify: @escaping () -> Void = {}) {
        self.notify = notify
    }

    /// Recording is bounded on the Metal callback queue. No per-frame
    /// main-thread work or continuously running timer is needed.
    func record(command: MTLCommandBuffer, missed: Int, targetFPS: Int = 0, workload: Workload? = nil) {
        let start = command.gpuStartTime
        record(gpuMS: start > 0 ? (command.gpuEndTime - start) * 1000 : 0,
               missed: missed, targetFPS: targetFPS, completed: command.status == .completed, workload: workload)
    }

    func record(gpuMS: Double, missed: Int, targetFPS: Int = 0, completed: Bool = true,
                workload: Workload? = nil, at time: TimeInterval = CACurrentMediaTime()) {
        let frame = Frame(time: time, gpuMS: gpuMS, targetFPS: targetFPS,
                          missed: missed + (completed ? 0 : 1), completed: completed, reduced: workload?.reduced == true)
        let update = lock.withLock {
            if frames.count < capacity { frames.append(frame) } else { frames[next] = frame }
            next = (next + 1) % capacity
            let second = Int(time), index = second % buckets.count
            if buckets[index].second != second { buckets[index] = Bucket(second: second) }
            buckets[index].add(frame)
            if let workload, frame.validGPU {
                if profiles.count >= 96, profiles[workload] == nil,
                   let oldest = profiles.min(by: { $0.value.lastTime < $1.value.lastTime })?.key {
                    profiles.removeValue(forKey: oldest)
                }
                profiles[workload, default: Profile()].add(frame)
            }
            // The first callback after idle used to arrive on frame one, before
            // the eight-frame threshold. A 2× animation can finish within 400ms.
            if time - lastFrame >= 0.4 { burstCount = 0 }
            lastFrame = time
            if completed { burstCount += 1 }
            guard burstCount >= 8, time - lastNotification >= 0.4 else { return false }
            lastNotification = time
            return true
        }
        if let workload {
            events.send(.frame(effectID: workload.effect, gpuMS: frame.validGPU ? frame.gpuMS : nil,
                               missed: missed, targetFPS: targetFPS, completed: completed))
        }
        if update {
            notify()
            changes.send()
        }
    }

    /// Sum the measured costs at each window’s own proposed cadence. Never
    /// extrapolate a heavy foreground effect to every other active surface.
    func predictsOverload(_ workloads: [Workload], at time: TimeInterval = CACurrentMediaTime()) -> Bool {
        lock.withLock {
            var load = 0.0
            for workload in workloads {
                guard let profile = profiles[workload], profile.count >= 8,
                      time - profile.lastTime < 60 else { continue }
                load += profile.gpuMS * Double(workload.fps) / 1_000
                if profile.missed / (1 + profile.missed) > 0.12 { return true }
            }
            return load > 0.85
        }
    }

    func recordSchedule(start: TimeInterval, at time: TimeInterval = CACurrentMediaTime()) {
        guard time >= start, time.isFinite else { return }
        lock.withLock {
            let sample = (time, (time - start) * 1_000)
            if schedules.count < 48 { schedules.append(sample) } else { schedules[nextSchedule] = sample }
            nextSchedule = (nextSchedule + 1) % 48
        }
    }

    var schedulingP95MS: Double? { schedulingP95(at: CACurrentMediaTime()) }

    func schedulingP95(at time: TimeInterval) -> Double? {
        let samples = lock.withLock { schedules }
        return Self.summary(samples.compactMap {
            $0.time <= time && time - $0.time < 4 ? $0.ms : nil
        }).p95
    }

    func recordCadence(effectID: String, intervals: Int, duration: TimeInterval, at time: TimeInterval) {
        guard intervals > 0, duration > 0, duration.isFinite else { return }
        let item = DisplaySample(time: time, intervals: intervals, duration: duration)
        lock.withLock {
            if displaySamples.count < 1024 { displaySamples.append(item) } else { displaySamples[nextSample] = item }
            nextSample = (nextSample + 1) % 1024
        }
        events.send(.presented(effectID: effectID, intervalMS: duration * 1_000 / Double(intervals),
                               actualFPS: Double(intervals) / duration, sampledFrames: intervals))
    }

    /// First *presented* live frame on the driving display. Held Frame 0 is
    /// deliberately excluded. A zero presentedTime denotes a discarded frame.
    func recordPresentation(effectID: String, submitted: TimeInterval, presented: TimeInterval, observed: TimeInterval?) {
        guard submitted > 0, presented.isFinite, presented >= submitted else { return }
        let handoff = observed.flatMap { $0 > 0 && $0 <= submitted ? (presented - $0) * 1000 : nil }
        let item = Presentation(time: presented, submissionMS: (presented - submitted) * 1000,
                                handoffMS: handoff)
        lock.withLock {
            if presentations.count < 128 { presentations.append(item) } else { presentations[nextPresentation] = item }
            nextPresentation = (nextPresentation + 1) % 128
        }
        events.send(.first(effectID: effectID, presentationMS: item.submissionMS, handoffMS: handoff))
        changes.send()
    }

    var history: [Point] { history(at: CACurrentMediaTime()) }

    func history(at time: TimeInterval) -> [Point] {
        let now = Int(time)
        let samples = lock.withLock { buckets }
        return (0..<samples.count).reversed().compactMap { age in
            let second = now - age
            guard second >= 0 else { return nil }
            let b = samples[second % samples.count]
            guard b.second == second else { return nil }
            let total = b.missed + b.completed
            return Point(ageSeconds: age, frameCount: b.completed,
                         gpuMS: b.validGPU == 0 ? nil : b.gpuTotal / Double(b.validGPU),
                         droppedPercent: total == 0 ? nil : 100 * Double(b.missed) / Double(total))
        }
    }

    var snapshot: Snapshot { snapshot(at: CACurrentMediaTime()) }

    func snapshot(at time: TimeInterval) -> Snapshot {
        let (samples, shown, displayed) = lock.withLock { (frames, presentations, displaySamples) }
        var intervals = 0, duration: TimeInterval = 0
        for sample in displayed where sample.time <= time && time - sample.time < 4 {
            intervals += sample.intervals
            duration += sample.duration
        }
        var loads: [Double] = []
        var reducedCount = 0
        var times: [Double] = []
        var missed = 0, completed = 0, fpsSum = 0, fpsCount = 0
        for frame in samples where frame.time <= time && time - frame.time < 4 {
            missed += frame.missed
            guard frame.completed else { continue }
            completed += 1
            if frame.targetFPS > 0 { fpsSum += frame.targetFPS; fpsCount += 1 }
            if frame.reduced { reducedCount += 1 }
            if frame.validGPU {
                times.append(frame.gpuMS)
                if frame.targetFPS > 0 { loads.append(frame.gpuMS * Double(frame.targetFPS) / 1_000) }
            }
        }
        let total = missed + completed
        let fresh = shown.filter { $0.time <= time && time - $0.time < 4 }
        let gpu = Self.summary(times), load = Self.summary(loads)
        let submission = Self.summary(fresh.map(\.submissionMS))
        let delays = fresh.compactMap(\.handoffMS)
        let handoff = Self.summary(delays)
        return Snapshot(frameCount: completed, gpuMS: gpu.mean, gpuP95MS: gpu.p95,
                        droppedPercent: total == 0 ? nil : 100 * Double(missed) / Double(total),
                        targetFPS: fpsCount == 0 ? nil : (fpsSum + fpsCount / 2) / fpsCount,
                        presentationMS: submission.mean, presentationP95MS: submission.p95,
                        handoffMS: handoff.mean, handoffP95MS: handoff.p95,
                        presentationCount: fresh.count, handoffCount: delays.count,
                        actualFPS: duration > 0 ? Double(intervals) / duration : nil,
                        presentationSamples: intervals, reducedCount: reducedCount,
                        meanLoad: load.mean, p95Load: load.p95)
    }

    private static func summary(_ values: [Double]) -> (mean: Double?, p95: Double?) {
        guard !values.isEmpty else { return (nil, nil) }
        return (values.reduce(0, +) / Double(values.count), values.sorted()[(values.count * 95 + 99) / 100 - 1])
    }

}

/// Observe the driving display only. Discarded drawables do not advance the
/// clock. Batch intervals before publishing, without retaining any drawable.
final class FirstWindowPresentation: @unchecked Sendable {
    private let lock = NSLock()
    private var last: TimeInterval?
    private var duration: TimeInterval = 0
    private var intervals = 0
    private var firstInterval = true
    private var ended = false
    private let observed: TimeInterval?
    private let metrics: WindowRenderMetrics
    private let effectID: String

    init(observed: TimeInterval?, effectID: String = "", metrics: WindowRenderMetrics = .shared) {
        self.observed = observed
        self.effectID = effectID
        self.metrics = metrics
    }

    func watch(_ drawable: MTLDrawable, submitted: TimeInterval = CACurrentMediaTime()) {
        drawable.addPresentedHandler { [self] in
            finish(submitted: submitted, presented: $0.presentedTime)
        }
    }

    func finish(submitted: TimeInterval, presented: TimeInterval) {
        guard submitted > 0, presented.isFinite, presented >= submitted else { return }
        var batch: (Int, TimeInterval)?
        let first = lock.withLock {
            guard !ended else { return false }
            guard let previous = last else { last = presented; return true }
            guard presented > previous else { return false }
            last = presented
            duration += presented - previous
            intervals += 1
            if firstInterval || intervals >= 6 || duration >= 0.08 {
                firstInterval = false
                batch = (intervals, duration)
                intervals = 0
                duration = 0
            }
            return false
        }
        if first {
            metrics.recordPresentation(effectID: effectID, submitted: submitted, presented: presented, observed: observed)
        } else if let batch {
            metrics.recordCadence(effectID: effectID, intervals: batch.0, duration: batch.1, at: presented)
        }
    }

    /// Publish even a short animation's partial final batch. Ignore delayed
    /// drawable callbacks after this generation has been retired.
    func end() {
        let batch: (Int, TimeInterval, TimeInterval)? = lock.withLock {
            guard !ended else { return nil }
            ended = true
            guard intervals > 0, let last else { return nil }
            return (intervals, duration, last)
        }
        if let batch {
            metrics.recordCadence(effectID: effectID, intervals: batch.0, duration: batch.1, at: batch.2)
        }
    }
}
