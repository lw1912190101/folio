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

/// One app's choices. An absent event inherits the current global assignment,
/// including any changes applied later through a style preset.
struct AppRule: Codable, Equatable {
    var open: Assignment?
    var close: Assignment?
    var quit: Assignment?
    var minimize: Assignment?

    subscript(_ event: WindowEvent) -> Assignment? {
        get {
            switch event {
            case .open: open
            case .close: close
            case .quit: quit
            case .minimize: minimize
            }
        }
        set {
            switch event {
            case .open: open = newValue
            case .close: close = newValue
            case .quit: quit = newValue
            case .minimize: minimize = newValue
            }
        }
    }

    var effectIDs: [String] { WindowEvent.allCases.compactMap { self[$0]?.effectID } }

    /// Older versions used one assignment for every exit event, never for opening.
    static func legacy(_ exit: Assignment) -> Self {
        AppRule(close: exit, quit: exit, minimize: exit)
    }

    /// Only export an override to older readers if it covers all three exit events.
    var legacyExit: Assignment? { close == quit && close == minimize ? close : nil }
}

extension EffectMeta {
    func playbackDuration(speed: Double) -> Double {
        max(0.1, duration / max(0.1, speed))
    }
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
        case .tactile: T("Selvedge, Origami, Bookfall & Gilded Edge", "抽纬、折纸、书页落下与描金")
        case .cyberpunk: T("Glitch, ASCII, Warp & Neon Scan", "故障、字符、跃迁与霓虹扫描")
        case .vivid: T("Shatter, Confetti, Water Ripple & Sparkle", "碎裂、彩纸、水波与星光")
        case .allRandom: T("Rotate all built-in & custom effects", "全部内置与自定义特效随机轮换")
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

    var recommendedSpeed: Double { self == .tactile ? 1.1 : 1.0 }

    func apply(to settings: Settings, library: EffectLibrary = .shared) {
        if settings.usePresetSpeed { settings.speed = recommendedSpeed }
        let allIDs = Set(library.effects.map(\.id))
        switch self {
        case .tactile:
            let keep: Set<String> = ["selvedge", "origami-fold", "bookfall", "drypoint", "marquetry", "plumb", "piano-fall", "sticker-peel", "gilded-edge", "register"]
            settings.shuffleExcluded = allIDs.subtracting(keep)
            settings.assignments = [.close: .random, .quit: .effect("bookfall"), .open: .effect("gilded-edge"), .minimize: .off]
        case .cyberpunk:
            let keep: Set<String> = ["glitch", "ascii", "warp-speed", "black-hole", "pixel-dissolve", "radar-scan"]
            settings.shuffleExcluded = allIDs.subtracting(keep)
            settings.assignments = [.close: .random, .quit: .effect("black-hole"), .open: .effect("radar-scan"), .minimize: .off]
        case .vivid:
            let keep: Set<String> = ["confetti", "petal-breeze", "fireflies", "shatter", "burn", "dust", "melt", "ripple-vanish", "vacuum", "sparkle", "bloom"]
            settings.shuffleExcluded = allIDs.subtracting(keep)
            settings.assignments = [.close: .random, .quit: .effect("confetti"), .open: .effect("sparkle"), .minimize: .off]
        case .allRandom:
            settings.shuffleExcluded = []
            settings.assignments = [.close: .random, .quit: .random, .open: .random, .minimize: .off]
        }
    }
}

/// Serializable backup snapshot of user preferences.
struct SettingsBackup: Codable {
    static let currentVersion = 5
    static let sizeLimit = 4 * 1024 * 1024
    var version: Int = currentVersion
    var profiles: [MotionProfile]?
    var performanceMode: PerformanceMode?
    var speed: Double
    var eventSpeeds: [WindowEvent: Double]?
    var favoriteEffects: Set<String>?
    var lightweightEffects: Bool?
    var usePresetSpeed: Bool?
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
    var appRules: [String: AppRule]?
    /// Older version 1 backups have no ⌘W exceptions.
    var passThroughApps: Set<String>?
    var effectParameters: EffectParameters.Preferences?

    enum BackupError: LocalizedError, Equatable {
        case unsupported(Int), invalid, tooLarge

        var errorDescription: String? {
            switch self {
            case .unsupported(let version):
                T("Folio supports configuration versions 1–\(currentVersion). This file uses version \(version).",
                  "Folio 支持版本 1 至 \(currentVersion) 的配置文件，当前文件版本为 \(version)。")
            case .invalid:
                T("Choose a complete Folio configuration in JSON format.", "请选择完整的 Folio JSON 配置文件。")
            case .tooLarge:
                T("Configuration files must be 4 MB or smaller.", "配置文件不能超过 4 MB。")
            }
        }
    }

