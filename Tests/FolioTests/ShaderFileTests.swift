import Foundation
import Testing
@testable import Folio

struct ShaderFileTests {
    private func withFile(_ body: (URL) throws -> Void) throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("effect.metal")
        try ShaderFile.create("// original", at: url)
        try body(url)
    }

    @Test func unchangedFileSavesAndPreviousRevisionCannotOverwriteTheNewOne() throws {
        try withFile { url in
            let original = try ShaderFile(reading: url)
            let saved = try original.replacing(with: "// updated")
            try saved.check()
            #expect(throws: ShaderFile.Conflict.changed) { try original.replacing(with: "// stale") }
            #expect(try ShaderFile(reading: url).source == "// updated")
            try saved.replacing(with: "// latest").check()
        }
    }

    @Test func timestampPreservingExternalChangeWinsAndCopyNeverClobbers() throws {
        try withFile { url in
            let original = try ShaderFile(reading: url)
            let date = try #require(url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
            try "// external".write(to: url, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
            #expect(throws: ShaderFile.Conflict.changed) { try original.replacing(with: "// mine") }

            let copy = url.deletingLastPathComponent().appendingPathComponent("copy.metal")
            try ShaderFile.create("// mine", at: copy)
            #expect(throws: (any Error).self) { try ShaderFile.create("// collision", at: copy) }
            #expect(try ShaderFile(reading: copy).source == "// mine")
            #expect(try ShaderFile(reading: url).source == "// external")
        }
    }

    @Test func deletionDoesNotRecreateOriginalAndInvalidUTF8IsNotAnEmptyShader() throws {
        try withFile { url in
            let original = try ShaderFile(reading: url)
            try FileManager.default.removeItem(at: url)
            #expect(throws: ShaderFile.Conflict.deleted) { try original.replacing(with: "// mine") }
            #expect(!FileManager.default.fileExists(atPath: url.path))
            try Data([0xff, 0x00, 0xff]).write(to: url)
            #expect(throws: (any Error).self) { try ShaderFile(reading: url) }
            #expect(throws: ShaderFile.Conflict.changed) { try original.replacing(with: "// mine") }
        }
    }

    @Test func changesDuringCompilationAreDetectedEvenForEquivalentUnicodeText() throws {
        try withFile { url in
            let saved = try ShaderFile(reading: url).replacing(with: "// café")
            try "// cafe\u{301}".write(to: url, atomically: true, encoding: .utf8)
            #expect(throws: ShaderFile.Conflict.changed) { try saved.check() }
            let reloaded = try ShaderFile(reading: url)
            try reloaded.replacing(with: "// saved after reload").check()
        }
    }
}
