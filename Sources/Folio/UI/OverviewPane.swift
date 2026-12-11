import AppKit
import ServiceManagement
import SwiftUI
import UniformTypeIdentifiers

/// Main flagship dashboard: Hero Status Banner, 2×2 Interactive Live Event Stage,
/// One-Click Style Presets, Speed Studio, and System Preferences.
struct OverviewPane: View {
    @ObservedObject private var settings = Settings.shared
    @ObservedObject private var library = EffectLibrary.shared
    @EnvironmentObject private var nav: SettingsNavigation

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
            VStack(alignment: .leading, spacing: 22) {
                heroBanner
                eventStageSection
                presetsSection
                playbackSection
                systemSection
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 22)
        }
        .onAppear { launchAtLogin = SMAppService.mainApp.status == .enabled }
    }

    // MARK: Hero Banner

    private var heroBanner: some View {
        let axOK = AX.isTrusted()
        let active = settings.isEffectivelyEnabled && axOK
        let pausedRemaining: Int? = {
            guard let until = settings.pausedUntil, until > Date() else { return nil }
            return max(1, Int(ceil(until.timeIntervalSinceNow / 60)))
        }()

        return ZStack(alignment: .topTrailing) {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(Studio.heroGradient)
                .overlay(
                    RadialGradient(
                        colors: [Studio.coral.opacity(0.24), .clear],
                        center: .bottomTrailing,
                        startRadius: 12,
                        endRadius: 340
                    )
                    .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                )
                .overlay(
                    RadialGradient(
                        colors: [Studio.warmIvory.opacity(0.09), .clear],
                        center: .topLeading,
                        startRadius: 8,
                        endRadius: 280
                    )
                    .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .strokeBorder(Studio.warmIvory.opacity(0.14), lineWidth: 1)
                )
                .shadow(color: Studio.pineTeal.opacity(0.28), radius: 14, y: 6)

            HStack(alignment: .center, spacing: 18) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        HStack(spacing: 6) {
                            Circle()
                                .fill(!axOK ? Color.red : (active ? Color.green : Color.orange))
                                .frame(width: 8, height: 8)
                                .shadow(color: active ? .green.opacity(0.8) : .clear, radius: 4)
                            Text(!axOK ? T("Accessibility Permission Required", "需要开启辅助功能权限")
                                 : pausedRemaining != nil ? T("Paused · \(pausedRemaining!) min left", "已暂停 · 剩余 \(pausedRemaining!) 分钟")
                                 : active ? T("Metal Engine Active", "Metal 渲染引擎运行中")
                                 : T("Effects Disabled", "特效已关闭"))
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(.white)
                        }
                        .padding(.horizontal, 10).padding(.vertical, 4)
                        .background(Capsule().fill(.white.opacity(0.16)))

                        if axOK && !SnapshotService.hasPermission {
                            Button { nav.tab = .diagnostics } label: {
                                Label(T("Enable Screen Recording", "开启录屏实景"), systemImage: "record.circle")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(.white.opacity(0.95))
                                    .padding(.horizontal, 9).padding(.vertical, 4)
                                    .background(Capsule().fill(Color.orange.opacity(0.55)))
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    Text(T("Give every window a sense of touch.", "让每一扇窗口，都有触感。"))
                        .font(.system(size: 22, weight: .bold))
                        .foregroundStyle(Studio.warmIvory)

                    Text(T("\(library.effects.count) GPU shaders · 120 Hz Metal overlay · toggle anytime with \(GlobalHotKey.shortcutDisplay)",
                           "内置 \(library.effects.count) 个 GPU 着色器 · 120 Hz Metal 叠加层 · 按 \(GlobalHotKey.shortcutDisplay) 随时开关"))
                        .font(.callout)
                        .foregroundStyle(Studio.warmIvory.opacity(0.80))

                    HStack(spacing: 8) {
                        Button {
                            if let e = ExitEngine.shared.chooseEffect(for: .close) ?? library.readyEffects(for: .close).first {
                                ExitEngine.shared.preview(e, event: .close)
                            }
                        } label: {
                            Label(T("Test Close Effect", "试播关闭特效"), systemImage: "play.fill")
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(Studio.deepInk)
                                .padding(.horizontal, 14).padding(.vertical, 7)
                                .background(Capsule().fill(Studio.coral))
                        }
                        .buttonStyle(.plain)

                        if !axOK {
                            Button { nav.tab = .diagnostics } label: {
                                Label(T("Grant Permission", "前往授权"), systemImage: "lock.open.fill")
                                    .font(.system(size: 12.5, weight: .semibold))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 13).padding(.vertical, 7)
                                    .background(Capsule().fill(.white.opacity(0.22)))
                            }
                            .buttonStyle(.plain)
                        } else if pausedRemaining != nil {
                            Button { settings.resumeFromPause() } label: {
                                Label(T("Resume Now", "立即恢复"), systemImage: "play.circle")
                                    .font(.system(size: 12.5, weight: .semibold))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 13).padding(.vertical, 7)
                                    .background(Capsule().fill(.white.opacity(0.22)))
                            }
                            .buttonStyle(.plain)
                        } else if settings.enabled {
                            Menu {
                                Button(T("Pause 30 minutes", "暂停 30 分钟")) { settings.pause(for: 30 * 60) }
                                Button(T("Pause 1 hour", "暂停 1 小时")) { settings.pause(for: 60 * 60) }
                                Button(T("Pause 3 hours", "暂停 3 小时")) { settings.pause(for: 180 * 60) }
                            } label: {
                                Label(T("Pause", "临时暂停"), systemImage: "pause.circle")
                                    .font(.system(size: 12.5, weight: .semibold))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 13).padding(.vertical, 7)
                                    .background(Capsule().fill(.white.opacity(0.18)))
                            }
                            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                        }
                    }
                    .padding(.top, 4)
                }

                Spacer(minLength: 12)

                VStack(spacing: 6) {
                    Toggle("", isOn: Binding(
                        get: { settings.isEffectivelyEnabled },
                        set: { on in
                            if on { settings.resumeFromPause() } else { settings.pausedUntil = nil; settings.enabled = false }
                        }
                    ))
                    .toggleStyle(.switch)
                    .labelsHidden()
                    .tint(.green)
                    .scaleEffect(1.15)

                    Text(settings.isEffectivelyEnabled ? T("ON", "已开启") : T("OFF", "已关闭"))
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.white.opacity(0.8))
                }
            }
            .padding(22)
        }
    }

    // MARK: 2×2 Interactive Event Stage

    private var eventStageSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            StudioSectionHeader(
                T("Window Events", "窗口触发场景"),
                subtitle: T("Click any card to choose a visual effect, or click ▶ to preview live on screen.",
                            "点击卡片切换对应动效，或点击右下角 ▶ 在屏幕上实时试播。"),
                symbol: "macwindow"
            )

            LazyVGrid(columns: [GridItem(.flexible(), spacing: 14), GridItem(.flexible(), spacing: 14)], spacing: 14) {
                ForEach([WindowEvent.close, .quit, .open, .minimize]) { event in
                    EventStageCard(event: event)
                }
            }
        }
    }

    // MARK: One-Click Style Presets

    private var presetsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            StudioSectionHeader(
                T("Curated Style Presets", "一键风格预设"),
                subtitle: T("Quickly configure speed, shuffle pool, and event effects in one click.",
                            "一键切换成套速率、随机池与场景动效搭配。"),
                symbol: "paintpalette"
            ) {
                if let statusMessage {
                    Text(statusMessage)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.green)
                        .transition(.opacity)
                }
            }

            LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                ForEach(StylePreset.allCases) { preset in
                    PresetTile(preset: preset) {
                        preset.apply(to: settings, library: library)
                        withAnimation { statusMessage = T("Applied “\(preset.title)”", "已应用「\(preset.title)」") }
                        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
                            withAnimation { statusMessage = nil }
                        }
                    }
                }
            }
        }
    }

    // MARK: Playback & Speed

    private var playbackSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            StudioSectionHeader(T("Motion & Rendering", "动效速率与渲染"), symbol: "speedometer")
            StudioCard {
                VStack(alignment: .leading, spacing: 14) {
                    HStack {
                        Text(T("Animation Speed", "播放速度")).font(.system(size: 13, weight: .medium))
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
                                .background(Capsule().fill(active ? Color.accentColor : Color.primary.opacity(0.07)))
                            }
                        }
                    }
                    HStack(spacing: 12) {
                        Slider(value: $settings.speed, in: 0.4...2.5, step: 0.1)
                        Text(String(format: "%.1f×", settings.speed))
                            .font(.system(size: 13, weight: .semibold).monospacedDigit())
                            .frame(width: 42, alignment: .trailing)
                    }
                    Divider().opacity(0.5)
                    StudioToggleRow(
                        symbol: "shadow",
                        tint: .indigo,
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
            StudioSectionHeader(T("Preferences & System", "偏好设置与系统"), symbol: "gearshape")
            StudioCard {
                VStack(spacing: 12) {
                    StudioToggleRow(
                        symbol: "power",
                        tint: .green,
                        title: T("Launch at login", "登录时自动启动"),
                        detail: loginItemError ?? T("Start Folio automatically in the menu bar when you sign in.",
                                                    "登录 macOS 时自动在菜单栏启动 Folio。"),
                        isOn: Binding(get: { launchAtLogin }, set: { setLaunchAtLogin($0) })
                    )
                    Divider().opacity(0.5)
                    StudioToggleRow(
                        symbol: "keyboard",
                        tint: .blue,
                        title: T("Global toggle shortcut (\(GlobalHotKey.shortcutDisplay))", "全局一键开关快捷键（\(GlobalHotKey.shortcutDisplay)）"),
                        detail: T("Quickly enable or disable effects from any app without opening the menu bar.",
                                  "在任意应用中直接按下快捷键开关特效，无需点击菜单栏。"),
                        isOn: $settings.globalShortcutEnabled
                    )
                    Divider().opacity(0.5)
                    StudioToggleRow(
                        symbol: "rectangle.inset.filled.and.person.filled",
                        tint: .cyan,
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

/// Interactive visual stage card for one WindowEvent (Close / Quit / Open / Minimize).
private struct EventStageCard: View {
    let event: WindowEvent
    @ObservedObject private var settings = Settings.shared
    @ObservedObject private var library = EffectLibrary.shared
    @State private var choosing = false
    @State private var hovering = false

    var body: some View {
        let current = settings.assignment(for: event)
        VStack(alignment: .leading, spacing: 0) {
            ZStack {
                AssignmentArt(assignment: current)
                    .frame(height: 112)
                    .clipped()

                if current != .off {
                    // Subtle bottom vignette for legibility on vivid backgrounds.
                    LinearGradient(colors: [.clear, .black.opacity(0.24)], startPoint: .center, endPoint: .bottom)
                        .allowsHitTesting(false)
                }
            }
            .overlay(alignment: .topLeading) {
                Label(event.title, systemImage: event.symbol)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 8).padding(.vertical, 4)
                    .background(.ultraThinMaterial.opacity(0.95), in: Capsule())
                    .background(Capsule().fill(.black.opacity(0.35)))
                    .padding(8)
            }
            .overlay(alignment: .bottomTrailing) {
                if current != .off {
                    Button {
                        if let e = ExitEngine.shared.chooseEffect(for: event) {
                            ExitEngine.shared.preview(e, event: event)
                        }
                    } label: {
                        Image(systemName: "play.fill")
                            .font(.system(size: 10.5, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 26, height: 26)
                            .background(Circle().fill(.black.opacity(hovering ? 0.65 : 0.42)))
                            .overlay(Circle().strokeBorder(.white.opacity(0.25), lineWidth: 0.75))
                    }
                    .buttonStyle(.plain)
                    .padding(8)
                    .help(T("Preview on screen", "在屏幕上试播"))
                }
            }

            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(EffectAssignmentRow.title(current))
                        .font(.system(size: 13.5, weight: .semibold))
                        .lineLimit(1)
                    Text(EffectAssignmentRow.subtitle(current))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(5)
                    .background(Circle().fill(Color.primary.opacity(0.06)))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
        }
        .background(
            RoundedRectangle(cornerRadius: Studio.cardRadius, style: .continuous)
                .fill(.background.secondary)
        )
        .clipShape(RoundedRectangle(cornerRadius: Studio.cardRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: Studio.cardRadius, style: .continuous)
                .strokeBorder(hovering ? Color.accentColor.opacity(0.45) : Color.primary.opacity(0.08), lineWidth: 1)
        )
        .contentShape(RoundedRectangle(cornerRadius: Studio.cardRadius, style: .continuous))
        .onTapGesture { choosing = true }
        .onHover { h in withAnimation(.easeOut(duration: 0.14)) { hovering = h } }
        .popover(isPresented: $choosing, arrowEdge: .bottom) {
            EffectChooser(event: event) { choosing = false }
        }
    }
}

private struct PresetTile: View {
    let preset: StylePreset
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 11) {
                ZStack {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(preset.tint.opacity(0.16))
                    Image(systemName: preset.symbol)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(preset.tint)
                }
                .frame(width: 34, height: 34)

                VStack(alignment: .leading, spacing: 2) {
                    Text(preset.title)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.primary)
                    Text(preset.subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(11)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(.background.secondary)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(hovering ? preset.tint.opacity(0.5) : Color.primary.opacity(0.075), lineWidth: 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { h in withAnimation(.easeOut(duration: 0.12)) { hovering = h } }
    }
}
