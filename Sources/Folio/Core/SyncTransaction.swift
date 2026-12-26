import Foundation

extension SharedMotionDocument {
    /// Construct the complete result without touching live defaults or files.
    /// Two valid individual folders may exceed the limit when combined.
    func receiving(_ remote: Self, parts: Set<SharedPart>) throws -> Self {
        try remote.validate()
        var result = self
        let common = parts.intersection(remote.included)
        guard !common.isEmpty else { throw SyncFailure.selection }
        if common.contains(.speed) {
            result.values.speed = remote.values.speed
            result.values.eventSpeeds = remote.values.eventSpeeds
        }
        if common.contains(.assignments) { result.values.assignments = remote.values.assignments }
        if common.contains(.shuffle) { result.values.shuffle = remote.values.shuffle }
        if common.contains(.parameters) { result.values.parameters = remote.values.parameters }
        if common.contains(.rules) { result.values.rules = remote.values.rules }
        if common.contains(.profiles) { result.profiles = remote.profiles }
        if common.contains(.shaders) {
            var files = shaders ?? [:], sources = choices ?? [:]
            for (name, text) in remote.shaders ?? [:] {
                files[name] = text
                let id = String(name.dropLast(6))
                let choice = remote.choices?[id]
                sources[id] = choice == EffectOverride.Choice.automatic.rawValue ? nil : choice
            }
            result.shaders = files
            result.choices = sources
        }
        _ = try result.encoded()
        return result
    }

    func verifyRestorable(over settings: Data) throws {
        var proposed = try SettingsBackup.validated(settings)
        if let profiles { proposed.profiles = profiles }
        if let value = values.speed {
            proposed.speed = value
            proposed.eventSpeeds = values.eventSpeeds
        }
        if let value = values.assignments { proposed.assignments = value }
        if let value = values.shuffle { proposed.shuffleExcluded = value }
        if let value = values.parameters { proposed.effectParameters = value }
        if let value = values.rules {
            proposed.appRules = value.overrides
            proposed.appOverrides = value.overrides.compactMapValues(\.legacyExit)
            proposed.passThroughApps = value.passThrough
            proposed.excludedApps = value.excluded
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        _ = try SettingsBackup.validated(encoder.encode(proposed))
    }
}

/// Stage a complete ledger before writing any shader. The final rename and the
/// nonthrowing preference updates happen together on the main actor. If the
/// ledger cannot be committed, undo only files still matching our exact bytes.
struct SyncTransaction {
    let ledger: URL
    let staging: URL
    let effects: URL
    let merged: SharedMotionDocument
    let local: SharedMotionDocument
    let changed: [String]

    init(ledger: URL, effects: URL, merged: SharedMotionDocument, local: SharedMotionDocument) {
        self.ledger = ledger
        staging = ledger.deletingLastPathComponent().appendingPathComponent(".receive-\(UUID().uuidString).tmp")
        self.effects = effects
        self.merged = merged
        self.local = local
        changed = Array(merged.changedFiles(over: local).keys)
    }

    func stage(state: Data, settings: Data, backup: URL, saveSources: Bool) throws {
        let fm = FileManager.default
        try merged.verifyRestorable(over: settings)
        try fm.createDirectory(at: backup, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try settings.write(to: backup.appendingPathComponent("Settings.json"), options: .withoutOverwriting)
        if saveSources {
            try JSONEncoder().encode(local.choices ?? [:]).write(to: backup.appendingPathComponent("Sources.json"), options: .withoutOverwriting)
        }
        try state.write(to: staging, options: .withoutOverwriting)
        do {
            if merged.shaders != nil {
                var check = local
                try check.addFiles(in: effects)
                guard local.sameContent(as: check) else { throw SyncFailure.localChanges }
                try merged.installFiles(over: local, folder: effects, backup: backup)
            }
        } catch {
            try? fm.removeItem(at: staging)
            throw error
        }
    }

    func checkFiles() throws {
        guard merged.shaders != nil else { return }
        var check = merged
        try check.addFiles(in: effects)
        guard merged.sameContent(as: check) else { throw SyncFailure.localChanges }
    }

    func commit() throws {
        guard rename(staging.path, ledger.path) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    func undo() {
        merged.rollback(changed, over: local, folder: effects)
        try? FileManager.default.removeItem(at: staging)
    }
}
