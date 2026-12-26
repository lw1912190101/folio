import Foundation
import CryptoKit

/// Match by file ID *and* exact bytes. Never move or rewrite a user's shader during an upgrade.
struct EffectOverride: Identifiable, Equatable {
    enum Choice: String, CaseIterable { case automatic, mine, builtIn }
    enum Source: Equatable { case previousRelease, same, custom }

    let id: String
    let source: Source
    let choice: Choice

    var usesBuiltIn: Bool {
        switch choice {
        case .automatic: return source != .custom
        case .builtIn: return true
        case .mine: return false
        }
    }

    private static let key = "effectSourceChoices"
    static func set(_ choice: Choice, id: String, defaults: UserDefaults = .standard) {
        var choices = defaults.dictionary(forKey: key) as? [String: String] ?? [:]
        choices[id] = choice == .automatic ? nil : choice.rawValue
        defaults.set(choices, forKey: key)
    }

    static func classify(_ data: Data, builtIn: Data, known: Set<String>) -> Source {
        if builtIn == data { return .same }
        let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        return known.contains(hash) ? .previousRelease : .custom
    }

    static func inspect(user: [URL], bundled: URL, defaults: UserDefaults = .standard) -> [Self] {
        let choices = defaults.dictionary(forKey: key) as? [String: String] ?? [:]
        let manifest = (try? String(contentsOf: bundled.appendingPathComponent("LegacySHA256.txt"), encoding: .utf8)) ?? ""
        var known: [String: Set<String>] = [:]
        for line in manifest.split(separator: "\n") {
            let fields = line.split(separator: " ", maxSplits: 1)
            if fields.count == 2 { known[String(fields[1]), default: []].insert(String(fields[0])) }
        }
        return user.compactMap { url in
            let id = url.deletingPathExtension().lastPathComponent
            guard let original = try? Data(contentsOf: bundled.appendingPathComponent(url.lastPathComponent)),
                  let data = try? Data(contentsOf: url) else { return nil }
            let source = classify(data, builtIn: original, known: known[id] ?? [])
            return Self(id: id, source: source, choice: choices[id].flatMap(Choice.init) ?? .automatic)
        }
    }
}
