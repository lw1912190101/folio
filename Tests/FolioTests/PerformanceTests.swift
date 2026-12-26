import Foundation
import Testing
@testable import Folio

struct PerformanceTests {
    @Test func modesAndPressure() {
        let balanced = PerformanceBudget.resolve(.balanced)
        #expect(balanced.maxFPS == 0 && balanced.maxAnimations == 4 && balanced.cacheLimitMB == 64)
        #expect(PerformanceBudget.resolve(.balanced, battery: true).maxFPS == 90)
        #expect(PerformanceBudget.resolve(.smooth, battery: true).maxFPS == 0)
        #expect(PerformanceBudget.resolve(.balanced, busy: true).maxFPS == 60)
        #expect(PerformanceBudget.resolve(.balanced, lowPower: true).adaptiveSaving)
        #expect(PerformanceBudget.resolve(.economy).maxFPS == 60)
        for mode in PerformanceMode.allCases {
            let reduced = PerformanceBudget.resolve(mode, pressure: .warning)
            #expect(reduced.pressured && reduced.cacheLimitMB <= 16 && reduced.maxAnimations <= 2)
            let critical = PerformanceBudget.resolve(mode, pressure: .critical)
            #expect(critical.pressured && critical.maxFPS <= 30 && critical.maxAnimations == 1)
            #expect(PerformanceBudget.resolve(mode, thermal: .serious).maxFPS <= 60)
        }
    }

    @Test func shortBurstsDoNotTriggerSaving() {
        let sample = WindowRenderMetrics.Snapshot(frameCount: 7, gpuMS: 16, gpuP95MS: 22, droppedPercent: 20)
        #expect(!PerformanceBudget.overloaded(sample, fps: 120))
        let sustained = WindowRenderMetrics.Snapshot(frameCount: 16, gpuMS: 8, gpuP95MS: 10, droppedPercent: 2)
        #expect(PerformanceBudget.overloaded(sustained, fps: 120))
        #expect(!PerformanceBudget.overloaded(sustained, fps: 60))
        var slowerDisplay = sustained
        slowerDisplay.targetFPS = 60
        #expect(!PerformanceBudget.overloaded(slowerDisplay, fps: 144))
        #expect(PerformanceBudget.overloaded(.init(frameCount: 9, gpuMS: nil, gpuP95MS: nil, droppedPercent: 20), fps: 60))
    }

    @Test func samplingHasNoFabricatedBaseline() {
        let old = ProcessMetrics(uptime: 2, cpuTime: 1, physicalMB: nil)
        let new = ProcessMetrics(uptime: 4, cpuTime: 1.5, physicalMB: nil)
        #expect(new.cpuPercent(since: nil) == nil)
        #expect(new.cpuPercent(since: new) == nil)
        #expect(new.cpuPercent(since: old) == 25)
    }

    @Test func updateNeedsCompleteBundledLibrary() throws {
        let manifest = try String(contentsOf: Paths.builtInEffects.appendingPathComponent("BundledEffects.txt"), encoding: .utf8)
        let expected = Set(manifest.split(separator: "\n").map(String.init))
        let files = try FileManager.default.contentsOfDirectory(at: Paths.builtInEffects, includingPropertiesForKeys: nil)
        let names = Set(files.filter { $0.pathExtension == "metal" && $0.lastPathComponent != "prelude.metal" }
            .map { $0.deletingPathExtension().lastPathComponent })
        #expect(expected == names)
        #expect(!StartupHealth.complete(expected: [], ready: [], engineReady: true))
        #expect(!StartupHealth.complete(expected: expected, ready: ["glint"], engineReady: true))
        #expect(!StartupHealth.complete(expected: expected, ready: expected.subtracting(["confetti"]), engineReady: true))
        #expect(!StartupHealth.complete(expected: expected, ready: expected, engineReady: false))
        #expect(StartupHealth.complete(expected: expected, ready: expected, engineReady: true))
    }
}
