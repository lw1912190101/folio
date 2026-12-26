import AppKit
import Metal

/// Exercise AppKit lifetimes and real Metal pipelines without affecting
/// other applications. This measures neither display cadence nor input taps.
enum WindowStress {
    @MainActor static func run(count: Int, effects: [Effect]) -> Int32 {
        guard (1...10_000).contains(count) else { return 2 }
        NSApplication.shared.setActivationPolicy(.prohibited)
        let frame = NSRect(x: 0, y: 0, width: 320, height: 180)
        guard let open = effects.first(where: { $0.id == "sparkle" }), let a = open.pipeline,
              let close = effects.first(where: { $0.id == "confetti" }), let b = close.pipeline,
              let target = OffscreenRenderer(width: 320, height: 180),
              let demo = Images.demoWindow(size: frame.size, scale: 1) else { return 1 }
        let stages: [(WindowEvent, Effect, MTLRenderPipelineState, Float)] =
            [(.open, open, a, 0.64), (.close, close, b, 0.09)]
        let refs = NSHashTable<NSWindow>.weakObjects()
        print("Hidden NSWindow + offscreen Metal, synthetic 320x180, two frames per cycle")
        for i in 1...count {
            let ok = autoreleasepool { () -> Bool in
                let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
                refs.add(window)
                window.isReleasedWhenClosed = false
                window.animationBehavior = .none
                defer { window.close() }
                guard let tex = Renderer.shared.makeTexture(from: demo) else { return false }
                for (event, effect, ps, p) in stages {
                    var u = ExitUniforms()
                    u.size = SIMD2(320, 180)
                    u.win = SIMD4(0, 0, 320, 180)
                    u.cursor = SIMD2(24, 20)
                    u.duration = Float(effect.meta.duration)
                    u.progress = p
                    u.time = p * u.duration
                    u.scale = 1
                    u.event = Int32(event.rawValue)
                    u.params = EffectParameters.resolve(effect.meta)
                    u.hasSnapshot = 1
                    u.corner = Float(Images.demoCorner)
                    u.seed = Float(i % 97) / 97
                    guard let data = target.renderBytes(ps, uniforms: u, texture: tex),
                          data.contains(where: { $0 != 0 }) else { return false }
                }
                return true
            }
            guard ok else { print("Failed at cycle \(i)"); return 1 }
            if i % 20 == 0 || i == count {
                autoreleasepool { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01)) }
            }
            if i % 100 == 0 || i == count {
                let mb = ProcessMetrics.sample().physicalMB ?? -1
                print(String(format: "cycles=%d frames=%d retained_windows=%d footprint_MiB=%.2f",
                             i, i * 2, refs.allObjects.count, mb))
            }
        }
        return refs.allObjects.isEmpty ? 0 : 1
    }
}
