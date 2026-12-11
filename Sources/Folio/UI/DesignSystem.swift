import AppKit
import SwiftUI

/// Cohesive design tokens and reusable studio components for Folio's UI.
enum Studio {
    static let pineTeal = Color(red: 0x10 / 255.0, green: 0x3B / 255.0, blue: 0x38 / 255.0)
    static let deepSlate = Color(red: 0x20 / 255.0, green: 0x2D / 255.0, blue: 0x36 / 255.0)
    static let deepInk = Color(red: 0x10 / 255.0, green: 0x1A / 255.0, blue: 0x20 / 255.0)
    static let coral = Color(red: 0xFF / 255.0, green: 0x62 / 255.0, blue: 0x3E / 255.0)
    static let innerVermilion = Color(red: 0xAE / 255.0, green: 0x40 / 255.0, blue: 0x2C / 255.0)
    static let warmIvory = Color(red: 0xFF / 255.0, green: 0xF1 / 255.0, blue: 0xD6 / 255.0)
    static let antiqueGold = Color(red: 0xE8 / 255.0, green: 0xBE / 255.0, blue: 0x72 / 255.0)

    static let heroGradient = LinearGradient(
        stops: [
            .init(color: pineTeal, location: 0.0),
            .init(color: deepSlate, location: 0.65),
            .init(color: Color(red: 0.11, green: 0.16, blue: 0.20), location: 1.0),
        ],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )

    static let thumbBackdrop = LinearGradient(
        colors: [Color(red: 0.08, green: 0.25, blue: 0.24), Color(red: 0.13, green: 0.19, blue: 0.24)],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )

    static let cardRadius: CGFloat = 15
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
        .shadow(color: Studio.pineTeal.opacity(0.35), radius: 5, y: 2)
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
                    .fill(.background.secondary)
            )
            .overlay(
                RoundedRectangle(cornerRadius: Studio.cardRadius, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.075), lineWidth: 1)
            )
    }
}

/// Crisp section title with icon and optional trailing accessory.
struct StudioSectionHeader<Trailing: View>: View {
    let title: String
    var subtitle: String? = nil
    var symbol: String? = nil
    @ViewBuilder var trailing: () -> Trailing

    init(_ title: String, subtitle: String? = nil, symbol: String? = nil, @ViewBuilder trailing: @escaping () -> Trailing) {
        self.title = title
        self.subtitle = subtitle
        self.symbol = symbol
        self.trailing = trailing
    }

    init(_ title: String, subtitle: String? = nil, symbol: String? = nil) where Trailing == EmptyView {
        self.title = title
        self.subtitle = subtitle
        self.symbol = symbol
        self.trailing = { EmptyView() }
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    if let symbol {
                        Image(systemName: symbol)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.secondary)
                    }
                    Text(title)
                        .font(.system(size: 14, weight: .semibold))
                }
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

/// Refined preference toggle row with tinted icon badge, title, and concise description.
struct StudioToggleRow: View {
    let symbol: String
    let tint: Color
    let title: String
    var detail: String? = nil
    @Binding var isOn: Bool

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(tint.opacity(0.14))
                Image(systemName: symbol)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(tint)
            }
            .frame(width: 28, height: 28)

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
            Toggle("", isOn: $isOn)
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
