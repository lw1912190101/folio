import AppKit
import SwiftUI

/// Cohesive design tokens and reusable studio components for Folio's UI.
enum Studio {
    static let pineTeal = Color(red: 0x10 / 255.0, green: 0x3B / 255.0, blue: 0x38 / 255.0)
    static let coral = Color(red: 0xFF / 255.0, green: 0x62 / 255.0, blue: 0x3E / 255.0)
    static let innerVermilion = Color(red: 0xAE / 255.0, green: 0x40 / 255.0, blue: 0x2C / 255.0)
    static let warmIvory = Color(red: 0xFF / 255.0, green: 0xF1 / 255.0, blue: 0xD6 / 255.0)
    // Ink, uncoated paper and a muted celadon wash.
    private static func adaptive(_ light: Int, _ dark: Int) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let rgb = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: CGFloat(rgb >> 16) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
                           blue: CGFloat(rgb & 255) / 255, alpha: 1)
        })
    }

    static let paper = adaptive(0xFAF9F4, 0x172523)
    static let rail = adaptive(0xE7ECE4, 0x101717)
    static let panel = adaptive(0xFFFEFB, 0x1C302D)
    static let ink = adaptive(0x173F3C, 0xF6F4E9)
    static let accent = adaptive(0x174F47, 0xA3DFC8)
    static let onAccent = adaptive(0xFFFDF4, 0x103932)
    static let wash = adaptive(0xE4EEE7, 0x284940)
    static let muted = adaptive(0x60756E, 0xADC2BA)
    static let selection = adaptive(0x184E44, 0x245B50)
    static let hairline = adaptive(0xDCE2DA, 0x364A46)
    static var heading: Font { serif(25) }

    static func serif(_ size: CGFloat) -> Font {
        .custom(Lang.isChinese ? "Songti SC" : "Georgia", fixedSize: size).weight(.bold)
    }

    static let thumbBackdrop = LinearGradient(
        colors: [Color(red: 0.08, green: 0.25, blue: 0.24), Color(red: 0.13, green: 0.19, blue: 0.24)],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )

    static let cardRadius: CGFloat = 11
    static let innerRadius: CGFloat = 10
}

/// Crisp SwiftUI vector rendering of Folio's folded-paper Z-ribbon emblem (mirrors scripts/make-icon.swift).
struct FolioEmblemView: View {
    var size: CGFloat = 36
    var active: Bool = true

    private func map(_ x: CGFloat, _ y: CGFloat, in rect: CGRect) -> CGPoint {
        let cx: CGFloat = 510, cy: CGFloat = 536, scale: CGFloat = 1.09
        let nx = 512 + (x - cx) * scale
        let ny = 512 + (y - cy) * scale
        let u = (nx - 100) / 824
        let v = (ny - 100) / 824
        return CGPoint(x: rect.minX + u * rect.width, y: rect.minY + v * rect.height)
    }

    private func poly(_ pts: [(CGFloat, CGFloat)], in rect: CGRect) -> Path {
        var p = Path()
        guard let first = pts.first else { return p }
        p.move(to: map(first.0, first.1, in: rect))
        for v in pts.dropFirst() { p.addLine(to: map(v.0, v.1, in: rect)) }
        p.closeSubpath()
        return p
    }

    var body: some View {
        let radius = size * (184.0 / 824.0)
        Canvas { ctx, sz in
            let rect = CGRect(origin: .zero, size: sz)
            let bg = Path(roundedRect: rect, cornerRadius: radius, style: .continuous)
            ctx.fill(bg, with: .linearGradient(
                Gradient(colors: [Color(red: 0x13 / 255.0, green: 0x46 / 255.0, blue: 0x42 / 255.0),
                                  Color(red: 0x0D / 255.0, green: 0x33 / 255.0, blue: 0x30 / 255.0)]),
                startPoint: CGPoint(x: 0, y: 0),
                endPoint: CGPoint(x: sz.width, y: sz.height)
            ))

            let lower = poly([(304, 604), (580, 604), (716, 740), (440, 740)], in: rect)
            let inner = poly([(580, 332), (716, 468), (580, 604), (444, 604)], in: rect)
            let upper = poly([(304, 332), (580, 332), (716, 468), (440, 468)], in: rect)

            ctx.fill(lower, with: .color(Studio.coral.opacity(active ? 1.0 : 0.45)))
            ctx.fill(inner, with: .color(Studio.innerVermilion.opacity(active ? 1.0 : 0.45)))
            ctx.fill(upper, with: .color(Studio.warmIvory.opacity(active ? 1.0 : 0.65)))
            ctx.stroke(bg, with: .color(Studio.warmIvory.opacity(0.16)), lineWidth: max(0.75, size * 0.02))
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
        .shadow(color: Studio.pineTeal.opacity(0.16), radius: 3, y: 2)
    }
}

/// Elevated rounded surface card that adapts cleanly to light and dark macOS appearances.
struct StudioCard<Content: View>: View {
    var padding: CGFloat = 16
    @ViewBuilder let content: () -> Content

