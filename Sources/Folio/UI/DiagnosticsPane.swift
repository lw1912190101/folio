import AppKit
import Metal
import SwiftUI

/// Permissions health, live Metal GPU / cache telemetry, shader benchmark runner, and window activity log.
struct DiagnosticsPane: View {
    @ObservedObject private var engine = ExitEngine.shared
    @ObservedObject private var library = EffectLibrary.shared
    @ObservedObject private var updater = UpdateChecker.shared

    @State private var ax = AX.isTrusted()
    @State private var screen = SnapshotService.hasPermission
    @State private var cacheCount = 0
    @State private var cacheMB: Double = 0
    @State private var benchRunning = false
    @State private var benchResults: [(id: String, name: String, ms: Double)] = []

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                permissionsSection
                updatesSection
                telemetrySection
                activitySection
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 22)
        }
        .task {
            while !Task.isCancelled {
                refreshLiveStats()
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    // MARK: Permissions

    private var permissionsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            StudioSectionHeader(
                T("System Permissions", "系统权限状态"),
                subtitle: T("Window snapshots stay strictly in memory. Network is used only when you manually check for updates.",
                            "窗口截图仅暂存内存且用完即释；仅在你手动点击检查更新时访问 GitHub。"),
                symbol: "lock.shield"
            )

            StudioCard {
                VStack(spacing: 14) {
                    PermissionCardRow(
                        granted: ax,
                        required: true,
                        title: T("Accessibility", "辅助功能"),
                        detail: T("Detects windows opening, closing and minimizing, and holds ⌘W / ⌘Q / ⌘M briefly for the true last frame.",
                                  "感知窗口打开、关闭与最小化，并在按下 ⌘W / ⌘Q / ⌘M 时短暂停留拍下真实最后一帧。"),
                        action: {
                            _ = AX.isTrusted(prompt: true)
                            openPrefs("x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
                        }
                    )
                    Divider().opacity(0.5)
                    PermissionCardRow(
                        granted: screen,
                        required: false,
                        title: T("Screen Recording", "屏幕录制"),
                        detail: T("Optional: captures the real window surface instead of an app-icon stand-in card.",
                                  "可选：开启后动效从窗口真实画面开始，未开启时将使用带 App 图标的磨砂卡片代替。"),
                        action: {
                            SnapshotService.requestPermission()
                            openPrefs("x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")
                        }
                    )
                    if !screen || !ax {
                        Divider().opacity(0.5)
                        HStack {
                            Text(T("After toggling macOS permissions, relaunch Folio so the change takes effect.",
                                   "在系统设置中勾选权限后，可一键重启 Folio 使权限立即生效。"))
                                .font(.caption).foregroundStyle(.secondary)
                            Spacer()
                            Button { Relaunch.relaunchCurrentApp() } label: {
                                Label(T("Relaunch Folio", "重新启动 Folio"), systemImage: "arrow.clockwise")
                            }
                            .controlSize(.small)
                        }
                    }
                }
            }
        }
    }

    // MARK: Software Updates

    private var updatesSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            StudioSectionHeader(
                T("Software Updates", "软件更新"),
                subtitle: T("Manually check GitHub Releases for new versions of Folio — zero background polling.",
                            "仅在你手动点击时检测 GitHub Releases 新版本，后台零联网。"),
                symbol: "arrow.triangle.2.circlepath"
            ) {
                Button {
                    updater.openReleasesPage(updater.availableRelease)
                } label: {
                    Label("GitHub Releases", systemImage: "arrow.up.right.square")
                }
                .controlSize(.small)
            }

            StudioCard {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(alignment: .center, spacing: 12) {
                        FolioEmblemView(size: 36, active: true)

                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                Text("Folio v\(updater.currentVersion)")
                                    .font(.system(size: 13.5, weight: .semibold))
                                updateStatusBadge
                            }
                            updateStatusCaption
                        }

                        Spacer(minLength: 10)

                        updateActionControls
                    }

                    if case .updateAvailable(let info) = updater.state {
                        Divider().opacity(0.5)
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(spacing: 8) {
                                if let asset = info.assetName {
                                    Label(asset + (info.formattedSize.map { " · \($0)" } ?? ""),
                                          systemImage: "shippingbox")
                                        .font(.caption.weight(.medium))
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                if let published = info.publishedAt {
                                    Text("· " + DateFormatter.localizedString(from: published, dateStyle: .medium, timeStyle: .none))
                                        .font(.caption)
                                        .foregroundStyle(.tertiary)
                                }
                                Spacer(minLength: 6)
                                Button(T("Release Page", "查看发布页")) {
                                    updater.openReleasesPage(info)
                                }
                                .buttonStyle(.link)
                                .font(.caption)
                            }

                            if !info.notes.isEmpty {
                                ScrollView {
                                    Text(info.notes)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .textSelection(.enabled)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                }
                                .frame(maxHeight: 108)
                                .padding(10)
                                .background(
                                    RoundedRectangle(cornerRadius: Studio.innerRadius, style: .continuous)
                                        .fill(Color.primary.opacity(0.04))
                                )
                            }
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var updateStatusBadge: some View {
        switch updater.state {
        case .idle:
            Text(T("Manual Check", "手动检测"))
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 6).padding(.vertical, 1.5)
                .background(Capsule().fill(Color.primary.opacity(0.08)))
        case .checking:
            Text(T("Checking…", "检测中…"))
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.blue)
                .padding(.horizontal, 6).padding(.vertical, 1.5)
                .background(Capsule().fill(Color.blue.opacity(0.15)))
        case .upToDate:
            Text(T("Up to Date", "已是最新"))
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.green)
                .padding(.horizontal, 6).padding(.vertical, 1.5)
                .background(Capsule().fill(Color.green.opacity(0.15)))
        case .updateAvailable(let info):
            Text(T("v\(info.version) Available", "发现 v\(info.version)"))
                .font(.caption2.weight(.semibold))
                .foregroundStyle(Studio.coral)
                .padding(.horizontal, 6).padding(.vertical, 1.5)
                .background(Capsule().fill(Studio.coral.opacity(0.16)))
        case .failed:
            Text(T("Check Failed", "检测失败"))
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.orange)
                .padding(.horizontal, 6).padding(.vertical, 1.5)
                .background(Capsule().fill(Color.orange.opacity(0.16)))
        }
    }

    @ViewBuilder
    private var updateStatusCaption: some View {
        switch updater.state {
        case .idle:
            Text(T("Click Check for Updates to query the latest release on GitHub.",
                   "点击右侧按钮立即检测 GitHub 最新发行版。"))
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        case .checking:
            Text(T("Connecting to GitHub Releases…",
                   "正在连接 GitHub Releases 获取最新版本信息…"))
                .font(.caption).foregroundStyle(.secondary)
        case .upToDate(let latest, let checkedAt):
            Text(T("Latest release is v\(latest) · Checked at \(Self.timeFormatter.string(from: checkedAt))",
                   "当前已是最新版本（v\(latest)）· 检测于 \(Self.timeFormatter.string(from: checkedAt))"))
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        case .updateAvailable(let info):
            Text(T("Folio v\(info.version) is ready to download from GitHub Releases.",
                   "检测到新版本 Folio v\(info.version)，可一键前往下载安装包。"))
                .font(.caption).foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
        case .failed(let message):
            Text(message)
                .font(.caption).foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private var updateActionControls: some View {
        switch updater.state {
        case .checking:
            Button {} label: {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text(T("Checking…", "检测中…"))
                }
            }
            .controlSize(.small)
            .disabled(true)
        case .updateAvailable(let info):
            HStack(spacing: 6) {
                Button {
                    updater.checkForUpdates()
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .controlSize(.small)
                .help(T("Check Again", "重新检测"))

                Button {
                    updater.openDownload(info)
                } label: {
                    Label(T("Download", "下载更新"), systemImage: "arrow.down.circle.fill")
                }
                .buttonStyle(.borderedProminent)
                .tint(Studio.coral)
                .controlSize(.small)
            }
        case .idle, .upToDate, .failed:
            Button {
                updater.checkForUpdates()
            } label: {
                Label(T("Check for Updates", "检查更新"), systemImage: "arrow.triangle.2.circlepath")
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
        }
    }

    // MARK: Telemetry & GPU Benchmark

    private var telemetrySection: some View {
        let readyCount = library.effects.filter(\.isReady).count
        let gpuName = Renderer.shared.device.name

        return VStack(alignment: .leading, spacing: 12) {
            StudioSectionHeader(
                T("Engine & GPU Health", "引擎与 GPU 状态"),
                symbol: "cpu"
            ) {
                HStack(spacing: 8) {
                    Button {
                        engine.snapshots.clearCache()
                        refreshLiveStats()
                    } label: {
                        Label(T("Clear Cache", "清空截图缓存"), systemImage: "trash")
                    }
                    .controlSize(.small)
                    .disabled(cacheCount == 0)

                    Button { runBenchmark() } label: {
                        if benchRunning {
                            ProgressView().controlSize(.small)
                        } else {
                            Label(T("Benchmark GPU", "测试全部着色器帧耗时"), systemImage: "gauge.with.needle")
                        }
                    }
                    .controlSize(.small)
                    .disabled(benchRunning)
                }
            }

            LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
                MetricTile(symbol: "cpu.fill", tint: .purple,
                           label: T("Metal Device", "Metal 显卡"),
                           value: gpuName)
                MetricTile(symbol: "sparkles", tint: .blue,
                           label: T("Compiled Shaders", "已编译着色器"),
                           value: "\(readyCount) / \(library.effects.count)")
                MetricTile(symbol: "memorychip", tint: .teal,
                           label: T("Snapshot Cache", "显存截图缓存"),
                           value: String(format: "%d · %.1f MB", cacheCount, cacheMB))
                MetricTile(symbol: "bolt.circle", tint: engine.interceptor.isRunning ? .green : .secondary,
                           label: T("Event Tap", "快捷键捕获器"),
                           value: engine.interceptor.isRunning ? T("Active", "运行中") : T("Standby", "待机"))
            }

            if !benchResults.isEmpty {
                StudioCard(padding: 14) {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text(T("Retina GPU Frame Time (2560×1600 · 120 Hz budget = 8.3 ms)",
                                   "Retina GPU 单帧耗时（2560×1600 · 120 Hz 预算 8.3 ms）"))
                                .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                            Spacer()
                            Button(T("Hide", "收起")) { benchResults = [] }
                                .buttonStyle(.borderless).font(.caption)
                        }
                        ForEach(benchResults, id: \.id) { row in
                            HStack(spacing: 10) {
                                Text(row.name).font(.caption.weight(.medium)).frame(width: 110, alignment: .leading).lineLimit(1)
                                GeometryReader { geo in
                                    let frac = min(row.ms / 10.0, 1.0)
                                    ZStack(alignment: .leading) {
                                        Capsule().fill(Color.primary.opacity(0.08))
                                        Capsule().fill(row.ms <= 8.3 ? Color.green : Color.orange)
                                            .frame(width: max(geo.size.width * frac, 4))
                                    }
                                }
                                .frame(height: 6)
                                Text(String(format: "%.2f ms", row.ms))
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(row.ms <= 8.3 ? Color.secondary : Color.orange)
                                    .frame(width: 62, alignment: .trailing)
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: Live Activity Log

    private var activitySection: some View {
        VStack(alignment: .leading, spacing: 12) {
            StudioSectionHeader(
                T("Live Window Activity", "实时窗口事件日志"),
                subtitle: T("Shows what played and why any window was skipped.",
                            "记录最近触发的窗口动效（实景/卡片）及跳过原因，便于排查。"),
                symbol: "waveform.path.ecg"
            ) {
                if !engine.recentActivity.isEmpty {
                    Button(T("Clear", "清空")) { engine.clearActivity() }
                        .controlSize(.small)
                }
            }

            StudioCard(padding: 12) {
                if engine.recentActivity.isEmpty {
                    HStack(spacing: 10) {
                        Image(systemName: "clock").foregroundStyle(.tertiary)
                        Text(T("No window events recorded yet. Open or close a window to inspect live diagnostics.",
                               "暂无记录。关闭、最小化或打开任意窗口后这里会实时显示诊断详情。"))
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    .padding(6)
                } else {
                    VStack(spacing: 7) {
                        ForEach(engine.recentActivity) { item in
                            HStack(spacing: 8) {
                                Image(systemName: item.skipReason == nil ? "checkmark.circle.fill" : "minus.circle.fill")
                                    .foregroundStyle(item.skipReason == nil ? .green : .secondary)
                                    .font(.caption)
                                Text(Self.timeFormatter.string(from: item.time))
                                    .font(.caption.monospacedDigit()).foregroundStyle(.tertiary)
                                Text(item.appName).font(.callout.weight(.medium)).lineLimit(1)
                                Text(item.event.title).font(.caption).foregroundStyle(.secondary)
                                Spacer()
                                if let reason = item.skipReason {
                                    Text(reason).font(.caption).foregroundStyle(.orange)
                                } else if let effect = item.effectName {
                                    Text(effect).font(.caption.weight(.medium))
                                    Text(item.hasSnapshot ? T("Live", "实景") : T("Card", "卡片"))
                                        .font(.caption2.weight(.semibold))
                                        .padding(.horizontal, 6).padding(.vertical, 1.5)
                                        .background(Capsule().fill((item.hasSnapshot ? Color.green : Color.orange).opacity(0.18)))
                                }
                            }
                            .padding(.horizontal, 4)
                            if item.id != engine.recentActivity.last?.id { Divider().opacity(0.4) }
                        }
                    }
                }
            }
        }
    }

    // MARK: Actions

    private func refreshLiveStats() {
        ax = AX.isTrusted()
        screen = SnapshotService.hasPermission
        let stats = engine.snapshots.cacheStats
        cacheCount = stats.count
        cacheMB = Double(stats.bytes) / (1024 * 1024)
    }

    private func openPrefs(_ url: String) {
        if let u = URL(string: url) { NSWorkspace.shared.open(u) }
    }

    private func runBenchmark() {
        benchRunning = true
        let items: [(id: String, name: String, duration: Double, padding: CGFloat?, pipeline: MTLRenderPipelineState)] =
            library.effects.compactMap { e in
                guard let ps = e.pipeline else { return nil }
                return (e.id, e.meta.displayName, e.meta.duration, e.meta.padding, ps)
            }
        Task {
            let results: [(id: String, name: String, ms: Double)] = await Task.detached(priority: .userInitiated) {
                guard let snap = Images.demoWindow(size: CGSize(width: 720, height: 460), scale: 2),
                      let tex = Renderer.shared.makeTexture(from: snap) else { return [] }
                var out: [(String, String, Double)] = []
                for item in items {
                    let pad = (item.padding ?? 4000) * 2
                    let cw = Int(min(2560, 1440 + pad * 2)), ch = Int(min(1600, 920 + pad * 2))
                    guard let off = OffscreenRenderer(width: cw, height: ch) else { continue }
                    var u = ExitUniforms()
                    u.size = SIMD2(Float(cw), Float(ch))
                    u.win = SIMD4(Float(cw - 1440) / 2, Float(ch - 920) / 2, 1440, 920)
                    u.cursor = SIMD2(u.win.x + 30, u.win.y + 30)
                    u.duration = Float(item.duration)
                    u.scale = 2
                    u.corner = Float(Images.demoCorner * 2)
                    u.seed = 0.37
                    if let ms = off.benchmark(item.pipeline, uniforms: u, texture: tex, frames: 12) {
                        out.append((item.id, item.name, ms))
                    }
                }
                return out.sorted { $0.2 > $1.2 }
            }.value
            benchResults = results
            benchRunning = false
        }
    }
}

private struct PermissionCardRow: View {
    let granted: Bool
    let required: Bool
    let title: String
    let detail: String
    let action: () -> Void

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            ZStack {
                Circle()
                    .fill((granted ? Color.green : Color.orange).opacity(0.16))
                Image(systemName: granted ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(granted ? .green : .orange)
            }
            .frame(width: 34, height: 34)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(title).font(.system(size: 13.5, weight: .semibold))
                    Text(granted ? T("Granted", "已授权") : (required ? T("Required", "必需") : T("Optional", "可选")))
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(granted ? .green : (required ? .red : .orange))
                        .padding(.horizontal, 6).padding(.vertical, 1.5)
                        .background(Capsule().fill((granted ? Color.green : (required ? Color.red : Color.orange)).opacity(0.15)))
                }
                Text(detail)
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 10)

            if !granted {
                Button(T("Grant…", "前往开启…"), action: action)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
            }
        }
    }
}

private struct MetricTile: View {
    let symbol: String
    let tint: Color
    let label: String
    let value: String

    var body: some View {
        HStack(spacing: 11) {
            ZStack {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(tint.opacity(0.14))
                Image(systemName: symbol)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(tint)
            }
            .frame(width: 32, height: 32)

            VStack(alignment: .leading, spacing: 2) {
                Text(label).font(.caption).foregroundStyle(.secondary)
                Text(value).font(.system(size: 13, weight: .semibold)).lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.background.secondary))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.primary.opacity(0.075), lineWidth: 1))
    }
}
