import Foundation

enum SharedPart: String, CaseIterable, Identifiable, Codable {
    case assignments, speed, shuffle, parameters, rules, profiles, shaders
    var id: String { rawValue }
    var title: String {
        switch self {
        case .assignments: T("Effects", "动效分配")
        case .speed: T("Speed", "播放速度")
        case .shuffle: T("Shuffle pool", "随机池")
        case .parameters: T("Parameters", "特效参数")
        case .rules: T("App rules", "应用规则")
        case .profiles: T("Saved profiles", "完整方案")
        case .shaders: T("Custom files", "自定义文件")
        }
    }
    static let basic: Set<Self> = [.assignments, .speed, .shuffle, .parameters]
    static let motion = basic.union([.rules])
}

/// Whitelist portable fields. Local performance, scenes, credentials, display
/// settings, update paths and permissions are never part of this format.
struct MotionValues: Codable, Equatable {
    var assignments: [WindowEvent: Assignment]?
    var speed: Double?
    var eventSpeeds: [WindowEvent: Double]?
    var shuffle: Set<String>?
    var parameters: EffectParameters.Preferences?
    struct Rules: Codable, Equatable {
        let overrides: [String: AppRule]
        let excluded: [String]
        let passThrough: Set<String>
    }
    var rules: Rules?

    init(_ settings: Settings, parts: Set<SharedPart> = SharedPart.motion) {
        if parts.contains(.assignments) { assignments = settings.assignments }
        if parts.contains(.speed) {
            speed = settings.speed
            eventSpeeds = settings.eventSpeeds.isEmpty ? nil : settings.eventSpeeds
        }
        if parts.contains(.shuffle) { shuffle = settings.shuffleExcluded }
        if parts.contains(.parameters) { parameters = settings.effectParameters }
        if parts.contains(.rules) {
            rules = Rules(overrides: settings.appOverrides, excluded: settings.excludedApps, passThrough: settings.passThroughApps)
        }
    }

    var included: Set<SharedPart> {
        var parts = Set<SharedPart>()
        if assignments != nil { parts.insert(.assignments) }
        if speed != nil { parts.insert(.speed) }
        if shuffle != nil { parts.insert(.shuffle) }
        if parameters != nil { parts.insert(.parameters) }
        if rules != nil { parts.insert(.rules) }
        return parts
    }

    var valid: Bool {
        func validID(_ key: String) -> Bool {
            !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && key.utf8.count <= 512 &&
                !key.contains("/") && !key.contains("\0")
        }
        guard Settings.validSpeeds(eventSpeeds), eventSpeeds == nil || speed != nil else { return false }
        if let speed, !speed.isFinite || !(0.4...2.5).contains(speed) { return false }
        if let assignments, assignments.isEmpty || !assignments.values.compactMap(\.effectID).allSatisfy(validID) { return false }
        if let shuffle, !shuffle.allSatisfy(validID) { return false }
        if let parameters, !parameters.allSatisfy({ validID($0.key) && $0.value.allSatisfy { validID($0.key) && $0.value.isFinite } }) { return false }
        if let rules {
            guard rules.overrides.allSatisfy({ validID($0.key) && $0.value.effectIDs.allSatisfy(validID) }),
                  rules.excluded.allSatisfy(validID), rules.passThrough.allSatisfy(validID) else { return false }
        }
        return true
    }

    func apply(to settings: Settings, parts: Set<SharedPart> = SharedPart.motion) {
        guard valid else { return }
        if parts.contains(.speed), let speed { settings.applyRates(speed, overrides: eventSpeeds) }
        if parts.contains(.shuffle), let shuffle { settings.shuffleExcluded = shuffle }
        if parts.contains(.parameters), let parameters { settings.effectParameters = parameters }
        if parts.contains(.rules), let rules {
            settings.appOverrides = rules.overrides
            settings.excludedApps = rules.excluded
            settings.passThroughApps = rules.passThrough
        }
        if parts.contains(.assignments), let assignments { settings.assignments = assignments }
    }
}

struct MotionProfile: Identifiable, Codable, Equatable {
    let id: UUID
    var name: String
    var values: MotionValues
    init(name: String, settings: Settings, id: UUID = UUID()) {
        self.id = id
        self.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        self.values = MotionValues(settings)
    }
    static func valid(_ items: [Self]) -> Bool {
        items.count <= 50 && Set(items.map(\.id)).count == items.count &&
        Set(items.map { $0.name.lowercased() }).count == items.count && items.allSatisfy {
            (1...40).contains($0.name.count) && !$0.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
                !$0.name.contains(where: { $0.isNewline }) && $0.values.valid && $0.values.included == SharedPart.motion
        }
    }
    var summary: String {
        let speed = (values.eventSpeeds ?? [:]).isEmpty ? String(format: "%.1f×", values.speed ?? 1)
            : T("Per-event speeds", "独立倍速")
        let orders = [WindowEvent.open, .close, .quit, .minimize].map { event -> String in
            switch values.assignments?[event] ?? .off {
            case .effect(let id): return EffectLibrary.shared.effect(id: id)?.meta.displayName ?? id
            case .random: return T("Shuffle", "随机")
            case .off: return T("Off", "关")
            }
        }
        return ([speed] + orders).joined(separator: " · ")
    }
}
