import Foundation

/// Integration check with two genuine releases in a temporary directory. No process is started or stopped.
@main
struct TestRelease {
    static func main() throws {
        guard CommandLine.arguments.count == 3 else { exit(64) }
        let previous = URL(fileURLWithPath: CommandLine.arguments[1])
        let zip = URL(fileURLWithPath: CommandLine.arguments[2])
        let fm = FileManager.default
        let temp = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: temp, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: temp) }
        let target = temp.appendingPathComponent("Folio.app")
        try fm.copyItem(at: previous, to: target)
        let original = try SignedRelease.inspect(target)
        func prepared() throws -> UpdatePlan {
            try UpdatePlan.prepare(target: target, source: zip, root: temp)
        }
        func unchanged() throws {
            guard try SignedRelease.inspect(target) == original else { throw UpdateFailure.rollback }
        }
        let stale = try prepared()
        try Data("modified".utf8).write(to: stale.staged(temp).appendingPathComponent("Contents/Resources/Effects/glint.metal"))
        do { try stale.authorize(target: target, root: temp); fatalError("accepted modified bundle") }
        catch UpdateFailure.signature {}
        try unchanged()
        print("PASS changed candidate refused before backup")

        let badBackup = try prepared()
        try badBackup.authorize(target: target, root: temp)
        try Data("modified".utf8).write(to: badBackup.backup(temp))
        do {
            try badBackup.activate(target: target, root: temp, launchAndCheck: { fatalError("started") }, stopNew: { false })
            fatalError("accepted modified backup")
        } catch UpdateFailure.backup {}
        try unchanged()
        print("PASS changed backup refused before exchange")

        let failed = try prepared()
        try failed.authorize(target: target, root: temp)
        var launched = false
        do {
            try failed.activate(target: target, root: temp, launchAndCheck: {
                launched = true
                guard try SignedRelease.inspect(target) == failed.new else { throw UpdateFailure.signature }
                throw UpdateFailure.launch
            }, stopNew: { true })
            fatalError("missed startup failure")
        } catch UpdateFailure.launch {}
        precondition(launched)
        try unchanged()
        print("PASS simulated failed startup restored original signed release")

        let success = try prepared()
        let config = Data("{\"format\":3}".utf8)
        try success.authorize(target: target, root: temp, settings: config)
        try success.activate(target: target, root: temp, launchAndCheck: {}, stopNew: { fatalError("unexpected stop") })
        guard try SignedRelease.inspect(target) == success.new else { throw UpdateFailure.signature }
        print("PASS successful exchange and backup")
        do { _ = try prepared(); fatalError("accepted same version") } catch UpdateFailure.version {}
        do { _ = try UpdatePlan.prepare(target: target, source: previous, root: temp); fatalError("accepted downgrade") }
        catch UpdateFailure.version {}
        print("PASS downgrade and reinstall refused")
        let entries = UpdateHistory.list(temp)
        guard entries.count == 1, let entry = entries.first, entry.id == success.id,
              entry.release == original, entry.installed == success.new,
              try Data(contentsOf: entry.archive(temp).deletingLastPathComponent()
                .appendingPathComponent(UpdateHistory.settingsName)) == config else { throw UpdateFailure.backup }
        print("PASS verified history and settings snapshot")
        if original.build >= 10300 {
            let restore = try UpdatePlan.prepareRestore(target: target, root: temp, id: entry.id)
            try restore.authorize(target: target, root: temp)
            let archive = entry.archive(temp)
            let bytes = try Data(contentsOf: archive)
            try Data("changed".utf8).write(to: archive)
            do {
                try restore.activate(target: target, root: temp, launchAndCheck: { fatalError("started") }, stopNew: { false })
                fatalError("accepted modified restore source")
            } catch UpdateFailure.backup {}
            guard try SignedRelease.inspect(target) == success.new else { throw UpdateFailure.rollback }
            print("PASS modified restore source refused")
            try bytes.write(to: archive)
            try restore.activate(target: target, root: temp, launchAndCheck: {}, stopNew: { fatalError("unexpected stop") })
            try unchanged()
            guard UpdateHistory.list(temp).count == 2 else { throw UpdateFailure.backup }
            print("PASS explicit local restore reverified both releases")
        }
    }
}
