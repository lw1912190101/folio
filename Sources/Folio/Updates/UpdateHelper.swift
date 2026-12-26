import AppKit

/// The live app starts another copy of its signed executable in detached helper mode.
/// This process never initializes the menu bar, interceptors, capture service or effect library.
enum UpdateHelper {
    static let finishFlag = "--folio-finish-update"
    static let healthFlag = "--folio-update-health"

    static var healthID: UUID? {
        let args = CommandLine.arguments
        guard let flag = args.firstIndex(of: healthFlag), flag + 1 < args.count else { return nil }
        return UUID(uuidString: args[flag + 1])
    }

    static func markCleanExit() {
        guard let id = healthID else { return }
        let marker = Paths.support.appendingPathComponent("Updates/\(id.uuidString)/quit-\(getpid())")
        try? Data().write(to: marker, options: .withoutOverwriting)
    }

    enum LaunchAction { case accept, retry, rollback }
    static func action(ready: Bool, exited: Bool, clean: Bool, attempt: Int) -> LaunchAction {
        if ready && (!exited || clean) { return .accept }
        if exited && !clean && attempt == 0 { return .retry }
        return .rollback
    }

    static func wait(seconds: TimeInterval, until condition: () -> Bool) -> Bool {
        let deadline = ProcessInfo.processInfo.systemUptime + seconds
        while !condition() {
            guard ProcessInfo.processInfo.systemUptime < deadline else { return false }
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.08))
        }
        return true
    }

    static func start(_ plan: UpdatePlan) throws {
        let bundle = Bundle.main
        try UpdatePlan.location(bundle.bundleURL)
        guard let exe = bundle.executableURL else { throw UpdateFailure.location }
        try Relaunch.spawnDetached([exe.path, finishFlag, plan.id.uuidString, String(getpid())])
    }

    static func run(_ args: [String]) -> Int32 {
        let root = Paths.support
        let target = Bundle.main.bundleURL
        do {
            guard args.count == 3, let id = UUID(uuidString: args[1]), let parent = Int32(args[2]),
                  parent > 1, getppid() == parent || getppid() == 1 else { return 64 }
            try UpdatePlan.location(target)
            guard wait(seconds: 25, until: { kill(parent, 0) != 0 && errno == ESRCH }) else {
                throw UpdateFailure.running
            }
            let plan: UpdatePlan
            do {
                plan = try UpdatePlan.approved(id: id, root: root)
            } catch {
                record(UpdateFailure.backup.localizedDescription, root: root)
                if (try? SignedRelease.inspect(target)) != nil {
                    _ = try? SignedRelease.run("/usr/bin/open", ["-g", target.path], failure: .launch)
                }
                throw error
            }
            try commit(plan, target: target, root: root)
            return 0
        } catch {
            log.error("Update did not complete: \(error.localizedDescription, privacy: .public)")
            return 1
        }
    }

    static func commit(_ plan: UpdatePlan, target: URL, root: URL) throws {
        try UpdatePlan.location(target)
        let workspace = NSWorkspace.shared
        let ready = plan.directory(root).appendingPathComponent("ready")
        var started: NSRunningApplication?
        var launchError: Error?
        let instances = {
            NSRunningApplication.runningApplications(withBundleIdentifier: SignedRelease.bundleID)
                .filter { $0.processIdentifier != getpid() && !$0.isTerminated && $0.bundleURL?.path == target.path }
        }
        guard wait(seconds: 4, until: { instances().isEmpty }) else { throw UpdateFailure.running }
        do {
            try plan.activate(target: target, root: root, launchAndCheck: {
                // One retry for an early crash. A user quit after readiness,
                // a hung launch and an OS launch denial are never restarted.
                for attempt in 0...1 {
                    guard instances().isEmpty else { throw UpdateFailure.running }
                    started = nil
                    launchError = nil
                    try? FileManager.default.removeItem(at: ready)
                    let config = NSWorkspace.OpenConfiguration()
                    config.createsNewApplicationInstance = true
                    config.activates = false
                    config.arguments = [healthFlag, plan.id.uuidString]
                    workspace.openApplication(at: target, configuration: config) { app, error in
                        DispatchQueue.main.async {
                            started = app
                            launchError = error
                        }
                    }
                    func acknowledged(_ app: NSRunningApplication) -> Bool {
                        let token = try? String(contentsOf: ready, encoding: .utf8)
                        return token == "\(app.processIdentifier):\(plan.new.build)"
                    }
                    guard wait(seconds: 45, until: {
                        if launchError != nil || started?.isTerminated == true { return true }
                        guard let app = started, app.bundleURL?.path == target.path else { return false }
                        return acknowledged(app)
                    }), launchError == nil, let app = started, app.bundleURL?.path == target.path else {
                        throw UpdateFailure.launch
                    }
                    let healthy = acknowledged(app)
                    if healthy { _ = wait(seconds: plan.new.build >= 10400 ? 15 : 3, until: { app.isTerminated }) }
                    let quit = plan.directory(root).appendingPathComponent("quit-\(app.processIdentifier)")
                    switch action(ready: healthy, exited: app.isTerminated,
                                  clean: FileManager.default.fileExists(atPath: quit.path), attempt: attempt) {
                    case .accept: return
                    case .retry: continue
                    case .rollback: throw UpdateFailure.launch
                    }
                }
                throw UpdateFailure.launch
            }, stopNew: {
                if let app = started, app.bundleURL?.path == target.path, !app.isTerminated {
                    app.terminate()
                    if !wait(seconds: 3, until: { app.isTerminated }) {
                        // Only the exact newly launched instance can be stopped here.
                        app.forceTerminate()
                        guard wait(seconds: 2, until: { app.isTerminated }) else { return false }
                    }
                }
                return instances().isEmpty
            })
            record(plan.restoreID == nil ? T("Updated to \(plan.new.version). Previous version backed up.",
                     "已更新至 \(plan.new.version)，上一版已备份。")
                     : T("Restored \(plan.new.version).", "已恢复至 \(plan.new.version)。"), root: root)
        } catch {
            let restored = (try? SignedRelease.inspect(target)) == plan.old
            let text = restored
                ? T("Kept \(plan.old.version). ", "已保留 \(plan.old.version)。") + error.localizedDescription
                : UpdateFailure.rollback.localizedDescription
            record(text, root: root)
            if restored && instances().isEmpty {
                _ = try? SignedRelease.run("/usr/bin/open", ["-g", target.path], failure: .launch)
            }
            throw error
        }
    }

    static func record(_ text: String, root: URL) {
        try? text.write(to: root.appendingPathComponent("LastUpdate.txt"), atomically: true, encoding: .utf8)
    }

    /// A PID alone isn't a successful launch. The main loop must be responsive with a ready Metal pipeline.
    static func acknowledgeWhenReady(_ isReady: @escaping () -> Bool) {
        guard let id = healthID,
              let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String else { return }
        let attempt = Paths.support.appendingPathComponent("Updates/\(id.uuidString)")
        guard FileManager.default.fileExists(atPath: attempt.appendingPathComponent("approved.json").path) else { return }
        let deadline = ProcessInfo.processInfo.systemUptime + 42
        func poll() {
            if isReady() {
                let url = attempt.appendingPathComponent("ready")
                try? "\(getpid()):\(build)".write(to: url, atomically: true, encoding: .utf8)
            } else if ProcessInfo.processInfo.systemUptime < deadline {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { poll() }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { poll() }
    }
}
