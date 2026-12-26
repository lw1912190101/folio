import AppKit

/// A value snapshot built on the main thread. Event taps must never query AppKit,
/// traverse an accessibility tree, or read mutable Settings/Effect objects.
struct CapturePolicy {
    var active = false
    var precise = false
    var reduceCaptures = false
    var assignments: [WindowEvent: Assignment] = [:]
    var overrides: [String: AppRule] = [:]
    var excluded: Set<String> = []
    var passThroughApps: Set<String> = []
    var minSide: CGFloat = 0
    var fullscreenBounds: [CGRect] = []
    var readyIDs: [WindowEvent: Set<String>] = [:]
    var randomEvents: Set<WindowEvent> = []

    /// Tracking a close and photographing it are independent. Empty sets
    /// mean no image work, nil preserves conservative behavior during setup.
    var imageIDs: [WindowEvent: Set<String>]?
    var imageShuffle: Set<WindowEvent>?
    // A hybrid can use an image only during an input-time handoff. Do not
    // keep sampling it on focus or idle, even when precise mode is enabled.
    var stageOnly: Set<String> = []
    var stageOnlyShuffle: Set<WindowEvent> = []
    var captureAllowed = true
    var predictiveRefresh = false

    static let exitEvents: [WindowEvent] = [.close, .quit, .minimize]

    // AXTabs is optional. These apps commonly manage tabs in custom controls.
    private static let tabbedApps: Set<String> = [
        "com.apple.safari", "com.apple.safaritechnologypreview", "com.google.chrome",
        "com.google.chrome.canary", "company.thebrowser.browser", "org.mozilla.firefox",
        "com.microsoft.edgemac", "com.brave.browser", "com.vivaldi.vivaldi",
        "com.operasoftware.opera", "com.kagi.kagimacos", "app.zen-browser.zen",
        "org.chromium.chromium", "com.microsoft.vscode", "com.microsoft.vscodeinsiders",
        "com.todesktop.230313mzl4w4u92", "com.apple.dt.xcode", "com.apple.finder",
        "com.apple.terminal", "com.googlecode.iterm2", "com.apple.preview", "md.obsidian",
        "com.mitchellh.ghostty", "dev.zed.zed", "com.exafunction.windsurf"
    ]

    static func knownTabbedApp(_ bundleID: String?) -> Bool {
        tabbedApps.contains(bundleID?.lowercased() ?? "")
    }

    static func assignment(for event: WindowEvent, bundleID: String?,
                           defaults: [WindowEvent: Assignment], overrides: [String: AppRule]) -> Assignment {
        if let bundleID, let value = overrides[bundleID]?[event] { return value }
        return defaults[event] ?? .off
    }

    private func available(_ event: WindowEvent, _ bundleID: String?) -> Bool {
        switch Self.assignment(for: event, bundleID: bundleID, defaults: assignments, overrides: overrides) {
        case .off: return false
        case .random: return randomEvents.contains(event)
        case .effect(let id): return readyIDs[event]?.contains(id) == true
        }
    }

    private func enabledAnywhere(_ event: WindowEvent) -> Bool {
        available(event, nil) || overrides.keys.contains { !excluded.contains($0) && available(event, $0) }
    }

    var needsTracking: Bool { active && WindowEvent.allCases.contains(where: enabledAnywhere) }
    private func imageRequested(_ event: WindowEvent, _ bundleID: String?) -> Bool {
        guard available(event, bundleID) else { return false }
        switch Self.assignment(for: event, bundleID: bundleID, defaults: assignments, overrides: overrides) {
        case .off: return false
        case .effect(let id): return imageIDs == nil || imageIDs?[event]?.contains(id) == true
        case .random: return imageShuffle?.contains(event) ?? true
        }
    }

    private func needsImageAnywhere(_ event: WindowEvent) -> Bool {
        imageRequested(event, nil) || overrides.keys.contains { !excluded.contains($0) && imageRequested(event, $0) }
    }

