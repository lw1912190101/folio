import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Rules & Scenarios Studio: capture tuning, smart playback conditions, per-app custom effects, and exclusions.
struct RulesPane: View {
    @ObservedObject private var settings = Settings.shared
    @ObservedObject private var library = EffectLibrary.shared
    @ObservedObject private var modes = PerformanceModes.shared
    @State private var dropExcludedTargeted = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                Text(SettingsTab.rules.title).font(Studio.heading).foregroundStyle(Studio.ink)
                SceneSettingsView()
                performanceRules
                captureSection
                conditionsSection
                perAppSection
                excludedSection
            }
            .padding(.horizontal, 28)
            .padding(.vertical, 18)
        }
    }

    private var performanceRules: some View {
        VStack(alignment: .leading, spacing: 12) {
            StudioSectionHeader(T("App performance", "按 App 设置性能模式"), subtitle:
                T("Applies while the app is in front. Pauses, battery scenes and system limits still apply.",
                  "应用在前台时生效。暂停、电池节能场景和系统保护优先。仅在本机保存。")) {
                Menu(T("Add App", "添加 App")) {
                    Button(T("Choose…", "选择应用…")) {
                        chooseApp { id in
                            if modes.rules[id] == nil { modes.set(settings.performanceMode, for: id) }
                        }
                    }
                    Divider()
                    ForEach(availableApps(excluding: Set(modes.rules.keys)), id: \.self) { id in
                        Button(appName(id)) { modes.set(settings.performanceMode, for: id) }
                    }
                }.fixedSize().controlSize(.small)
            }
            if !modes.rules.isEmpty {
                StudioCard(padding: 12) {
                    VStack(spacing: 12) {
                        ForEach(modes.rules.keys.sorted(), id: \.self) { id in
                            HStack {
                                AppIconView(bundleID: id, size: 22)
                                Text(appName(id)).font(.callout.weight(.medium)).lineLimit(1).help(id)
                                Spacer(minLength: 6)
                                Picker(appName(id), selection: Binding(
                                    get: { modes.rules[id] ?? settings.performanceMode },
                                    set: { modes.set($0, for: id) })) {
                                        ForEach(PerformanceMode.allCases) { mode in Text(mode.title).tag(mode) }
                                    }.labelsHidden().pickerStyle(.segmented).frame(maxWidth: 280)
                                Button { modes.set(nil, for: id) } label: {
                                    Image(systemName: "minus.circle.fill").foregroundStyle(.secondary)
                                }.buttonStyle(.borderless).help(T("Use default", "恢复默认"))
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: Capture Engine

    private var captureSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            StudioSectionHeader(
                T("Snapshot Capture", "窗口画面捕捉"),
                subtitle: T("Controls how Folio grabs the window's final frame right before it disappears.",
                            "选择 Folio 在何时获取窗口画面。")
            )
            StudioCard {
                VStack(spacing: 12) {
                    StudioToggleRow(
                        symbol: "bolt.shield.fill",
                        title: T("Precise last frame", "捕捉最后一帧"),
                        detail: T("Briefly holds ⌘W, ⌘Q or a close-button click for capture. ⌘M always goes through immediately.",
                                  "短暂拦截 ⌘W、⌘Q 或关闭按钮点击，捕捉窗口消失前的画面。⌘M 始终直接放行。"),
                        isOn: $settings.preciseCapture
                    )
                    Divider().opacity(0.5)
                    passThroughRow
                    Divider().opacity(0.5)
                    StudioToggleRow(
                        symbol: "arrow.triangle.2.circlepath",
                        title: T("Refresh the focused window on demand", "按需刷新当前窗口"),
                        detail: T("Folio prepares a snapshot when the pointer nears the top-left close button or after recent activity. It stops refreshing when idle and never records pointer movements.",
                                  "鼠标靠近左上角关闭按钮或近期有操作时，Folio 会按需准备截图。静止时不会持续截图，也不记录鼠标轨迹。"),
                        isOn: $settings.refreshFocused
                    )
                }
            }
        }
    }

    private var passThroughRow: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                Image(systemName: "keyboard")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(Studio.accent)
                    .frame(width: 23)
                VStack(alignment: .leading, spacing: 2) {
                    Text(T("Pass ⌘W through immediately", "直接放行 ⌘W"))
                        .font(.system(size: 13, weight: .medium))
                    Text(T("Add tabbed apps Folio doesn’t detect. The close button, ⇧⌘W and ⌘Q are unaffected.",
                           "添加未被自动识别的多标签 App。关闭按钮、⇧⌘W 和 ⌘Q 不受影响。"))
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 12)
                Menu(T("Add App", "添加 App")) {
                    Button(T("Choose App…", "选择 App…")) {
                        chooseApp { settings.passThroughApps.insert($0) }
                    }
                    Section(T("Running Apps", "运行中的 App")) {
                        ForEach(availableApps(excluding: settings.passThroughApps), id: \.self) { id in
                            Button(appName(id)) { settings.passThroughApps.insert(id) }
                        }
                    }
                }
                .controlSize(.small).fixedSize()
            }
            if !settings.passThroughApps.isEmpty {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 170), spacing: 12)], spacing: 8) {
                    ForEach(settings.passThroughApps.sorted(), id: \.self) { id in
                        let name = appName(id)
                        HStack(spacing: 6) {
                            AppIconView(bundleID: id, size: 18)
                            Text(name).font(.callout).lineLimit(1).help(id)
                            Spacer(minLength: 0)
                            Button {
                                settings.passThroughApps.remove(id)
                            } label: {
                                Image(systemName: "minus.circle.fill").foregroundStyle(.secondary)
                            }
                            .buttonStyle(.borderless)
                            .accessibilityLabel(T("Remove \(name) from ⌘W exceptions", "从 ⌘W 例外中移除\(name)"))
                        }
                    }
                }
                .padding(.leading, 35)
            }
        }
        .padding(.vertical, 3)
    }

    // MARK: Smart Conditions

    private var conditionsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            StudioSectionHeader(
                T("Smart Conditions", "智能播放条件")
            )
            StudioCard {
                VStack(spacing: 12) {
                    StudioToggleRow(
                        symbol: "figure.walk.motion",
                        title: T("Respect macOS Reduce Motion", "遵循系统“减弱动态效果”"),
                        detail: T("Automatically stays still whenever macOS Reduce Motion is turned on.",
                                  "系统开启“减弱动态效果”时自动停止播放一切窗口动画。"),
                        isOn: $settings.respectReduceMotion
                    )
                    Divider().opacity(0.5)
                    StudioToggleRow(
                        symbol: "arrow.up.left.and.arrow.down.right",
                        title: T("Skip full-screen windows", "跳过全屏窗口"),
                        detail: T("Avoids playing animations when closing or quitting full-screen Spaces.",
                                  "关闭或退出全屏应用时不播放动画。"),
                        isOn: $settings.skipFullscreen
                    )
                    Divider().opacity(0.5)
                    StudioToggleRow(
                        symbol: "battery.25percent",
                        title: T("Pause in Low Power Mode", "低电量模式自动暂停"),
                        detail: T("Saves GPU power automatically while macOS Low Power Mode is active.",
                                  "低电量模式下暂停动效和后台检查。"),
                        isOn: $settings.pauseInLowPowerMode
                    )
                    Divider().opacity(0.5)
                    HStack(spacing: 12) {
                        Image(systemName: "aspectratio")
                            .font(.system(size: 16, weight: .medium))
                            .foregroundStyle(Studio.accent)
                            .frame(width: 23)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(T("Ignore windows smaller than", "忽略小于此尺寸的窗口"))
                                .font(.system(size: 13, weight: .medium))
                            Text(T("Skips tiny popovers, alerts, and utility inspectors.", "跳过小弹窗、浮层与工具检查器。"))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 12)
                        StudioSlider(label: T("Minimum window size", "最小窗口尺寸"), value: $settings.minWindowSize, range: 40...600, step: 10)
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
                subtitle: T("Choose an effect per event, or inherit the current Overview setting.",
                            "单独设置每个事件，也可以继承总览中的当前设置。")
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
                    LazyVStack(spacing: 12) {
                        ForEach(sortedKeys, id: \.self) { bundleID in
                            appRule(for: bundleID)
                            if bundleID != sortedKeys.last { Divider().opacity(0.45) }
                        }
                    }
                }
            }
        }
    }

    private func appRule(for bundleID: String) -> some View {
        let name = appName(bundleID)
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                AppIconView(bundleID: bundleID, size: 24)
                Text(name).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                if bundleID != name {
                    Text(bundleID).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 4)
                Button(role: .destructive) {
                    settings.appOverrides.removeValue(forKey: bundleID)
                } label: { Image(systemName: "minus.circle.fill").foregroundStyle(.secondary) }
                .buttonStyle(.borderless)
                .accessibilityLabel(T("Remove rules for \(name)", "移除 \(name) 的规则"))
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 270), spacing: 22)], spacing: 8) {
                ForEach([WindowEvent.open, .close, .quit, .minimize]) { event in
                    eventRule(event, for: bundleID)
                }
            }
        }
        .padding(.horizontal, 6).padding(.vertical, 4)
    }

    private func eventRule(_ event: WindowEvent, for bundleID: String) -> some View {
        let current = settings.appOverrides[bundleID]?[event]
        let fallback = settings.assignment(for: event)
        let title = AssignmentPreview(fallback, for: event).title
        let preview = AssignmentPreview(current ?? fallback, for: event)
        let shuffle = AssignmentPreview(.random, for: event)
        let effects = library.selectableEffects(for: event)
        let binding = Binding<Assignment?>(
            get: { settings.appOverrides[bundleID]?[event] },
            set: { settings.appOverrides[bundleID]?[event] = $0 }
        )
        return HStack(spacing: 6) {
            Text(event.title)
                .font(.system(size: 12, weight: .medium))
                .frame(width: Lang.isChinese ? 58 : 84, alignment: .leading)
            Picker(event.title, selection: binding) {
                Text(T("Default · \(title)", "继承 · \(title)")).tag(Assignment?.none)
                Text(T("Off", "关闭动效")).tag(Assignment?.some(.off))
                Text(shuffle.title).tag(Assignment?.some(.random))
                Divider()
                ForEach(effects) { effect in
                    Text(effect.meta.displayName).tag(Assignment?.some(.effect(effect.id)))
                }
                if case .effect(let id) = current, !effects.contains(where: { $0.id == id }) {
                    Text(id).tag(Assignment?.some(.effect(id)))
                }
            }
            .labelsHidden()
            .controlSize(.small)
            .frame(maxWidth: .infinity)
            .help(preview.canPlay ? preview.title : preview.subtitle)
            Button {
                preview.play(event, bundleID: bundleID, library: library, settings: settings)
            } label: { Image(systemName: "play.circle") }
            .buttonStyle(.borderless)
            .disabled(!preview.canPlay)
            .help(preview.canPlay ? T("Preview", "试播") + " · " + event.title : preview.subtitle)
        }
    }

    // MARK: Excluded Apps

    private var excludedSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            StudioSectionHeader(
                T("Excluded Apps", "排除列表"),
                subtitle: T("Folio never plays effects or captures snapshots for these apps. You can also drag .app bundles here.",
                            "这些 App 不会触发任何特效或截屏。也支持直接将 .app 拖入下方卡片。")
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
            settings.appOverrides[b] = AppRule()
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
