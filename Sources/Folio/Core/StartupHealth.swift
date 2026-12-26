import Foundation

/// A signed update must contain a working copy of every bundled shader. A
/// user's override or prior GPU fault can prevent loading it for normal use.
final class StartupHealth {
    let expected: Set<String>
    private var verified: Set<String> = []
    private var attempted: Set<String> = []

    init() {
        guard let resources = Bundle.main.resourceURL,
              let text = try? String(contentsOf: resources.appendingPathComponent("BundledEffects.txt"), encoding: .utf8),
              let prelude = try? Data(contentsOf: resources.appendingPathComponent("Effects/prelude.metal")),
              !prelude.isEmpty else { expected = []; return }
        let ids = Set(text.split(separator: "\n").map(String.init))
        expected = ids.allSatisfy(Self.validBundledID) ? ids : []
    }

    static func validBundledID(_ id: String) -> Bool {
        !id.isEmpty && id != "prelude" && id.utf8.allSatisfy {
            (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 95
        }
    }

    /// Only this health check can create an input for the isolated compiler.
    /// Never follow an override, a symlink or the development source fallback.
    struct BundledResource {
        let source: URL
        let prelude: URL

        fileprivate init?(_ id: String, expected: Set<String>) {
            guard expected.contains(id), StartupHealth.validBundledID(id),
                  let resources = Bundle.main.resourceURL else { return nil }
            let root = resources.resolvingSymlinksInPath().appendingPathComponent("Effects", isDirectory: true)
            source = root.appendingPathComponent(id + ".metal")
            prelude = root.appendingPathComponent("prelude.metal")
            for file in [source, prelude] {
                guard file.resolvingSymlinksInPath().path == file.path,
                      (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { return nil }
            }
        }
    }

    func bundledResource(for id: String) -> BundledResource? {
        BundledResource(id, expected: expected)
    }

    static func complete(expected: Set<String>, ready: Set<String>, engineReady: Bool) -> Bool {
        engineReady && expected.count >= 40 && expected.isSubset(of: ready)
    }

    /// Only a guard inherited before the first successful compile is exempt
    /// from normal readiness. A new fault during this launch still fails it.
    static func requiresIndependentCheck(_ effect: Effect) -> Bool {
        !effect.isBuiltIn || (effect.stoppedByGuard && effect.revision == 0)
    }

    func ready() -> Bool {
        let library = EffectLibrary.shared
        var ready = Set<String>()
        for effect in library.effects where expected.contains(effect.id) {
            let id = effect.id
            if !Self.requiresIndependentCheck(effect) {
                if effect.isReady && effect.error == nil { ready.insert(id) }
            } else if verified.contains(id) {
                ready.insert(id)
            } else if attempted.insert(id).inserted,
                      let resource = bundledResource(for: id) {
                library.verifyBundledForUpdate(resource) { [weak self] success in
                    if success { self?.verified.insert(id) }
                }
            }
        }
        // A missing user permission is handled in Settings, not by downgrading.
        return Self.complete(expected: expected, ready: ready,
                             engineReady: !AX.isTrusted() || ExitEngine.shared.running)
    }
}
