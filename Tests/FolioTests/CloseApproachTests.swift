import CoreGraphics
import Foundation
import Testing
@testable import Folio

struct CloseApproachTests {
    private func window(_ id: CGWindowID, pid: pid_t = 42, x: CGFloat = -900) -> WindowInfo {
        WindowInfo(windowID: id, pid: pid, frame: CGRect(x: x, y: 100, width: 640, height: 400),
                   title: "", bundleID: nil, appName: "")
    }

    @Test func motionIsOptInAndNeverSubscribesToDrags() {
        func bit(_ type: CGEventType) -> CGEventMask { CGEventMask(1) << CGEventMask(type.rawValue) }
        let original: [CGEventType] = [.keyDown, .keyUp, .flagsChanged, .leftMouseDown,
                                       .leftMouseUp, .rightMouseDown, .otherMouseDown]
        let base = original.reduce(CGEventMask(0)) { $0 | bit($1) }
        #expect(EventInterceptor.eventMask(motion: false) == base)
        #expect(EventInterceptor.eventMask(motion: true) == (base | bit(.mouseMoved)))
        let interceptor = EventInterceptor()
        interceptor.setApproachEnabled(true)
        interceptor.setApproachEnabled(false)
        #expect(!interceptor.isRunning)
    }

    @Test func eventWindowAnnotationIsOptional() throws {
        // Construct an event in memory. Never install a tap or post it.
        let event = try #require(CGEvent(mouseEventSource: nil, mouseType: .leftMouseDown,
                                         mouseCursorPosition: .zero, mouseButton: .left))
        event.setIntegerValueField(.mouseEventWindowUnderMousePointer, value: 0)
        #expect(EventInterceptor.pointerWindow(event) == nil)
        event.setIntegerValueField(.mouseEventWindowUnderMousePointer, value: 91)
        #expect(EventInterceptor.pointerWindow(event) == 91)
    }

    @Test func highRateMotionSamplesOnlyWhileMovingAndHintsOncePerVisit() {
        let target = window(3)
        var state = CloseApproach()
        var samples = 0, hints = 0
        for tick in 0..<10_000 {
            let time = Double(tick) / 1_000
            guard state.shouldSample(at: time) else { continue }
            samples += 1
            if state.entered(target, at: time) { hints += 1 }
        }
        #expect((320...334).contains(samples))
        #expect(hints == 1)
    }

    @Test func reentryDebouncesByOwnerAndLimitsWindowSwitches() {
        var state = CloseApproach()
        let a = window(1), b = window(2)
        let signals = [state.entered(a, at: 0), state.entered(nil, at: 0.03),
                       state.entered(b, at: 0.08), state.entered(b, at: 0.21),
                       state.entered(a, at: 0.50), state.entered(nil, at: 0.80),
                       state.entered(a, at: 1.01), state.entered(window(1, pid: 52), at: 1.27)]
        #expect(signals == [true, false, false, true, false, false, true, true])
    }

    @Test func preheatRequiresVisibleCornerAndMatchingOwner() {
        let front = window(1, x: -1100), back = window(2)
        let point = CGPoint(x: -884, y: 119)
        let windows = [front.windowID: front, back.windowID: back]
        let stack: [WindowTracker.StackEntry] = [(1, front.frame, front.pid), (2, back.frame, back.pid)]
        func hint(_ entries: [WindowTracker.StackEntry], id: CGWindowID? = nil,
                  minimized: Set<CGWindowID> = []) -> CGWindowID? {
            WindowTracker.closeApproachCandidate(at: point, windowID: id, stack: entries,
                windows: windows, minimized: minimized)?.windowID
        }
        #expect(hint(stack) == nil)
        #expect(hint(stack, id: 2) == nil)
        #expect(hint([]) == nil)
        #expect(hint([stack[1]]) == 2)
        #expect(hint([stack[1]], id: 1) == nil)
        #expect(hint([stack[1]], minimized: [2]) == nil)
        #expect(hint([(2, back.frame, 52)]) == nil)
        #expect(hint([(2, back.frame.offsetBy(dx: 5, dy: 0), back.pid)]) == nil)
    }

    @Test func customHeaderClickUsesWindowAnnotationOrStableZOrder() {
        let front = window(4), back = window(3), unlisted = window(6)
        let stack: [WindowTracker.StackEntry] = [(4, front.frame, front.pid), (3, back.frame, back.pid)]
        let windows = [front.windowID: front, back.windowID: back, unlisted.windowID: unlisted]
        let point = CGPoint(x: -780, y: 166)
        func ids(stale: Bool, hint: CGWindowID? = nil, minimized: Set<CGWindowID> = []) -> [CGWindowID] {
            WindowTracker.buttonCandidates(at: point, stack: stack, windows: windows,
                minimized: minimized, stale: stale, windowID: hint).map(\.windowID)
        }
        #expect(ids(stale: false) == [4])
        #expect(ids(stale: true) == [4, 3, 6])
        #expect(ids(stale: false, hint: 3) == [3])
        #expect(ids(stale: true, hint: 6) == [6])
        #expect(ids(stale: true, hint: 3, minimized: [3]).isEmpty)
        #expect(WindowTracker.closeApproachCandidate(at: point, windowID: nil, stack: stack,
            windows: windows, minimized: []) == nil)
        #expect(!WindowTracker.nearButtons(CGPoint(x: -860, y: 198), frame: front.frame))
    }
}
