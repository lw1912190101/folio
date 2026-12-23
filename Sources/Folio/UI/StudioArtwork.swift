import SwiftUI

/// Decode the two prints once. The four covers share a single sheet,
/// with a small inset to keep neighbouring ink out of the crop.
enum StudioArtwork {
    private static func image(_ name: String) -> NSImage? {
        let folder = Bundle.main.resourceURL?.appendingPathComponent("Artwork")
        let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Artwork")
        return [folder, source].compactMap { $0 }.lazy.compactMap {
            NSImage(contentsOf: $0.appendingPathComponent(name + ".jpg"))
        }.first
    }

    static let lake = image("Lake")
    static let covers: [StylePreset: NSImage] = {
        guard let sheet = image("Prints")?.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return [:] }
        var result: [StylePreset: NSImage] = [:]
        let w = sheet.width / 2, h = sheet.height / 2
        let designs: [StylePreset] = [.tactile, .cyberpunk, .vivid, .allRandom]
        for (i, preset) in designs.enumerated() {
            let rect = CGRect(x: (i % 2) * w, y: (i / 2) * h, width: w, height: h)
            if let crop = sheet.cropping(to: rect.insetBy(dx: 5, dy: 5)) {
                result[preset] = NSImage(cgImage: crop, size: .zero)
            }
        }
        return result
    }()
}

struct StudioPrint: View {
    let image: NSImage?
    var body: some View {
        Color.clear.overlay {
            if let image {
                Image(nsImage: image).resizable().scaledToFill()
            } else {
                Studio.thumbBackdrop
            }
        }
        .clipped()
        .accessibilityHidden(true)
    }
}

extension StudioArtwork {
    /// A miniature print in a macOS window. Shared by effects in the same family.
    static func window(for style: StylePreset) -> CGImage? {
        guard let image = covers[style]?.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let context = CGContext(data: nil, width: 720, height: 460, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let bounds = CGRect(x: 0, y: 0, width: 720, height: 460)
        let radius = Images.demoCorner
        context.addPath(CGPath(roundedRect: bounds, cornerWidth: radius, cornerHeight: radius, transform: nil))
        context.clip()
        context.setFillColor(CGColor(red: 0.99, green: 0.98, blue: 0.94, alpha: 1))
        context.fill(bounds)
        let dots = [NSColor.systemRed, .systemYellow, .systemGreen]
        for (index, color) in dots.enumerated() {
            context.setFillColor(color.cgColor)
            context.fillEllipse(in: CGRect(x: 21 + 27 * index, y: 423, width: 16, height: 16))
        }
        context.draw(image, in: CGRect(x: 0, y: 0, width: 720, height: 402))
        return context.makeImage()
    }
}
