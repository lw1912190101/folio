import ApplicationServices
import Foundation
import Testing
@testable import Folio

struct WindowRecoveryTests {
    private func window(_ id: CGWindowID, pid: pid_t = 42, origin: CGFloat = 100) -> WindowInfo {
        WindowInfo(windowID: id, pid: pid,
                   frame: CGRect(x: origin, y: origin, width: 600, height: 400),
                   title: "", bundleID: nil, appName: "")
    }

    @Test func malformedSiblingDoesNotHideValidWindowsOrAuthorizePruning() throws {
        // Construct references only, without IPC, system events or permission prompts.
        let ref = AXUIElementCreateApplication(getpid())
        let mixed: NSArray = [ref, NSNull(), ref]
        let valid = try #require(AX.decodeElements(mixed, strict: false))
        #expect(valid == [ref, ref])
        #expect(AX.decodeElements(mixed, strict: true) == nil)
        #expect(AX.decodeElements(nil, strict: true) == nil)
        #expect(AX.decodeElements(NSArray(), strict: true)?.isEmpty == true)
    }

    @Test func staleStackCanFindButtonsOnAnotherWindowWithoutTrustingCoveredButtons() {
        let first = window(1, origin: 0), second = window(2)
        let stack: [WindowTracker.StackEntry] = [(1, first.frame, first.pid), (2, second.frame, second.pid)]
        let windows: [CGWindowID: WindowInfo] = [1: first, 2: second]
        func candidates(_ point: CGPoint, stale: Bool, minimized: Set<CGWindowID> = []) -> [CGWindowID] {
            WindowTracker.buttonCandidates(at: point, stack: stack, windows: windows,
                                           minimized: minimized, stale: stale).map(\.windowID)
        }
        let button = CGPoint(x: 115, y: 116)
        #expect(candidates(button, stale: false).isEmpty)
        #expect(candidates(button, stale: true) == [2])
        #expect(candidates(button, stale: true, minimized: [2]).isEmpty)
        #expect(candidates(CGPoint(x: 15, y: 16), stale: false) == [1])
        #expect(candidates(CGPoint(x: 300, y: 240), stale: true).isEmpty)
        let emptyStack = WindowTracker.buttonCandidates(at: button, stack: [], windows: windows,
                                                        minimized: [], stale: true)
        #expect(emptyStack.map(\.windowID) == [2])
    }

    @Test func resumedCloseRequiresPositiveEvidenceAndAnActiveDesktop() {
        let front = window(1), second = window(2), reused = window(1, pid: 52)
        var state = WindowTracker.ResumeVisibility(at: 10, focused: front, frontmostPID: 42)
        func accepts(_ window: WindowInfo, time: Double = 10.05, minimized: Bool = false,
                     spaceChanged: Bool = false, hidden: Bool = false) -> Bool {
            state.permits(window, at: time, minimized: minimized, spaceChanged: spaceChanged, hidden: hidden)
        }
        #expect(accepts(front))
        #expect(!accepts(front, time: 9.99))
        #expect(!accepts(front, time: 10.46))
        #expect(!accepts(reused))
        #expect(!accepts(second))
        state.noteClose(second)
        #expect(accepts(second))
        for candidate in [front, second] {
            #expect(!accepts(candidate, minimized: true))
            #expect(!accepts(candidate, hidden: true))
            #expect(!accepts(candidate, spaceChanged: true))
        }
        state = WindowTracker.ResumeVisibility(at: 10, focused: front, frontmostPID: 52)
        #expect(!accepts(front))
        #expect(!accepts(second))
        state = WindowTracker.ResumeVisibility()
        #expect(!accepts(front))
    }

    @Test func orderOutHiddenWindowsAndAXTimeoutsDoNotProveDestruction() {
        #expect(WindowTracker.confirmedMissing(role: .invalidUIElement, listed: nil, serverWindow: nil))
        #expect(WindowTracker.confirmedMissing(role: .success, listed: false, serverWindow: false))
        #expect(!WindowTracker.confirmedMissing(role: .success, listed: false, serverWindow: true))
        #expect(!WindowTracker.confirmedMissing(role: .success, listed: true, serverWindow: false))
        #expect(!WindowTracker.confirmedMissing(role: .success, listed: nil, serverWindow: false))
        #expect(!WindowTracker.confirmedMissing(role: .success, listed: false, serverWindow: nil))
        #expect(!WindowTracker.confirmedMissing(role: .cannotComplete, listed: false, serverWindow: false))
    }

    @Test func onlyRecoverFreshDisappearancesOnTheSameDesktop() {
        func accepts(_ time: Double = 0.032, onScreen: Bool = false, minimized: Bool = false,
                     hidden: Bool = false, spaceChanged: Bool = false) -> Bool {
            WindowTracker.canRecoverClose(elapsed: time, onScreen: onScreen, minimized: minimized,
                                          hidden: hidden, spaceChanged: spaceChanged)
        }
        #expect(accepts())
        #expect(!accepts(0.35))
        #expect(!accepts(-0.01))
        #expect(!accepts(onScreen: true))
        #expect(!accepts(minimized: true))
        #expect(!accepts(hidden: true))
        #expect(!accepts(spaceChanged: true))
    }
}
