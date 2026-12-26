import AppKit
import Combine
import Metal
import SwiftUI

/// Permissions health, live Metal GPU / cache telemetry, shader benchmark runner, and window activity log.
struct DiagnosticsPane: View {
    @ObservedObject private var engine = ExitEngine.shared
    @ObservedObject private var library = EffectLibrary.shared
    @State private var latency: (count: Int, p95Ms: Double?) = (0, nil)

    @State private var graphics = ResourceBudget.shared.snapshot
    @State private var visible = false
    @State private var previous: ProcessMetrics?
    @State private var cpu: Double?
    @State private var frames = WindowRenderMetrics.shared.snapshot
    @State private var history = WindowRenderMetrics.shared.history
    @State private var asOf = Date()
    @State private var refreshID = 0
    @State private var captures = (count: 0, reservedBytes: 0, backgroundCount: 0)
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
            VStack(alignment: .leading, spacing: 24) {
                Text(SettingsTab.diagnostics.title).font(Studio.heading).foregroundStyle(Studio.ink)
                permissionsSection
                UpdatePane()
                HealthCheckView()
                telemetrySection
                PerformanceHistoryView(visible: visible)
                activitySection
            }
            .padding(.horizontal, 28)
            .padding(.vertical, 18)
        }
        .onAppear { visibilityChanged() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didChangeOcclusionStateNotification)) { _ in
            visibilityChanged()
        }
        .onDisappear { visible = false }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didWakeNotification)) { _ in
            if visible { refreshID &+= 1 }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if visible { refreshID &+= 1 }
        }
        .onReceive(engine.$recentActivity.dropFirst()) { _ in
            if visible { refreshID &+= 1 }
        }
        .onReceive(WindowRenderMetrics.shared.changes
            .throttle(for: .milliseconds(250), scheduler: DispatchQueue.main, latest: true)) {
            if visible { refreshID &+= 1 }
        }
        .task(id: visible ? refreshID : -1) {
            guard visible else { previous = nil; return }
            // Sample on demand. Each burst has a settling sample, a four-second
            // reset and a final chart expiry. There is no idle sampling loop.
            refreshLiveStats()
            do {
                try await Task.sleep(for: .milliseconds(450))
                refreshLiveStats()
                guard !history.isEmpty || frames.presentationCount > 0 else { return }
                try await Task.sleep(for: .seconds(4))
                refreshLiveStats()
                guard let latest = history.last else { return }
                try await Task.sleep(for: .seconds(60 - latest.ageSeconds))
                refreshLiveStats()
            } catch { return }
        }
    }

    // MARK: Permissions

    private var permissionsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            StudioSectionHeader(
                T("System Permissions", "系统权限状态"),
                subtitle: T("Window snapshots are kept in memory only.",
                            "窗口画面仅在内存中短暂保留。")
            )

            StudioCard {
                VStack(spacing: 14) {
                    PermissionCardRow(
                        granted: ax,
                        required: true,
                        title: T("Accessibility", "辅助功能"),
                        detail: T("Detects window events and lets Folio briefly hold ⌘W or ⌘Q for capture. ⌘M always goes through immediately.",
                                  "检测窗口事件，并允许 Folio 短暂拦截 ⌘W 或 ⌘Q 以捕捉最后一帧。⌘M 始终直接放行。"),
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
                        detail: T("Optional for effects that transform window contents. Particle exits require no screenshots.",
                                  "窗口变形可使用实景截图。纯粒子退场无需截图，未授权时也能播放。"),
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

    // MARK: Telemetry & GPU Benchmark

    private var telemetrySection: some View {
        let readyCount = library.effects.filter(\.isReady).count
        let gpuName = Renderer.shared.device.name

        return VStack(alignment: .leading, spacing: 12) {
            StudioSectionHeader(
                T("Engine & GPU Health", "引擎与 GPU 状态")
            ) {
                HStack(spacing: 8) {
                    Button { refreshID &+= 1 } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .controlSize(.small)
                    .help(T("Refresh diagnostics", "刷新诊断数据"))
                    .accessibilityLabel(T("Refresh diagnostics", "刷新诊断数据"))
                    Button {
                        engine.snapshots.clearCache()
                        refreshID &+= 1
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

            StudioCard {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 12) {
                        MetricTile(label: T("Metal Device", "Metal 显卡"),
                                   value: gpuName)
                        Divider()
                        MetricTile(label: T("Ready on demand", "按需就绪"),
                                   value: "\(readyCount) / \(library.effects.count)")
                        Divider()
                        MetricTile(label: T("Snapshot Cache", "显存截图缓存"),
                                   value: String(format: "%d · %.1f MB", cacheCount, cacheMB))
                        Divider()
                        MetricTile(label: T("Event Tap", "快捷键捕获器"),
                                   value: engine.interceptor.isRunning ? T("Active", "运行中") : T("Standby", "待机"))
                    }.fixedSize(horizontal: false, vertical: true)
                    let amount = String(format: "%.1f / %d MB", Double(graphics.total) / 1_048_576, graphics.limit / 1_048_576)
                    HStack {
                        Text(T("Graphics budget  ", "图形预算  ") + amount).font(.caption.weight(.medium).monospacedDigit())
                        Spacer()
                        Button(T("Release idle resources", "回收闲置资源")) {
                            PerformanceHistory.releaseIdle()
                            refreshID &+= 1
                        }.controlSize(.small).disabled(benchRunning || UpdateChecker.shared.monitoring)
                    }
                    let parts = [graphics.capture, graphics.render, graphics.thumbnail].map {
                        String(format: "%.1f", Double($0) / 1_048_576)
                    }
                    Text(T("Capture \(parts[0]) · Animation \(parts[1]) · Previews \(parts[2]) MB (estimates)",
                           "截图 \(parts[0]) · 动画 \(parts[1]) · 缩略图 \(parts[2]) MB（估算）"))
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    let reserved = String(format: "%.1f MB", Double(captures.reservedBytes) / 1_048_576)
                    Text(T("Captures in flight \(captures.count) · Background \(captures.backgroundCount) · Reserved \(reserved)",
                           "正在截图 \(captures.count) 个 · 其中后台 \(captures.backgroundCount) 个 · 已预留 \(reserved)"))
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
            }

            StudioCard {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 10) {
                        MetricTile(label: "Folio CPU", value: cpu.map { String(format: "%.1f%%", $0) } ?? "—")
                        Divider()
                        MetricTile(label: T("Memory", "内存占用"),
                                   value: previous?.physicalMB.map { String(format: "%.1f MB", $0) } ?? "—")
                        Divider()
                        MetricTile(label: T("Mean GPU", "GPU 平均"),
                                   value: frames.gpuMS.map { String(format: "%.2f ms", $0) } ?? "—")
                        Divider()
                        MetricTile(label: "GPU P95",
                                   value: frames.gpuP95MS.map { String(format: "%.2f ms", $0) } ?? "—")
                        Divider()
                        MetricTile(label: T("Est. drops", "估算掉帧率"),
                                   value: frames.droppedPercent.map { String(format: "%.1f%%", $0) } ?? "—")
                    }.fixedSize(horizontal: false, vertical: true)
                    let cadence = frames.actualFPS.map { String(format: "%.1f FPS", $0) } ?? "—"
                    Text(T("Presented  \(cadence) · \(frames.presentationSamples) intervals · \(frames.reducedCount) reduced frames",
                           "上屏帧率  \(cadence) · 采样 \(frames.presentationSamples) 个间隔 · 降分辨率 \(frames.reducedCount) 帧"))
                        .font(.caption.monospacedDigit()).foregroundStyle(Studio.accent)
                    Text(T("CPU per core · Live animations over 4s · \(frames.frameCount) frames · Drops estimated from submission intervals",
                           "CPU 按单核计 · 近 4 秒真实窗口动效 \(frames.frameCount) 帧 · 按提交间隔估算掉帧率"))
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }

            StudioCard(padding: 14) {
                VStack(alignment: .leading, spacing: 12) {
                    PresentationTimingView(frames: frames)
                    Text(T("The first moving frame on the main part of each window is counted. Previews and held still frames are excluded.",
                           "仅统计窗口占用面积最大屏幕上的首个动态帧，不含预览和预置静止画面。"))
                        .font(.caption).foregroundStyle(.secondary)
                    Divider()
                    RenderHistoryView(points: history, asOf: Self.timeFormatter.string(from: asOf))
                }
            }

            if let p95 = latency.p95Ms {
                Text(T("Shortcut release P95 · ", "快捷键放行延迟 P95 · ") + String(format: "%.1f ms", p95)
                     + T(" · Last \(latency.count) held shortcuts, including timeouts", " · 最近 \(latency.count) 次暂缓的快捷键，含超时"))
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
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
                            "查看真实窗口的播放方式、轻量退场和跳过原因。")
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
                                    Text(item.source.label)
                                        .help(item.sourceDetail ?? item.source.label)
                                        .font(.caption2.weight(.semibold))
                                        .padding(.horizontal, 6).padding(.vertical, 1.5)
                                        .background(Capsule().fill(item.source.tint.opacity(0.16)))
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

    private func visibilityChanged() {
        visible = NSApp.windows.contains { $0 is FolioWindow && $0.occlusionState.contains(.visible) }
            || CommandLine.arguments.contains("--snapshot-ui")
    }

    private func refreshLiveStats() {
        let now = ProcessMetrics.sample()
        if let percent = now.cpuPercent(since: previous) {
            cpu = percent
            previous = now
        } else if previous == nil {
            cpu = nil
            previous = now
        }
        graphics = ResourceBudget.shared.snapshot
        frames = WindowRenderMetrics.shared.snapshot
        history = WindowRenderMetrics.shared.history
        asOf = Date()
        PerformanceHistory.shared.process(memory: now.physicalMB, cpu: nil, at: asOf)
        captures = engine.snapshots.inFlightStats
        latency = engine.interceptor.shortcutLatency
        ax = AX.isTrusted()
        screen = SnapshotService.hasPermission
        let stats = engine.snapshots.cacheStats
        cacheCount = stats.count
        cacheMB = Double(stats.bytes) / (1024 * 1024)
    }

    private func openPrefs(_ url: String) {
        if let u = URL(string: url) { NSWorkspace.shared.open(u) }
    }

    @MainActor
    private func runBenchmark() {
        benchRunning = true
        Task {
            library.beginBenchmark()
            defer { library.endBenchmark() }
            // A normal launch intentionally leaves unassigned shaders cold.
            // Join pending compiles only for an explicit all-effects benchmark.
            library.requestAll()
            for effect in library.effects where !effect.isReady && effect.isSelectable {
                _ = await withCheckedContinuation { continuation in
                    library.whenReady(effect) { continuation.resume(returning: $0) }
                }
            }
            let items: [(id: String, name: String, duration: Double, padding: CGFloat?, pipeline: MTLRenderPipelineState, params: SIMD4<Float>)] =
                library.effects.compactMap { e in
                    guard let ps = e.pipeline else { return nil }
                    return (e.id, e.meta.displayName, e.meta.duration, e.meta.padding, ps, EffectParameters.values(for: e))
                }
            let results: [(id: String, name: String, ms: Double)] = await Task.detached(priority: .userInitiated) {
                guard let snap = Images.demoWindow(size: CGSize(width: 720, height: 460), scale: 2),
                      let tex = Renderer.shared.makeTexture(from: snap) else { return [] }
                var out: [(String, String, Double)] = []
                for item in items {
                    let pad = (item.padding ?? 4000) * 2
                    let cw = Int(min(2560, 1440 + pad * 2)), ch = Int(min(1600, 920 + pad * 2))
                    guard let off = OffscreenRenderer(width: cw, height: ch) else { continue }
                    var u = ExitUniforms()
                    u.params = item.params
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
            refreshID &+= 1
        }
    }
}

private extension ActivityEntry.Source {
    var label: String {
        switch self {
        case .snapshot: T("Snapshot", "实景")
        case .effectOnly: T("Effect only", "纯特效")
        case .placeholder: T("Stand-in", "占位卡片")
        case .lightweight: T("Lightweight", "轻量")
        }
    }

    var tint: Color {
        switch self {
        case .snapshot: .green
        case .effectOnly: Studio.accent
        case .placeholder: .orange
        case .lightweight: Studio.accent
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
    let label: String
    let value: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            Text(value)
                .font(.system(size: 14, weight: .semibold).monospacedDigit())
                .foregroundStyle(Studio.ink)
                .lineLimit(1).minimumScaleFactor(0.82)
                .help(value)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
