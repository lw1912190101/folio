import ImageIO
import SwiftUI

/// Full-size prints belong to the overview page. The thumbnail grid decodes
/// a separate, budget-sized sheet and never retains the full-size originals.
final class StudioArtwork: ObservableObject {
    private static func url(_ name: String) -> URL? {
        let folder = Bundle.main.resourceURL?.appendingPathComponent("Artwork")
        let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Artwork")
        return [folder, source].compactMap { $0?.appendingPathComponent(name + ".jpg") }
            .first { FileManager.default.fileExists(atPath: $0.path) }
    }

    static func style(for id: String) -> StylePreset {
        switch id {
        case "confetti", "petal-breeze", "fireflies", "shatter", "burn", "dust", "melt":
            .vivid
        case "glitch", "ascii", "warp-speed", "black-hole", "radar-scan", "prism-split",
             "oldtv", "pixel-dissolve", "sparkle":
            .cyberpunk
        case "selvedge", "origami-fold", "bookfall", "drypoint", "marquetry",
             "piano-fall", "gilded-edge", "register", "sticker-peel":
            .tactile
        default:
            .allRandom
        }
    }

    lazy var crane: NSImage? = Self.window(for: .tactile).map { NSImage(cgImage: $0, size: .zero) }
    lazy var lake = Self.url("Lake").flatMap { NSImage(contentsOf: $0) }
    lazy var covers: [StylePreset: NSImage] = {
        guard let sheet = Self.coverSheet() else { return [:] }
        var result: [StylePreset: NSImage] = [:]
        for preset in StylePreset.allCases {
            if let crop = Self.cover(for: preset, from: sheet) {
                result[preset] = NSImage(cgImage: crop, size: .zero)
            }
        }
        return result
    }()

    static func coverSheet(maxSize: Int? = nil) -> CGImage? {
        guard let url = url("Prints"),
              let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        guard let maxSize else { return CGImageSourceCreateImageAtIndex(source, 0, nil) }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: maxSize
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    private static func cover(for style: StylePreset, from sheet: CGImage) -> CGImage? {
        let designs: [StylePreset] = [.tactile, .cyberpunk, .vivid, .allRandom]
        guard let index = designs.firstIndex(of: style) else { return nil }
        let w = sheet.width / 2, h = sheet.height / 2
        let rect = CGRect(x: (index % 2) * w, y: (index / 2) * h, width: w, height: h)
        let inset = max(1, (CGFloat(w) / 168).rounded())
        return sheet.cropping(to: rect.insetBy(dx: inset, dy: inset))
    }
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
    static func window(for style: StylePreset, scale: CGFloat = 1, sheet: CGImage? = nil) -> CGImage? {
        let width = max(1, Int((720 * scale).rounded()))
        let height = max(1, Int((460 * scale).rounded()))
        guard let sheet = sheet ?? coverSheet(), let image = cover(for: style, from: sheet),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                                          | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
        let bounds = CGRect(x: 0, y: 0, width: 720, height: 460)
        context.scaleBy(x: CGFloat(width) / 720, y: CGFloat(height) / 460)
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
