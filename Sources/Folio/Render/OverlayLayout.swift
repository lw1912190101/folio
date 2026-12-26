import CoreGraphics

/// AppKit rectangles in points. The shader sees one top-left-origin canvas even
/// when the display origins, backing scales and refresh rates differ.
struct OverlayLayout {
    struct Display {
        let frame: CGRect
        let scale: CGFloat
        let fps: Int
    }

    struct Tile {
        let displayIndex: Int
        let frame: CGRect
        let pixelScale: Float
        let origin: SIMD2<Float>
    }

    let canvas: CGRect
    let scale: CGFloat
    let fps: Int
    let driverFPS: Int
    let windowPixels: Int
    let surfacePixels: Int
    let tiles: [Tile]

    /// MTKView normally draws at a divisor of its display refresh rate. Pick a
    /// supported cadence under both the slowest display and the energy cap.
    func targetFPS(limit: Int) -> Int {
        let ceiling = limit > 0 ? min(fps, limit) : fps
        let divisor = (driverFPS + ceiling - 1) / ceiling
        return max(1, driverFPS / divisor)
    }

    init?(window: CGRect, padding: CGFloat?, displays: [Display]) {
        // A screen that only touches the padding must not receive a full-screen effect.
        var visible: [(index: Int, area: CGFloat, frame: CGRect)] = []
        for (i, display) in displays.enumerated() {
            let intersection = window.intersection(display.frame)
            guard !intersection.isEmpty, display.scale > 0 else { continue }
            let frame = padding.map {
                window.insetBy(dx: -$0, dy: -$0).integral.intersection(display.frame)
            } ?? display.frame
            guard !frame.isEmpty, !visible.contains(where: { $0.frame == frame }) else { continue }
            visible.append((i, intersection.width * intersection.height, frame))
        }
        guard !visible.isEmpty else { return nil }
        // Use the screen with the most window area as the single display clock.
        visible.sort { $0.area > $1.area }
        let bounds = visible.reduce(CGRect.null) { $0.union($1.frame) }
        let density = visible.map { displays[$0.index].scale }.max() ?? 1
        canvas = bounds
        scale = density
        windowPixels = Int(visible.reduce(CGFloat.zero) { pixels, item in
            let scale = displays[item.index].scale
            return pixels + item.area * scale * scale
        })
        surfacePixels = Int(visible.reduce(CGFloat.zero) { pixels, item in
            let scale = displays[item.index].scale
            return pixels + item.frame.width * item.frame.height * scale * scale
        })
        fps = visible.map { displays[$0.index].fps }.filter { $0 > 0 }.min() ?? 60
        let driver = displays[visible[0].index].fps
        driverFPS = driver > 0 ? driver : fps
        tiles = visible.map { item in
            Tile(displayIndex: item.index, frame: item.frame,
                 pixelScale: Float(density / displays[item.index].scale),
                 origin: SIMD2(Float((item.frame.minX - bounds.minX) * density),
                               Float((bounds.maxY - item.frame.maxY) * density)))
        }
    }
}
