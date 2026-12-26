import AppKit
import Combine

/// Machine-local performance overrides are deliberately excluded from motion
/// profiles and sync. A pause is still enforced separately by the engine.
final class PerformanceModes: ObservableObject {
    static let shared = PerformanceModes()
    private let defaults: UserDefaults
    private static let key = "performancePerApplication"
    private var token: AnyCancellable?
    @Published private(set) var rules: [String: PerformanceMode]
    @Published private(set) var current: PerformanceMode?
    private var front: String?
    var effective: PerformanceMode {
        Self.resolve(manual: Settings.shared.performanceMode, app: current, scene: SceneController.shared.current)
    }
    static func resolve(manual: PerformanceMode, app: PerformanceMode?, scene: SceneState) -> PerformanceMode {
        if scene.active.contains(.battery) { return .economy }
        return app ?? scene.performanceMode ?? manual
    }
    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        rules = (defaults.dictionary(forKey: Self.key) as? [String: String] ?? [:]).compactMapValues(PerformanceMode.init(rawValue:))
    }
    func start() {
        guard token == nil else { return }
        let ws = NSWorkspace.shared
        token = ws.notificationCenter.publisher(for: NSWorkspace.didActivateApplicationNotification)
            .receive(on: DispatchQueue.main).sink { [weak self] _ in
                self?.activate(ws.frontmostApplication?.bundleIdentifier)
            }
        activate(ws.frontmostApplication?.bundleIdentifier)
    }
    func set(_ mode: PerformanceMode?, for id: String) {
        guard !id.isEmpty, id.utf8.count <= 255, !id.contains("/"), rules[id] != mode else { return }
        rules[id] = mode
        defaults.set(rules.mapValues(\.rawValue), forKey: Self.key)
        activate(front)
    }
    func activate(_ id: String?) {
        front = id
        let next = id.flatMap { rules[$0] }
        guard next != current else { return }
        current = next
        NotificationCenter.default.post(name: .folioSceneDidChange, object: self)
    }
}
