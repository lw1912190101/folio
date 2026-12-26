import SwiftUI

/// The overview and history use the exact same interpretation of a completed
/// close. All preview actions are local to the Studio and never enter this log.
private enum CloseKind: Hashable {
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
        let status = item.map { CloseKind($0) }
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
    @State private var filter: CloseKind = .all

    var body: some View {
        let closes = engine.recentActivity.filter { $0.event == .close }
        let extra: [CloseKind] = [.effectOnly, .placeholder]
        let choices: [CloseKind] = [.all, .snapshot, .lightweight, .skip] +
            extra.filter { kind in filter == kind || closes.contains { CloseKind($0) == kind } }
        let records = closes.filter { filter == .all || CloseKind($0) == filter }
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
                                StudioCloseRow(entry: record)
                            }
                        }
                        .padding(.horizontal, 20)
                    }
                }
                Text(T("Snapshot uses the window image. Lightweight exits don't display an image of the window. Skipped entries show the reason.",
                       "实景使用窗口截图，轻量退场不会显示窗口画面。跳过的窗口会注明原因。"))
                    .font(.system(size: 13)).foregroundStyle(Studio.muted)
            }
            .frame(maxWidth: 1090)
            .padding(.horizontal, 32).padding(.vertical, 27)
            .frame(maxWidth: .infinity)
        }
    }
}

private struct StudioCloseRow: View {
    let entry: ActivityEntry

    var body: some View {
        let kind = CloseKind(entry)
        HStack(spacing: 12) {
            Text(entry.time, format: .dateTime.hour().minute().second())
                .monospacedDigit().font(.system(size: 12)).foregroundStyle(Studio.muted)
                .frame(minWidth: 65, alignment: .leading)
            Text(entry.appName)
                .font(.system(size: 14, weight: .semibold)).foregroundStyle(Studio.ink)
                .lineLimit(1).help(entry.appName)
            Spacer(minLength: 10)
            Text(entry.skipReason ?? [entry.effectName, entry.sourceDetail].compactMap { $0 }.joined(separator: " · "))
                .font(.system(size: 13)).foregroundStyle(Studio.muted)
                .multilineTextAlignment(.trailing).fixedSize(horizontal: false, vertical: true)
            Text(kind.title)
                .font(.system(size: 12, weight: .medium))
                .fixedSize()
                .foregroundStyle(kind == .skip ? Studio.muted : Studio.accent)
                .padding(.horizontal, 10).padding(.vertical, 5)
                .background(kind == .skip ? Studio.hairline : Studio.wash, in: RoundedRectangle(cornerRadius: 8))
        }
        .padding(.vertical, 19).padding(.horizontal, 4)
    }
}
