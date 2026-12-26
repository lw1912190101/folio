import AppKit
import ServiceManagement
import SwiftUI
import UniformTypeIdentifiers

/// Keep the original preferences and presets together behind the gear menu.
struct StudioPreferencesPane: View {
    @StateObject private var artwork = StudioArtwork()
    @ObservedObject private var settings = Settings.shared
    @ObservedObject private var library = EffectLibrary.shared

    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    @State private var loginItemError: String?
    @State private var statusMessage: String?

    private let speedPresets: [(value: Double, labelEn: String, labelZh: String)] = [
        (0.7, "0.7× Slow", "0.7× 舒缓"),
        (1.0, "1.0× Classic", "1.0× 经典"),
        (1.3, "1.3× Crisp", "1.3× 利落"),
        (1.6, "1.6× Snappy", "1.6× 疾速"),
    ]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                HStack(alignment: .firstTextBaseline) {
                    Text(SettingsTab.general.title).font(Studio.heading).foregroundStyle(Studio.ink)
                    Spacer()
                    Text(T("\(settings.playCount) window animations", "已播放窗口动效 \(settings.playCount) 次"))
                        .foregroundStyle(Studio.muted).monospacedDigit()
                }
                playbackSection
                presetsSection
                systemSection
            }
            .frame(maxWidth: 920)
            .padding(.horizontal, 32)
            .padding(.vertical, 24)
            .frame(maxWidth: .infinity)
        }
        .onAppear { launchAtLogin = SMAppService.mainApp.status == .enabled }
    }

    private var presetsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            StudioSectionHeader(T("Style presets", "风格预设")) {
                HStack(spacing: 12) {
                    if let statusMessage {
                        Text(statusMessage).font(.caption).foregroundStyle(Studio.accent).lineLimit(1)
                    }
                    Toggle(T("Use preset speed", "使用预设速度"), isOn: $settings.usePresetSpeed)
                        .toggleStyle(.checkbox).controlSize(.small).fixedSize()
                        .help(T("When off, switching presets keeps your current playback speed.",
                                "关闭后，切换风格时保留当前播放速度。"))
                }
            }
            HStack(alignment: .top, spacing: 14) {
                ForEach(StylePreset.allCases) { preset in
                    PresetPrint(preset: preset, cover: artwork.covers[preset]) {
                        preset.apply(to: settings, library: library)
                        statusMessage = T("Applied “\(preset.title)”", "已应用「\(preset.title)」")
                    }
                }
            }
        }
        .task(id: statusMessage) {
            guard statusMessage != nil else { return }
            do { try await Task.sleep(for: .seconds(2.5)) } catch { return }
            statusMessage = nil
        }
    }

    // MARK: Playback & Speed

    private var playbackSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            StudioSectionHeader(T("Motion & Rendering", "动效速率与渲染"))
            StudioCard {
                VStack(alignment: .leading, spacing: 14) {
                    StudioToggleRow(
                        symbol: "sparkles",
                        title: T("Lightweight exits", "轻量退场"),
                        detail: T("Skip window captures for exit effects. Effects that need a window image use particles instead.",
                                  "关闭、退出和最小化时免截图。需要窗口画面的变形特效将改用粒子退场。"),
                        isOn: $settings.lightweightEffects
                    )
                    Divider().opacity(0.5)
                    PerformanceSettings()
                    Divider().opacity(0.5)
                    HStack {
                        Text(T("Default speed", "默认播放速度")).font(.system(size: 13, weight: .medium))
                        Spacer()
                        HStack(spacing: 6) {
                            ForEach(speedPresets, id: \.value) { p in
                                let active = abs(settings.speed - p.value) < 0.05
                                Button(T(p.labelEn, p.labelZh)) {
                                    withAnimation(.easeOut(duration: 0.15)) { settings.speed = p.value }
                                }
                                .buttonStyle(.plain)
                                .font(.system(size: 11, weight: .semibold))
                                .padding(.horizontal, 8).padding(.vertical, 4)
                                .foregroundStyle(active ? Color.white : Color.secondary)
                                .background(RoundedRectangle(cornerRadius: 6).fill(active ? Studio.selection : Color.primary.opacity(0.05)))
                            }
                        }
                    }
                    if !settings.eventSpeeds.isEmpty {
                        Text(T("Changing the default speed resets the rates set for individual events.",
                               "修改默认速度会重置各窗口事件的独立倍速。"))
                            .font(.caption).foregroundStyle(Studio.muted)
                    }
                    HStack(spacing: 12) {
                        StudioSlider(label: T("Default speed", "默认播放速度"), value: $settings.speed, range: 0.4...2.5, step: 0.1)
                        Text(String(format: "%.1f×", settings.speed))
                            .font(.system(size: 13, weight: .semibold).monospacedDigit())
                            .frame(width: 42, alignment: .trailing)
                    }
                    Divider().opacity(0.5)
                    StudioToggleRow(
                        symbol: "shadow",
                        title: T("Dissolve window drop shadow", "柔和消散窗口阴影"),
                        detail: T("Fades out a stand-in shadow underneath closing windows so the transition feels seamless.",
                                  "窗口关闭瞬间同步淡出底部投影，避免系统阴影突然消失造成割裂感。"),
                        isOn: $settings.windowShadow
                    )
                }
            }
        }
    }

    // MARK: System & Preferences

    private var systemSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            StudioSectionHeader(T("Preferences & System", "偏好设置与系统"))
            StudioCard {
                VStack(spacing: 12) {
                    StudioToggleRow(
                        symbol: "power",
                        title: T("Launch at login", "登录时自动启动"),
                        detail: loginItemError ?? T("Start Folio automatically in the menu bar when you sign in.",
                                                    "登录 macOS 时自动在菜单栏启动 Folio。"),
                        isOn: Binding(get: { launchAtLogin }, set: { setLaunchAtLogin($0) })
                    )
                    Divider().opacity(0.5)
                    StudioToggleRow(
                        symbol: "keyboard",
                        title: T("Global toggle shortcut (\(GlobalHotKey.shortcutDisplay))", "全局一键开关快捷键（\(GlobalHotKey.shortcutDisplay)）"),
                        detail: T("Quickly enable or disable effects from any app without opening the menu bar.",
                                  "在任意应用中直接按下快捷键开关特效，无需点击菜单栏。"),
                        isOn: $settings.globalShortcutEnabled
                    )
                    Divider().opacity(0.5)
                    StudioToggleRow(
                        symbol: "rectangle.inset.filled.and.person.filled",
                        title: T("Show subtle on-screen HUD", "切换状态时显示轻提示 HUD"),
                        detail: T("Displays a brief frosted-glass pill when toggling via shortcut or pausing.",
                                  "使用快捷键开关或临时暂停时，在屏幕底部短暂显示毛玻璃状态胶囊。"),
                        isOn: $settings.showHUD
                    )
                    Divider().opacity(0.5)
                    HStack {
                        Label(T("Language · 语言", "语言 · Language"), systemImage: "globe")
                            .font(.system(size: 13, weight: .medium))
                        Spacer()
                        Picker("", selection: $settings.language) {
                            ForEach(AppLanguage.allCases) { Text($0.title).tag($0) }
                        }
                        .labelsHidden()
                        .frame(width: 210)
                    }
                    Divider().opacity(0.5)
                    HStack {
                        Label(T("Appearance", "外观主题"), systemImage: "circle.lefthalf.filled")
                            .font(.system(size: 13, weight: .medium))
                        Spacer()
                        Picker("", selection: $settings.appearance) {
                            ForEach(AppAppearance.allCases) { Text($0.title).tag($0) }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .frame(width: 220)
                    }
                    Divider().opacity(0.5)
                    HStack(spacing: 10) {
                        Label(T("Configuration Backup", "配置备份与还原"), systemImage: "externaldrive.badge.checkmark")
                            .font(.system(size: 13, weight: .medium))
                        Spacer()
                        Button(T("Export JSON…", "导出配置…")) { exportConfig() }
                            .controlSize(.small)
                        Button(T("Import JSON…", "导入配置…")) { importConfig() }
                            .controlSize(.small)
                        if settings.playCount > 0 {
                            Button(T("Reset Counter", "计数清零")) { settings.playCount = 0 }
                                .controlSize(.small)
                        }
                    }
                }
            }
        }
    }

    // MARK: Actions

    private func setLaunchAtLogin(_ enabled: Bool) {
        loginItemError = nil
        do {
            if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            launchAtLogin = SMAppService.mainApp.status == .enabled
        } catch {
            launchAtLogin = SMAppService.mainApp.status == .enabled
            loginItemError = error.localizedDescription
        }
    }

    private func exportConfig() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "folio-settings.json"
        if panel.runModal() == .OK, let url = panel.url {
            do {
                try settings.backupData().write(to: url, options: .atomic)
            } catch {
                NSAlert(error: error).runModal()
            }
        }
    }

    private func importConfig() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        if panel.runModal() == .OK, let url = panel.url {
            do {
                let file = try FileHandle(forReadingFrom: url)
                defer { try? file.close() }
                let data = try file.read(upToCount: SettingsBackup.sizeLimit + 1) ?? Data()
                try settings.importJSON(data)
                StatusHUD.shared.show(symbol: "checkmark.circle.fill",
                                      title: T("Configuration Imported", "配置已导入"), tint: .green)
            } catch {
                let alert = NSAlert()
                alert.alertStyle = .warning
                alert.messageText = T("Import failed. Your settings are unchanged.", "导入失败，现有配置未更改。")
                alert.informativeText = error.localizedDescription
                alert.runModal()
            }
        }
    }
}

