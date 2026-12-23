import AppKit
import Combine
import SwiftUI

/// Which effect plays for an event.
enum Assignment: Codable, Hashable {
    case off
    case random
    case effect(String)

    var effectID: String? { if case .effect(let id) = self { return id } else { return nil } }
}

/// Curated one-click style profiles combining speed, assignments, and shuffle pools.
enum StylePreset: String, CaseIterable, Identifiable {
    case tactile, cyberpunk, vivid, allRandom
    var id: String { rawValue }

    var title: String {
        switch self {
        case .tactile: T("Tactile Craft", "纸韵手作")
        case .cyberpunk: T("Sci-Fi & Neon", "赛博霓虹")
        case .vivid: T("Playful & Vivid", "灵动趣味")
        case .allRandom: T("Full Shuffle", "全特效随机")
        }
    }

    var subtitle: String {
        switch self {
        case .tactile: T("1.1× · Selvedge, Origami, Bookfall & Gilded Edge", "1.1× · 抽纬、折纸、书页落下与描金")
        case .cyberpunk: T("1.0× · Glitch, ASCII, Warp & Neon Scan", "1.0× · 故障、字符、跃迁与霓虹扫描")
        case .vivid: T("1.0× · Shatter, Confetti, Water Ripple & Sparkle", "1.0× · 碎裂、彩纸、水波与星光")
        case .allRandom: T("1.0× · Rotate all built-in & custom effects", "1.0× · 全部内置与自定义特效随机轮换")
        }
    }

    var symbol: String {
        switch self {
        case .tactile: "square.2.layers.3d.top.filled"
        case .cyberpunk: "bolt.horizontal.circle.fill"
        case .vivid: "sparkles"
        case .allRandom: "shuffle.circle.fill"
        }
    }

    var tint: Color {
        switch self {
        case .tactile: Color(red: 1.0, green: 0.384, blue: 0.243)
        case .cyberpunk: .teal
        case .vivid: .orange
        case .allRandom: .blue
        }
    }

    func apply(to settings: Settings, library: EffectLibrary = .shared) {
        let allIDs = Set(library.effects.map(\.id))
        switch self {
        case .tactile:
            let keep: Set<String> = ["selvedge", "origami-fold", "bookfall", "drypoint", "marquetry", "plumb", "piano-fall", "sticker-peel", "gilded-edge", "register"]
            settings.shuffleExcluded = allIDs.subtracting(keep)
            settings.assignments = [.close: .random, .quit: .effect("bookfall"), .open: .effect("gilded-edge"), .minimize: .effect("plumb")]
            settings.speed = 1.1
        case .cyberpunk:
            let keep: Set<String> = ["glitch", "ascii", "warp-speed", "black-hole", "pixel-dissolve", "radar-scan"]
            settings.shuffleExcluded = allIDs.subtracting(keep)
            settings.assignments = [.close: .random, .quit: .effect("black-hole"), .open: .effect("radar-scan"), .minimize: .effect("warp-speed")]
            settings.speed = 1.0
        case .vivid:
            let keep: Set<String> = ["confetti", "petal-breeze", "fireflies", "shatter", "burn", "dust", "melt", "ripple-vanish", "vacuum", "sparkle", "bloom"]
            settings.shuffleExcluded = allIDs.subtracting(keep)
            settings.assignments = [.close: .random, .quit: .effect("confetti"), .open: .effect("sparkle"), .minimize: .effect("vacuum")]
            settings.speed = 1.0
        case .allRandom:
            settings.shuffleExcluded = []
            settings.assignments = [.close: .random, .quit: .random, .open: .random, .minimize: .off]
            settings.speed = 1.0
        }
    }
}

/// Serializable backup snapshot of user preferences.
struct SettingsBackup: Codable {
    var version: Int = 1
    var speed: Double
    var preciseCapture: Bool
    var refreshFocused: Bool
    var minWindowSize: Double
    var respectReduceMotion: Bool
    var skipFullscreen: Bool
    var pauseInLowPowerMode: Bool
    var windowShadow: Bool
    var globalShortcutEnabled: Bool
    var showHUD: Bool
    var assignments: [WindowEvent: Assignment]
    var shuffleExcluded: Set<String>
    var excludedApps: [String]
    var appOverrides: [String: Assignment]
}

