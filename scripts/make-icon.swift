// Draws Folio's macOS App Icon at 1024×1024: a crisp folded paper ribbon on pine-teal.
// Usage: swift scripts/make-icon.swift out.png
import AppKit

let size: CGFloat = 1024
let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "AppIcon.png"
let cs = CGColorSpace(name: CGColorSpace.sRGB)!
let ctx = CGContext(data: nil, width: Int(size), height: Int(size), bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!

func color(_ hex: UInt32, _ a: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xff) / 255,
            green: CGFloat((hex >> 8) & 0xff) / 255,
            blue: CGFloat(hex & 0xff) / 255, alpha: a)
}

// Convert top-left design coordinates (y downward) to CGContext coordinates (y upward),
// optically centered at (512, 512) with balanced Dock presence.
func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: size - y) }
func ribbonPt(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
    let cx: CGFloat = 510, cy: CGFloat = 536
    let scale: CGFloat = 1.09
    let nx = 512 + (x - cx) * scale
    let ny = 512 + (y - cy) * scale
    return pt(nx, ny)
}

func polygon(_ points: [(CGFloat, CGFloat)]) -> CGPath {
    let p = CGMutablePath()
    guard let first = points.first else { return p }
    p.move(to: ribbonPt(first.0, first.1))
    for v in points.dropFirst() { p.addLine(to: ribbonPt(v.0, v.1)) }
    p.closeSubpath()
    return p
}

// 1. macOS squircle tile (824×824 centered, radius 184) in Pine-Teal #103B38.
let tile = CGRect(x: 100, y: 100, width: 824, height: 824)
let tilePath = CGPath(roundedRect: tile, cornerWidth: 184, cornerHeight: 184, transform: nil)

ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -14), blur: 32, color: color(0x041312, 0.42))
ctx.addPath(tilePath)
ctx.setFillColor(color(0x103B38))
ctx.fillPath()
ctx.restoreGState()

// Clip to tile for interior shading & ribbon planes.
ctx.saveGState()
ctx.addPath(tilePath)
ctx.clip()

// Subtle rich tonal depth inside the pine-teal plate so it feels crafted on macOS Dock.
let bgGrad = CGGradient(colorsSpace: cs, colors: [color(0x134642), color(0x0D3330)] as CFArray, locations: [0, 1])!
ctx.drawLinearGradient(bgGrad, start: pt(200, 100), end: pt(824, 924), options: [])

// Very soft warm ambient bounce behind the coral return fold.
let warmBounce = CGGradient(colorsSpace: cs, colors: [color(0xFF623E, 0.14), color(0xFF623E, 0.0)] as CFArray, locations: [0, 1])!
ctx.drawRadialGradient(warmBounce, startCenter: pt(560, 620), startRadius: 20, endCenter: pt(560, 620), endRadius: 340, options: [])

// 2. Plane 1 — Lower coral return strip (#FF623E)
let lowerRibbon = polygon([(304, 604), (580, 604), (716, 740), (440, 740)])
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -14), blur: 28, color: color(0x051817, 0.42))
ctx.addPath(lowerRibbon)
ctx.setFillColor(color(0xFF623E))
ctx.fillPath()
ctx.restoreGState()

// Subtle contact shadow along the crease where Plane 2 meets Plane 1.
ctx.saveGState()
ctx.addPath(lowerRibbon)
ctx.clip()
let lowerCrease = CGGradient(colorsSpace: cs, colors: [color(0x6E1B10, 0.30), color(0x6E1B10, 0.0)] as CFArray, locations: [0, 1])!
ctx.drawLinearGradient(lowerCrease, start: ribbonPt(510, 604), end: ribbonPt(510, 650), options: [])
ctx.restoreGState()

// 3. Plane 2 — Inner turned fold (#AE402C) connecting upper & lower ribbons.
let innerFold = polygon([(580, 332), (716, 468), (580, 604), (444, 604)])
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: -6, height: -10), blur: 22, color: color(0x051817, 0.35))
ctx.addPath(innerFold)
ctx.setFillColor(color(0xAE402C))
ctx.fillPath()
ctx.restoreGState()

// Soft cast shadow from the upper paper face across the inner turned fold.
ctx.saveGState()
ctx.addPath(innerFold)
ctx.clip()
let foldShade = CGGradient(colorsSpace: cs, colors: [color(0x5E180D, 0.45), color(0xAE402C, 0.0)] as CFArray, locations: [0, 1])!
ctx.drawLinearGradient(foldShade, start: ribbonPt(580, 468), end: ribbonPt(580, 540), options: [])
ctx.restoreGState()

// 4. Plane 3 — Upper warm ivory paper face (#FFF1D6)
let upperFace = polygon([(304, 332), (580, 332), (716, 468), (440, 468)])
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -14), blur: 26, color: color(0x061918, 0.38))
ctx.addPath(upperFace)
ctx.setFillColor(color(0xFFF1D6))
ctx.fillPath()
ctx.restoreGState()

// Subtle crisp paper highlight along the upper face.
ctx.saveGState()
ctx.addPath(upperFace)
ctx.clip()
let paperSheen = CGGradient(colorsSpace: cs, colors: [color(0xFFFFFF, 0.30), color(0xFFF1D6, 0.0)] as CFArray, locations: [0, 1])!
ctx.drawLinearGradient(paperSheen, start: ribbonPt(304, 332), end: ribbonPt(620, 468), options: [])
ctx.restoreGState()

// Subtle top glass sheen + hairline inner border on the tile.
let topSheen = CGGradient(colorsSpace: cs, colors: [color(0xFFFFFF, 0.09), color(0xFFFFFF, 0.0)] as CFArray, locations: [0, 1])!
ctx.drawLinearGradient(topSheen, start: pt(512, 100), end: pt(512, 420), options: [])
ctx.restoreGState()

ctx.addPath(tilePath)
ctx.setStrokeColor(color(0xFFF1D6, 0.14))
ctx.setLineWidth(3)
ctx.strokePath()

let img = ctx.makeImage()!
let rep = NSBitmapImageRep(cgImage: img)
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
print("wrote \(out)")
