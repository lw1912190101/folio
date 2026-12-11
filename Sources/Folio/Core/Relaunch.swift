import AppKit
import Foundation

/// Cleanly relaunches the running app bundle in a detached session after termination.
enum Relaunch {
    static func relaunchCurrentApp() {
        let app = Bundle.main.bundleURL
        let script = #"pid=$1; app=$2; i=0; while kill -0 "$pid" 2>/dev/null && [ $i -lt 600 ]; do sleep 0.1; i=$((i+1)); done; exec /usr/bin/open "$app""#
        do {
            try spawnDetached(["/bin/sh", "-c", script, "sh", String(getpid()), app.path])
            NSApp.terminate(nil)
        } catch {
            log.error("relaunch failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    private static func spawnDetached(_ argv: [String]) throws {
        var attr: posix_spawnattr_t?
        posix_spawnattr_init(&attr)
        defer { posix_spawnattr_destroy(&attr) }
        posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_SETSID | POSIX_SPAWN_CLOEXEC_DEFAULT))
        var files: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&files)
        defer { posix_spawn_file_actions_destroy(&files) }
        posix_spawn_file_actions_addopen(&files, 0, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_addopen(&files, 1, "/dev/null", O_WRONLY, 0)
        posix_spawn_file_actions_addopen(&files, 2, "/dev/null", O_WRONLY, 0)
        let cargs = argv.map { strdup($0) } + [nil]
        defer { cargs.forEach { free($0) } }
        var pid: pid_t = 0
        let rc = posix_spawn(&pid, argv[0], &files, &attr, cargs, environ)
        guard rc == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(rc))
        }
    }
}