/// All user preferences, persisted locally to UserDefaults. 100% offline.
final class Settings: ObservableObject {
    static let shared = Settings()
    private let d = UserDefaults.standard

    @Published var enabled: Bool { didSet { d.set(enabled, forKey: "enabled") } }
    @Published var language: AppLanguage {
        didSet {
            d.set(language.rawValue, forKey: "language")
            Lang.apply(language)
            if language == .system { d.removeObject(forKey: "AppleLanguages") } else { d.set([language.rawValue], forKey: "AppleLanguages") }
            EffectLibrary.shared.sortByName()
        }
    }
    @Published var appearance: AppAppearance {
        didSet {
            d.set(appearance.rawValue, forKey: "appearance")
            NSApp?.appearance = appearance.nsAppearance
        }
    }
    @Published var assignments: [WindowEvent: Assignment] { didSet { save(assignments, "assignments") } }
    /// Effects excluded from random shuffle.
    @Published var shuffleExcluded: Set<String> { didSet { save(shuffleExcluded, "shuffleExcluded") } }
    @Published var excludedApps: [String] { didSet { d.set(excludedApps, forKey: "excludedApps") } }
    @Published var speed: Double { didSet { d.set(speed, forKey: "speed") } }
    /// Hold ⌘W / ⌘Q / ⌘M and close-button clicks for a few milliseconds to grab the true last frame.
    @Published var preciseCapture: Bool { didSet { d.set(preciseCapture, forKey: "preciseCapture") } }
    /// Periodically refresh the focused window's snapshot so programmatic closes look right too.
    @Published var refreshFocused: Bool { didSet { d.set(refreshFocused, forKey: "refreshFocused") } }
    @Published var minWindowSize: Double { didSet { d.set(minWindowSize, forKey: "minWindowSize") } }
    @Published var respectReduceMotion: Bool { didSet { d.set(respectReduceMotion, forKey: "respectReduceMotion") } }
    /// Skip animations for full-screen windows.
    @Published var skipFullscreen: Bool { didSet { d.set(skipFullscreen, forKey: "skipFullscreen") } }
    /// Automatically pause effects when macOS Low Power Mode is active.
    @Published var pauseInLowPowerMode: Bool { didSet { d.set(pauseInLowPowerMode, forKey: "pauseInLowPowerMode") } }
    /// Fade out a synthetic drop shadow under closing windows.
    @Published var windowShadow: Bool { didSet { d.set(windowShadow, forKey: "windowShadow") } }
    /// Global shortcut (⌃⌥⌘E) to toggle effects on/off from any app.
    @Published var globalShortcutEnabled: Bool { didSet { d.set(globalShortcutEnabled, forKey: "globalShortcutEnabled") } }
    /// Show frosted HUD pill when toggling via global shortcut or quick pause.
    @Published var showHUD: Bool { didSet { d.set(showHUD, forKey: "showHUD") } }
    /// Optional per-app effect overrides (bundle ID -> close/quit/minimize assignment).
    @Published var appOverrides: [String: Assignment] { didSet { save(appOverrides, "appOverrides") } }
    /// Temporary pause end time (nil = not temporarily paused).
    @Published var pausedUntil: Date? = nil
    @Published var playCount: Int { didSet { d.set(playCount, forKey: "playCount") } }

