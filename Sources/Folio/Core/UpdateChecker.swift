import AppKit
import UniformTypeIdentifiers
import Foundation

/// A shared directory is opt-in. GitHub is always checked manually.
@MainActor
final class UpdateChecker: ObservableObject {
    static let shared = UpdateChecker()

    nonisolated static let repoSlug = "lw1912190101/folio"
    nonisolated static let releasesPageURL = URL(string: "https://github.com/\(repoSlug)/releases")!
    nonisolated static let latestAPIURL = URL(string: "https://api.github.com/repos/\(repoSlug)/releases/latest")!

    struct ReleaseInfo: Equatable, Sendable {
        let version: String
        let tagName: String
        let title: String
        let notes: String
        let pageURL: URL
        let downloadURL: URL?
        let assetName: String?
        let assetSize: Int64?
        let publishedAt: Date?

        var formattedSize: String? {
            guard let assetSize, assetSize > 0 else { return nil }
            let fmt = ByteCountFormatter()
            fmt.countStyle = .file
            return fmt.string(fromByteCount: assetSize)
        }
    }

    enum UpdateError: Error, Sendable {
        case noReleases
        case rateLimited
        case httpStatus(Int)
        case invalidPayload
        case network(String)

        var localizedMessage: String {
            switch self {
            case .noReleases:
                T("No published releases found on GitHub yet.",
                  "GitHub 仓库暂无已发布的版本。")
            case .rateLimited:
                T("GitHub API rate limit reached. Open the Releases page directly.",
                  "已达到 GitHub API 访问频率限制，请直接前往发布页查看。")
            case .httpStatus(let code):
                T("GitHub returned HTTP \(code). Please try again later.",
                  "GitHub 返回异常状态码（HTTP \(code)），请稍后重试。")
            case .invalidPayload:
                T("Could not read release information from GitHub.",
                  "无法解析 GitHub 返回的版本信息。")
            case .network(let detail):
                T("Unable to reach GitHub: \(detail)",
                  "无法连接 GitHub：\(detail)")
            }
        }
    }

    enum State: Equatable {
        case idle
        case checking
        case upToDate(latestVersion: String, checkedAt: Date)
        case updateAvailable(ReleaseInfo)
        case failed(String)
    }

    @Published private(set) var state: State = .idle

    var currentVersion: String {
        AppVersion.normalize(AppVersion.current ?? "1.0.0")
    }

    var hasUpdate: Bool {
        if pending != nil { return true }
        if case .updateAvailable = state { return true }
        return false
    }

    var availableRelease: ReleaseInfo? {
        if case .updateAvailable(let info) = state { return info }
        return nil
    }

    var isChecking: Bool {
        if case .checking = state { return true }
        return false
    }

    private init() {}

    @Published private(set) var folder = UserDefaults.standard.url(forKey: "folioUpdateFolder")
    @Published var checkOnLaunch = UserDefaults.standard.bool(forKey: "checkUpdateFolderOnLaunch") {
        didSet {
            UserDefaults.standard.set(checkOnLaunch, forKey: "checkUpdateFolderOnLaunch")
            if !checkOnLaunch { schedule.launchDue = false }
            scheduleCheck()
        }
    }
    @Published var periodic = UserDefaults.standard.bool(forKey: "checkUpdateFolderDaily") {
        didSet {
            UserDefaults.standard.set(periodic, forKey: "checkUpdateFolderDaily")
            scheduleCheck()
        }
    }
    private var dailyTimer: Timer?
    private var wakeObserver: NSObjectProtocol?
    private var schedule = FolderCheckSchedule()
    private var checkingFolder = false
    private let successDatesKey = "folioUpdateFolderCheckDates"
    @Published private(set) var lastFolderCheck: Date?
    @Published private(set) var nextFolderCheck: Date?
    @Published private(set) var history: [UpdateHistory] = []
    @Published private(set) var notes: String?
    @Published private(set) var monitoring = false
    @Published private(set) var pending: UpdatePlan?
    @Published private(set) var installing = false
    @Published private(set) var message: String?
    @Published private(set) var lastResult = try? String(contentsOf: Paths.support.appendingPathComponent("LastUpdate.txt"), encoding: .utf8)

    var upcomingVersion: String? { pending?.new.version ?? availableRelease?.version }
    var busy: Bool { isChecking || installing || monitoring }

    func checkForUpdates() {
        guard !busy, pending == nil else { return }
        if let folder { check(source: folder, isFolder: true) }
        else { choose(folder: false) }
    }

