import Foundation
import Testing
@testable import Folio

struct StudioJournalTests {
    @Test func captureFailureCanStillPlayALightweightExit() {
        let entry = ActivityEntry(time: .distantPast, appName: "Example", event: .close,
                                  effectName: "Sticker Peel", source: .lightweight, skipReason: nil,
                                  sourceDetail: "Snapshot expired", captureDetail: "Frame age 1.2 s")
        #expect(StudioActivityKind(entry) == .lightweight)
    }

    @Test func canceledPresentationTakesPriorityOverTheProposedSource() {
        let sources: [ActivityEntry.Source] = [.snapshot, .lightweight, .effectOnly, .placeholder]
        for source in sources {
            let entry = ActivityEntry(time: .distantPast, appName: "Example", event: .close,
                                      effectName: "Sticker Peel", source: source,
                                      skipReason: "First frame canceled", captureDetail: "Capture 22 ms")
            #expect(StudioActivityKind(entry) == .skip)
        }
    }

    @Test func entriesWithoutCaptureDetailsStillUseTheirOriginalFilter() {
        let sources: [(ActivityEntry.Source, StudioActivityKind)] = [
            (.snapshot, .snapshot), (.effectOnly, .effectOnly),
            (.lightweight, .lightweight), (.placeholder, .placeholder)
        ]
        for (source, expected) in sources {
            let entry = ActivityEntry(time: .distantPast, appName: "Example", event: .close,
                                      effectName: "Example", source: source, skipReason: nil)
            #expect(StudioActivityKind(entry) == expected)
        }
    }
}
