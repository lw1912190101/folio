import AppKit
import Foundation

/// Manual-only GitHub Releases update checker. Never makes background network requests on launch.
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

    func checkForUpdates() {
        guard !isChecking else { return }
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

            let pageURL = URL(string: decoded.htmlURL) ?? releasesPageURL
            let asset = pickPreferredAsset(from: decoded.assets)
            let downloadURL = asset.flatMap { URL(string: $0.browserDownloadURL) }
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

            var s = isDMG ? 200 : 100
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
