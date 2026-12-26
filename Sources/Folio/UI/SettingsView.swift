import AppKit
import SwiftUI

enum SettingsTab: String, CaseIterable, Identifiable {
    case overview, effects, journal, general, rules, profiles, diagnostics
    var id: String { rawValue }

    static let primary: [Self] = [.overview, .effects, .journal]
    static let preferences: [Self] = [.general, .rules, .profiles, .diagnostics]

    var title: String {
        switch self {
        case .overview: T("Window Motion", "窗口动效")
        case .effects: T("Effects", "特效库")
        case .journal: T("Close History", "关窗记录")
        case .general: T("Preferences", "偏好设置")
        case .rules: T("Rules & Scenes", "规则与场景")
        case .profiles: T("Profiles & Sync", "方案与同步")
        case .diagnostics: T("Permissions & Diagnostics", "权限与诊断")
        }
    }

    var symbol: String {
        switch self {
        case .overview: "macwindow"
        case .effects: "sparkles"
        case .journal: "clock.arrow.circlepath"
        case .general: "gearshape"
        case .rules: "slider.horizontal.3"
        case .profiles: "bookmark"
        case .diagnostics: "checkmark.shield"
        }
    }
}

final class SettingsNavigation: ObservableObject {
    @Published var tab: SettingsTab = .overview
    @Published var libraryEvent: WindowEvent = .close
    @Published var libraryEffectID: String?
    @Published var autoplay = false

    @MainActor func select(_ destination: SettingsTab) {
        guard destination != tab, ShaderEditingGuard.shared.canProceed() else { return }
        if destination == .effects { libraryEffectID = Settings.shared.assignment(for: libraryEvent).effectID }
        tab = destination
    }
}

struct SettingsView: View {
    @EnvironmentObject var nav: SettingsNavigation
    @ObservedObject private var settings = Settings.shared

    var body: some View {
        GeometryReader { proxy in
            VStack(spacing: 0) {
                StudioHeader(height: proxy.size.height < 666 ? 59 : 75)
                detail.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(Studio.paper.ignoresSafeArea())
        .tint(Studio.accent)
        .id(settings.language)
    }

    @ViewBuilder private var detail: some View {
        switch nav.tab {
        case .overview: OverviewPane()
        case .effects: EffectsPane()
        case .journal: StudioJournalPane()
        case .general: StudioPreferencesPane()
        case .rules: RulesPane()
        case .profiles: ProfilesPane()
        case .diagnostics: DiagnosticsPane()
        }
    }
}

private struct StudioHeader: View {
    let height: CGFloat
    @EnvironmentObject private var nav: SettingsNavigation
    @Environment(\.colorScheme) private var scheme
    @ObservedObject private var settings = Settings.shared
    @ObservedObject private var updater = UpdateChecker.shared
    @State private var hovered: SettingsTab?

    var body: some View {
        GeometryReader { proxy in
            let compact = proxy.size.width < 930
            HStack(spacing: compact ? 13 : 19) {
                Button { nav.select(.overview) } label: {
                    HStack(spacing: 10) {
                        FolioEmblemView(size: compact ? 32 : 36, active: settings.isEffectivelyEnabled)
                        Text("Folio")
                            .font(.custom("Georgia", fixedSize: compact ? 27 : 31).weight(.bold))
                            .tracking(-1.5)
                            .foregroundStyle(Studio.ink)
                    }
                }
                .buttonStyle(.plain)
                .help(SettingsTab.overview.title)
                .padding(.trailing, compact ? 5 : (Lang.isChinese ? 47 : 25))
                HStack(spacing: compact ? 17 : 25) {
                    ForEach(SettingsTab.primary) { tab in
                        let active = nav.tab == tab
                        Button { nav.select(tab) } label: {
                            HStack(spacing: 6) {
                                Image(systemName: tab.symbol)
                                    .font(.system(size: 15, weight: .regular))
                                Text(tab.title).font(.system(size: compact ? 13 : 14, weight: .medium))
                            }
                            .foregroundStyle(active || hovered == tab ? Studio.accent : Studio.muted)
                            .padding(.horizontal, 2)
                            .frame(maxHeight: .infinity)
                            .contentShape(Rectangle())
                            .overlay(alignment: .bottom) {
                                if active { Capsule().fill(Studio.accent).frame(height: 3) }
                            }
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(active ? .isSelected : [])
                        .onHover { if $0 { hovered = tab } else if hovered == tab { hovered = nil } }
                    }
                }
                .lineLimit(1)
                Spacer(minLength: 0)
                preferences
                let dark = scheme == .dark
                Button { settings.appearance = dark ? .light : .dark } label: {
                    Image(systemName: dark ? "sun.max" : "moon")
                        .font(.system(size: 16))
                        .foregroundStyle(Studio.ink)
                        .frame(width: 34, height: 34)
                        .background(Studio.panel, in: Circle())
                        .overlay(Circle().strokeBorder(Studio.hairline))
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(dark ? T("Use light appearance", "切换到浅色") : T("Use dark appearance", "切换到深色"))
                .help(dark ? T("Use light appearance", "切换到浅色") : T("Use dark appearance", "切换到深色"))
            }
            .padding(.horizontal, compact ? 24 : 31)
            .frame(height: height)
        }
        .frame(height: height)
        .background(alignment: .bottom) { Studio.hairline.frame(height: 1) }
    }

    private var preferences: some View {
        Menu {
            ForEach(SettingsTab.preferences) { tab in
                Button { nav.select(tab) } label: {
                    Label(tab.title, systemImage: nav.tab == tab ? "checkmark" : tab.symbol)
                }
            }
            Divider()
            if let until = settings.pausedUntil, until > Date() {
                Button(T("Resume effects", "恢复动效")) { settings.resumeFromPause() }
            } else if settings.enabled {
                Menu(T("Pause effects", "暂停动效")) {
                    Button(T("15 minutes", "15 分钟")) { settings.pause(for: 900) }
                    Button(T("1 hour", "1 小时")) { settings.pause(for: 3600) }
                    Button(T("3 hours", "3 小时")) { settings.pause(for: 10800) }
                }
            }
            Button(T("Follow system appearance", "外观跟随系统")) { settings.appearance = .system }
                .disabled(settings.appearance == .system)
            Divider()
            Button(updater.upcomingVersion.map { T("Update to v\($0)…", "更新到 v\($0)…") }
                   ?? T("Check for Updates…", "检查更新…")) {
                nav.select(.diagnostics)
                if nav.tab == .diagnostics { updater.checkForUpdates() }
            }.disabled(updater.isChecking)
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "gearshape").font(.system(size: 16))
                if Lang.isChinese { Text("设置").font(.system(size: 12)) }
            }
            .foregroundStyle(SettingsTab.preferences.contains(nav.tab) ? Studio.accent : Studio.muted)
            .padding(.vertical, 8)
            .overlay(alignment: .topTrailing) {
                if updater.hasUpdate || !AX.isTrusted() || !SnapshotService.hasPermission {
                    Circle().fill(updater.hasUpdate ? Studio.coral : .orange)
                        .frame(width: 7, height: 7).offset(x: 4, y: 4)
                }
            }
        }
        .fixedSize()
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .help(T("Settings, diagnostics and updates", "设置、诊断与更新"))
        .accessibilityLabel(T("Settings, diagnostics and updates", "设置、诊断与更新"))
    }
}
