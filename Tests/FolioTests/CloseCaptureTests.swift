import CoreGraphics
import Foundation
import Testing
@testable import Folio

struct CloseCaptureTests {
    let window = WindowInfo(windowID: 42, pid: 51, frame: CGRect(x: 70, y: 52, width: 900, height: 640),
                            title: "", bundleID: "test.close", appName: "test")
    let policy = CapturePolicy(active: true, precise: true, assignments: [.close: .effect("sticker-peel")],
                               readyIDs: [.close: ["sticker-peel", "burn", "confetti"]],
                               randomEvents: [.close], imageIDs: [.close: ["sticker-peel", "burn"]],
                               imageShuffle: [.close], stageOnly: ["burn"], predictiveRefresh: true)

    @Test func idleAndStableWindowsRetainPresentationButNotAcrossChanges() {
        let idle = CloseCapture.ageLimit(stable: false, compared: false, unchanged: true)
        let stable = CloseCapture.ageLimit(stable: true, compared: true, unchanged: true)
        let changed = CloseCapture.ageLimit(stable: false, compared: true, unchanged: true)
        let edits = CloseCapture.ageLimit(stable: true, compared: true, unchanged: false)
        #expect(idle == 4 && stable == 5.5)
        #expect(changed == 1 && edits == 1)
        func decision(_ age: Double, _ limit: Double, delay: Double = 0.01,
                      style: ExitStyle = .surface) -> ExitStyle.Reason? {
            style.fallback(forced: false, permitted: true, snapshotAge: age, elapsed: delay, ageLimit: limit)
        }
        #expect(decision(3.99, idle) == nil)
        #expect(decision(4, idle) == .stale)
        #expect(decision(5.49, stable) == nil)
        #expect(decision(5.5, stable) == .stale)
        #expect(decision(5.5, 1000) == .stale)
        #expect(decision(1.01, edits) == .stale)
        #expect(decision(1.01, changed) == .stale)
        #expect(decision(2, stable, delay: 0.045) == .late)
        #expect(decision(2, stable, style: .hybrid) == .stale)
        #expect(decision(0.1, stable, style: .hybrid) == .unstaged)
        #expect(decision(0.1, stable, style: .particles) == .particles)
        #expect(decision(.nan, stable) == .stale)
        #expect(decision(0.2, stable, delay: -.infinity) == .late)
    }

    @Test func closePressIsNotAnEditButPriorClicksAndScrollingAre() {
        var state = CloseInput()
        state.noteInput(at: 10)
        state.noteInput(at: 13)
        state.mark(.button, for: window, at: 13)
        let trigger = state.trigger(for: window, at: 13.1)
        #expect(trigger == .button)
        #expect(state.unchanged(since: 2, trigger: trigger, now: 13.1) { $0 == .leftMouseDown ? 0.1 : 10 })
        #expect(!state.unchanged(since: 4, trigger: trigger, now: 13.1) { _ in 10 })
        #expect(!state.unchanged(since: 2, trigger: trigger, now: 13.1) { $0 == .scrollWheel ? 0.3 : 10 })
        #expect(!state.unchanged(since: 2, trigger: trigger, now: 13.1) { $0 == .keyDown ? 0.4 : 10 })
        #expect(state.trigger(for: window, at: 13.7) == nil)
        let other = WindowInfo(windowID: 42, pid: 52, frame: window.frame, title: "", bundleID: nil, appName: "")
        #expect(state.trigger(for: other, at: 13.1) == nil)
        state.noteInput(at: 13.2)
        #expect(state.trigger(for: window, at: 13.25) == nil)
        #expect(!state.unchanged(since: 1.1, trigger: .shortcut, now: 13.25) { _ in 10 })
    }

    @Test func speculativeWorkRequiresVisibleOptedInSurface() {
        var r = policy
        #expect(r.needsApproach && r.anticipatesClose(window))
        r.predictiveRefresh = false
        #expect(!r.needsApproach && !r.anticipatesClose(window))
        #expect(r.action(.closeWindow, for: window) == .hold)
        r = policy
        r.captureAllowed = false
        #expect(!r.needsApproach && !r.anticipatesClose(window))
        r = policy
        r.reduceCaptures = true
        #expect(!r.needsApproach && !r.anticipatesClose(window))
        r = policy
        r.precise = false
        #expect(!r.needsApproach && !r.anticipatesClose(window))
        r = policy
        r.excluded = ["test.close"]
        #expect(!r.anticipatesClose(window))
        r = policy
        for effect in ["confetti", "burn"] {
            r.assignments[.close] = .effect(effect)
            #expect(!r.needsApproach && !r.anticipatesClose(window))
        }
        r.assignments[.close] = .random
        r.stageOnlyShuffle = [.close]
        #expect(!r.needsApproach && !r.anticipatesClose(window))
        r.overrides["test.close"] = AppRule(close: .effect("sticker-peel"))
        #expect(r.needsApproach && r.anticipatesClose(window))
        r.excluded = ["test.close"]
        #expect(!r.needsApproach && !r.anticipatesClose(window))
    }

    @Test func onlyTheCloseCornerPrefetchesOnPress() {
        #expect(CloseCapture.closeCorner(CGPoint(x: 88, y: 71), window: window))
        #expect(!CloseCapture.closeCorner(CGPoint(x: 63, y: 71), window: window))
        #expect(!CloseCapture.closeCorner(CGPoint(x: 200, y: 71), window: window))
        #expect(!CloseCapture.closeCorner(CGPoint(x: 88, y: 300), window: window))
    }

    @Test func editingRefreshIsBoundedAndStopsWhenIdle() {
        var input = CloseInput()
        var probes = 0
        for index in 0..<1000 {
            let time = Double(index) * 0.01
            input.noteInput(at: time)
            if input.reserveProbe(at: time, interval: 2) { probes += 1 }
        }
        #expect(probes == 5)
        #expect(!input.quietForProbe(at: 10))
        #expect(input.quietForProbe(at: 10.3))
        #expect(!input.quietForProbe(at: 12))
        func needs(_ age: Double?, last: Double = 0.4, stable: Bool = false) -> Bool {
            CloseCapture.refreshNeeded(age: age, lastInput: last, stable: stable, timing: .balanced, afterBurst: true)
        }
        #expect(!needs(0.2))
        #expect(needs(2))
        #expect(!needs(2, stable: true))
        #expect(!needs(2, last: 3))
        #expect(!needs(nil, last: 6))
        #expect(!needs(nil, last: .nan))
        #expect(needs(nil))
    }
}