    func choose(folder selectingFolder: Bool) {
        guard !busy, pending == nil else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = selectingFolder
        panel.canChooseFiles = !selectingFolder
        panel.allowsMultipleSelection = false
        panel.resolvesAliases = true
        panel.prompt = selectingFolder ? T("Use Folder", "使用此文件夹") : T("Verify", "校验更新")
        panel.message = selectingFolder
            ? T("Use the folder that receives signed Folio release ZIPs.", "选择接收 Folio 更新 ZIP 的共享文件夹或同步目录。")
            : T("Select a signed Folio ZIP or Folio.app from a mounted disk image.", "选择签名版 ZIP 或已挂载镜像里的 Folio.app。")
        if !selectingFolder { panel.allowedContentTypes = [.zip, .applicationBundle] }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        if selectingFolder {
            folder = url
            schedule = FolderCheckSchedule()
            UserDefaults.standard.set(url, forKey: "folioUpdateFolder")
            scheduleCheck()
        }
        check(source: url, isFolder: selectingFolder)
    }

    func disconnect() {
        guard !busy else { return }
        discard()
        state = .idle
        message = nil
        checkOnLaunch = false
        periodic = false
        folder = nil
        schedule = FolderCheckSchedule()
        scheduleCheck()
        UserDefaults.standard.removeObject(forKey: "folioUpdateFolder")
    }

    func refreshResult() {
        lastResult = try? String(contentsOf: Paths.support.appendingPathComponent("LastUpdate.txt"), encoding: .utf8)
    }

    private var folderCheckDates: [String: Date] {
        UserDefaults.standard.dictionary(forKey: successDatesKey) as? [String: Date] ?? [:]
    }