    var needsExitCapture: Bool { active && Self.exitEvents.contains(where: needsImageAnywhere) }
    var needsCollection: Bool { active && WindowEvent.allCases.contains(where: needsImageAnywhere) }
    var needsTap: Bool { active && precise && Self.exitEvents.contains(where: enabledAnywhere) }

    func allows(_ event: WindowEvent, for window: WindowInfo) -> Bool {
        guard active, !excluded.contains(window.bundleID ?? ""),
              window.frame.width >= minSide, window.frame.height >= minSide * 0.6,
              !fullscreenBounds.contains(where: { window.fills($0) }) else { return false }
        return available(event, window.bundleID)
    }

    func needsImage(_ event: WindowEvent, for window: WindowInfo) -> Bool {
        captureAllowed && allows(event, for: window) && imageRequested(event, window.bundleID)
    }

    private func wantsBackgroundImage(_ event: WindowEvent, bundleID: String?) -> Bool {
        guard imageRequested(event, bundleID) else { return false }
        switch Self.assignment(for: event, bundleID: bundleID, defaults: assignments, overrides: overrides) {
        case .effect(let id): return !stageOnly.contains(id)
        case .random: return !stageOnlyShuffle.contains(event)
        case .off: return false
        }
    }

    func needsSnapshot(_ window: WindowInfo) -> Bool {
        captureAllowed && Self.exitEvents.contains {
            allows($0, for: window) && wantsBackgroundImage($0, bundleID: window.bundleID)
        }
    }

    var needsApproach: Bool {
        guard predictiveRefresh, precise, active, captureAllowed, !reduceCaptures else { return false }
        return wantsBackgroundImage(.close, bundleID: nil) || overrides.keys.contains {
            !excluded.contains($0) && wantsBackgroundImage(.close, bundleID: $0)
        }
    }

    func anticipatesClose(_ window: WindowInfo) -> Bool {
        predictiveRefresh && precise && captureAllowed && !reduceCaptures && allows(.close, for: window) &&
            wantsBackgroundImage(.close, bundleID: window.bundleID)
    }

    enum Action { case pass, watch, hold }

    func action(_ intent: Intent, for window: WindowInfo, explicitWindow: Bool = false) -> Action {
        guard precise, allows(intent.event, for: window) else { return .pass }
        if intent == .minimize { return .watch }
        if intent == .closeWindow, !explicitWindow,
           window.hasMultipleTabs || Self.knownTabbedApp(window.bundleID) || passThroughApps.contains(window.bundleID ?? "") {
            return .pass
        }
        return needsImage(intent.event, for: window) ? .hold : .watch
    }
}

/// Maximum time spent holding an input, in seconds. Never wait for a background quit window.
struct CaptureTiming {
    let close: TimeInterval
    let quit: TimeInterval
    let mouseUp: TimeInterval
    let reuse: TimeInterval
    let polling: TimeInterval
    let focusDelay: TimeInterval
    let refresh: TimeInterval

    static let smooth = Self(close: 0.050, quit: 0.065, mouseUp: 0.024, reuse: 0.090,
                             polling: 0.9, focusDelay: 0.30, refresh: 4)
    static let balanced = Self(close: 0.038, quit: 0.048, mouseUp: 0.016, reuse: 0.140,
                               polling: 1.6, focusDelay: 0.40, refresh: 4)
    static let economy = Self(close: 0.020, quit: 0.025, mouseUp: 0.008, reuse: 0.220,
                              polling: 3, focusDelay: 0.50, refresh: 5)

    /// Periodic refresh is useful while the user is editing. The age limit never
    /// grows during idle periods, and explicit close/quit still requests a fresh image.
    func isRecentInteraction(_ elapsed: TimeInterval) -> Bool {
        elapsed >= 0 && elapsed < 2 * refresh
    }

    func inputTimeout(_ action: InputDeadline.Action) -> TimeInterval {
        InputDeadline.shared.timeout(action, timing: self, schedulingMS: WindowRenderMetrics.shared.schedulingP95MS)
    }

    static var current: Self {
        let budget = PerformanceController.shared.current
        if budget.pressured || budget.adaptiveSaving || budget.mode == .economy { return .economy }
        return budget.mode == .smooth ? .smooth : .balanced
    }
}
