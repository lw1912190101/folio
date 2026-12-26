import SwiftUI

/// Reserve the bottom row before sizing the stage. A short window should
/// still show the names and durations of all four suggested effects.
private struct OverviewLayout {
    let width: CGFloat
    let short: Bool
    let inset, gap, side, left, height, tileWidth, coverHeight, top: CGFloat
    var coverGap: CGFloat { width < 930 ? 13 : 18 }
    var timeline: CGFloat { short ? 44 : 52 }

    init(_ size: CGSize) {
        width = min(size.width, 1160)
        short = size.height < 610
        let compact = width < 930
        inset = compact ? 24 : 32
        gap = compact ? 20 : 32
        side = compact && Lang.isChinese ? 248 : 285
        left = max(300, width - inset * 2 - gap - side)
        top = short ? 14 : compact ? 21 : 27
        tileWidth = max(1, (width - inset * 2 - (compact ? 39 : 54)) / 4)
        coverHeight = min(tileWidth / 1.94, short ? 104 : 135)
        let otherRows: CGFloat = short ? 137 : 176
        let available = size.height - top - otherRows - coverHeight
        height = max(225, min(left / (compact ? 1.70 : 1.94), available))
    }
}

struct OverviewPane: View {
    @EnvironmentObject private var nav: SettingsNavigation
    @ObservedObject private var settings = Settings.shared
    @ObservedObject private var library = EffectLibrary.shared
    @StateObject private var artwork = StudioArtwork()
    @State private var shuffledID: String?
    @State private var picking = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var event: WindowEvent { nav.libraryEvent }
    private var preview: AssignmentPreview {
        AssignmentPreview(settings.assignment(for: event), for: event, settings: settings, library: library)
    }

    /// Keep a user's current choice in view, even when selected in a profile
    /// or the full library. Fill the other three slots with compatible prints.
    private func suggestions(for preview: AssignmentPreview) -> [Effect] {
        let curated = event == .open ? ["sparkle", "bloom", "gilded-edge", "fireflies"]
            : ["confetti", "origami-fold", "pixel-dissolve", "venetian"]
        let compatible = library.selectableEffects(for: event)
        var items = curated.compactMap { id in compatible.first { $0.id == id } }
        if preview.canPlay, let fixed = preview.fixed, !items.contains(where: { $0 === fixed }) {
            let style = StudioArtwork.style(for: fixed.id)
            if let index = items.firstIndex(where: { StudioArtwork.style(for: $0.id) == style }) {
                items[index] = fixed
            } else { items.insert(fixed, at: 0) }
        }
        for item in compatible where items.count < 4 && !items.contains(where: { $0 === item }) {
            items.append(item)
        }
        return Array(items.prefix(4))
    }

    var body: some View {
        let preview = preview
        let sample = preview.fixed ?? preview.shuffle.first { $0.id == shuffledID } ?? preview.shuffle.first
        GeometryReader { proxy in
            let layout = OverviewLayout(proxy.size)
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    HStack(alignment: .top, spacing: layout.gap) {
                        StudioMotionStage(event: event, sample: sample, preview: preview, artwork: artwork,
                                          height: layout.height, short: layout.short, choose: { picking = true }, reshuffle: {
                            guard let next = preview.shuffle.filter({ $0.id != sample?.id }).randomElement() else { return }
                            shuffledID = next.id
                            nav.autoplay = true
                        })
                        .id("\(event.rawValue)-\(sample?.id ?? "")-\(preview.assignment == .random)")
                        .frame(width: layout.left)
                        .popover(isPresented: $picking, arrowEdge: .trailing) {
                            EffectChooser(event: event) { picking = false }
                        }
                        events(short: layout.short).frame(width: layout.side, height: layout.height + layout.timeline)
                    }
                    HStack {
                        Text(T("Effects for ", "") + event.title + T("", "的特效"))
                            .font(Studio.serif(21)).foregroundStyle(Studio.ink)
                        Spacer()
                        Button { nav.select(.effects) } label: {
                            HStack(spacing: 6) {
                                Text(T("Browse effects", "浏览特效库"))
                                Image(systemName: "arrow.right")
                            }
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(Studio.accent)
                            .padding(.vertical, 5)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                    .frame(height: 30)
                    .padding(.top, layout.short ? 12 : 25).padding(.bottom, layout.short ? 11 : 16)
                    HStack(alignment: .top, spacing: layout.coverGap) {
                        ForEach(suggestions(for: preview)) { effect in
                            StudioEffectPrint(effect: effect, artwork: artwork,
                                              coverHeight: layout.coverHeight, selected: preview.fixed === effect,
                                              speed: settings.speed(for: event)) {
                                settings.assignments[event] = .effect(effect.id)
                                nav.autoplay = settings.isEffectivelyEnabled && !reduceMotion
                            }
                            .frame(width: layout.tileWidth)
                        }
                    }
                }
                .frame(width: max(0, layout.width - layout.inset * 2), alignment: .leading)
                .padding(.horizontal, layout.inset)
                .padding(.top, layout.top).padding(.bottom, layout.short ? 11 : 22)
                .frame(maxWidth: .infinity)
            }
        }
        .onChange(of: event) { shuffledID = nil; nav.autoplay = false }
        .onDisappear { nav.autoplay = false }
    }

