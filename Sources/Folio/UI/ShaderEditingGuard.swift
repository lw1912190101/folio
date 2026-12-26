import AppKit

/// The app, updater and window share one check. Replacing an editor (e.g. after
/// Save a Copy) must never unregister the newer editor's protection.
@MainActor
final class ShaderEditingGuard {
    static let shared = ShaderEditingGuard()
    private var session: (token: UUID, id: String, check: () -> Bool)?
    private var confirming = false

    var editingID: String? { session?.id }

    func attach(token: UUID, id: String, check: @escaping () -> Bool) {
        session = (token, id, check)
    }

    func detach(token: UUID) {
        if session?.token == token { session = nil }
    }

    func canProceed() -> Bool {
        guard !confirming else { return false }
        guard let active = session else { return true }
        confirming = true
        defer { confirming = false }
        return active.check()
    }
}
