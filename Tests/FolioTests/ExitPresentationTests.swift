import AppKit
import Testing
@testable import Folio

struct ExitPresentationTests {
    private let window = WindowInfo(windowID: 1, pid: 123, frame: CGRect(x: 0, y: 0, width: 1000, height: 720),
                                    title: "", bundleID: "app.test", appName: "Test")

    private var particles: CapturePolicy {
        CapturePolicy(active: true, precise: true, assignments: [.close: .effect("confetti"), .quit: .random],
                      readyIDs: [.close: ["confetti", "fold", "burn"], .quit: ["petal-breeze"]],
                      randomEvents: [.quit], imageIDs: [.close: ["fold", "burn"]], imageShuffle: [],
                      stageOnly: ["burn"])
    }

    @Test func particlesTrackRealClosesWithoutCollectionOrHoldingInput() {
        var policy = particles
        for granted in [true, false] {
            policy.captureAllowed = granted
            #expect(policy.needsTap && policy.needsTracking)
            #expect(!policy.needsCollection && !policy.needsExitCapture)
            #expect(!policy.needsSnapshot(window))
            #expect(policy.action(.closeWindow, for: window) == .watch)
            #expect(policy.action(.quitApp, for: window) == .watch)
        }
        policy.passThroughApps.insert("app.test")
        #expect(policy.action(.closeWindow, for: window) == .pass)
        #expect(policy.action(.closeWindow, for: window, explicitWindow: true) == .watch)
        policy.active = false
        #expect(!policy.needsTracking && !policy.needsTap)
    }

    @Test func onlyActivePhotoAssignmentsNeedBackgroundFrames() {
        var policy = particles
        policy.overrides["app.test"] = AppRule(close: .effect("burn"))
        #expect(policy.needsCollection && policy.needsExitCapture)
        #expect(!policy.needsSnapshot(window))
        #expect(policy.action(.closeWindow, for: window) == .hold)
        policy.overrides["app.test"] = AppRule(close: .effect("fold"))
        #expect(policy.needsSnapshot(window))
        policy.captureAllowed = false
        #expect(!policy.needsSnapshot(window))
        #expect(policy.action(.closeWindow, for: window) == .watch)
        policy.excluded.insert("app.test")
        #expect(!policy.needsCollection)
        #expect(policy.action(.closeWindow, for: window) == .pass)
        policy.excluded = []
        policy.overrides = [:]
        policy.captureAllowed = true
        policy.imageShuffle = [.quit]
        #expect(policy.needsSnapshot(window))
        policy.stageOnlyShuffle = [.quit]
        #expect(!policy.needsSnapshot(window))
        #expect(policy.action(.quitApp, for: window) == .hold)
        policy.assignments[.open] = .effect("sweep")
        policy.readyIDs[.open] = ["sweep"]
        policy.imageIDs?[.open] = ["sweep"]
        policy.imageShuffle = []
        #expect(policy.needsCollection && !policy.needsExitCapture)
    }

    @Test func builtInOnlyAndStagingRestrictions() {
        for id in ["confetti", "petal-breeze"] {
            #expect(ExitStyle(id: id, builtIn: true) == .particles)
            #expect(ExitStyle(id: id, builtIn: false) == .surface)
            #expect(!ExitStyle.particles.requiresCapture(.close, precise: true, lightweight: false))
        }
        for id in ["dust", "burn", "ripple-vanish"] {
            let style = ExitStyle(id: id, builtIn: true)
            #expect(style == .hybrid)
            #expect(ExitStyle(id: id, builtIn: false) == .surface)
            #expect(!style.requiresCapture(.minimize, precise: true, lightweight: false))
            #expect(!style.requiresCapture(.close, precise: false, lightweight: false))
            #expect(style.requiresCapture(.quit, precise: true, lightweight: false))
        }
        for style in [ExitStyle.surface, .hybrid, .particles] {
            #expect(!style.requiresCapture(.close, precise: true, lightweight: true))
        }
    }

    @Test func noOpaqueRestartsAfterMissedHandoff() {
        func reason(_ style: ExitStyle = .surface, forced: Bool = false, access: Bool = true,
                    age: Double? = 0.1, elapsed: Double = 0.005) -> ExitStyle.Reason? {
            style.fallback(forced: forced, permitted: access, snapshotAge: age, elapsed: elapsed)
        }
        #expect(reason(.particles, age: nil) == .particles)
        #expect(reason(.hybrid) == .unstaged)
        #expect(reason(forced: true) == .forced)
        #expect(reason(access: false) == .noAccess)
        #expect(reason(age: nil) == .unavailable)
        #expect(reason(age: .nan) == .stale)
        #expect(reason(age: 1) == .stale)
        #expect(reason(elapsed: 0.045) == .late)
        #expect(reason(elapsed: 0.044) == nil)
    }