    private func events(short: Bool) -> some View {
        VStack(spacing: short ? 8 : 12) {
            HStack {
                Text(SettingsTab.overview.title).font(Studio.heading).foregroundStyle(Studio.ink)
                    .lineLimit(1).minimumScaleFactor(0.78)
                Spacer(minLength: 0)
                Toggle(T("Enable effects", "开启动效"), isOn: Binding(
                    get: { settings.isEffectivelyEnabled },
                    set: { enabled in
                        if enabled { settings.resumeFromPause() }
                        else { settings.pausedUntil = nil; settings.enabled = false }
                    }
                ))
                .toggleStyle(StudioMasterSwitch())
                .help(settings.isEffectivelyEnabled ? T("Turn off effects", "关闭动效") : T("Enable effects", "开启动效"))
            }
            .frame(height: short ? 33 : 39).padding(.horizontal, 3)
            VStack(spacing: 5) {
                ForEach([WindowEvent.close, .quit, .open, .minimize]) { choice in
                    StudioEventRow(event: choice, active: event == choice,
                                   preview: AssignmentPreview(settings.assignment(for: choice), for: choice)) {
                        nav.libraryEvent = choice
                    }
                }
            }
            .frame(maxHeight: .infinity)
            StudioCloseSummary()
        }
    }
}

private struct StudioEventRow: View {
    let event: WindowEvent
    let active: Bool
    let preview: AssignmentPreview
    let select: () -> Void
    @State private var selecting = false
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 0) {
            Button(action: select) {
                HStack(spacing: 9) {
                    Image(systemName: event == .quit ? "power" : event.symbol)
                        .font(.system(size: 16)).frame(width: 19)
                    Text(event.title).font(.system(size: 14, weight: .medium))
                    Spacer(minLength: 4)
                }
                .padding(.leading, 13)
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
            }
            .fixedSize(horizontal: true, vertical: false)
            .accessibilityAddTraits(active ? .isSelected : [])
            .help(T("Show in preview", "在左侧预览"))
            Button { select(); selecting = true } label: {
                HStack(spacing: 10) {
                    Spacer(minLength: 4)
                    Text(preview.assignment == .off ? T("Off", "未启用") : preview.title)
                        .font(.system(size: 13, weight: active ? .semibold : .regular))
                        .lineLimit(1).minimumScaleFactor(0.82)
                        .foregroundStyle(active ? Studio.accent : Studio.muted)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .medium)).foregroundStyle(Studio.muted.opacity(0.75))
                }
                .padding(.trailing, 15)
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
            }
            .help(preview.title + " · " + preview.subtitle)
            .accessibilityLabel(event.title + " · " + preview.title)
            .popover(isPresented: $selecting, arrowEdge: .leading) {
                EffectChooser(event: event) { selecting = false }
            }
        }
        .buttonStyle(.plain)
        .foregroundStyle(active ? Studio.accent : Studio.ink)
        .frame(minHeight: 40, maxHeight: .infinity)
        .background(active || hovering ? Studio.wash : .clear, in: RoundedRectangle(cornerRadius: 12))
        .onHover { hovering = $0 }
    }
}

