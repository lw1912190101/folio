import SwiftUI

/// Summary, history and diagnostics classify the same event consistently.
/// A failed presentation may still have a selected effect and a source.
enum StudioActivityKind: Hashable {
    case all, snapshot, lightweight, skip, effectOnly, placeholder

    init(_ entry: ActivityEntry) {
        if entry.skipReason != nil { self = .skip; return }
        switch entry.source {
        case .snapshot: self = .snapshot
        case .lightweight: self = .lightweight
        case .effectOnly: self = .effectOnly
        case .placeholder: self = .placeholder
        }
    }

    var title: String {
        switch self {
        case .all: T("All", "全部")
        case .snapshot: T("Snapshot", "实景")
        case .lightweight: T("Lightweight", "轻量")
        case .skip: T("Skipped", "跳过")
        case .effectOnly: T("Effect only", "纯特效")
        case .placeholder: T("Placeholder", "占位")
        }
    }
}

struct StudioCloseSummary: View {
    @EnvironmentObject private var nav: SettingsNavigation
    @ObservedObject private var engine = ExitEngine.shared

    var body: some View {
        let item = engine.recentActivity.first { $0.event == .close }
        let status = item.map { StudioActivityKind($0) }
        Button { nav.select(.journal) } label: {
            HStack(spacing: 5) {
                Image(systemName: status == .skip ? "minus.circle" : status == nil ? "clock" : "checkmark.circle")
                    .font(.system(size: 13))
                Text(status.map { T("Last close · ", "上次关窗 · ") + $0.title } ?? T("No closes yet", "暂无关窗记录"))
                    .lineLimit(1)
                    .minimumScaleFactor(0.87)
                Spacer(minLength: 2)
                Text(T("History", "查看记录")).fontWeight(.medium).foregroundStyle(Studio.accent)
                Image(systemName: "chevron.right").font(.system(size: 10)).foregroundStyle(Studio.accent)
            }
            .font(.system(size: 12))
            .foregroundStyle(Studio.muted)
            .padding(.horizontal, 3)
            .padding(.top, 17)
            .overlay(alignment: .top) { Studio.hairline.frame(height: 1) }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(item?.skipReason ?? item?.sourceDetail ?? SettingsTab.journal.title)
    }
}

struct StudioJournalPane: View {
    @ObservedObject private var engine = ExitEngine.shared
    @State private var filter: StudioActivityKind = .all

    var body: some View {
        let closes = engine.recentActivity.filter { $0.event == .close }
        let extra: [StudioActivityKind] = [.effectOnly, .placeholder]
        let choices: [StudioActivityKind] = [.all, .snapshot, .lightweight, .skip] +
            extra.filter { kind in filter == kind || closes.contains { StudioActivityKind($0) == kind } }
        let records = closes.filter { filter == .all || StudioActivityKind($0) == filter }
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack {
                    Text(SettingsTab.journal.title).font(Studio.heading).foregroundStyle(Studio.ink)
                    Spacer()
                    StudioSegments(values: choices, selection: $filter) { $0.title }
                }
                Text(T("Recent close events from this session on this Mac. Previews are excluded.",
                       "仅显示本机本次运行期间的近期关窗记录。试播不会新增记录。"))
                    .font(.system(size: 13)).foregroundStyle(Studio.muted)
                StudioCard(padding: 0) {
                    if records.isEmpty {
                        VStack(spacing: 12) {
                            Image(systemName: "clock.arrow.circlepath").font(.system(size: 28))
                            Text(closes.isEmpty ? T("No close events yet", "尚未检测到关窗事件") :
                                 T("No closes match this filter", "没有符合该筛选条件的记录"))
                                .font(.system(size: 15, weight: .medium))
                            if closes.isEmpty {
                                Text(T("Close a window in another app, then return here.", "关闭其他应用的一扇窗口，再回到这里查看。"))
                            } else {
                                Button(T("Show all", "显示全部")) { filter = .all }
                            }
                        }
                        .foregroundStyle(Studio.muted)
                        .frame(maxWidth: .infinity, minHeight: 256)
                    } else {
                        LazyVStack(spacing: 0) {
                            ForEach(records) { record in
                                if record.id != records.first?.id { Studio.hairline.frame(height: 1) }
                                StudioActivityRow(entry: record)
                            }
                        }
                        .padding(.horizontal, 20)
                    }
                }
                Text(T("Snapshot exits use the window image. Lightweight exits play without it, so the result can differ from the selected effect. Skipped means no animation played.",
                       "实景退场使用窗口画面。轻量退场也会播放，但不显示窗口画面，效果可能与所选特效不同。跳过表示未播放。"))
                    .font(.system(size: 13)).foregroundStyle(Studio.muted)
            }
            .frame(maxWidth: 1090)
            .padding(.horizontal, 32).padding(.vertical, 27)
            .frame(maxWidth: .infinity)
        }
    }
}

/// Keep the selection separate from the actual presentation. Optional timing
/// and capture details are selectable even when a narrow window wraps them.
struct StudioActivityRow: View {
    let entry: ActivityEntry
    var showEvent = false

    private var kind: StudioActivityKind { StudioActivityKind(entry) }
    private var reason: String? { entry.skipReason ?? entry.sourceDetail }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(entry.time, format: .dateTime.hour().minute().second())
                .font(.system(size: 12).monospacedDigit()).foregroundStyle(Studio.muted)
                .fixedSize().frame(minWidth: 65, alignment: .leading)
            VStack(alignment: .leading, spacing: 5) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) {
                        application.fixedSize()
                        Spacer(minLength: 4)
                        explanation.fixedSize()
                        status
                    }
                    VStack(alignment: .leading, spacing: 5) {
                        HStack(spacing: 12) {
                            application
                            Spacer(minLength: 4)
                            status
                        }
                        explanation
                    }
                }
                if let detail = entry.captureDetail, !detail.isEmpty {
                    Text(detail)
                        .font(.system(size: 12).monospacedDigit())
                        .foregroundStyle(Studio.muted)
                        .lineSpacing(2)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, showEvent ? 8 : 14).padding(.horizontal, 4)
    }

    private var application: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(entry.appName)
                .font(.system(size: showEvent ? 13 : 14, weight: .semibold))
                .foregroundStyle(Studio.ink)
                .lineLimit(1).help(entry.appName)
            if showEvent {
                Text(entry.event.title).font(.system(size: 12)).foregroundStyle(Studio.muted).fixedSize()
            }
        }
    }

    private var explanation: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            if let effect = entry.effectName {
                Text(T("Selected “\(effect)”", "所选「\(effect)」"))
                    .foregroundStyle(Studio.muted)
            }
            if let reason {
                Text(reason).foregroundStyle(Studio.ink)
            }
        }
        .font(.system(size: showEvent ? 12 : 13))
        .fixedSize(horizontal: false, vertical: true)
    }

    private var status: some View {
        let skipped = kind == .skip
        return HStack(spacing: 5) {
            Image(systemName: skipped ? "minus.circle" : "checkmark.circle").accessibilityHidden(true)
            Text(skipped ? T("Skipped", "已跳过") : T("Played · ", "已播放 · ") + kind.title)
        }
        .font(.system(size: 12, weight: .medium))
        .fixedSize()
        .foregroundStyle(skipped ? Studio.muted : Studio.accent)
        .padding(.horizontal, 9).padding(.vertical, 4)
        .background(skipped ? Studio.hairline.opacity(0.55) : Studio.wash, in: RoundedRectangle(cornerRadius: 8))
    }
}
