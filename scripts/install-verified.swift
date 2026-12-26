import AppKit

/// One-time bridge from the original pinned 1.2.1 and a convenience for the signing Mac.
/// Reuses the in-app transaction, including the new process's startup acknowledgement.
@main
struct LocalInstall {
    static func main() {
        let target = URL(fileURLWithPath: "/Applications/Folio.app")
        let root = Paths.support
        guard CommandLine.arguments.count == 2 else { exit(64) }
        let candidate = URL(fileURLWithPath: CommandLine.arguments[1])
        do {
            try UpdatePlan.location(target)
            let plan = try UpdatePlan.prepare(target: target, source: candidate, root: root)
            do {
                try plan.authorize(target: target, root: root)
                print("Verified backup at \(plan.backup(root).path)")
                let running = {
                    NSRunningApplication.runningApplications(withBundleIdentifier: SignedRelease.bundleID)
                        .filter { !$0.isTerminated && $0.bundleURL?.path == target.path }
                }
                for app in running() { app.terminate() }
                guard UpdateHelper.wait(seconds: 8, until: { running().isEmpty }) else { throw UpdateFailure.running }
            } catch {
                try? FileManager.default.removeItem(at: plan.directory(root))
                throw error
            }
            try UpdateHelper.commit(plan, target: target, root: root)
            print("Updated \(plan.old.version) to \(plan.new.version). Startup verified.")
        } catch {
            fputs("Folio update failed: \(error.localizedDescription)\n", stderr)
            exit(1)
        }
    }
}