/// Keep time-dependent updates inside the stage. One scrub never redraws the
/// effect list or writes to Settings.
private struct StudioMotionStage: View {
    let event: WindowEvent
    let sample: Effect?
    let preview: AssignmentPreview
    let artwork: StudioArtwork
    let height: CGFloat
    let short: Bool
    let choose: () -> Void
    let reshuffle: () -> Void
    @EnvironmentObject private var nav: SettingsNavigation
    @ObservedObject private var settings = Settings.shared
    @ObservedObject private var library = EffectLibrary.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @StateObject private var playback = StudioPlayback(progress: 0)
    @State private var hovering = false

    private var speed: Double { settings.speed(for: event) }
    private var duration: Double { sample?.meta.playbackDuration(speed: speed) ?? 0 }
    private var enabled: Bool { settings.isEffectivelyEnabled && preview.canPlay }
    private var ready: Bool { enabled && sample?.isReady == true }

    private var poster: Double {
        switch sample?.id {
        case "confetti", "petal-breeze": 0.115
        case "origami-fold": 0.28
        case "pixel-dissolve", "bloom": 0.36
        case "venetian": 0.43
        case "sparkle", "fireflies": 0.45
        case "gilded-edge": 0.50
        default: 0.29
        }
    }

    private func toggle() {
        if playback.progress >= 1 && preview.shuffle.count > 1 {
            reshuffle()
        } else {
            playback.toggle(seconds: duration)
        }
    }

