import Foundation

/// Local recovery only. Keep the original text so a draft recovered after an
/// external edit cannot overwrite a newer version without detecting a conflict.
struct ShaderDraft: Codable, Equatable {
    let id: String
    let original: String?
    let text: String

    func alreadySaved(to file: ShaderFile?) -> Bool {
        guard let file else { return false }
        return file.source.utf8.elementsEqual(text.utf8)
    }
}

struct ShaderDraftStore {
    static let shared = ShaderDraftStore(directory: Paths.support.appendingPathComponent("Drafts", isDirectory: true))
    let directory: URL

    private func path(_ id: String) -> URL {
        directory.appendingPathComponent(EffectGuard.hash(id) + ".json")
    }

    func save(_ draft: ShaderDraft) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try JSONEncoder().encode(draft).write(to: path(draft.id), options: .atomic)
    }

    func read(_ id: String) -> ShaderDraft? {
        guard let data = try? Data(contentsOf: path(id)),
              let draft = try? JSONDecoder().decode(ShaderDraft.self, from: data),
              draft.id == id else { return nil }
        return draft
    }

    func remove(_ id: String) {
        try? FileManager.default.removeItem(at: path(id))
    }

    func ids() -> [String] {
        let items = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return items.compactMap { file -> String? in
            guard file.pathExtension == "json", let data = try? Data(contentsOf: file),
                  let draft = try? JSONDecoder().decode(ShaderDraft.self, from: data),
                  path(draft.id).lastPathComponent == file.lastPathComponent else { return nil }
            return draft.id
        }.sorted()
    }
}