    @Test func oneShotVerificationTracksDisplayButIsBounded() {
        #expect(WindowTracker.firstVerificationMS(fps: 0) == 16)
        #expect(WindowTracker.firstVerificationMS(fps: 60) == 16)
        #expect(WindowTracker.firstVerificationMS(fps: 120) == 8)
        #expect(WindowTracker.firstVerificationMS(fps: 240) == 8)
    }

    @Test func disabledSessionRejectsEvenQueuedCapture() async {
        let service = SnapshotService(permitted: true) { _, _ in
            Issue.record("Unexpected screenshot request")
            return nil
        }
        let old = service.session
        service.setCollectionEnabled(false)
        let suspended = service.session
        for id: CGWindowID in 1...20 {
            let result = await service.capture(id, intent: true)
            #expect(result == nil)
        }
        service.setCollectionEnabled(true)
        let earlier = await service.capture(51, intent: false, session: old)
        let paused = await service.capture(52, intent: false, session: suspended)
        #expect(earlier == nil && paused == nil)
        #expect(service.cacheStats.count == 0)
    }
}

@MainActor
struct EventRateTests {
    private func isolated(_ body: (Settings, UserDefaults) throws -> Void) throws {
        let name = "FolioTests.\(UUID().uuidString)"
        let d = try #require(UserDefaults(suiteName: name))
        defer { d.removePersistentDomain(forName: name) }
        d.set(2.0, forKey: "speed")
        try body(Settings(defaults: d), d)
    }

    @Test func inheritsThenOverridesOnlyOneEvent() throws {
        try isolated { s, d in
            for event in WindowEvent.allCases { #expect(s.speed(for: event) == 2) }
            s.setSpeed(0.1, for: .close)
            s.setSpeed(.nan, for: .close)
            s.setSpeed(6, for: .minimize)
            #expect(s.speed(for: .close) == 0.4)
            #expect(s.speed(for: .minimize) == 2.5)
            #expect(s.speed(for: .quit) == 2)
            #expect(Settings(defaults: d).eventSpeeds == s.eventSpeeds)
            s.setSpeed(2, for: .minimize)
            #expect(s.eventSpeeds == [.close: 0.4])
            let values = MotionValues(s)
            s.speed = 1.2
            #expect(s.eventSpeeds.isEmpty)
            values.apply(to: s, parts: [.rules])
            #expect(s.speed(for: .close) == 1.2)
            values.apply(to: s, parts: [.speed])
            #expect(s.speed(for: .close) == 0.4 && s.speed == 2)
            var malformed = values
            malformed.speed = nil
            #expect(!malformed.valid)
        }
    }

    @Test func backupsAndSelectiveSharingPreserveLocalChoices() throws {
        try isolated { s, _ in
            s.setSpeed(1.25, for: .open)
            s.favoriteEffects = ["confetti", "paper"]
            s.lightweightEffects = true
            let data = try s.backupData()
            let share = SharedMotionDocument(sender: UUID(), settings: s, parts: [.speed])
            s.speed = 1
            s.favoriteEffects = []
            s.lightweightEffects = false
            share.apply(to: s, parts: [.speed])
            #expect(s.speed(for: .open) == 1.25 && s.speed(for: .close) == 2)
            #expect(s.favoriteEffects.isEmpty && !s.lightweightEffects)
            try s.importJSON(data)
            #expect(s.favoriteEffects == ["confetti", "paper"] && s.lightweightEffects)
            var json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
            json["eventSpeeds"] = [0, 9]
            let bad = try JSONSerialization.data(withJSONObject: json)
            #expect(throws: SettingsBackup.BackupError.invalid) { try s.importJSON(bad) }
            #expect(s.speed(for: .open) == 1.25)
            json["version"] = 4
            for key in ["eventSpeeds", "lightweightEffects", "favoriteEffects"] { json[key] = nil }
            try s.importJSON(JSONSerialization.data(withJSONObject: json))
            #expect(s.eventSpeeds.isEmpty && s.speed == 2)
            #expect(s.lightweightEffects && s.favoriteEffects.count == 2)
        }
    }
}
