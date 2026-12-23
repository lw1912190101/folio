import AppKit
import ServiceManagement
import SwiftUI
import UniformTypeIdentifiers

/// One shared preview for the four window events.
struct OverviewPane: View {
    @ObservedObject private var settings = Settings.shared
    @ObservedObject private var library = EffectLibrary.shared
    @EnvironmentObject private var nav: SettingsNavigation

    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    @State private var loginItemError: String?
    @State private var statusMessage: String?
    @State private var selected: WindowEvent = .close

    private let speedPresets: [(value: Double, labelEn: String, labelZh: String)] = [
        (0.7, "0.7× Slow", "0.7× 舒缓"),
        (1.0, "1.0× Classic", "1.0× 经典"),
        (1.3, "1.3× Crisp", "1.3× 利落"),
        (1.6, "1.6× Snappy", "1.6× 疾速"),
    ]

    var body: some View {
        GeometryReader { proxy in
            page(stageHeight: max(224, min(310, (proxy.size.width - 346) / 1.84)))
        }
        .onAppear { launchAtLogin = SMAppService.mainApp.status == .enabled }
    }

    private func page(stageHeight: CGFloat) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                VStack(spacing: 16) {
                    controls
                    HStack(spacing: 20) {
                        EventPrint(event: selected).id(selected)
                        VStack(spacing: 4) {
                            ForEach([WindowEvent.close, .quit, .open, .minimize]) { event in
                                EventLine(event: event, selected: $selected)
                            }
                        }
                        .frame(minWidth: 218, idealWidth: 248, maxWidth: 270)
                    }
                    .frame(height: stageHeight)
                }
                presetsSection
                playbackSection
                systemSection
            }
            .frame(maxWidth: 860)
            .padding(.horizontal, 28)
            .padding(.vertical, 18)
            .frame(maxWidth: .infinity)
        }
    }

    private var controls: some View {
        HStack(spacing: 14) {
            Text(T("Window Motion", "窗口动效")).font(Studio.heading).foregroundStyle(Studio.ink)
            Spacer(minLength: 4)
            if !AX.isTrusted() {
                Button { nav.tab = .diagnostics } label: {
                    Label(T("Accessibility", "开启辅助功能"), systemImage: "lock.open")
                }
            } else if !SnapshotService.hasPermission {
                Button(T("Screen Recording", "开启屏幕录制")) { nav.tab = .diagnostics }
            }
            if let until = settings.pausedUntil, until > Date() {
                let minutes = max(1, Int(ceil(until.timeIntervalSinceNow / 60)))
                Button(T("Resume (\(minutes)m left)", "恢复（剩余 \(minutes) 分钟）")) { settings.resumeFromPause() }
            } else if settings.enabled {
                Menu {
                    Button(T("Pause 30 minutes", "暂停 30 分钟")) { settings.pause(for: 30 * 60) }
                    Button(T("Pause 1 hour", "暂停 1 小时")) { settings.pause(for: 60 * 60) }
                    Button(T("Pause 3 hours", "暂停 3 小时")) { settings.pause(for: 180 * 60) }
                } label: {
                    Label(T("Pause", "暂停"), systemImage: "pause.circle")
                }
                .menuStyle(.borderlessButton).fixedSize()
            }
            Divider().frame(height: 18)
            Toggle(T("Effects", "动效开关"),
                   isOn: Binding(get: { settings.isEffectivelyEnabled }, set: { on in
                       if on { settings.resumeFromPause() } else { settings.pausedUntil = nil; settings.enabled = false }
                   }))
                .toggleStyle(.switch).fixedSize()
                .help(GlobalHotKey.shortcutDisplay)
        }
        .font(.system(size: 12, weight: .medium))
        .buttonStyle(.plain)
        .foregroundStyle(Studio.accent)
    }

    private var presetsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            StudioSectionHeader(T("Style presets", "风格预设")) {
                Text(statusMessage ?? T("Sets effects, shuffle and speed", "一键切换动效、随机池与速度"))
                    .font(.caption)
                    .foregroundStyle(statusMessage == nil ? Color.secondary : Studio.accent)
            }
            HStack(alignment: .top, spacing: 14) {
                ForEach(StylePreset.allCases) { preset in
                    PresetPrint(preset: preset) {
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
                    HStack {
                        Text(T("Playback speed", "播放速度")).font(.system(size: 13, weight: .medium))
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
                    HStack(spacing: 12) {
                        StudioSlider(label: T("Playback speed", "播放速度"), value: $settings.speed, range: 0.4...2.5, step: 0.1)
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
        guard let data = settings.exportJSON() else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "folio-settings.json"
        if panel.runModal() == .OK, let url = panel.url {
            try? data.write(to: url, options: .atomic)
        }
    }

    private func importConfig() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        if panel.runModal() == .OK, let url = panel.url, let data = try? Data(contentsOf: url) {
            do {
                try settings.importJSON(data)
                StatusHUD.shared.show(symbol: "checkmark.circle.fill",
                                      title: T("Configuration Imported", "配置已导入"), tint: .green)
            } catch {
                let alert = NSAlert(error: error)
                alert.runModal()
            }
        }
    }
}

private struct EventPrint: View {
    let event: WindowEvent
    @ObservedObject private var settings = Settings.shared
    @ObservedObject private var library = EffectLibrary.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovering = false
    @State private var shuffled: Effect?

    private var sample: Effect? {
        switch settings.assignment(for: event) {
        case .off: nil
        case .effect(let id): library.effect(id: id)
        case .random: shuffled
        }
    }

    var body: some View {
        let assignment = settings.assignment(for: event)
        Button {
            if let effect = (assignment == .random && shuffled?.isReady == true ? shuffled : nil) ?? ExitEngine.shared.chooseEffect(for: event) {
                ExitEngine.shared.preview(effect, event: event)
            }
        } label: {
            ZStack(alignment: .bottomLeading) {
                StudioPrint(image: StudioArtwork.lake)
                if hovering && !reduceMotion, let effect = sample, effect.isReady {
                    Color.black.opacity(0.24)
                    EffectThumbnail(effect: effect, windowWidth: 0.49, transparent: true, speed: settings.speed)
                        .padding(.bottom, 28)
                }
                LinearGradient(colors: [.clear, .black.opacity(0.5)], startPoint: .center, endPoint: .bottom)
                HStack(spacing: 12) {
                    if assignment != .off {
                        Image(systemName: "play.fill").font(.system(size: 13, weight: .bold))
                            .padding(.leading, 2).frame(width: 37, height: 37)
                            .foregroundStyle(Studio.pineTeal)
                            .background(.white.opacity(hovering ? 1 : 0.92), in: Circle())
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        Text(event.title).font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.white.opacity(0.86))
                        Text(EffectAssignmentRow.title(assignment))
                            .font(.system(size: 19, weight: .semibold, design: .serif))
                            .lineLimit(1)
                    }
                    Spacer()
                    if case .effect = assignment, let sample {
                        Text(String(format: "%.2f s", max(0.1, sample.meta.duration / max(0.1, settings.speed))))
                            .font(.system(size: 11, design: .monospaced))
                    }
                }
                .foregroundStyle(.white)
                .padding(18)
            }
            .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
            .contentShape(Rectangle())
        }
        .frame(maxWidth: .infinity)

        .buttonStyle(.plain)
        .disabled(assignment == .off)
        .accessibilityLabel(T("Play on screen", "在屏幕上试播") + " · " + event.title + " · " + EffectAssignmentRow.title(assignment))
        .help(reduceMotion ? T("Play on screen", "在屏幕上试播") : T("Hover for a preview, click to play on screen", "悬停预览，点击在屏幕上试播"))
        .onHover { hovering = $0 }
        .onChange(of: hovering, initial: true) {
            shuffled = hovering && assignment == .random ? ExitEngine.shared.chooseEffect(for: event) : nil
        }
    }
}

private struct EventLine: View {
    let event: WindowEvent
    @Binding var selected: WindowEvent
    @ObservedObject private var settings = Settings.shared
    @ObservedObject private var library = EffectLibrary.shared
    @State private var choosing = false
    @State private var hovering = false

    var body: some View {
        let current = settings.assignment(for: event)
        let active = selected == event
        HStack(spacing: 0) {
            Button { selected = event } label: {
                HStack(spacing: 9) {
                    Image(systemName: event.symbol)
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(active ? Studio.accent : Studio.ink.opacity(0.72))
                    Text(event.title).font(.system(size: 13, weight: active ? .semibold : .regular))
                    Spacer(minLength: 4)
                }
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
            }
            .fixedSize(horizontal: true, vertical: false)
            .accessibilityAddTraits(active ? .isSelected : [])
            .help(T("Show in preview", "在左侧预览"))
            Button {
                selected = event
                choosing = true
            } label: {
                HStack(spacing: 7) {
                    Spacer(minLength: 2)
                    Text(EffectAssignmentRow.title(current))
                        .font(.system(size: 12.5, weight: .medium)).lineLimit(1)
                    Image(systemName: "chevron.up.chevron.down").font(.system(size: 10, weight: .semibold))
                }
                .frame(maxHeight: .infinity)
                .foregroundStyle(active ? Studio.accent : Studio.ink.opacity(0.72))
                .contentShape(Rectangle())
            }
            .help(EffectAssignmentRow.subtitle(current))
            .popover(isPresented: $choosing, arrowEdge: .leading) {
                EffectChooser(event: event) { choosing = false }
            }
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 13)
        .frame(maxHeight: .infinity)
        .background(active ? Studio.accent.opacity(0.11) : Color.primary.opacity(hovering ? 0.05 : 0),
                    in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .onHover { hovering = $0 }
    }
}

private struct PresetPrint: View {
    let preset: StylePreset
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 8) {
                StudioPrint(image: StudioArtwork.covers[preset])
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
        .help(preset.subtitle)
        .onHover { hovering = $0 }
    }
}
