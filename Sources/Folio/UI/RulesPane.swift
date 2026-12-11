import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Rules & Scenarios Studio: capture tuning, smart playback conditions, per-app custom effects, and exclusions.
struct RulesPane: View {
    @ObservedObject private var settings = Settings.shared
    @ObservedObject private var library = EffectLibrary.shared
    @State private var dropExcludedTargeted = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                captureSection
                conditionsSection
                perAppSection
                excludedSection
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 22)
        }
    }

    // MARK: Capture Engine

    private var captureSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            StudioSectionHeader(
                T("Snapshot Capture", "最后一帧捕获引擎"),
                subtitle: T("Controls how Folio grabs the window's final frame right before it disappears.",
                            "控制 Folio 如何在窗口消失瞬间获取真实画面。"),
                symbol: "camera.aperture"
            )
            StudioCard {
                VStack(spacing: 12) {
                    StudioToggleRow(
                        symbol: "bolt.shield.fill",
                        tint: .blue,
                        title: T("Precise last frame", "精确最后一帧"),
                        detail: T("Briefly holds ⌘W, ⌘Q, ⌘M and close-button clicks to capture the exact frame. Rapid tab closes are skipped automatically.",
                                  "按下 ⌘W / ⌘Q / ⌘M 或点击关闭按钮时极短暂停留拍下最后一帧；连续快速关标签页时会自动放行不卡顿。"),
                        isOn: $settings.preciseCapture
                    )
                    Divider().opacity(0.5)
                    StudioToggleRow(
                        symbol: "arrow.triangle.2.circlepath",
                        tint: .teal,
                        title: T("Keep the front window's picture fresh", "后台刷新前台窗口画面"),
                        detail: T("Re-captures the focused window every few seconds so windows closed programmatically also animate from a recent frame.",
                                  "每隔几秒刷新一次当前窗口快照，让程序自行关闭的窗口也能使用最新画面。"),
                        isOn: $settings.refreshFocused
                    )
                }
            }
        }
    }

    // MARK: Smart Conditions

    private var conditionsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            StudioSectionHeader(
                T("Smart Conditions", "智能播放条件"),
                symbol: "wand.and.rays"
            )
            StudioCard {
                VStack(spacing: 12) {
                    StudioToggleRow(
                        symbol: "figure.walk.motion",
                        tint: .purple,
                        title: T("Respect macOS Reduce Motion", "遵循系统“减弱动态效果”"),
                        detail: T("Automatically stays still whenever macOS Reduce Motion is turned on.",
                                  "系统开启“减弱动态效果”时自动停止播放一切窗口动画。"),
                        isOn: $settings.respectReduceMotion
                    )
                    Divider().opacity(0.5)
                    StudioToggleRow(
                        symbol: "arrow.up.left.and.arrow.down.right",
                        tint: .indigo,
                        title: T("Skip full-screen windows", "跳过全屏窗口"),
                        detail: T("Avoids playing animations when closing or quitting full-screen Spaces.",
                                  "关闭或退出全屏应用时不播放动画。"),
                        isOn: $settings.skipFullscreen
                    )
                    Divider().opacity(0.5)
                    StudioToggleRow(
                        symbol: "battery.25percent",
                        tint: .orange,
                        title: T("Pause in Low Power Mode", "低电量模式自动暂停"),
                        detail: T("Saves GPU power automatically while macOS Low Power Mode is active.",
                                  "Mac 处于低电量模式时自动暂停渲染与后台轮询。"),
                        isOn: $settings.pauseInLowPowerMode
                    )
                    Divider().opacity(0.5)
                    HStack(spacing: 12) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(Color.secondary.opacity(0.14))
                            Image(systemName: "aspectratio")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(.secondary)
                        }
                        .frame(width: 28, height: 28)

                        VStack(alignment: .leading, spacing: 2) {
                            Text(T("Ignore windows smaller than", "忽略小于此尺寸的窗口"))
                                .font(.system(size: 13, weight: .medium))
                            Text(T("Skips tiny popovers, alerts, and utility inspectors.", "跳过小弹窗、浮层与工具检查器。"))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 12)
                        Slider(value: $settings.minWindowSize, in: 40...600, step: 10)
                            .frame(width: 160)
                        Text("\(Int(settings.minWindowSize)) pt")
                            .font(.system(size: 12.5, weight: .semibold).monospacedDigit())
                            .frame(width: 54, alignment: .trailing)
                    }
                    .padding(.vertical, 2)
                }
            }
        }
    }

    // MARK: Per-App Custom Effects

    private var perAppSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            StudioSectionHeader(
                T("Per-App Custom Effects", "按 App 定制专属特效"),
                subtitle: T("Assign a dedicated close / quit / minimize effect for specific apps.",
                            "为特定应用（如终端、访达、浏览器）指定专属退场动效。"),
                symbol: "app.badge.checkmark"
            ) {
                HStack(spacing: 8) {
                    Menu(T("Add Running App", "添加运行中 App")) {
                        ForEach(availableApps(excluding: Set(settings.appOverrides.keys)), id: \.self) { b in
                            Button(appName(b)) { addOverride(b) }
                        }
                    }
                    .controlSize(.small)
                    Button(T("Choose…", "选择…")) { chooseApp { addOverride($0) } }
                        .controlSize(.small)
                }
            }

            StudioCard(padding: 12) {
                if settings.appOverrides.isEmpty {
                    HStack(spacing: 10) {
                        Image(systemName: "sparkles.rectangle.stack").foregroundStyle(.tertiary)
                        Text(T("No per-app rules yet. Every app uses your default Overview assignments.",
                               "暂未设置单 App 规则，所有应用默认遵循总览中的配置。"))
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    .padding(6)
                } else {
                    let sortedKeys = settings.appOverrides.keys.sorted { appName($0).localizedCompare(appName($1)) == .orderedAscending }
                    let readyClose = library.readyEffects(for: .close)
                    VStack(spacing: 8) {
                        ForEach(sortedKeys, id: \.self) { bundleID in
                            let currentOverride = settings.appOverrides[bundleID] ?? .random
                            HStack(spacing: 10) {
                                AppIconView(bundleID: bundleID, size: 24)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(appName(bundleID)).font(.system(size: 13, weight: .medium))
                                    Text(bundleID).font(.caption2).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Picker("", selection: overrideBinding(for: bundleID)) {
                                    Text(T("Off", "关闭")).tag(Assignment.off)
                                    Text(T("Shuffle", "随机")).tag(Assignment.random)
                                    Divider()
                                    ForEach(readyClose) { e in
                                        Text(e.meta.displayName).tag(Assignment.effect(e.id))
                                    }
                                    if case .effect(let id) = currentOverride, !readyClose.contains(where: { $0.id == id }) {
                                        Text(id).tag(Assignment.effect(id))
                                    }
                                }
                                .labelsHidden()
                                .frame(width: 155)

                                Button {
                                    if let e = ExitEngine.shared.chooseEffect(for: .close, bundleID: bundleID) {
                                        ExitEngine.shared.preview(e, event: .close)
                                    }
                                } label: { Image(systemName: "play.circle") }
                                .buttonStyle(.borderless)
                                .disabled(currentOverride == .off)
                                .help(T("Preview effect", "试播此特效"))

                                Button(role: .destructive) {
                                    settings.appOverrides.removeValue(forKey: bundleID)
                                } label: { Image(systemName: "minus.circle.fill").foregroundStyle(.secondary) }
                                .buttonStyle(.borderless)
                            }
                            .padding(.horizontal, 6).padding(.vertical, 4)
                            if bundleID != sortedKeys.last { Divider().opacity(0.45) }
                        }
                    }
                }
            }
        }
    }

    // MARK: Excluded Apps

    private var excludedSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            StudioSectionHeader(
                T("Excluded Apps", "排除列表"),
                subtitle: T("Folio never plays effects or captures snapshots for these apps. You can also drag .app bundles here.",
                            "这些 App 不会触发任何特效或截屏。也支持直接将 .app 拖入下方卡片。"),
                symbol: "nosign"
            ) {
                HStack(spacing: 8) {
                    Menu(T("Add Running App", "添加运行中 App")) {
                        ForEach(availableApps(excluding: Set(settings.excludedApps)), id: \.self) { b in
                            Button(appName(b)) { addExcluded(b) }
                        }
                    }
                    .controlSize(.small)
                    Button(T("Choose…", "选择…")) { chooseApp { addExcluded($0) } }
                        .controlSize(.small)
                }
            }

            StudioCard(padding: 12) {
                if settings.excludedApps.isEmpty {
                    HStack(spacing: 10) {
                        Image(systemName: "checkmark.circle").foregroundStyle(.tertiary)
                        Text(T("No apps excluded.", "当前没有排除任何 App。"))
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    .padding(6)
                } else {
                    VStack(spacing: 8) {
                        ForEach(settings.excludedApps, id: \.self) { bundleID in
                            HStack(spacing: 10) {
                                AppIconView(bundleID: bundleID, size: 22)
                                Text(appName(bundleID)).font(.system(size: 13, weight: .medium))
                                Text(bundleID).font(.caption).foregroundStyle(.secondary)
                                Spacer()
                                Button(role: .destructive) {
                                    settings.excludedApps.removeAll { $0 == bundleID }
                                } label: { Image(systemName: "minus.circle.fill").foregroundStyle(.secondary) }
                                .buttonStyle(.borderless)
                            }
                            .padding(.horizontal, 6).padding(.vertical, 3)
                            if bundleID != settings.excludedApps.last { Divider().opacity(0.45) }
                        }
                    }
                }
            }
            .overlay(
                RoundedRectangle(cornerRadius: Studio.cardRadius, style: .continuous)
                    .strokeBorder(dropExcludedTargeted ? Color.accentColor : .clear, lineWidth: 2)
            )
            .onDrop(of: [.fileURL], isTargeted: $dropExcludedTargeted) { providers in
                handleAppDrop(providers)
            }
        }
    }

    // MARK: Helpers

    private func overrideBinding(for bundleID: String) -> Binding<Assignment> {
        Binding(
            get: { settings.appOverrides[bundleID] ?? .random },
            set: { settings.appOverrides[bundleID] = $0 }
        )
    }

    private func availableApps(excluding current: Set<String>) -> [String] {
        var seen = Set<String>()
        return NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular }
            .compactMap(\.bundleIdentifier)
            .filter { !current.contains($0) && $0 != Bundle.main.bundleIdentifier && seen.insert($0).inserted }
            .sorted { appName($0).localizedCompare(appName($1)) == .orderedAscending }
    }

    private func addExcluded(_ b: String) {
        if !settings.excludedApps.contains(b) { settings.excludedApps.append(b) }
    }

    private func addOverride(_ b: String) {
        if settings.appOverrides[b] == nil {
            let first = library.readyEffects(for: .close).first.map { Assignment.effect($0.id) } ?? .random
            settings.appOverrides[b] = first
        }
    }

    private func chooseApp(_ onPick: (String) -> Void) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        if panel.runModal() == .OK, let url = panel.url, let b = Bundle(url: url)?.bundleIdentifier { onPick(b) }
    }

    private func handleAppDrop(_ providers: [NSItemProvider]) -> Bool {
        var handled = false
        for p in providers where p.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            handled = true
            p.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                guard let data = item as? Data, let url = URL(dataRepresentation: data, relativeTo: nil),
                      let bundleID = Bundle(url: url)?.bundleIdentifier else { return }
                DispatchQueue.main.async { self.addExcluded(bundleID) }
            }
        }
        return handled
    }
}
