import AppKit
import Combine
import CoreAudio
import IOKit.ps

extension Notification.Name {
    static let folioSceneDidChange = Notification.Name("app.folio.mac.sceneChanged")
}

enum MotionScene: String, CaseIterable, Codable, Identifiable {
    case office, game, video, sharing, battery, fastDisplay
    var id: String { rawValue }
    var symbol: String {
        switch self {
        case .office: "desktopcomputer"
        case .game: "gamecontroller"
        case .video: "play.rectangle"
        case .sharing: "rectangle.on.rectangle"
        case .battery: "battery.75percent"
        case .fastDisplay: "display.2"
        }
    }
    var title: String {
        switch self {
        case .office: T("Everyday", "日常办公")
        case .game: T("Gaming", "游戏")
        case .video: T("Video", "视频播放")
        case .sharing: T("Screen sharing", "屏幕共享")
        case .battery: T("On battery", "电池供电")
        case .fastDisplay: T("High refresh display", "外接高刷屏")
        }
    }
    var detail: String {
        switch self {
        case .office: T("Use Balanced when no other mode applies.", "未触发其他性能模式时使用智能均衡。")
        case .game: T("Pause for games or selected apps in front.", "游戏类别或指定应用在前台时暂停动效。")
        case .video: T("Cut background captures in video players. Selected apps use foreground status.", "播放器有输出时减少后台截图。自选应用在前台即生效。")
        case .sharing: T("Pause during display mirroring or while a selected sharing app runs, even in the background.", "镜像显示、识别到共享进程或指定会议应用运行时暂停，切换前台后仍有效。")
        case .battery: T("Use Economy when unplugged.", "使用电池供电时切换到节能模式。")
        case .fastDisplay: T("Prefer Smooth with an external display over 60 Hz on AC power.", "接通电源并连接超过 60 Hz 的外接屏幕时优先流畅。")
        }
    }
    var acceptsApps: Bool { self == .game || self == .video || self == .sharing }
}

struct ScenePreferences: Codable, Equatable {
    var enabled: Set<MotionScene> = []
    var apps: [MotionScene: Set<String>] = [:]
    var valid: Bool {
        apps.allSatisfy { key, entries in
            key.acceptsApps && entries.count <= 128 && entries.allSatisfy {
                !$0.isEmpty && $0.utf8.count <= 255 && !$0.contains("/") && !$0.contains("\0")
            }
        }
    }
}

struct SceneState: Equatable {
    var active: [MotionScene] = []
    var performanceMode: PerformanceMode?
    var pauseEffects: Bool { active.contains(.sharing) || active.contains(.game) }
    var reduceCaptures: Bool { active.contains(.video) || pauseEffects }
    var title: String { active.isEmpty ? T("Manual", "手动设置") : active.map(\.title).joined(separator: " · ") }

    static func resolve(_ prefs: ScenePreferences, game: Bool, video: Bool, sharing: Bool,
                        battery: Bool, external: Bool, manualShare: Bool = false) -> Self {
        var result = Self()
        let on = prefs.enabled
        if manualShare || (sharing && on.contains(.sharing)) { result.active.append(.sharing) }
        if game && on.contains(.game) { result.active.append(.game) }
        if video && on.contains(.video) { result.active.append(.video) }
        if battery && on.contains(.battery) {
            result.active.append(.battery)
            result.performanceMode = .economy
        } else if external && !battery && on.contains(.fastDisplay) {
            result.active.append(.fastDisplay)
            result.performanceMode = .smooth
        } else if on.contains(.office) && result.active.isEmpty {
            result.active.append(.office)
            result.performanceMode = .balanced
        }
        return result
    }
}

/// No stream is opened. Observe only the boolean output activity of the
/// foreground player and detach its listeners when the foreground app changes.
private final class PlayerOutput {
    private var bindings: [(AudioObjectID, AudioObjectPropertyAddress, AudioObjectPropertyListenerBlock)] = []
    private var pid: pid_t?
    private var object: AudioObjectID = 0
    var changed: (() -> Void)?
    private func reset() {
        for (id, var address, block) in bindings {
            AudioObjectRemovePropertyListenerBlock(id, &address, .main, block)
        }
        bindings.removeAll()
        object = 0
    }
    private func subscribe(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector, refresh: Bool) {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            guard let self, self.pid != nil else { return }
            if refresh { self.pid = nil; self.reset() }
            self.changed?()
        }
        if AudioObjectAddPropertyListenerBlock(id, &address, .main, block) == noErr {
            bindings.append((id, address, block))
        }
    }
    func active(_ next: pid_t?) -> Bool {
        if pid != next { reset(); pid = next }
        guard var process = next else { return false }
        guard #available(macOS 14.2, *) else { return true }
        if bindings.isEmpty {
            let system = AudioObjectID(kAudioObjectSystemObject)
            var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyTranslatePIDToProcessObject,
                mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
            var size = UInt32(MemoryLayout<AudioObjectID>.size)
            var found: AudioObjectID = 0
            let status = AudioObjectGetPropertyData(system, &address, UInt32(MemoryLayout<pid_t>.size), &process, &size, &found)
            subscribe(system, kAudioHardwarePropertyProcessObjectList, refresh: true)
            if status == noErr && found != 0 {
                object = found
                subscribe(found, kAudioProcessPropertyIsRunningOutput, refresh: false)
            }
        }
        guard object != 0 else { return true }
        var address = AudioObjectPropertyAddress(mSelector: kAudioProcessPropertyIsRunningOutput,
            mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var output: UInt32 = 0, size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(object, &address, 0, nil, &size, &output) != noErr || output != 0
    }
}

