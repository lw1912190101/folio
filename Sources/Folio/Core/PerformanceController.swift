import AppKit
import Combine
import IOKit.ps

enum PerformanceMode: String, CaseIterable, Codable, Identifiable {
    case smooth, balanced, economy
    var id: String { rawValue }
    var title: String {
        switch self {
        case .smooth: T("Smooth", "极致流畅")
        case .balanced: T("Balanced", "智能均衡")
        case .economy: T("Economy", "节能")
        }
    }
    var detail: String {
        switch self {
        case .smooth:
            T("Prioritize the display’s refresh rate and more simultaneous effects.",
              "优先跟随显示器刷新率，允许更多窗口同时播放。")
        case .balanced:
            T("Adapt to power source, temperature and recent GPU load.",
              "根据供电、温度和近期 GPU 负载自动调节，空闲时停止采样。")
        case .economy:
            T("Cap animations at 60 fps and reduce captures and cache size.",
              "动画上限 60 帧，减少后台截图和缓存。")
        }
    }
}

extension Notification.Name {
    static let folioPerformanceDidChange = Notification.Name("app.folio.mac.performanceChanged")
}

struct PerformanceBudget: Equatable {
    let mode: PerformanceMode
    let maxFPS: Int // zero follows the display
    let maxAnimations: Int
    let pressured: Bool
    let cacheLimitMB: Int
    let adaptiveSaving: Bool

    var summary: String {
        let fps = maxFPS == 0 ? T("Display rate", "跟随屏幕") : "≤ \(maxFPS) FPS"
        let detail = T("Up to \(maxAnimations) effects · \(cacheLimitMB) MB cache",
                       "最多 \(maxAnimations) 个并发动画 · 缓存 \(cacheLimitMB) MB")
        return "\(fps) · \(detail)" + (pressured ? T(" · Memory pressure", " · 内存压力") : "")
    }

    static func resolve(_ mode: PerformanceMode, battery: Bool = false, lowPower: Bool = false,
                        thermal: ProcessInfo.ThermalState = .nominal, busy: Bool = false,
                        pressure: DispatchSource.MemoryPressureEvent = .normal) -> Self {
        let severe = thermal == .critical || pressure.contains(.critical)
        let pressured = pressure.contains(.critical) || pressure.contains(.warning)
        let limited = pressured || thermal == .serious || thermal == .critical
            || mode == .economy || (mode == .balanced && (busy || lowPower))
        let moderate = mode == .balanced && (battery || thermal == .fair)
        return Self(mode: mode, maxFPS: severe ? 30 : limited ? 60 : moderate ? 90 : 0,
                    maxAnimations: severe ? 1 : limited ? 2 : moderate ? 3 : mode == .smooth ? 6 : 4,
                    pressured: pressured,
                    cacheLimitMB: pressured ? 16 : limited ? 32 : moderate ? 48 : mode == .smooth ? 96 : 64,
                    adaptiveSaving: limited || moderate)
    }

    static func overloaded(_ frames: WindowRenderMetrics.Snapshot, fps: Int) -> Bool {
        guard frames.frameCount >= 8 else { return false }
        let interval = 1000 / Double(max(frames.targetFPS ?? fps, 1))
        let meanLoad = frames.meanLoad ?? ((frames.gpuMS ?? 0) / interval)
        let p95Load = frames.p95Load ?? ((frames.gpuP95MS ?? 0) / interval)
        return meanLoad > 0.85 || p95Load > 1.25
            || (frames.droppedPercent ?? 0) > 12
    }

    /// Preserve the front window's cadence in a burst. A single historically
    /// expensive effect may start one tier lower, without changing the global
    /// capture budget or the user's chosen mode.
    func playbackLimit(target: Int, foreground: Bool, concurrent: Int, predicted: Bool) -> Int {
        guard mode == .balanced else { return target }
        if concurrent > 1 {
            if foreground { return target }
            return min(target, predicted || adaptiveSaving ? 30 : 60)
        }
        guard predicted else { return target }
        return min(target, target > 60 ? 60 : 30)
    }
}