    var body: some View {
        VStack(spacing: short ? 8 : 16) {
            ZStack {
                StudioPrint(image: artwork.lake)
                if enabled, let sample {
                    if !sample.isReady || (playback.poster && event != .open &&
                        (settings.lightweightEffects || sample.id == "confetti" || sample.id == "petal-breeze")) {
                        StudioCrane(image: artwork.crane)
                    }
                    EffectThumbnail(effect: sample, windowWidth: 0.435, windowCenterX: 0.476,
                                    transparent: true, animate: false, event: event,
                                    progress: playback.poster ? poster : playback.progress, artwork: .tactile)
                    Button { toggle() } label: {
                        ZStack {
                            Color.clear
                            if hovering || !ready {
                                Circle().fill(.black.opacity(0.52)).frame(width: 54, height: 54)
                                    .overlay(Circle().strokeBorder(.white.opacity(0.42)))
                                if ready {
                                    Image(systemName: playback.playing ? "pause.fill" : "play.fill")
                                        .font(.system(size: 20)).foregroundStyle(.white)
                                } else {
                                    ProgressView().controlSize(.small)
                                }
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(!ready)
                    .accessibilityLabel(playback.playing ? T("Pause preview", "暂停预览") : T("Play preview", "播放预览"))
                    .onHover { hovering = $0 }
                    .contextMenu {
                        Button(T("Play on screen", "在屏幕上试播")) {
                            preview.play(event, preferred: sample)
                        }
                        Button(T("Choose an effect…", "选择特效…"), action: choose)
                    }
                } else {
                    StudioCrane(image: artwork.crane)
                    Color.black.opacity(0.42)
                    HStack(spacing: 12) {
                        Text(unavailable).font(.system(size: 15, weight: .medium)).foregroundStyle(.white)
                        Button(settings.isEffectivelyEnabled ? T("Choose effect", "选择特效") : T("Enable", "启用")) {
                            if settings.isEffectivelyEnabled { choose() } else { settings.resumeFromPause() }
                        }
                        .buttonStyle(.borderedProminent).tint(Studio.pineTeal)
                    }
                }
            }
            .frame(height: height)
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .studioPlaybackLifecycle(playback)
            HStack(spacing: 16) {
                StudioTimeline(playback: playback, label: T("Preview timeline", "动效时间轴"),
                               time: String(format: "%.2f / %.2f s", duration * (playback.poster ? poster : playback.progress), duration),
                               toggle: toggle)
                    .disabled(!ready)
                speedMenu.disabled(!enabled)
            }
        }
        .onAppear {
            playback.setPoster(poster)
            if !enabled { nav.autoplay = false }
        }
        .onChange(of: nav.autoplay && ready, initial: true) { _, requested in
            guard requested else { return }
            nav.autoplay = false
            if !reduceMotion { playback.start(seconds: duration) }
        }
        .onChange(of: enabled) { if !enabled { playback.pause(); nav.autoplay = false } }
        .onChange(of: speed) { playback.pause() }
        .onChange(of: settings.lightweightEffects) { playback.pause() }
    }

    private var unavailable: String {
        if !settings.isEffectivelyEnabled {
            return settings.enabled ? T("Effects paused", "动效已暂停") : T("Effects off", "动效已关闭")
        }
        if preview.assignment == .off { return T("No effect assigned", "此动作未分配特效") }
        return preview.assignment == .random ? T("Empty shuffle pool", "随机池为空") : T("Effect unavailable", "特效暂不可用")
    }

    private var speedMenu: some View {
        Menu {
            ForEach([0.5, 0.7, 1.0, 1.3, 1.6, 2.0, 2.5], id: \.self) { value in
                Button {
                    settings.setSpeed(value, for: event)
                } label: {
                    if abs(speed - value) < 0.001 {
                        Label(String(format: "%.1f×", value), systemImage: "checkmark")
                    } else {
                        Text(String(format: "%.1f×", value))
                    }
                }
            }
            Divider()
            Button(T("Use default", "使用默认速度") + String(format: " · %.1f×", settings.speed)) {
                settings.setSpeed(settings.speed, for: event)
            }
        } label: {
            HStack(spacing: 7) {
                Text(String(format: "%.1f×", speed)).font(.system(size: 13, weight: .medium).monospacedDigit())
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 11, weight: .semibold))
            }
            .foregroundStyle(Studio.ink)
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .help(event.title + " · " + T("Playback speed", "播放速度"))
    }
}

private struct StudioEffectPrint: View {
    let effect: Effect
    let artwork: StudioArtwork
    let coverHeight: CGFloat
    let selected: Bool
    let speed: Double
    let choose: () -> Void
    @State private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: choose) {
            VStack(alignment: .leading, spacing: 10) {
                StudioPrint(image: artwork.covers[StudioArtwork.style(for: effect.id)])
                    .frame(height: coverHeight)
                    .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                    .overlay(alignment: .topTrailing) {
                        if selected {
                            Image(systemName: "checkmark")
                                .font(.system(size: 12, weight: .bold))
                                .foregroundStyle(Studio.pineTeal)
                                .frame(width: 23, height: 23)
                                .background(Studio.warmIvory, in: Circle())
                                .shadow(color: .black.opacity(0.12), radius: 2, y: 1)
                                .padding(9)
                        }
                    }
                    .overlay {
                        if selected {
                            RoundedRectangle(cornerRadius: 15, style: .continuous)
                                .stroke(Studio.accent, lineWidth: 2).padding(-4)
                        }
                    }
                    .offset(y: hovering && !reduceMotion ? -3 : 0)
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: hovering)
                HStack(spacing: 6) {
                    Text(effect.meta.displayName)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Studio.ink).lineLimit(1)
                    Spacer(minLength: 0)
                    Text(String(format: "%.2f s", effect.meta.playbackDuration(speed: speed)))
                        .font(.system(size: 12).monospacedDigit()).foregroundStyle(Studio.muted)
                        .fixedSize()
                }
                .padding(.horizontal, 1)
            }
            .contentShape(Rectangle())
        }
        .frame(maxWidth: .infinity)
        .buttonStyle(.plain)
        .help(effect.meta.displayName)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .onHover { hovering = $0 }
    }
}

private struct StudioMasterSwitch: ToggleStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: {
            Capsule()
                .fill(configuration.isOn ? Color(red: 0.145, green: 0.447, blue: 0.384) : Studio.hairline)
                .frame(width: 41, height: 24)
                .overlay(alignment: configuration.isOn ? .trailing : .leading) {
                    Circle().fill(.white).frame(width: 18, height: 18)
                        .shadow(color: .black.opacity(0.14), radius: 2, y: 1)
                        .padding(.horizontal, 3)
                }
                .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: configuration.isOn)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityRepresentation {
            Toggle(isOn: configuration.$isOn) { configuration.label }.toggleStyle(.switch)
        }
    }
}