private struct PerformanceSettings: View {
    @ObservedObject private var settings = Settings.shared
    @ObservedObject private var performance = PerformanceController.shared
    @ObservedObject private var scenes = SceneController.shared
    @ObservedObject private var modes = PerformanceModes.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                Text(T("Performance", "性能模式"))
                    .font(.system(size: 13, weight: .medium))
                Spacer()
                Picker(T("Performance", "性能模式"), selection: $settings.performanceMode) {
                    ForEach(PerformanceMode.allCases) { mode in
                        Text(mode.title).tag(mode).help(mode.detail)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(maxWidth: 305, alignment: .trailing)
            }
            if let mode = modes.current, !scenes.current.active.contains(.battery) {
                Label(T("Front app · \(mode.title)", "前台应用独立模式 · \(mode.title)"),
                      systemImage: "app.badge").font(.callout.weight(.medium)).foregroundStyle(Studio.accent)
            }
            if !scenes.current.active.isEmpty {
                Label(scenes.current.title + " · " + (scenes.current.pauseEffects
                    ? T("Effects paused", "已暂停动效")
                    : modes.effective.title),
                    systemImage: "bolt.circle").font(.callout.weight(.medium)).foregroundStyle(Studio.accent)
            }
            Text(modes.effective.detail)
                .font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Label(performance.budget.summary, systemImage: "gauge.with.needle")
                .font(.caption.weight(.medium).monospacedDigit())
                .foregroundStyle(Studio.accent)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct PresetPrint: View {
    let preset: StylePreset
    let cover: NSImage?
    @ObservedObject private var settings = Settings.shared
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 8) {
                StudioPrint(image: cover)
                    .aspectRatio(1.84, contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(Studio.accent.opacity(hovering ? 1 : 0), lineWidth: 2))
                HStack(spacing: 4) {
                    Text(preset.title).font(.system(size: 13, weight: .medium)).lineLimit(1)
                    Spacer(minLength: 0)
                    if hovering {
                        Image(systemName: "arrow.up.right").font(.caption).foregroundStyle(Studio.accent)
                    }
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint(preset.subtitle)
        .help(settings.usePresetSpeed ? String(format: "%.1f× · %@", preset.recommendedSpeed, preset.subtitle) : preset.subtitle)
        .onHover { hovering = $0 }
    }
}