    var body: some View {
        content()
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: Studio.cardRadius, style: .continuous)
                    .fill(Studio.panel)
            )
            .overlay(
                RoundedRectangle(cornerRadius: Studio.cardRadius, style: .continuous)
                    .strokeBorder(Studio.hairline, lineWidth: 0.7)
            )
    }
}

/// Section heading and optional trailing controls.
struct StudioSectionHeader<Trailing: View>: View {
    let title: String
    var subtitle: String? = nil
    @ViewBuilder var trailing: () -> Trailing

    init(_ title: String, subtitle: String? = nil, @ViewBuilder trailing: @escaping () -> Trailing) {
        self.title = title
        self.subtitle = subtitle
        self.trailing = trailing
    }

    init(_ title: String, subtitle: String? = nil) where Trailing == EmptyView {
        self.title = title
        self.subtitle = subtitle
        self.trailing = { EmptyView() }
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Studio.ink)
                if let subtitle {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 8)
            trailing()
        }
    }
}

/// Shared preference row.
struct StudioToggleRow: View {
    let symbol: String
    let title: String
    var detail: String? = nil
    @Binding var isOn: Bool

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(Studio.accent)
                .frame(width: 23)

            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 13, weight: .medium))
                if let detail {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 12)
            Toggle(title, isOn: $isOn)
                .toggleStyle(.switch)
                .labelsHidden()
                .controlSize(.small)
        }
        .padding(.vertical, 3)
    }
}

/// Compact glass badge pill for statuses and metadata.
struct StatusPill: View {
    let text: String
    let color: Color
    var pulsing: Bool = false

    var body: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(color)
                .frame(width: 7, height: 7)
                .shadow(color: pulsing ? color.opacity(0.75) : .clear, radius: 4)
            Text(text)
                .font(.system(size: 11.5, weight: .semibold))
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .background(Capsule().fill(color.opacity(0.15)))
        .overlay(Capsule().strokeBorder(color.opacity(0.28), lineWidth: 0.75))
    }
}

/// App icon + display name helpers shared across Rules and Diagnostics.
func appName(_ bundleID: String) -> String {
    if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
        return FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
    }
    return bundleID
}

struct AppIconView: View {
    let bundleID: String
    var size: CGFloat = 22

    var body: some View {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                .resizable()
                .frame(width: size, height: size)
        } else {
            Image(systemName: "app.fill")
                .font(.system(size: size * 0.75))
                .foregroundStyle(.secondary)
                .frame(width: size, height: size)
        }
    }
}

/// Keep keyboard increments without drawing a tick for every 10 pt or 0.1×.
struct StudioSlider: View {
    let label: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let step: Double

    private func setValue(_ raw: Double) {
        let snapped = range.lowerBound + ((raw - range.lowerBound) / step).rounded() * step
        let next = min(range.upperBound, max(range.lowerBound, snapped))
        if abs(next - value) > 0.0001 { value = next }
    }

    var body: some View {
        Slider(value: Binding(get: { value }, set: setValue), in: range) { Text(label) }
            .labelsHidden()
            .onMoveCommand { direction in
                switch direction {
                case .left, .down: setValue(value - step)
                case .right, .up: setValue(value + step)
                default: break
                }
            }
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .decrement: setValue(value - step)
                case .increment: setValue(value + step)
                @unknown default: break
                }
            }
    }
}