/// Scene preferences stay on this Mac. A scene never writes over the user's
/// chosen performance mode, pause duration or global enable switch.
final class SceneController: ObservableObject {
    static let shared = SceneController()
    @Published private(set) var current = SceneState()
    @Published var manualShare = false { didSet { refresh() } }
    @Published var preferences: ScenePreferences {
        didSet {
            if let data = try? JSONEncoder().encode(preferences) { UserDefaults.standard.set(data, forKey: "scenePreferences") }
            updateObservers()
            refresh()
        }
    }
    private var started = false
    private var cancellables: Set<AnyCancellable> = []
    private var powerSource: CFRunLoopSource?
    private let player = PlayerOutput()
    private var battery = false
    private init() {
        preferences = UserDefaults.standard.data(forKey: "scenePreferences")
            .flatMap { try? JSONDecoder().decode(ScenePreferences.self, from: $0) } ?? .init()
    }
    func start() {
        guard !started else { return }
        started = true
        updateObservers()
        refresh()
    }
    private func updateObservers() {
        guard started else { return }
        if preferences.enabled.isEmpty {
            cancellables.removeAll()
            if let powerSource { CFRunLoopRemoveSource(CFRunLoopGetMain(), powerSource, .commonModes) }
            powerSource = nil
            player.changed = nil
            return
        }
        guard cancellables.isEmpty else { return }
        player.changed = { [weak self] in self?.refresh() }
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didActivateApplicationNotification, NSWorkspace.didLaunchApplicationNotification,
                     NSWorkspace.didTerminateApplicationNotification, NSWorkspace.didWakeNotification,
                     NSWorkspace.activeSpaceDidChangeNotification] {
            workspace.publisher(for: name).receive(on: DispatchQueue.main)
                .sink { [weak self] _ in self?.refresh() }.store(in: &cancellables)
        }
        NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)
            .receive(on: DispatchQueue.main).sink { [weak self] _ in self?.refresh() }.store(in: &cancellables)
        if let signal = IOPSNotificationCreateRunLoopSource({ _ in SceneController.shared.powerChanged() }, nil)?.takeRetainedValue() {
            powerSource = signal
            CFRunLoopAddSource(CFRunLoopGetMain(), signal, .commonModes)
        }
        powerChanged()
    }
    private func powerChanged() {
        if let snapshot = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
           let source = IOPSGetProvidingPowerSourceType(snapshot)?.takeUnretainedValue() {
            battery = (source as String) == kIOPSBatteryPowerValue
        }
        refresh()
    }
    private func refresh() {
        let prefs = preferences, on = prefs.enabled
        if on.isEmpty {
            _ = player.active(nil)
            publish(SceneState(active: manualShare ? [.sharing] : []))
            return
        }
        let workspace = NSWorkspace.shared, front = workspace.frontmostApplication
        let bundle = front?.bundleIdentifier ?? ""
        let category = on.contains(.game) ? front?.bundleURL.flatMap { Bundle(url: $0) }?
            .object(forInfoDictionaryKey: "LSApplicationCategoryType") as? String : nil
        let game = prefs.apps[.game]?.contains(bundle) == true || category?.hasSuffix("games") == true
        let knownPlayer = ["com.apple.QuickTimePlayerX", "com.apple.TV", "org.videolan.vlc",
                           "com.colliderli.iina", "io.mpv", "com.firecore.infuse"].contains(bundle)
        let playing = player.active(on.contains(.video) && knownPlayer ? front?.processIdentifier : nil)
        let video = playing || prefs.apps[.video]?.contains(bundle) == true
        var sharing = false, external = false
        if on.contains(.sharing) || on.contains(.fastDisplay) {
            for screen in NSScreen.screens {
                guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { continue }
                let id = CGDirectDisplayID(number.uint32Value)
                if CGDisplayIsInMirrorSet(id) != 0 { sharing = true }
                if CGDisplayIsBuiltin(id) == 0 && screen.maximumFramesPerSecond > 60 { external = true }
            }
        }
        if on.contains(.sharing) && !sharing {
            let identifiers = (prefs.apps[.sharing] ?? []).union(["com.apple.ScreenSharing", "com.apple.ScreenSharingAgent",
                "us.zoom.CptHost", "com.apple.screensharing.agent"])
            sharing = workspace.runningApplications.contains { app in
                !app.isTerminated && identifiers.contains(app.bundleIdentifier ?? "")
            }
        }
        publish(.resolve(prefs, game: game, video: video, sharing: sharing, battery: battery,
                         external: external, manualShare: manualShare))
    }
    private func publish(_ state: SceneState) {
        guard current != state else { return }
        current = state
        NotificationCenter.default.post(name: .folioSceneDidChange, object: self)
    }
}
