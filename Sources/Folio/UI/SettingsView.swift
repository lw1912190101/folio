import AppKit
import SwiftUI

enum SettingsTab: String, CaseIterable, Identifiable {
    case overview, effects, rules, diagnostics
    var id: String { rawValue }

    var title: String {
        switch self {
        case .overview: T("Overview", "总览")
        case .effects: T("Effects", "特效库")
        case .rules: T("Rules", "规则与场景")
        case .diagnostics: T("System", "权限与诊断")
        }
    }

    var symbol: String {
        switch self {
        case .overview: "square.grid.2x2"
        case .effects: "sparkles"
        case .rules: "slider.horizontal.3"
        case .diagnostics: "checkmark.shield"
        }
    }
}

final class SettingsNavigation: ObservableObject {
    @Published var tab: SettingsTab = .overview
}

struct SettingsView: View {
    @EnvironmentObject var nav: SettingsNavigation
    @ObservedObject private var settings = Settings.shared
    @ObservedObject private var library = EffectLibrary.shared
    @ObservedObject private var updater = UpdateChecker.shared

    private var needsAttention: Bool {
        !AX.isTrusted() || !SnapshotService.hasPermission
    }

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Studio.hairline.frame(width: 0.6).ignoresSafeArea()
            detail
        }
        .background(Studio.paper.ignoresSafeArea())
        .tint(Studio.accent)
        .id(settings.language)
    }

    // MARK: Sidebar

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 28) {
            brandHeader
                .padding(.top, 19)
                .padding(.horizontal, 20)

            VStack(spacing: 4) {
                ForEach(SettingsTab.allCases) { tab in
                    SidebarNavButton(
                        tab: tab,
                        selected: nav.tab == tab,
                        badge: tab == .effects ? "\(library.effects.count)"
                             : (tab == .diagnostics && updater.hasUpdate ? T("New", "新版本") : nil),
                        badgeTint: tab == .diagnostics && updater.hasUpdate ? Studio.coral : nil,
                        alertDot: tab == .diagnostics && needsAttention
                    ) {
                        withAnimation(.easeOut(duration: 0.14)) { nav.tab = tab }
                    }
                }
            }
            .padding(.horizontal, 12)

            Spacer()

            sidebarFooter
                .padding(.horizontal, 12)
                .padding(.bottom, 14)
        }
        .frame(width: 188)
        .background(Studio.rail.ignoresSafeArea())
    }

    private var brandHeader: some View {
        HStack(spacing: 10) {
            FolioEmblemView(size: 34, active: settings.isEffectivelyEnabled)
            Text("Folio")
                .font(.system(size: 29, weight: .semibold, design: .serif))
                .tracking(-1)
                .foregroundStyle(Studio.ink)
        }
    }

    private var sidebarFooter: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text("\(settings.playCount)")
                    .font(.system(size: 26, weight: .medium, design: .serif))
                    .foregroundStyle(Studio.ink)
                Text(T("Windows animated", "已播放的窗口动效"))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Divider()
            Button {
                withAnimation(.easeOut(duration: 0.14)) { nav.tab = .diagnostics }
                updater.checkForUpdates()
            } label: {
                HStack(spacing: 4) {
                    if updater.isChecking {
                        ProgressView().controlSize(.mini)
                    } else {
                        Image(systemName: updater.hasUpdate ? "arrow.down.circle.fill" : "arrow.triangle.2.circlepath")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(updater.hasUpdate ? Studio.coral : .secondary)
                    }
                    Text(updater.isChecking ? T("Checking updates…", "正在检查更新…")
                         : updater.availableRelease.map { T("Update v\($0.version)", "发现新版本 v\($0.version)") }
                         ?? T("Check for updates", "检查更新"))
                        .font(.system(size: 11, weight: .medium)).lineLimit(1).minimumScaleFactor(0.86)
                        .foregroundStyle(updater.hasUpdate ? Studio.coral : .secondary)
                    Spacer(minLength: 0)
                    if !updater.isChecking && !updater.hasUpdate {
                        Text(AppVersion.current ?? "")
                            .font(.system(size: 10).monospacedDigit()).foregroundStyle(.secondary)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(updater.isChecking)
        }
        .padding(.horizontal, 8)
        .padding(.bottom, 6)
    }

    // MARK: Detail

    private var detail: some View {
        Group {
            switch nav.tab {
            case .overview: OverviewPane()
            case .effects: EffectsPane()
            case .rules: RulesPane()
            case .diagnostics: DiagnosticsPane()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct SidebarNavButton: View {
    let tab: SettingsTab
    let selected: Bool
    let badge: String?
    var badgeTint: Color? = nil
    let alertDot: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: tab.symbol)
                    .font(.system(size: 15, weight: .medium))
                    .frame(width: 20)
                Text(tab.title)
                    .font(.system(size: 13, weight: selected ? .semibold : .medium))
                Spacer()

                if alertDot {
                    Circle()
                        .fill(Color.orange)
                        .frame(width: 7, height: 7)
                } else if let badge {
                    Text(badge)
                        .font(.system(size: 11, weight: badgeTint == nil ? .medium : .semibold).monospacedDigit())
                        .foregroundStyle(selected ? Color.white.opacity(0.85) : (badgeTint ?? .secondary))
                        .padding(.horizontal, 6).padding(.vertical, 1)
                }
            }
            .foregroundStyle(selected ? Color.white : Studio.ink.opacity(0.84))
            .padding(.horizontal, 11)
            .frame(height: 38)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(selected ? Studio.selection : (hovering ? Color.primary.opacity(0.045) : .clear))
            )
            .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .onHover { hovering = $0 }
    }
}