/// Policy changes are serialized on the main queue. The event tap and render
/// threads only read a value snapshot and never block on the main queue.
final class PerformanceController: ObservableObject, @unchecked Sendable {
    static let shared = PerformanceController()
    @Published private(set) var budget = PerformanceBudget.resolve(.balanced)
    private var cached = PerformanceBudget.resolve(.balanced)
    private let lock = NSLock()
    var current: PerformanceBudget { lock.withLock { cached } }

    private var cancellables: Set<AnyCancellable> = []
    private var pressure: DispatchSource.MemoryPressureEvent = .normal
    private var pressureSource: DispatchSourceMemoryPressure?
    private var powerSource: CFRunLoopSource?
    private var battery = false
    private var busyUntil: TimeInterval = 0
    private var displayFPS = 60

    func start() {
        guard pressureSource == nil else { return }
        PerformanceModes.shared.start()
        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.normal, .warning, .critical], queue: .main)
        source.setEventHandler { [weak self] in
            guard let self, let data = self.pressureSource?.data else { return }
            self.pressure = data
            self.refresh()
        }
        pressureSource = source
        source.resume()

        if let signal = IOPSNotificationCreateRunLoopSource({ _ in
            PerformanceController.shared.powerChanged()
        }, nil)?.takeRetainedValue() {
            powerSource = signal
            CFRunLoopAddSource(CFRunLoopGetMain(), signal, .commonModes)
        }
        for name in [ProcessInfo.thermalStateDidChangeNotification, Notification.Name.NSProcessInfoPowerStateDidChange,
                     NSApplication.didChangeScreenParametersNotification, .folioSceneDidChange] {
            NotificationCenter.default.publisher(for: name).receive(on: DispatchQueue.main)
                .sink { [weak self] _ in self?.refresh() }.store(in: &cancellables)
        }
        Settings.shared.$performanceMode.removeDuplicates().dropFirst().receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.refresh() }.store(in: &cancellables)
        powerChanged()
    }

    private func powerChanged() {
        if let snapshot = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
           let source = IOPSGetProvidingPowerSourceType(snapshot)?.takeUnretainedValue() {
            battery = (source as String) == kIOPSBatteryPowerValue
        }
        refresh()
    }

    // Metal completion handlers call this at most once per 400ms of activity.
    // Extend the cool-off period without queuing additional timers each frame.
    func renderActivity() {
        guard current.mode == .balanced else { return }
        DispatchQueue.main.async { [self] in
            guard budget.mode == .balanced,
                  PerformanceBudget.overloaded(WindowRenderMetrics.shared.snapshot, fps: displayFPS) else { return }
            let start = busyUntil == 0
            busyUntil = ProcessInfo.processInfo.systemUptime + 8
            if start {
                refresh()
                recover()
            }
        }
    }

    private func recover() {
        let delay = busyUntil - ProcessInfo.processInfo.systemUptime
        if delay > 0 {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in self?.recover() }
        } else {
            busyUntil = 0
            refresh()
        }
    }

    private func refresh() {
        let info = ProcessInfo.processInfo
        let mode = PerformanceModes.shared.effective
        let next = PerformanceBudget.resolve(mode, battery: battery,
            lowPower: info.isLowPowerModeEnabled, thermal: info.thermalState,
            busy: busyUntil > info.systemUptime, pressure: pressure)
        let fastest = NSScreen.screens.map(\.maximumFramesPerSecond).max() ?? 60
        displayFPS = next.maxFPS == 0 ? max(60, fastest) : min(max(60, fastest), next.maxFPS)
        guard next != budget else { return }
        lock.withLock { cached = next }
        budget = next
        NotificationCenter.default.post(name: .folioPerformanceDidChange, object: self)
    }
}
