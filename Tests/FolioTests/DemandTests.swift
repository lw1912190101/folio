import Foundation
import Metal
import Testing
@testable import Folio

@MainActor
struct DemandTests {
    @Test func fixedAssignmentsAndEligibleShuffleOnly() {
        let demand = EffectDemand(enabled: true,
                                  assignments: [.close: .effect("fixed"), .open: .off],
                                  overrides: ["reader": AppRule(quit: .random, minimize: .effect("app")),
                                              "excluded": AppRule(open: .random)],
                                  shuffleExcluded: ["fixed", "app", "excluded"], excludedApps: ["excluded"])
        #expect(demand.priority(id: "fixed", events: [.close]) == .fixed)
        #expect(demand.priority(id: "app", events: [.minimize]) == .fixed)
        #expect(demand.priority(id: "random", events: [.quit, .close]) == .shuffle)
        #expect(demand.priority(id: "excluded", events: [.quit]) == .deferred)
        #expect(demand.priority(id: "open-only", events: [.open]) == .deferred)
        let disabled = EffectDemand(enabled: false, assignments: [.close: .random, .open: .effect("fixed")],
                                    overrides: [:], shuffleExcluded: [])
        #expect(disabled.priority(id: "fixed", events: [.open, .close]) == .deferred)
    }

    @Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil))
    func startupAndMenuCompileOnlyWhatIsNeededAndDoNotDuplicateWork() async throws {
        let id = UUID().uuidString
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(id)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let defaults = try #require(UserDefaults(suiteName: id))
        defer { defaults.removePersistentDomain(forName: id) }
        let settings = Settings(defaults: defaults)
        settings.assignments = [.close: .effect("bookfall")]
        let library = EffectLibrary(userDirectory: directory)
        library.loadForStartup(full: false, settings: settings)
        #expect(library.effects.count >= 40)
        #expect(library.effects.filter { $0.compileSequence != 0 }.map(\.id) == ["bookfall"])
        let preview = try #require(library.effect(id: "glint"))
        #expect(preview.isSelectable && !preview.isReady)
        var callbacks: [Bool] = []
        library.whenReady(preview) { callbacks.append($0) }
        library.whenReady(preview) { callbacks.append($0) }
        #expect(preview.compileSequence == 1)
        settings.assignments[.open] = .effect("gilded-edge")
        let opening = try #require(library.effect(id: "gilded-edge"))
        for _ in 0..<200 {
            if callbacks.count == 2 && opening.isReady { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(callbacks == [true, true])
        #expect(preview.isReady && opening.isReady)
        #expect(library.effects.filter { $0.compileSequence != 0 }.count == 3)
        let demand = EffectDemand(settings: settings)
        let later = ProcessInfo.processInfo.systemUptime + 2
        #expect(!opening.canEvict(demand: demand, protected: [], now: later))
        #expect(!preview.canEvict(demand: demand, protected: [preview.id], now: later))
        #expect(preview.canEvict(demand: demand, protected: [], now: later))
        preview.pipeline = nil
        library.requestAll()
        library.requestAll()
        #expect(preview.compileSequence == 2)
        #expect(library.effects.allSatisfy { $0.compileSequence == ($0 === preview ? 2 : 1) })
        for _ in 0..<300 {
            if library.effects.allSatisfy({ $0.isReady || $0.error != nil }) { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(library.effects.allSatisfy { $0.isReady })
    }

    @Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil))
    func rescanDetectsSyncedBytesWithoutRecompilingUnchangedFiles() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let library = EffectLibrary(userDirectory: directory)
        let file = directory.appendingPathComponent("local.metal")
        let first = EffectLibrary.starterTemplate(name: "First")
        let second = EffectLibrary.starterTemplate(name: "Second")
        try ShaderFile.create(first, at: file)
        let none = EffectDemand(enabled: false, assignments: [:], overrides: [:], shuffleExcluded: [])
        library.loadAll(demand: none)
        let effect = try #require(library.effect(id: "local"))
        #expect(effect.compileSequence == 0)
        let date = effect.modified
        try second.write(to: file, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: file.path)
        library.rescan()
        library.rescan()
        #expect(effect.compileSequence == 1)
        for _ in 0..<200 {
            if effect.isReady || effect.error != nil { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(effect.isReady)
        #expect(effect.meta.name == "Second")
        let revision = try ShaderFile(reading: file)
        var result: Bool?
        _ = try library.save(effect, source: first, replacing: revision) { result = $0 }
        library.rescan()
        #expect(effect.compileSequence == 2)
        for _ in 0..<200 {
            if result != nil { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(result == true)
        #expect(effect.meta.name == "First")
    }
}