    /// Validate the whole snapshot before publishing any individual setting. An
    /// unsupported version may even use a different encoding for existing keys.
    static func validated(_ data: Data) throws -> Self {
        struct Header: Decodable { let version: Int }
        guard data.count <= sizeLimit else { throw BackupError.tooLarge }
        let decoder = JSONDecoder()
        guard let header = try? decoder.decode(Header.self, from: data) else { throw BackupError.invalid }
        guard (1...currentVersion).contains(header.version) else { throw BackupError.unsupported(header.version) }
        guard let backup = try? decoder.decode(Self.self, from: data) else { throw BackupError.invalid }

        func validID(_ id: String) -> Bool {
            !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            !id.contains("/") && !id.contains("\0")
        }
        let rules = backup.appRules ?? [:]
        let parameters = backup.effectParameters ?? [:]
        guard MotionProfile.valid(backup.profiles ?? []), backup.speed.isFinite, backup.minWindowSize.isFinite,
              Settings.validSpeeds(backup.eventSpeeds),
              backup.favoriteEffects?.allSatisfy({ validID($0) && $0.utf8.count <= 512 }) != false,
              !backup.assignments.isEmpty,
              backup.assignments.values.compactMap(\.effectID).allSatisfy(validID),
              backup.shuffleExcluded.allSatisfy(validID),
              backup.excludedApps.allSatisfy(validID),
              backup.passThroughApps?.allSatisfy(validID) != false,
              backup.appOverrides.keys.allSatisfy(validID),
              backup.appOverrides.values.compactMap(\.effectID).allSatisfy(validID),
              rules.allSatisfy({ validID($0.key) && $0.value.effectIDs.allSatisfy(validID) }),
              parameters.allSatisfy({ validID($0.key) && $0.value.allSatisfy { validID($0.key) && $0.value.isFinite } })
        else { throw BackupError.invalid }
        return backup
    }
}

/// All user preferences, persisted locally to UserDefaults. 100% offline.
final class Settings: ObservableObject {
    static let shared = Settings()
    private let d: UserDefaults

    @Published var profiles: [MotionProfile] { didSet { save(profiles, "motionProfiles") } }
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
    @Published var performanceMode: PerformanceMode {
        didSet { d.set(performanceMode.rawValue, forKey: "performanceMode") }
    }
    // Existing installations keep their current rate for every event until
    // individually edited. Changing the master speed intentionally resets overrides.
    @Published var speed: Double {
        didSet {
            d.set(speed, forKey: "speed")
            if !eventSpeeds.isEmpty { eventSpeeds = [:] }
        }
    }
    @Published private(set) var eventSpeeds: [WindowEvent: Double] {
        didSet { save(eventSpeeds, "eventSpeeds") }
    }
    @Published var favoriteEffects: Set<String> {
        didSet { save(favoriteEffects, "favoriteEffects") }
    }
    @Published var lightweightEffects: Bool {
        didSet { d.set(lightweightEffects, forKey: "lightweightEffects") }
    }

    static func validSpeeds(_ rates: [WindowEvent: Double]?) -> Bool {
        rates?.values.allSatisfy { $0.isFinite && (0.4...2.5).contains($0) } ?? true
    }
    func speed(for event: WindowEvent) -> Double { eventSpeeds[event] ?? speed }
    func setSpeed(_ value: Double, for event: WindowEvent) {
        guard value.isFinite else { return }
        let requested = min(max(value, 0.4), 2.5)
        guard speed(for: event) != requested else { return }
        eventSpeeds[event] = requested == speed ? nil : requested
    }
    func applyRates(_ base: Double, overrides: [WindowEvent: Double]?) {
        guard base.isFinite, Self.validSpeeds(overrides) else { return }
        speed = min(max(base, 0.4), 2.5)
        if let overrides, !overrides.isEmpty { eventSpeeds = overrides }
    }
    @Published var usePresetSpeed: Bool { didSet { d.set(usePresetSpeed, forKey: "usePresetSpeed") } }
    /// Briefly hold eligible close and quit actions for capture. Always pass ⌘M through.
    @Published var preciseCapture: Bool { didSet { d.set(preciseCapture, forKey: "preciseCapture") } }
    /// Additional apps that receive plain ⌘W immediately, independent of their effect assignments.
    @Published var passThroughApps: Set<String> { didSet { save(passThroughApps, "passThroughApps") } }
    @Published var effectParameters: EffectParameters.Preferences {
        didSet { save(effectParameters, "effectParameters") }
    }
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
    /// Global shortcut (⌃⌥⌘F) to toggle effects on/off from any app.
    @Published var globalShortcutEnabled: Bool { didSet { d.set(globalShortcutEnabled, forKey: "globalShortcutEnabled") } }
    /// Show frosted HUD pill when toggling via global shortcut or quick pause.
    @Published var showHUD: Bool { didSet { d.set(showHUD, forKey: "showHUD") } }
    /// Keep the old key intact for rollback until the first explicit rule edit or import.
    @Published var appOverrides: [String: AppRule] {
        didSet {
            save(appOverrides, "appRules")
            save(appOverrides.compactMapValues(\.legacyExit), "appOverrides")
        }
    }
    /// Temporary pause end time (nil = not temporarily paused).
    @Published var pausedUntil: Date? = nil
    @Published var playCount: Int { didSet { d.set(playCount, forKey: "playCount") } }

