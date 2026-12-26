import SwiftUI

/// Both measurements use the first presented live frame. A staged, stationary
/// snapshot can be visible earlier and must not contribute to either interval.
struct PresentationTimingView: View {
    let frames: WindowRenderMetrics.Snapshot

    var body: some View {
        Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 8) {
            GridRow {
                Text(T("First animated frame · 4s", "首个动态帧 · 近 4 秒")).fontWeight(.semibold)
                Text(T("Mean", "平均")).gridColumnAlignment(.trailing)
                Text("P95").gridColumnAlignment(.trailing)
                Text(T("Samples", "样本数")).gridColumnAlignment(.trailing)
            }
            .foregroundStyle(.secondary)
            row(T("Disappearance observed → on screen", "观察到窗口消失 → 上屏"),
                frames.handoffMS, frames.handoffP95MS, frames.handoffCount)
            row(T("Metal submission → on screen", "提交绘制 → 上屏"),
                frames.presentationMS, frames.presentationP95MS, frames.presentationCount)
        }
        .font(.caption.monospacedDigit())
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func row(_ label: String, _ average: Double?, _ p95: Double?, _ count: Int) -> some View {
        GridRow {
            Text(label).frame(maxWidth: .infinity, alignment: .leading)
            Text(ms(average))
            Text(ms(p95))
            Text(String(count)).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }

    private func ms(_ value: Double?) -> String {
        value.map { String(format: "%.1f ms", $0) } ?? "—"
    }
}

struct RenderHistoryView: View {
    let points: [WindowRenderMetrics.Point]
    let asOf: String

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(T("Last 60 seconds", "最近 60 秒")).font(.callout.weight(.semibold))
                Spacer()
                Text(T("As of \(asOf)", "截至 \(asOf)")).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            if points.isEmpty {
                Label(T("Open or close a window to see live frame data.", "打开或关闭窗口后，这里会显示帧耗时和掉帧趋势。"),
                      systemImage: "chart.bar")
                    .font(.callout).foregroundStyle(.secondary)
            } else {
                HStack(spacing: 18) {
                    RenderTrend(title: T("Mean GPU time", "GPU 平均帧耗时"), color: Studio.accent,
                                points: points, value: \.gpuMS, format: "%.2f ms")
                    Divider()
                    RenderTrend(title: T("Estimated drops", "估算掉帧率"), color: Studio.coral,
                                points: points, value: \.droppedPercent, format: "%.1f%%")
                }
                .fixedSize(horizontal: false, vertical: true)
                Text(T("Each bar covers one second. Gaps have no samples. Hover for details.",
                       "每柱代表 1 秒，空白表示没有样本。将指针移到图表上查看详情。"))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

private struct RenderTrend: View {
    let title: String
    let color: Color
    let points: [WindowRenderMetrics.Point]
    let value: KeyPath<WindowRenderMetrics.Point, Double?>
    let format: String
    @State private var hover: Int?

    var body: some View {
        let peak = points.compactMap { $0[keyPath: value] }.max()
        let selected = points.first { $0.ageSeconds == hover }
        let result = hover == nil ? peak : selected?[keyPath: value]
        let readout = result.map { String(format: format, $0) } ?? "—"
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 4) {
                Text(title).fontWeight(.medium)
                Spacer(minLength: 4)
                Text(hover.map { "−\($0)s" } ?? T("Peak", "峰值")).foregroundStyle(.secondary)
                Text(readout).fontWeight(.semibold)
            }
            GeometryReader { geometry in
                Canvas { context, size in
                    let step = size.width / 60
                    for fraction: CGFloat in [0, 0.5, 1] {
                        let y = (size.height - 1) * fraction
                        context.fill(Path(CGRect(x: 0, y: y, width: size.width, height: 1)), with: .color(Studio.hairline))
                    }
                    if let hover {
                        let x = CGFloat(59 - hover) * step
                        context.fill(Path(CGRect(x: x, y: 0, width: step, height: size.height)),
                                     with: .color(color.opacity(0.2)))
                    }
                    for point in points {
                        guard let sample = point[keyPath: value] else { continue }
                        let ratio = sample / max(peak ?? 0, 0.0001)
                        let height = max(2, size.height * CGFloat(ratio))
                        let rect = CGRect(x: CGFloat(59 - point.ageSeconds) * step + step * 0.12,
                                          y: size.height - height, width: step * 0.76, height: height)
                        context.fill(Path(roundedRect: rect, cornerRadius: 1),
                                     with: .color(color.opacity(hover == nil || hover == point.ageSeconds ? 1 : 0.45)))
                    }
                }
                .contentShape(Rectangle())
                .onContinuousHover { phase in
                    switch phase {
                    case .active(let location):
                        let i = Int(location.x / max(1, geometry.size.width) * 60)
                        hover = max(0, min(59, 59 - i))
                    case .ended:
                        hover = nil
                    }
                }
            }.frame(height: 58)
            HStack {
                Text("−60s")
                Spacer()
                Text("−30s")
                Spacer()
                Text("0s")
            }.font(.caption2).foregroundStyle(.secondary)
        }
        .font(.caption.monospacedDigit())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(T("Peak", "峰值") + " " + (peak.map { String(format: format, $0) } ?? "—"))
    }
}
