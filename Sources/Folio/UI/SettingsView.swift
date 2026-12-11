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

    var tint: Color {
        switch self {
        case .overview: Color(red: 0.11, green: 0.48, blue: 0.45)
        case .effects: Studio.coral
        case .rules: Color(red: 0.86, green: 0.55, blue: 0.16)
        case .diagnostics: .green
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

    private var needsAttention: Bool {
        !AX.isTrusted() || !SnapshotService.hasPermission
    }

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Divider()
            detail
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .id(settings.language)
    }

    // MARK: Sidebar

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 14) {
            brandHeader
                .padding(.top, 26)
                .padding(.horizontal, 14)

            VStack(spacing: 4) {
                ForEach(SettingsTab.allCases) { tab in
                    SidebarNavButton(
                        tab: tab,
                        selected: nav.tab == tab,
                        badge: tab == .effects ? "\(library.effects.count)" : nil,
                        alertDot: tab == .diagnostics && needsAttention
                    ) {
                        withAnimation(.easeOut(duration: 0.14)) { nav.tab = tab }
                    }
                }
            }
            .padding(.horizontal, 10)

            Spacer()

            sidebarFooter
                .padding(.horizontal, 12)
                .padding(.bottom, 14)
        }
        .frame(width: 212)
        .background(.background.secondary.opacity(0.6))
    }

    private var brandHeader: some View {
        HStack(spacing: 11) {
            FolioEmblemView(size: 36, active: settings.isEffectivelyEnabled)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Text("Folio").font(.system(size: 16, weight: .bold))
                    Text(AppVersion.current ?? "1.0")
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 5).padding(.vertical, 1)
                        .background(Capsule().fill(Color.primary.opacity(0.07)))
                }
                HStack(spacing: 5) {
                    let active = settings.isEffectivelyEnabled && AX.isTrusted()
                    Circle()
                        .fill(!AX.isTrusted() ? Color.red : (active ? Color.green : Color.orange))
                        .frame(width: 6, height: 6)
                    Text(!AX.isTrusted() ? T("Needs permission", "缺少权限")
                         : active ? T("Active", "运行中")
                         : T("Paused", "已暂停"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
        }
    }

    private var sidebarFooter: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                VStack(alignment: .leading, spacing: 1) {
                    Text(T("Windows Sent Off", "已送走窗口"))
                        .font(.caption2).foregroundStyle(.secondary)
                    Text("\(settings.playCount)")
                        .font(.system(size: 20, weight: .bold, design: .rounded))
                        .monospacedDigit()
                }
                Spacer()
                Image(systemName: "square.2.layers.3d.top.filled")
                    .font(.system(size: 18))
                    .foregroundStyle(Studio.coral)
            }
            Divider().opacity(0.5)
            HStack(spacing: 5) {
                Image(systemName: "lock.shield.fill")
                    .font(.caption2).foregroundStyle(.green)
                Text(T("100% Offline · Local GPU", "纯本地离线 · Metal 加速"))
                    .font(.caption2).foregroundStyle(.secondary)
            }
        }
        .padding(11)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.primary.opacity(0.045))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.06), lineWidth: 1)
        )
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
    let alertDot: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(selected ? tab.tint : Color.primary.opacity(0.07))
                    Image(systemName: tab.symbol)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(selected ? Color.white : Color.secondary)
                }
                .frame(width: 24, height: 24)

                Text(tab.title)
                    .font(.system(size: 13, weight: selected ? .semibold : .medium))
                    .foregroundStyle(selected ? .primary : .secondary)

                Spacer()

                if alertDot {
                    Circle()
                        .fill(Color.orange)
                        .frame(width: 7, height: 7)
                } else if let badge {
                    Text(badge)
                        .font(.system(size: 11, weight: .medium).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6).padding(.vertical, 1)
                        .background(Capsule().fill(Color.primary.opacity(0.07)))
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(selected ? Color.primary.opacity(0.09) : (hovering ? Color.primary.opacity(0.045) : .clear))
            )
            .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}
