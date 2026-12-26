import Combine
import SwiftUI

struct PerformanceHistoryView: View {
    @State private var hours = 1
    @State private var report = PerformanceHistory.Report()
    @State private var selected: Int?
    @State private var expanded = false
    @State private var now = Date()
    let visible: Bool
    private let source = PerformanceHistory.shared
    private func update() {
        now = Date()
        report = source.report(hours: hours, at: now)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            StudioSectionHeader(T("Performance history", "长期性能统计"),
                subtitle: T("Since launch · In memory only · Minute buckets",
                            "仅在本次运行期间保留，按分钟汇总进程数据。")) {
                Picker(T("Range", "时间范围"), selection: $hours) {
                    Text(T("1 hour", "1 小时")).tag(1)
                    Text(T("24 hours", "24 小时")).tag(24)
                }.pickerStyle(.segmented).labelsHidden().frame(width: 160)
            }
            StudioCard {
                VStack(alignment: .leading, spacing: 13) {
                    HStack {
                        Text(period).fontWeight(.medium)
                        Spacer()
                        Text(T("\(report.measuredMinutes) sampled minutes", "已采样 \(report.measuredMinutes) 分钟"))
                    }.font(.caption).foregroundStyle(.secondary)
                    plot(T("Memory", "物理内存"), color: Studio.accent, unit: " MB", values: report.series.map(\.peak))
                    plot("CPU", color: Studio.coral, unit: "%", values: report.series.map(\.cpu))
                    plot(T("Animations", "播放次数"), color: .blue, unit: "",
                         values: report.series.map { $0.stamp < 0 ? nil : Double($0.plays) })
                    Text(T("Each bar spans \(hours == 1 ? 1 : 15) min. Memory and CPU show sampled peaks. Gaps have no data.",
                           "每格 \(hours == 1 ? 1 : 15) 分钟。内存和 CPU 显示该时段采样峰值，空白处可能没有样本。"))
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Divider()
                    HStack {
                        let cpu = report.meanCPU.map { String(format: "%.2f%%", $0) } ?? "—"
                        let missed = report.dropped.map { String(format: "%.1f%%", $0) } ?? "—"
                        Text(T("Avg. CPU  \(cpu)", "平均 CPU  \(cpu)"))
                        Spacer()
                        Text(T("\(report.total.plays) animations", "播放 \(report.total.plays) 次"))
                        Spacer()
                        Text(T("Est. drops  \(missed)", "估算掉帧率  \(missed)"))
                    }.font(.caption.monospacedDigit())
                }
            }
            StudioCard(padding: 14) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text(T("Slowest effects", "特效耗时排行")).font(.callout.weight(.semibold))
                        Spacer()
                        Text(T("Live GPU mean · ms/frame", "真实窗口 GPU 平均耗时 · 毫秒/帧"))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    if report.ranking.isEmpty {
                        Text(T("Play an animation on a real window to see its cost here. Previews are excluded.",
                               "实际打开或关闭窗口后显示耗时，不计入预览和离屏测速。"))
                            .font(.caption).foregroundStyle(.secondary)
                    } else {
                        ForEach(Array(report.ranking.prefix(expanded ? 50 : 5)), id: \.id) { row in
                            HStack(spacing: 10) {
                                Text(EffectLibrary.shared.effect(id: row.id)?.meta.displayName ?? row.id)
                                    .lineLimit(1).frame(width: 106, alignment: .leading)
                                GeometryReader { g in
                                    let peak = max(0.001, report.ranking.first?.cost.mean ?? 1)
                                    Capsule().fill(Studio.hairline).overlay(alignment: .leading) {
                                        Capsule().fill(row.cost.mean > 8.33 ? Studio.coral : Studio.accent)
                                            .frame(width: max(1, g.size.width * row.cost.mean / peak))
                                    }
                                }.frame(height: 5)
                                Text(T("\(row.cost.frames) frames", "\(row.cost.frames) 帧"))
                                    .foregroundStyle(.secondary).frame(minWidth: 64, alignment: .trailing)
                                Text(String(format: "%.2f", row.cost.mean)).frame(width: 50, alignment: .trailing)
                            }.font(.caption.monospacedDigit())
                        }
                        if report.ranking.count > 5 {
                            Button(expanded ? T("Less", "收起") : T("More", "查看更多")) { expanded.toggle() }
                                .buttonStyle(.link).font(.caption)
                        }
                    }
                }
            }
        }.onAppear(perform: update)
            .onChange(of: hours) { selected = nil; update() }
            .onChange(of: visible) { if visible { update() } }
            .onReceive(source.changes.throttle(for: .seconds(2), scheduler: DispatchQueue.main, latest: true)) { _ in
                if visible { update() }
            }
    }
    private var period: String {
        guard let selected else { return T("Peak · Hover for details", "峰值 · 悬停查看时段") }
        let step = hours == 1 ? 1 : 15
        let end = Int(now.timeIntervalSince1970 / 60) - (report.series.count - 1 - selected) * step
        func label(_ minute: Int) -> String {
            Date(timeIntervalSince1970: Double(minute * 60)).formatted(date: .omitted, time: .shortened)
        }
        return step == 1 ? label(end) : label(end - step + 1) + " – " + label(end)
    }
    private func plot(_ title: String, color: Color, unit: String, values: [Double?]) -> some View {
        let peak = values.compactMap { $0 }.max()
        let value = selected.flatMap { values.indices.contains($0) ? values[$0] : nil }
        let label = (selected == nil ? peak : value).map { String(format: unit == "%" ? "%.2f" : "%.0f", $0) + unit } ?? "—"
        return HStack(spacing: 8) {
            Text(title).frame(width: 72, alignment: .leading)
            GeometryReader { proxy in
                Canvas { context, size in
                    let step = size.width / CGFloat(max(values.count, 1))
                    for (index, value) in values.enumerated() {
                        let x = Double(index) * step
                        if selected == index {
                            context.fill(Path(CGRect(x: x, y: 0, width: step, height: size.height)), with: .color(color.opacity(0.18)))
                        }
                        guard let value else { continue }
                        let height = max(1.5, value / max(peak ?? 1, 0.001) * size.height)
                        let rect = CGRect(x: x, y: size.height - height, width: max(1, step - 1), height: height)
                        context.fill(Path(roundedRect: rect, cornerRadius: 1.4), with: .color(color))
                    }
                }.background(Studio.hairline.opacity(0.35)).clipShape(RoundedRectangle(cornerRadius: 3))
                    .contentShape(Rectangle())
                    .onContinuousHover { phase in
                        switch phase {
                        case .active(let point):
                            selected = max(0, min(values.count - 1, Int(point.x / max(1, proxy.size.width) * Double(values.count))))
                        case .ended: selected = nil
                        }
                    }
            }.frame(height: 32)
            Text(label).monospacedDigit().frame(width: 74, alignment: .trailing)
        }.font(.caption).accessibilityElement(children: .combine)
    }
}
