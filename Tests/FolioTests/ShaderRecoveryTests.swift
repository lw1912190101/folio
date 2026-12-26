import Foundation
import Testing
@testable import Folio

@MainActor
struct ShaderRecoveryTests {
    @Test func draftsSurviveDeletionAndRefuseToOverwriteAConflictingSource() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = ShaderDraftStore(directory: directory.appendingPathComponent("Drafts"))
        defer { try? FileManager.default.removeItem(at: directory) }
        let draft = ShaderDraft(id: "花瓣", original: "// original", text: "// local")
        try store.save(draft)
        #expect(store.ids() == ["花瓣"])
        let url = directory.appendingPathComponent("花瓣.metal")
        let loaded = try #require(store.read("花瓣"))
        #expect(loaded == draft)
        let original = ShaderFile(url: url, source: try #require(loaded.original))
        #expect(throws: ShaderFile.Conflict.deleted) { try original.replacing(with: loaded.text) }
        try ShaderFile.create("// synced", at: url)
        #expect(throws: ShaderFile.Conflict.changed) { try original.replacing(with: loaded.text) }
        #expect(try ShaderFile(reading: url).source == "// synced")
        #expect(!loaded.alreadySaved(to: nil))
        #expect(try !loaded.alreadySaved(to: ShaderFile(reading: url)))
        let copy = directory.appendingPathComponent("copy.metal")
        try ShaderFile.create(loaded.text, at: copy)
        #expect(try loaded.alreadySaved(to: ShaderFile(reading: copy)))
        store.remove(loaded.id)
        #expect(store.ids().isEmpty)
        #expect(store.read(loaded.id) == nil)
    }

    @Test func latestDraftWinsAndIdentifiersAreNotPaths() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = ShaderDraftStore(directory: directory.appendingPathComponent("Drafts"))
        defer { try? FileManager.default.removeItem(at: directory) }
        let id = "../do-not-escape"
        try store.save(.init(id: id, original: nil, text: "old"))
        try store.save(.init(id: id, original: nil, text: "new"))
        #expect(store.read(id)?.text == "new")
        #expect(store.ids() == [id])
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path) == ["Drafts"])
    }

    @Test func transitionGuardBlocksReentryAndStaleDetachCannotDisableNewerEditor() {
        let guarder = ShaderEditingGuard()
        let old = UUID(), new = UUID()
        #expect(guarder.canProceed())
        guarder.attach(token: old, id: "old") { true }
        var saving = true
        guarder.attach(token: new, id: "new") {
            #expect(!guarder.canProceed())
            return !saving
        }
        guarder.detach(token: old)
        #expect(guarder.editingID == "new")
        #expect(!guarder.canProceed())
        saving = false
        #expect(guarder.canProceed())
        guarder.detach(token: new)
        #expect(guarder.editingID == nil)
    }
}
