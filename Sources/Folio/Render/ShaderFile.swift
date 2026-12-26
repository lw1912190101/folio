import Foundation

/// The exact revision that the editor loaded or last saved. An external editor can
/// replace a file while preserving its timestamp, even before FSEvents fires.
struct ShaderFile {
    enum Conflict: LocalizedError, Equatable {
        case changed, deleted, replaced

        var errorDescription: String? {
            switch self {
            case .changed:
                T("This shader changed on disk. Your text is still here.",
                  "着色器已被外部修改，编辑器中的内容仍保留。")
            case .deleted:
                T("The original file was removed. Save a copy to keep your text.",
                  "原文件已被移除，可另存副本以保留当前内容。")
            case .replaced:
                T("The library now uses another version of this shader.",
                  "特效库已切换到此着色器的另一个版本。")
            }
        }
    }

    let url: URL
    let source: String

    init(reading url: URL) throws {
        let bytes = try Self.read(url)
        guard let source = String(data: bytes, encoding: .utf8) else { throw CocoaError(.fileReadInapplicableStringEncoding) }
        self.url = url
        self.source = source
    }

    init(url: URL, source: String) {
        self.url = url
        self.source = source
    }

    private static func read(_ url: URL) throws -> Data {
        do {
            return try Data(contentsOf: url, options: .uncached)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            throw Conflict.deleted
        }
    }

    func check() throws {
        guard try Self.read(url).elementsEqual(source.utf8) else { throw Conflict.changed }
    }

    /// Coordinate the final comparison and replacement with document-based editors.
    /// Never recreate a deleted shader on behalf of a stale editor.
    func replacing(with edited: String) throws -> Self {
        var coordinationError: NSError?
        var result: Result<Void, Error>?
        NSFileCoordinator().coordinate(writingItemAt: url, options: .forReplacing, error: &coordinationError) { target in
            result = Result {
                guard target.standardizedFileURL == url.standardizedFileURL else { throw Conflict.replaced }
                try check()
                try Data(edited.utf8).write(to: target, options: .atomic)
            }
        }
        if let coordinationError { throw coordinationError }
        guard let result else { throw CocoaError(.fileWriteUnknown) }
        try result.get()
        return Self(url: url, source: edited)
    }

    /// Creation must never silently replace another editor's file, even if our
    /// proposed unique filename became occupied after checking the directory.
    static func create(_ source: String, at url: URL) throws {
        try Data(source.utf8).write(to: url, options: .withoutOverwriting)
    }
}
