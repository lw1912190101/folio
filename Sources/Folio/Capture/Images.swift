import AppKit
import CoreText

/// Procedural images: the demo window used for previews, and the stand-in card used when
/// Screen Recording is not granted. Pure CoreGraphics + CoreText so it is 100% thread-safe
/// (used both on the main thread and by background shader validation).
enum Images {
    private static let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!

    private static func context(_ w: Int, _ h: Int) -> CGContext? {
        CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                  space: sRGB,
                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
    }

    private static func rgba(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor {
        CGColor(colorSpace: sRGB, components: [r, g, b, a])!
    }

    private static func gray(_ w: CGFloat, _ a: CGFloat = 1) -> CGColor {
        rgba(w, w, w, a)
    }

    private static func hsb(_ h: CGFloat, _ s: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor {
        let h6 = (h.truncatingRemainder(dividingBy: 1) + 1).truncatingRemainder(dividingBy: 1) * 6
        let sector = Int(floor(h6)) % 6
        let f = h6 - floor(h6)
        let p = b * (1 - s)
        let q = b * (1 - s * f)
        let t = b * (1 - s * (1 - f))
        let (r, g, bl): (CGFloat, CGFloat, CGFloat) = switch sector {
        case 0: (b, t, p)
        case 1: (q, b, p)
        case 2: (p, b, t)
        case 3: (p, q, b)
        case 4: (t, p, b)
        default: (b, p, q)
        }
        return rgba(r, g, bl, a)
    }

    private static func roundedRect(_ rect: CGRect, radius: CGFloat) -> CGPath {
        let r = min(radius, min(rect.width, rect.height) * 0.5)
        return CGPath(roundedRect: rect, cornerWidth: r, cornerHeight: r, transform: nil)
    }

    private static func fillGradient(_ ctx: CGContext, in rect: CGRect, colors: [CGColor], angleDeg: CGFloat) {
        guard let grad = CGGradient(colorsSpace: sRGB, colors: colors as CFArray, locations: nil) else { return }
        // Match NSGradient angle convention in a flipped (top-left) context.
        let rad = angleDeg * .pi / 180
        let dx = cos(rad), dy = -sin(rad)
        let halfDiag = hypot(rect.width, rect.height) * 0.5
        let cx = rect.midX, cy = rect.midY
        let start = CGPoint(x: cx - dx * halfDiag, y: cy - dy * halfDiag)
        let end = CGPoint(x: cx + dx * halfDiag, y: cy + dy * halfDiag)
        ctx.drawLinearGradient(grad, start: start, end: end, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    }

    /// Draws single-line text in a top-left-origin flipped CGContext using CoreText (thread-safe).
    private static func drawText(_ string: String, at origin: CGPoint, maxWidth: CGFloat? = nil,
                                 centered: Bool = false, size: CGFloat, weight: CTFontSymbolicTraits? = nil,
                                 bold: Bool = false, medium: Bool = false, color: CGColor, in ctx: CGContext) {
        let fontWeight: CGFloat = bold ? 0.4 : (medium ? 0.23 : 0.0)
        let traits: [CFString: Any] = [kCTFontWeightTrait: fontWeight]
        let desc = CTFontDescriptorCreateWithAttributes([
            kCTFontFamilyNameAttribute: ".AppleSystemUIFont",
            kCTFontTraitsAttribute: traits,
            kCTFontSizeAttribute: size,
        ] as CFDictionary)
        let font = CTFontCreateWithFontDescriptor(desc, size, nil)
        let attrs: [CFString: Any] = [
            kCTFontAttributeName: font,
            kCTForegroundColorAttributeName: color,
        ]
        var line = CTLineCreateWithAttributedString(CFAttributedStringCreate(nil, string as CFString, attrs as CFDictionary))
        if let maxWidth, CTLineGetTypographicBounds(line, nil, nil, nil) > maxWidth {
            let token = CTLineCreateWithAttributedString(CFAttributedStringCreate(nil, "…" as CFString, attrs as CFDictionary))
            if let truncated = CTLineCreateTruncatedLine(line, Double(maxWidth), .end, token) {
                line = truncated
            }
        }
        var ascent: CGFloat = 0, descent: CGFloat = 0
        let width = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, nil))
        let x = centered && maxWidth != nil ? origin.x + max(0, (maxWidth! - width) * 0.5) : origin.x
        let baselineY = origin.y + ascent
        ctx.saveGState()
        ctx.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        ctx.textPosition = CGPoint(x: x, y: baselineY)
        CTLineDraw(line, ctx)
        ctx.restoreGState()
    }

    /// Draws with a top-left origin in points using pure CoreGraphics.
    private static func draw(size: CGSize, scale: CGFloat, _ body: (CGContext) -> Void) -> CGImage? {
        let w = max(Int((size.width * scale).rounded()), 1), h = max(Int((size.height * scale).rounded()), 1)
        guard let ctx = context(w, h) else { return nil }
        ctx.translateBy(x: 0, y: CGFloat(h))
        ctx.scaleBy(x: scale, y: -scale)
        body(ctx)
        return ctx.makeImage()
    }

    static let demoCorner: CGFloat = 16

    /// A believable app window with a sidebar, a photo and some text. Thread-safe.
    static func demoWindow(size: CGSize = CGSize(width: 720, height: 460), scale: CGFloat = 2,
                           dark: Bool = false, accent: CGColor? = nil) -> CGImage? {
        let accentColor = accent ?? rgba(0.0, 0.478, 1.0, 0.85)
        return draw(size: size, scale: scale) { ctx in
            let bounds = CGRect(origin: .zero, size: size)
            ctx.addPath(roundedRect(bounds, radius: demoCorner))
            ctx.clip()

            ctx.setFillColor(dark ? gray(0.13) : gray(0.985))
            ctx.fill(bounds)

            // Sidebar
            let sidebar = CGRect(x: 0, y: 0, width: 190, height: size.height)
            ctx.setFillColor(dark ? gray(0.18) : rgba(0.93, 0.94, 0.96))
            ctx.fill(sidebar)

            // Traffic lights
            let lights: [CGColor] = [
                rgba(1.0, 0.37, 0.34),
                rgba(1.0, 0.74, 0.18),
                rgba(0.16, 0.79, 0.25),
            ]
            for (i, c) in lights.enumerated() {
                ctx.setFillColor(c)
                ctx.fillEllipse(in: CGRect(x: 18 + CGFloat(i) * 20, y: 18, width: 12, height: 12))
            }

            // Sidebar items
            let labels = ["Inbox", "Today", "Photos", "Projects", "Archive"]
            let textColor = dark ? gray(0.85) : gray(0.2)
            let secondaryColor = dark ? gray(0.62) : gray(0.48)
            for (i, label) in labels.enumerated() {
                let y = 62 + CGFloat(i) * 30
                if i == 2 {
                    ctx.setFillColor(accentColor)
                    ctx.addPath(roundedRect(CGRect(x: 10, y: y - 6, width: 170, height: 26), radius: 7))
                    ctx.fillPath()
                }
                let color = i == 2 ? gray(1) : textColor
                ctx.setFillColor(hsb(CGFloat(i) / 5, 0.6, 0.9))
                ctx.addPath(roundedRect(CGRect(x: 22, y: y, width: 14, height: 14), radius: 4))
                ctx.fillPath()
                drawText(label, at: CGPoint(x: 44, y: y - 1), size: 13, medium: true, color: color, in: ctx)
            }

            // Title
            drawText("Weekend in Kyoto", at: CGPoint(x: 214, y: 22), size: 22, bold: true, color: textColor, in: ctx)
            drawText("Photos · 24 items", at: CGPoint(x: 214, y: 54), size: 12, color: secondaryColor, in: ctx)

            // Hero "photo": sunset gradient with mountains and a sun
            let hero = CGRect(x: 214, y: 84, width: max(size.width - 238, 10), height: 200)
            ctx.saveGState()
            ctx.addPath(roundedRect(hero, radius: 12))
            ctx.clip()
            fillGradient(ctx, in: hero, colors: [
                rgba(0.20, 0.25, 0.62),
                rgba(0.93, 0.40, 0.45),
                rgba(1.00, 0.78, 0.42),
            ], angleDeg: -90)
            ctx.setFillColor(rgba(1, 0.93, 0.7))
            ctx.fillEllipse(in: CGRect(x: hero.midX + 40, y: hero.minY + 80, width: 64, height: 64))
            let mountains = CGMutablePath()
            mountains.move(to: CGPoint(x: hero.minX, y: hero.maxY))
            var x = hero.minX
            var up = true
            while x < hero.maxX {
                x += 60 + CGFloat(Int(x) % 37)
                mountains.addLine(to: CGPoint(x: x, y: hero.minY + (up ? 110 : 160)))
                up.toggle()
            }
            mountains.addLine(to: CGPoint(x: hero.maxX, y: hero.maxY))
            mountains.closeSubpath()
            ctx.setFillColor(rgba(0.17, 0.13, 0.30, 0.9))
            ctx.addPath(mountains)
            ctx.fillPath()
            ctx.restoreGState()

            // Thumbnails
            let thumbW = max((hero.width - 3 * 12) / 4, 4)
            for i in 0..<4 {
                let r = CGRect(x: hero.minX + CGFloat(i) * (thumbW + 12), y: hero.maxY + 16, width: thumbW, height: 64)
                ctx.saveGState()
                ctx.addPath(roundedRect(r, radius: 9))
                ctx.clip()
                fillGradient(ctx, in: r, colors: [
                    hsb(0.08 + CGFloat(i) * 0.18, 0.55, 0.95),
                    hsb(0.15 + CGFloat(i) * 0.18, 0.75, 0.70),
                ], angleDeg: -60)
                ctx.restoreGState()
            }

            // Text lines
            ctx.setFillColor(dark ? gray(1, 0.18) : gray(0, 0.10))
            for i in 0..<3 {
                let w = hero.width * [0.92, 0.78, 0.55][i]
                ctx.addPath(roundedRect(CGRect(x: hero.minX, y: hero.maxY + 98 + CGFloat(i) * 16, width: w, height: 8), radius: 4))
                ctx.fillPath()
            }
        }
    }

    /// Stand-in card: app icon and window title on a frosted card.
    static func placeholder(size: CGSize, scale: CGFloat, icon: NSImage?, title: String?, corner: CGFloat) -> CGImage? {
        let size = CGSize(width: max(size.width, 40), height: max(size.height, 40))
        let dark = AppAppearance.systemIsDark
        let iconCG: CGImage? = icon.flatMap { img in
            var rect = CGRect(origin: .zero, size: CGSize(width: 256, height: 256))
            return img.cgImage(forProposedRect: &rect, context: nil, hints: nil)
        }
        return draw(size: size, scale: scale) { ctx in
            let bounds = CGRect(origin: .zero, size: size)
            let shape = roundedRect(bounds.insetBy(dx: 0.5, dy: 0.5), radius: corner)
            ctx.saveGState()
            ctx.addPath(shape)
            ctx.clip()
            fillGradient(ctx, in: bounds, colors: dark
                ? [gray(0.20, 0.96), gray(0.12, 0.96)]
                : [gray(0.99, 0.96), gray(0.90, 0.96)], angleDeg: -90)
            ctx.restoreGState()

            ctx.setStrokeColor(dark ? gray(1, 0.12) : gray(0, 0.12))
            ctx.setLineWidth(1)
            ctx.addPath(shape)
            ctx.strokePath()

            let side = min(min(size.width, size.height) * 0.35, 128)
            let iconRect = CGRect(x: (size.width - side) / 2, y: (size.height - side) / 2 - 10, width: side, height: side)
            if let iconCG {
                ctx.saveGState()
                ctx.translateBy(x: iconRect.minX, y: iconRect.maxY)
                ctx.scaleBy(x: 1, y: -1)
                ctx.draw(iconCG, in: CGRect(origin: .zero, size: iconRect.size))
                ctx.restoreGState()
            }

            if let title, !title.isEmpty, size.height > 160 {
                drawText(title, at: CGPoint(x: 20, y: iconRect.maxY + 14), maxWidth: size.width - 40,
                         centered: true, size: 14, medium: true,
                         color: dark ? gray(0.85) : gray(0.25), in: ctx)
            }
        }
    }

    static func writePNG(_ image: CGImage, to url: URL) throws {
        let rep = NSBitmapImageRep(cgImage: image)
        guard let data = rep.representation(using: .png, properties: [:]) else {
            throw NSError(domain: "Folio", code: 1, userInfo: [NSLocalizedDescriptionKey: "PNG encoding failed"])
        }
        try data.write(to: url)
    }

    /// Composites frames onto a checkerboard-free dark backdrop grid.
    static func contactSheet(rows: [(label: String, frames: [CGImage])], cell: CGSize, background: CGImage? = nil) -> CGImage? {
        let cols = rows.map(\.frames.count).max() ?? 0
        let labelW: CGFloat = 150
        let size = CGSize(width: labelW + CGFloat(cols) * cell.width, height: CGFloat(rows.count) * cell.height)
        return draw(size: size, scale: 1) { ctx in
            ctx.setFillColor(rgba(0.10, 0.11, 0.14))
            ctx.fill(CGRect(origin: .zero, size: size))
            for (r, row) in rows.enumerated() {
                let y = CGFloat(r) * cell.height
                drawText(row.label, at: CGPoint(x: 8, y: y + cell.height / 2 - 8), maxWidth: labelW - 16,
                         size: 13, bold: true, color: gray(1), in: ctx)
                for (c, img) in row.frames.enumerated() {
                    let rect = CGRect(x: labelW + CGFloat(c) * cell.width, y: y, width: cell.width, height: cell.height)
                    let inset = rect.insetBy(dx: 2, dy: 2)
                    ctx.saveGState()
                    ctx.clip(to: inset)
                    fillGradient(ctx, in: inset, colors: [rgba(0.08, 0.25, 0.24), rgba(0.13, 0.19, 0.24)], angleDeg: -45)
                    ctx.restoreGState()
                    ctx.saveGState()
                    ctx.translateBy(x: rect.minX, y: rect.maxY)
                    ctx.scaleBy(x: 1, y: -1)
                    ctx.draw(img, in: CGRect(origin: .zero, size: rect.size).insetBy(dx: 2, dy: 2))
                    ctx.restoreGState()
                }
            }
        }
    }
}