    private func scheduleCheck() {
        dailyTimer?.invalidate()
        dailyTimer = nil
        nextFolderCheck = nil
        lastFolderCheck = folder.flatMap { folderCheckDates[FolderCheckSchedule.key(for: $0)] }
        let now = Date()
        guard folder != nil, !checkingFolder, pending == nil,
              let due = schedule.due(lastSuccess: lastFolderCheck, periodic: periodic, now: now) else { return }
        // Allow startup and wake processing to settle. No shared volume access on the main thread.
        let delay = max(2, due.timeIntervalSince(now))
        nextFolderCheck = now.addingTimeInterval(delay)
        let timer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self, self.dailyTimer === timer, let folder = self.folder else { return }
                if self.busy || self.pending != nil {
                    self.schedule.failed(at: Date(), transient: true)
                    self.scheduleCheck()
                } else {
                    self.check(source: folder, isFolder: true, automatic: true)
                }
            }
        }
        timer.tolerance = min(delay * 0.05, 60)
        dailyTimer = timer
    }

    private func recordSuccess(in folder: URL) {
        var dates = folderCheckDates
        dates[FolderCheckSchedule.key(for: folder)] = Date()
        UserDefaults.standard.set(dates, forKey: successDatesKey)
        schedule = FolderCheckSchedule()
    }

    func refreshHistory() {
        refreshResult()
        let root = Paths.support
        Task { history = await Task.detached(priority: .utility) { UpdateHistory.list(root) }.value }
    }

    func startIfEnabled() {
        if wakeObserver == nil {
            wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.scheduleCheck() }
            }
        }
        schedule.launchDue = folder != nil && checkOnLaunch
        scheduleCheck()
        guard let id = UpdateHelper.healthID else { return }
        let root = Paths.support
        let attempt = root.appendingPathComponent("Updates/\(id.uuidString)")
        guard FileManager.default.fileExists(atPath: attempt.appendingPathComponent("approved.json").path) else { return }
        monitoring = true
        let settings = try? Settings.shared.backupData()
        let installed = Bundle.main.bundleURL
        Task {
            // The 1.3.0 updater and command-line bridge have no settings exporter.
            // Capture the unchanged preferences when the new process first starts.
            let legacy = await Task.detached(priority: .utility) { () -> UpdateHistory? in
                guard let plan = try? UpdatePlan.approved(id: id, root: root),
                      (try? SignedRelease.inspect(installed)) == plan.new else { return nil }
                if let settings { try? plan.storeSettings(settings, root: root) }
                return try? plan.history(root)
            }.value
            // A 1.3.0 helper removes its staging folder after the shorter grace
            // period. Index its backup only after it has committed the upgrade.
            for _ in 0..<70 {
                try? await Task.sleep(for: .seconds(1))
                if !FileManager.default.fileExists(atPath: attempt.path) {
                    if let legacy {
                        await Task.detached(priority: .utility) {
                            if (try? UpdateHistory.read(id, root: root)) == nil,
                               (try? SignedRelease.inspect(installed)) == legacy.installed {
                                if (try? legacy.register(root)) != nil { UpdateHistory.prune(root) }
                            }
                        }.value
                    }
                    break
                }
            }
            monitoring = false
            refreshHistory()
        }
    }

    func restore(_ entry: UpdateHistory) {
        guard !busy, pending == nil else { return }
        state = .checking
        message = T("Rechecking local backup…", "正在复验本机备份…")
        let installed = Bundle.main.bundleURL, root = Paths.support
        Task {
            do {
                pending = try await Task.detached(priority: .userInitiated) {
                    try UpdatePlan.location(installed)
                    return try UpdatePlan.prepareRestore(target: installed, root: root, id: entry.id)
                }.value
                state = .idle
            } catch { state = .failed(error.localizedDescription) }
            message = nil
        }
    }

    private func releaseNotes(_ plan: UpdatePlan?) -> String? {
        guard let plan else { return nil }
        let url = plan.staged(Paths.support).appendingPathComponent("Contents/Resources/ReleaseNotes.txt")
        guard let info = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
              info.isRegularFile == true, let bytes = info.fileSize, bytes <= 16_384 else { return nil }
        return try? String(contentsOf: url, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func discard() {
        guard !installing, let plan = pending else { return }
        pending = nil
        notes = nil
        try? FileManager.default.removeItem(at: plan.directory(Paths.support))
        message = nil
        scheduleCheck()
    }

    private func check(source: URL, isFolder: Bool, automatic: Bool = false) {
        guard !busy, pending == nil else { return }
        if isFolder {
            checkingFolder = true
            scheduleCheck()
        }
        state = .checking
        message = T("Verifying version, signatures and architectures…", "正在校验版本、证书和处理器架构…")
        let installed = Bundle.main.bundleURL, current = currentVersion, root = Paths.support
        Task {
            defer {
                if isFolder { checkingFolder = false }
                scheduleCheck()
            }
            do {
                let plan = try await Task.detached(priority: automatic ? .utility : .userInitiated) { () -> UpdatePlan? in
                    if isFolder {
                        return try await FolderZIP.prepare(directory: source, after: current, installed: installed, root: root)
                    }
                    try UpdatePlan.location(installed)
                    return try UpdatePlan.prepare(target: installed, source: source, root: root)
                }.value
                if isFolder { recordSuccess(in: source) }
                pending = plan
                notes = releaseNotes(plan)
                state = .idle
                message = plan == nil ? T("No newer Folio ZIP in this folder.", "此文件夹中没有更高版本的 Folio 更新包。") : nil
            } catch {
                if isFolder {
                    schedule.failed(at: Date(), transient: FolderCheckSchedule.retryable(error))
                    if schedule.failures > 0 && (periodic || schedule.launchDue) {
                        state = .idle
                        message = T("Folder or ZIP not ready. Folio will check again shortly.",
                                    "共享目录或更新包尚未就绪，稍后将自动重试。")
                        return
                    }
                }
                message = nil
                state = .failed(error.localizedDescription)
            }
        }
    }

    func install() {
        guard !busy, !FolderSync.shared.applying, let plan = pending, ShaderEditingGuard.shared.canProceed() else { return }
        installing = true
        message = T("Backing up and verifying the current version…", "正在备份并复验当前版本…")
        let installed = Bundle.main.bundleURL, root = Paths.support
        Task {
            do {
                let settings = try Settings.shared.backupData()
                try await Task.detached(priority: .userInitiated) {
                    try UpdatePlan.location(installed)
                    try plan.authorize(target: installed, root: root, settings: settings)
                }.value
                guard ShaderEditingGuard.shared.canProceed() else {
                    installing = false
                    discard()
                    return
                }
                try UpdateHelper.start(plan)
                NSApp.terminate(nil)
            } catch {
                installing = false
                discard()
                state = .failed(error.localizedDescription)
            }
        }
    }

    func showBackups() {
        let url = Paths.support.appendingPathComponent("Backups", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        NSWorkspace.shared.open(url)
    }

    func checkGitHub() {
        guard !busy, pending == nil else { return }
        message = nil
        state = .checking
        let current = currentVersion
        Task {
            let result = await Self.fetchLatestRelease(userAgentVersion: current)
            switch result {
            case .success(let release):
                if AppVersion.compare(current, release.version) == .orderedAscending {
                    state = .updateAvailable(release)
                } else {
                    state = .upToDate(latestVersion: release.version, checkedAt: Date())
                }
            case .failure(let error):
                state = .failed(error.localizedMessage)
            }
        }
    }

    func openDownload(_ release: ReleaseInfo) {
        NSWorkspace.shared.open(release.downloadURL ?? release.pageURL)
    }

    func openReleasesPage(_ release: ReleaseInfo? = nil) {
        NSWorkspace.shared.open(release?.pageURL ?? Self.releasesPageURL)
    }

    // MARK: Network

    nonisolated static func fetchLatestRelease(userAgentVersion: String = AppVersion.current ?? "1.0.0") async -> Result<ReleaseInfo, UpdateError> {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 12
        config.timeoutIntervalForResource = 15
        config.waitsForConnectivity = false
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }

        var request = URLRequest(url: latestAPIURL)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        request.setValue("Folio/\(userAgentVersion) (macOS)", forHTTPHeaderField: "User-Agent")

        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                return .failure(.invalidPayload)
            }
            switch http.statusCode {
            case 200:
                break
            case 404:
                return .failure(.noReleases)
            case 403, 429:
                return .failure(.rateLimited)
            default:
                return .failure(.httpStatus(http.statusCode))
            }

            let decoded = try JSONDecoder().decode(GitHubReleasePayload.self, from: data)
            let version = AppVersion.normalize(decoded.tagName)
            guard !version.isEmpty else { return .failure(.invalidPayload) }

            let pageURL = safePage(decoded.htmlURL) ?? releasesPageURL
            let asset = pickPreferredAsset(from: decoded.assets)
            let downloadURL = asset.flatMap { safePage($0.browserDownloadURL) }
            let publishedAt = decoded.publishedAt.flatMap(parseISO8601)
            let title = decoded.name?.trimmingCharacters(in: .whitespacesAndNewlines)
            let notes = (decoded.body ?? "").trimmingCharacters(in: .whitespacesAndNewlines)

            let info = ReleaseInfo(
                version: version,
                tagName: decoded.tagName,
                title: (title?.isEmpty == false ? title! : "Folio \(decoded.tagName)"),
                notes: notes,
                pageURL: pageURL,
                downloadURL: downloadURL,
                assetName: asset?.name,
                assetSize: asset?.size,
                publishedAt: publishedAt
            )
            return .success(info)
        } catch let err as DecodingError {
            log.error("update decode error: \(String(describing: err))")
            return .failure(.invalidPayload)
        } catch {
            return .failure(.network(error.localizedDescription))
        }
    }

    private nonisolated static func safePage(_ string: String) -> URL? {
        guard let url = URL(string: string), url.scheme == "https", url.host == "github.com",
              url.path.hasPrefix("/\(repoSlug)/releases/") else { return nil }
        return url
    }

    private nonisolated static func pickPreferredAsset(from assets: [GitHubAssetPayload]) -> GitHubAssetPayload? {
        #if arch(arm64)
        let hostArch = "arm64"
        #else
        let hostArch = "x86_64"
        #endif

        func score(_ asset: GitHubAssetPayload) -> Int {
            let lower = asset.name.lowercased()
            let isDMG = lower.hasSuffix(".dmg")
            let isZIP = lower.hasSuffix(".zip")
            guard isDMG || isZIP else { return -1 }

            var s = isZIP ? 200 : 100
            if lower.contains("universal") {
                s += 30
            } else if lower.contains(hostArch) {
                s += 20
            } else if lower.contains("arm64") || lower.contains("x86_64") {
                s += 1
            } else {
                s += 10
            }
            return s
        }

        return assets
            .filter { score($0) >= 0 }
            .max { score($0) < score($1) }
    }

    private nonisolated static func parseISO8601(_ raw: String) -> Date? {
        let withFrac = ISO8601DateFormatter()
        withFrac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = withFrac.date(from: raw) { return d }
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        return plain.date(from: raw)
    }

    private struct GitHubReleasePayload: Decodable, Sendable {
        let tagName: String
        let name: String?
        let body: String?
        let htmlURL: String
        let publishedAt: String?
        let assets: [GitHubAssetPayload]

        enum CodingKeys: String, CodingKey {
            case tagName = "tag_name"
            case name
            case body
            case htmlURL = "html_url"
            case publishedAt = "published_at"
            case assets
        }
    }

    private struct GitHubAssetPayload: Decodable, Sendable {
        let name: String
        let size: Int64
        let browserDownloadURL: String

        enum CodingKeys: String, CodingKey {
            case name
            case size
            case browserDownloadURL = "browser_download_url"
        }
    }
}
