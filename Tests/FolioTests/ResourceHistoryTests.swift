import Foundation
import Testing
@testable import Folio

struct ResourceHistoryTests {
    @Test func budgetAccountsForOtherOwnersWithoutDoubleSubtractingSelf() {
        let unit = ResourceBudget.mib
        let pool = ResourceBudget(budget: .resolve(.balanced))
        #expect(pool.snapshot.limit == 128 * unit)
        pool.report(.capture, bytes: 45 * unit)
        pool.report(.thumbnail, bytes: 8 * unit)
        #expect(pool.available(.render) == 75 * unit)
        pool.report(.render, bytes: 64 * unit)
        #expect(pool.available(.render) == 75 * unit)
        #expect(pool.available(.capture) == 56 * unit)
        #expect(pool.available(.placeholder) == 11 * unit)
        pool.report(.render, bytes: 130 * unit)
        #expect(pool.available(.thumbnail) == 0)
        #expect(pool.available(.capture) == 0)
        pool.report(.render, bytes: -1)
        #expect(pool.snapshot.total == 53 * unit)
        let limited = ResourceBudget(budget: .resolve(.smooth, pressure: .critical))
        #expect(limited.available(.thumbnail) == unit)
        #expect(limited.available(.placeholder) == 4 * unit)
        #expect(limited.available(.capture) == 16 * unit)
    }

    @Test func categoriesRemainConsistentUnderPressure() {
        let pool = ResourceBudget(budget: .resolve(.balanced))
        DispatchQueue.concurrentPerform(iterations: 1_000) { i in
            let slot = ResourceBudget.Category.allCases[i % 4]
            pool.report(slot, bytes: i * 100_000)
            #expect(pool.available(slot) >= 0)
        }
        for slot in ResourceBudget.Category.allCases { pool.report(slot, bytes: 0) }
        #expect(pool.snapshot.total == 0)
    }

    @Test func rollingHistory24hAndLongIdleGaps() {
        let history = PerformanceHistory()
        let start = Date(timeIntervalSince1970: 1_728_000_000)
        // Accelerated minute clock spanning 48h, including a full wrap.
        for index in 0..<(2 * 1440) {
            let date = start.addingTimeInterval(60 * Double(index))
            history.process(memory: 50, cpu: 0.25, at: date)
            history.frame(id: "fast", gpuMS: 0.75, missed: 0, completed: true, at: date)
            history.frame(id: "slow", gpuMS: 2.5, missed: 1, completed: true, at: date)
            history.play(at: date)
        }
        let last = start.addingTimeInterval(60 * Double(2 * 1440 - 1))
        let day = history.report(hours: 24, at: last)
        #expect(day.measuredMinutes == 1440)
        #expect(day.series.count == 96 && day.series.allSatisfy { $0.plays == 15 })
        #expect(day.total.frames == 2880 && day.total.plays == 1440)
        #expect(day.ranking.first?.id == "slow")
        #expect(day.ranking.first?.cost.mean == 2.5)
        #expect(day.meanCPU == 0.25)
        let hour = history.report(hours: 1, at: last)
        #expect(hour.series.count == 60 && hour.total.frames == 120)
        let blank = history.report(hours: 24, at: last.addingTimeInterval(86400))
        #expect(blank.total.plays == 0 && blank.ranking.isEmpty && blank.meanCPU == nil)
    }

    @Test func missingGPUDataIsNotAnArtificialZero() {
        let h = PerformanceHistory(), now = Date()
        h.frame(id: "late", gpuMS: nil, missed: 0, completed: false, at: now)
        h.frame(id: "late", gpuMS: 1, missed: 0, completed: true, at: now)
        let r = h.report(hours: 1, at: now)
        #expect(r.dropped == 50 && r.total.failures == 1)
        #expect(r.ranking.first?.cost.mean == 1)
        for i in 0..<1000 { h.frame(id: "\(i)", gpuMS: 1, missed: 0, completed: true, at: now) }
        #expect(h.report(hours: 1, at: now).ranking.count <= 32)
    }

    @Test @MainActor func appModesStayLocalAndHonorBatteryScene() throws {
        let suite = "FolioTest.modes.\(UUID())"
        let d = try #require(UserDefaults(suiteName: suite))
        defer { d.removePersistentDomain(forName: suite) }
        let m = PerformanceModes(defaults: d)
        m.activate("test.app")
        #expect(m.current == nil)
        m.set(.smooth, for: "test.app")
        #expect(m.current == .smooth)
        #expect(PerformanceModes.resolve(manual: .economy, app: m.current, scene: SceneState()) == .smooth)
        let scene = SceneState(active: [.battery], performanceMode: .economy)
        #expect(PerformanceModes.resolve(manual: .smooth, app: m.current, scene: scene) == .economy)
        m.activate("other.app")
        #expect(m.current == nil)
        let restored = PerformanceModes(defaults: d)
        restored.activate("test.app")
        #expect(restored.current == .smooth)
        restored.set(nil, for: "test.app")
        #expect(restored.rules.isEmpty && restored.current == nil)
    }
}
