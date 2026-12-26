import AppKit
import Testing
@testable import Folio

struct CapturePolicyTests {
    private let frame = CGRect(x: 0, y: 0, width: 1000, height: 720)
    private func window(_ bundle: String = "app.test") -> WindowInfo {
        WindowInfo(windowID: 1, pid: 123, frame: frame, title: "", bundleID: bundle, appName: "Test")
    }

    private var enabled: CapturePolicy {
        CapturePolicy(active: true, precise: true, assignments: [.close: .effect("fade"), .quit: .random],
                      minSide: 140, readyIDs: [.close: ["fade"], .minimize: ["fade"]], randomEvents: [.quit])
    }

    @Test func tabsNeverHoldPlainClose() {
        for id in ["com.google.Chrome", "com.microsoft.VSCode", "com.apple.Terminal",
                   "com.apple.finder", "com.todesktop.230313mzl4w4u92", "com.apple.dt.Xcode",
                   "com.apple.Preview", "com.googlecode.iterm2", "md.obsidian"] {
            #expect(enabled.action(.closeWindow, for: window(id)) == .pass)
            #expect(enabled.action(.closeWindow, for: window(id), explicitWindow: true) == .hold)
            #expect(enabled.action(.quitApp, for: window(id)) == .hold)
        }
        var w = window()
        #expect(enabled.action(.closeWindow, for: w) == .hold)
        w.hasMultipleTabs = true
        #expect(enabled.action(.closeWindow, for: w) == .pass)
    }

    @Test func perAppRulesCannotEnableOtherApps() {
        var policy = enabled
        policy.assignments = [:]
        policy.overrides = ["app.test": .legacy(.off)]
        #expect(!policy.needsTap)
        policy.overrides["app.other"] = .legacy(.effect("fade"))
        #expect(policy.needsTap)
        #expect(!policy.needsSnapshot(window()))
        #expect(policy.action(.closeWindow, for: window("app.other")) == .hold)
        #expect(policy.action(.minimize, for: window("app.other")) == .watch)
        #expect(policy.action(.minimize, for: window("app.third")) == .pass)
        policy.excluded.insert("app.other")
        #expect(!policy.needsTap)
        policy.assignments = enabled.assignments
        #expect(policy.action(.quitApp, for: window()) == .pass)
        #expect(policy.action(.closeWindow, for: window("app.other")) == .pass)
    }

    @Test func checksEligibilityBeforeCapture() {
        var policy = enabled
        policy.active = false
        #expect(!policy.needsSnapshot(window()))
        policy.active = true
        policy.fullscreenBounds = [frame]
        #expect(!policy.needsSnapshot(window()))
        policy.fullscreenBounds = []
        var small = window()
        small.frame.size.height = 80
        #expect(!policy.needsSnapshot(small))
        policy.readyIDs = [:]
        #expect(policy.action(.closeWindow, for: window()) == .pass)
        policy.randomEvents.insert(.close)
        #expect(policy.action(.closeWindow, for: window()) == .pass) // Missing fixed effect never becomes random.
        policy.assignments[.close] = .random
        #expect(policy.action(.closeWindow, for: window()) == .hold)
        policy.precise = false
        #expect(!policy.needsTap)
        #expect(policy.action(.quitApp, for: window()) == .pass)
        #expect(policy.needsSnapshot(window()))
    }

    @Test func customExceptionOnlyAffectsPlainCommandW() {
        var policy = enabled
        policy.passThroughApps.insert("app.test")
        #expect(policy.action(.closeWindow, for: window()) == .pass)
        #expect(policy.action(.closeWindow, for: window(), explicitWindow: true) == .hold)
        #expect(policy.action(.quitApp, for: window()) == .hold)
        #expect(policy.action(.closeWindow, for: window("app.other")) == .hold)
    }

    @Test func lateMinimizeDoesNotReplayAfterNativeAnimation() {
        #expect(!ExitEngine.isLateMinimize(after: 0.04))
        #expect(ExitEngine.isLateMinimize(after: 0.30))
        #expect(ExitEngine.isLateMinimize(after: 0.55))
        #expect(!ExitEngine.isLateMinimize(after: 2.0))
    }

    @Test func focusChangeOnlyCancelsTheOriginalLiveStage() {
        let a = UUID(), b = UUID(), c = UUID()
        let pending: [CGWindowID: UUID] = [1: a, 2: b, 3: c]
        // A vanished before focus changed. B stayed visible (save dialog).
        // C was reused for a new request before the CG check finished.
        let cancel = WindowTracker.liveStages(pending, current: [1: a, 2: b, 3: UUID()],
                                             visible: [2: frame, 3: frame])
        #expect(cancel == [2: b])
        #expect(WindowTracker.liveStages(pending, current: [:], visible: [1: frame]).isEmpty)
    }
}