    init(defaults: UserDefaults = .standard) {
        d = defaults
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
        let existingProfiles = Settings.load([MotionProfile].self, "motionProfiles", d) ?? []
        profiles = MotionProfile.valid(existingProfiles) ? existingProfiles : []
        enabled = d.bool(forKey: "enabled")
        language = AppLanguage(rawValue: d.string(forKey: "language") ?? "") ?? .system
        appearance = AppAppearance(rawValue: d.string(forKey: "appearance") ?? "") ?? .system
        performanceMode = PerformanceMode(rawValue: d.string(forKey: "performanceMode") ?? "") ?? .balanced
        let baseRate = d.double(forKey: "speed")
        speed = baseRate.isFinite ? min(max(baseRate, 0.4), 2.5) : 1
        let rates = Settings.load([WindowEvent: Double].self, "eventSpeeds", d) ?? [:]
        eventSpeeds = Settings.validSpeeds(rates) ? rates : [:]
        favoriteEffects = Settings.load(Set<String>.self, "favoriteEffects", d) ?? []
        lightweightEffects = d.bool(forKey: "lightweightEffects")
        usePresetSpeed = d.bool(forKey: "usePresetSpeed")
        preciseCapture = d.bool(forKey: "preciseCapture")
        passThroughApps = Settings.load(Set<String>.self, "passThroughApps", d) ?? []
        effectParameters = Settings.load(EffectParameters.Preferences.self, "effectParameters", d) ?? [:]
        refreshFocused = d.bool(forKey: "refreshFocused")
        minWindowSize = d.double(forKey: "minWindowSize")
        respectReduceMotion = d.bool(forKey: "respectReduceMotion")
        skipFullscreen = d.bool(forKey: "skipFullscreen")
        pauseInLowPowerMode = d.bool(forKey: "pauseInLowPowerMode")
        windowShadow = d.bool(forKey: "windowShadow")
        globalShortcutEnabled = d.bool(forKey: "globalShortcutEnabled")
        showHUD = d.bool(forKey: "showHUD")
        appOverrides = Settings.load([String: AppRule].self, "appRules", d)
            ?? Settings.load([String: Assignment].self, "appOverrides", d)?.mapValues(AppRule.legacy) ?? [:]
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

    func exportJSON() -> Data? { try? backupData() }

    /// The updater and the export panel use exactly the same restorable snapshot.
    func backupData() throws -> Data {
        let backup = SettingsBackup(
            profiles: profiles,
            performanceMode: performanceMode,
            speed: speed,
            eventSpeeds: eventSpeeds,
            favoriteEffects: favoriteEffects,
            lightweightEffects: lightweightEffects,
            usePresetSpeed: usePresetSpeed,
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
            appOverrides: appOverrides.compactMapValues(\.legacyExit),
            appRules: appOverrides,
            passThroughApps: passThroughApps,
            effectParameters: effectParameters
        )
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try enc.encode(backup)
        _ = try SettingsBackup.validated(data)
        return data
    }

    func importJSON(_ data: Data) throws {
        let b = try SettingsBackup.validated(data)
        if let profiles = b.profiles { self.profiles = profiles }
        performanceMode = b.performanceMode ?? .balanced
        applyRates(b.speed, overrides: b.eventSpeeds)
        if let favorites = b.favoriteEffects { favoriteEffects = favorites }
        if let lightweight = b.lightweightEffects { lightweightEffects = lightweight }
        usePresetSpeed = b.usePresetSpeed ?? false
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
        var seen = Set<String>()
        excludedApps = b.excludedApps.filter { seen.insert($0).inserted }
        appOverrides = b.appRules ?? b.appOverrides.mapValues(AppRule.legacy)
        passThroughApps = b.passThroughApps ?? []
        effectParameters = b.effectParameters ?? [:]
    }

    private func save<V: Encodable>(_ value: V, _ key: String) {
        if let data = try? JSONEncoder().encode(value) { d.set(data, forKey: key) }
    }

    private static func load<V: Decodable>(_ type: V.Type, _ key: String, _ d: UserDefaults) -> V? {
        guard let data = d.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(V.self, from: data)
    }
}
