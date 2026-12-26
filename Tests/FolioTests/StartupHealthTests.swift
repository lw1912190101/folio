import Foundation
import Metal
import Testing
@testable import Folio

struct StartupHealthTests {
    private func example(_ origin: EffectOrigin) -> Effect {
        Effect(id: "confetti", url: Paths.builtInEffects.appendingPathComponent("confetti.metal"),
               origin: origin, meta: EffectMeta.parse(source: "", fallbackName: "Confetti"), modified: Date())
    }

    @Test func historicalGPUProtectionDoesNotMaskANewFailure() {
        let item = example(.builtIn)
        #expect(!StartupHealth.requiresIndependentCheck(item))
        item.error = "Metal compile failure"
        #expect(!StartupHealth.requiresIndependentCheck(item))
        item.error = "GPU timeout"
        item.stoppedByGuard = true
        #expect(StartupHealth.requiresIndependentCheck(item))
        #expect(!item.isReady && !item.isSelectable)
        #expect(item.stoppedByGuard && item.error == "GPU timeout")
        item.revision = 1
        #expect(!StartupHealth.requiresIndependentCheck(item))
        #expect(StartupHealth.requiresIndependentCheck(example(.user)))
    }

    @Test func onlyKnownBundledEffectNamesCanBeVerified() throws {
        let check = StartupHealth()
        let list = try String(contentsOf: Paths.builtInEffects.appendingPathComponent("BundledEffects.txt"),
                              encoding: .utf8)
        for id in list.split(separator: "\n") { #expect(StartupHealth.validBundledID(String(id))) }
        for id in ["", "prelude", "../burn", "burn.metal", "/tmp/burn", "ripple/vanish", "bad\nname"] {
            #expect(!StartupHealth.validBundledID(id))
            #expect(check.bundledResource(for: id) == nil)
        }
        #expect(check.bundledResource(for: "user-only-shader") == nil)
    }

    @Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil))
    func noDevelopmentFallbackForIndependentCheck() async throws {
        let check = StartupHealth()
        // Command-line tests usually have no bundle. A packaged test fixture
        // exercises the complete Metal check without launching the application.
        if check.expected.isEmpty {
            #expect(check.bundledResource(for: "confetti") == nil)
            return
        }
        let source = try #require(check.bundledResource(for: "confetti"))
        let success = await withCheckedContinuation { continuation in
            EffectLibrary.shared.verifyBundledForUpdate(source) { continuation.resume(returning: $0) }
        }
        #expect(success)
    }
}