    private init() {
        d.register(defaults: [
            "enabled": true,
            "speed": 1.0,
            "preciseCapture": true,
            "refreshFocused": false,
            "minWindowSize": 140.0,
            "respectReduceMotion": true,
            "skipFullscreen": false,
            "pauseInLowPowerMode": false,
            "windowShadow": true,
            "globalShortcutEnabled": true,
            "showHUD": true,
        ])
        enabled = d.bool(forKey: "enabled")
        language = AppLanguage(rawValue: d.string(forKey: "language") ?? "") ?? .system
        appearance = AppAppearance(rawValue: d.string(forKey: "appearance") ?? "") ?? .system
        speed = d.double(forKey: "speed")
        preciseCapture = d.bool(forKey: "preciseCapture")
        refreshFocused = d.bool(forKey: "refreshFocused")
        minWindowSize = d.double(forKey: "minWindowSize")
        respectReduceMotion = d.bool(forKey: "respectReduceMotion")
        skipFullscreen = d.bool(forKey: "skipFullscreen")
        pauseInLowPowerMode = d.bool(forKey: "pauseInLowPowerMode")
        windowShadow = d.bool(forKey: "windowShadow")
        globalShortcutEnabled = d.bool(forKey: "globalShortcutEnabled")
        showHUD = d.bool(forKey: "showHUD")
        appOverrides = Settings.load([String: Assignment].self, "appOverrides", d) ?? [:]
        excludedApps = d.stringArray(forKey: "excludedApps") ?? []
        playCount = d.integer(forKey: "playCount")
        shuffleExcluded = Settings.load(Set<String>.self, "shuffleExcluded", d) ?? []
        assignments = Settings.load([WindowEvent: Assignment].self, "assignments", d) ?? [
            .close: .effect("selvedge"),
            .quit: .effect("bookfall"),
            .open: .effect("gilded-edge"),
            .minimize: .off,
        ]
    }

    func assignment(for event: WindowEvent) -> Assignment { assignments[event] ?? .off }

    /// Effective enabled state, taking temporary pause into account.
    var isEffectivelyEnabled: Bool {
        guard enabled else { return false }
        if let until = pausedUntil, until > Date() { return false }
        return true
    }

    func pause(for interval: TimeInterval) {
        pausedUntil = Date().addingTimeInterval(interval)
        let mins = max(1, Int(round(interval / 60)))
        StatusHUD.shared.show(symbol: "pause.circle.fill",
                              title: T("Effects Paused", "特效已暂停"),
                              subtitle: T("Resumes in \(mins) min", "\(mins) 分钟后自动恢复"),
                              tint: .orange)
    }

    func resumeFromPause() {
        pausedUntil = nil
        if !enabled { enabled = true }
        StatusHUD.shared.show(symbol: "sparkles",
                              title: T("Effects Resumed", "特效已恢复"),
                              tint: .green)
    }

    func exportJSON() -> Data? {
        let backup = SettingsBackup(
            speed: speed,
            preciseCapture: preciseCapture,
            refreshFocused: refreshFocused,
            minWindowSize: minWindowSize,
            respectReduceMotion: respectReduceMotion,
            skipFullscreen: skipFullscreen,
            pauseInLowPowerMode: pauseInLowPowerMode,
            windowShadow: windowShadow,
            globalShortcutEnabled: globalShortcutEnabled,
            showHUD: showHUD,
            assignments: assignments,
            shuffleExcluded: shuffleExcluded,
            excludedApps: excludedApps,
            appOverrides: appOverrides
        )
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try? enc.encode(backup)
    }

    func importJSON(_ data: Data) throws {
        let b = try JSONDecoder().decode(SettingsBackup.self, from: data)
        speed = min(max(b.speed, 0.4), 2.5)
        preciseCapture = b.preciseCapture
        refreshFocused = b.refreshFocused
        minWindowSize = min(max(b.minWindowSize, 40), 600)
        respectReduceMotion = b.respectReduceMotion
        skipFullscreen = b.skipFullscreen
        pauseInLowPowerMode = b.pauseInLowPowerMode
        windowShadow = b.windowShadow
        globalShortcutEnabled = b.globalShortcutEnabled
        showHUD = b.showHUD
        assignments = b.assignments
        shuffleExcluded = b.shuffleExcluded
        excludedApps = b.excludedApps
        appOverrides = b.appOverrides
    }

    private func save<V: Encodable>(_ value: V, _ key: String) {
        if let data = try? JSONEncoder().encode(value) { d.set(data, forKey: key) }
    }

    private static func load<V: Decodable>(_ type: V.Type, _ key: String, _ d: UserDefaults) -> V? {
        guard let data = d.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(V.self, from: data)
    }
}
