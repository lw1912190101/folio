import AppKit
import Metal
import SwiftUI

/// Command-line helpers for effect authors and CI:
///   Folio --check                          compile every effect, print errors
///   Folio --render-sheet out.png [--only a,b] [--frames 6] [--event open] [--placeholder]
///   Folio --bench [--max-ms 20]            GPU time per frame at Retina size
///   Folio --validate [--budget 8]          seamless start, clean end, and frame-time checks
///   Folio --snapshot-ui dir [--tab id] [--appearance dark|light] [--size WxH]
///   Folio --check-update [--as-version X.Y.Z]
///   Folio --stress-windows 1000          hidden AppKit windows and offscreen GPU work
///   Folio --version
/// Add `--effects-dir DIR` to read custom effects from DIR instead of Application Support.
enum DevTools {
    static let commands = ["--check", "--render-sheet", "--bench", "--render-frames", "--render-sequence",
                           "--validate", "--stress-windows", "--snapshot-ui", "--check-update", "--version"]

    static func run(_ args: [String]) -> Int32? {
        guard let cmd = args.first(where: { commands.contains($0) }) else { return nil }
        if cmd == "--version" {
            print(AppVersion.current ?? "dev")
            return 0
        }
        func value(_ flag: String) -> String? {
            guard let i = args.firstIndex(of: flag), i + 1 < args.count else { return nil }
            return args[i + 1]
        }
        if cmd == "--check-update" {
            let current = AppVersion.normalize(value("--as-version") ?? AppVersion.current ?? "1.0.0")
            final class Box: @unchecked Sendable { var result: Result<UpdateChecker.ReleaseInfo, UpdateChecker.UpdateError>? }
            let box = Box()
            let sem = DispatchSemaphore(value: 0)
            Task.detached {
                box.result = await UpdateChecker.fetchLatestRelease(userAgentVersion: current)
                sem.signal()
            }
            _ = sem.wait(timeout: .now() + 20)
            switch box.result {
            case .success(let info):
                let cmp = AppVersion.compare(current, info.version)
                let status = cmp == .orderedAscending ? "update-available" : "up-to-date"
                print("status=\(status) current=\(current) latest=\(info.version) tag=\(info.tagName) asset=\(info.assetName ?? "-") url=\(info.downloadURL?.absoluteString ?? info.pageURL.absoluteString)")
                return 0
            case .failure(let err):
                print("error: \(err.localizedMessage)")
                return 1
            case nil:
                print("error: timed out")
                return 1
            }
        }
        if let dir = value("--effects-dir") {
            Paths.effectsDirOverride = URL(fileURLWithPath: dir, isDirectory: true).standardizedFileURL
        }
        let lib = EffectLibrary.shared
        lib.loadAll(synchronously: true)

        var effects = lib.effects
        if let only = value("--only") {
            let ids = Set(only.split(separator: ",").map(String.init))
            effects = effects.filter { ids.contains($0.id) }
        }
        let event = value("--event").flatMap(WindowEvent.init(key:))

        switch cmd {
        case "--stress-windows":
            guard let count = value(cmd).flatMap(Int.init) else { return 2 }
            return MainActor.assumeIsolated { WindowStress.run(count: count, effects: effects) }
        case "--check":
            var failed = 0
            for e in effects {
                if let err = e.error {
                    failed += 1
                    print("✗ \(e.id)\n\(err)\n")
                } else {
                    print("✓ \(e.id)  \(e.meta.name)  \(e.meta.duration)s  events=\(e.meta.events.map(\.key).sorted().joined(separator: ","))")
                }
            }
            return failed == 0 ? 0 : 1

        case "--render-sheet":
            guard let out = value("--render-sheet") else { print("usage: --render-sheet out.png"); return 2 }
            let frames = Int(value("--frames") ?? "6") ?? 6
            let placeholder = args.contains("--placeholder")
            if let event { effects = effects.filter { $0.meta.events.contains(event) } }
            guard let sheet = renderSheet(effects, frames: frames, event: event ?? .close, placeholder: placeholder) else {
                print("render failed"); return 1
            }
            do { try Images.writePNG(sheet, to: URL(fileURLWithPath: out)) } catch { print(error); return 1 }
            print("wrote \(out)")
            return 0

        case "--render-frames":
            guard let dir = value("--render-frames"), let e = effects.first, let ps = e.pipeline else { return 2 }
            let frames = Int(value("--frames") ?? "8") ?? 8
            try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            let imgs = renderFrames(e, pipeline: ps, count: frames, event: event ?? .close, placeholder: false, scale: 2)
            for (i, img) in imgs.enumerated() {
                try? Images.writePNG(img, to: URL(fileURLWithPath: dir).appendingPathComponent(String(format: "%@-%02d.png", e.id, i)))
            }
            print("wrote \(imgs.count) frames to \(dir)")
            return 0

        case "--render-sequence":
            var meta: EffectMeta? = effects.first?.meta
            var pipeline: MTLRenderPipelineState? = effects.first?.pipeline
            if let path = value("--file") {
                guard let source = try? String(contentsOfFile: path, encoding: .utf8) else { print("can't read \(path)"); return 2 }
                let name = URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
                let result = lib.compile(source: source, fileName: name + ".metal")
                if let err = result.error { print(err); return 1 }
                meta = EffectMeta.parse(source: source, fallbackName: name)
                pipeline = result.pipeline
            }
            func nums(_ flag: String, _ sep: Character) -> [Double]? {
                value(flag).map { $0.split(separator: sep).compactMap { Double($0) } }
            }
            let stageWH = nums("--stage", "x") ?? [1920, 1080]
            guard let dir = value("--render-sequence"), let meta, let ps = pipeline,
                  let r = nums("--rect", ","), r.count == 4, stageWH.count == 2 else {
                print("usage: --render-sequence dir (--only id | --file x.metal) --stage WxH --rect x,y,w,h [--window win.png]"); return 2
            }
            let stage = CGRect(x: 0, y: 0, width: stageWH[0], height: stageWH[1])
            let win = CGRect(x: r[0], y: r[1], width: r[2], height: r[3])
            let scale = Double(value("--scale") ?? "1") ?? 1
            let picture: CGImage? = value("--window")
                .map { NSImage(contentsOfFile: $0)?.cgImage(forProposedRect: nil, context: nil, hints: nil) }
                ?? Images.demoWindow(size: CGSize(width: win.width / scale, height: win.height / scale), scale: scale)
            guard let src = picture, let tex = Renderer.shared.makeTexture(from: src) else { print("can't load the window picture"); return 1 }
            let fps = Double(value("--fps") ?? "60") ?? 60
            let canvas = (meta.padding.map { win.insetBy(dx: -$0 * scale, dy: -$0 * scale) } ?? stage)
                .intersection(stage).integral
            guard let off = OffscreenRenderer(width: Int(canvas.width), height: Int(canvas.height)) else { return 1 }

            var u = ExitUniforms()
            u.params = EffectParameters.resolve(meta)
            u.size = SIMD2(Float(canvas.width), Float(canvas.height))
            u.win = SIMD4(Float(win.minX - canvas.minX), Float(win.minY - canvas.minY), Float(win.width), Float(win.height))
            if let c = nums("--cursor", ","), c.count == 2 {
                u.cursor = SIMD2(Float(c[0] - canvas.minX), Float(c[1] - canvas.minY))
            } else {
                u.cursor = SIMD2(u.win.x + Float(26 * scale), u.win.y + Float(24 * scale))
            }
            u.accent = SIMD4(0.0, 0.478, 1.0, 1)
            u.duration = Float(meta.duration)
            u.scale = Float(scale)
            u.event = Int32((event ?? .close).rawValue)
            u.hasSnapshot = 1
            u.corner = Float(Double(value("--corner") ?? "") ?? (value("--window") == nil ? Images.demoCorner : 12) * scale)
            u.seed = Float(value("--seed") ?? "0.37") ?? 0.37
            u.shadow = args.contains("--shadow") ? 1 : 0

            try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            let count = Int((meta.duration * fps).rounded()) + 1
            for i in 0..<count {
                u.progress = Float(i) / Float(count - 1)
                u.time = u.progress * u.duration
                guard let img = off.render(ps, uniforms: u, texture: tex) else { return 1 }
                try? Images.writePNG(img, to: URL(fileURLWithPath: dir).appendingPathComponent(String(format: "%04d.png", i)))
            }
            let info: [String: Any] = ["effect": meta.name, "frames": count, "fps": fps, "duration": meta.duration,
                                       "canvas": ["x": canvas.minX, "y": canvas.minY, "w": canvas.width, "h": canvas.height]]
            if let data = try? JSONSerialization.data(withJSONObject: info, options: [.prettyPrinted, .sortedKeys]) {
                try? data.write(to: URL(fileURLWithPath: dir).appendingPathComponent("meta.json"))
            }
            print("wrote \(count) frames to \(dir)  canvas \(Int(canvas.minX)),\(Int(canvas.minY)) \(Int(canvas.width))x\(Int(canvas.height))")
            return 0

        case "--snapshot-ui":
            guard let dir = value("--snapshot-ui") else { return 2 }
            try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            let app = NSApplication.shared
            app.setActivationPolicy(.prohibited)
            let forcedAppearance = value("--appearance")
            if let forcedAppearance {
                app.appearance = NSAppearance(named: forcedAppearance == "dark" ? .darkAqua : .aqua)
            }
            ThumbnailView.stillFrames = true
            let size = value("--size").map { $0.split(separator: "x").compactMap { Double($0) } } ?? []
            let (width, height) = size.count == 2 ? (size[0], size[1]) : (940, 640)
            for tab in SettingsTab.allCases where value("--tab").map({ $0 == tab.rawValue }) ?? true {
                let nav = SettingsNavigation()
                nav.tab = tab
                let host = NSHostingView(rootView: SettingsView().environmentObject(nav))
                host.sizingOptions = []
                let w = NSWindow(contentRect: CGRect(x: -3000, y: -3000, width: width, height: height),
                                 styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
                if let forcedAppearance {
                    w.appearance = NSAppearance(named: forcedAppearance == "dark" ? .darkAqua : .aqua)
                }
                w.contentView = host
                w.orderFrontRegardless()
                RunLoop.main.run(until: Date().addingTimeInterval(Double(value("--wait") ?? "") ?? 0.6))
                if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                    host.cacheDisplay(in: host.bounds, to: rep)
                    let suffix = forcedAppearance.map { "-\($0)" } ?? ""
                    let url = URL(fileURLWithPath: dir).appendingPathComponent("\(tab.rawValue)\(suffix).png")
                    try? rep.representation(using: .png, properties: [:])?.write(to: url)
                    print("wrote \(url.path)")
                }
                w.orderOut(nil)
            }
            return 0

        case "--validate":
            var failed = 0
            let budget = Double(value("--budget") ?? "") ?? 8.0
            for e in effects {
                let src = (try? String(contentsOf: e.url, encoding: .utf8)) ?? ""
                let problems = EffectValidator.validate(src, budgetMs: budget)
                if problems.isEmpty { print("✓ \(e.id)") } else {
                    failed += 1
                    print("✗ \(e.id)"); problems.forEach { print("   - \($0)") }
                }
            }
            return failed == 0 ? 0 : 1

        case "--bench":
            let maxMs = value("--max-ms").flatMap(Double.init)
            var failed = 0
            let screen = CGSize(width: 2560, height: 1600)
            let win = CGSize(width: 1440, height: 920)
            guard let snap = Images.demoWindow(size: CGSize(width: 720, height: 460), scale: 2),
                  let tex = Renderer.shared.makeTexture(from: snap) else { return 1 }
            for e in effects {
                guard let ps = e.pipeline else {
                    failed += 1
                    print("✗ \(e.id) (compile error)")
                    continue
                }
                let pad = (e.meta.padding ?? 4000) * 2
                let cw = Int(min(screen.width, win.width + pad * 2)), ch = Int(min(screen.height, win.height + pad * 2))
                guard let off = OffscreenRenderer(width: cw, height: ch) else {
                    failed += 1
                    print("✗ \(e.id) (offscreen renderer \(cw)x\(ch) failed)")
                    continue
                }
                var u = ExitUniforms()
                u.params = EffectParameters.resolve(e.meta)
                u.size = SIMD2(Float(cw), Float(ch))
                u.win = SIMD4(Float((CGFloat(cw) - win.width) / 2), Float((CGFloat(ch) - win.height) / 2), Float(win.width), Float(win.height))
                u.cursor = SIMD2(u.win.x + 30, u.win.y + 30)
                u.duration = Float(e.meta.duration)
                u.scale = 2
                u.corner = Float(Images.demoCorner * 2)
                u.seed = 0.37
                guard let ms = off.benchmark(ps, uniforms: u, texture: tex) else {
                    failed += 1
                    print("✗ \(e.id) (GPU benchmark failed)")
                    continue
                }
                let over = maxMs.map { ms > $0 } ?? false
                if over { failed += 1 }
                print(String(format: "%@ %-22@ %6.2f ms/frame  (%dx%d)", over ? "✗" : ms > 8 ? "⚠︎" : "✓", e.id as NSString, ms, cw, ch))
            }
            return failed == 0 ? 0 : 1

        default:
            return nil
        }
    }

    /// Renders `count` frames spread over the effect, each composited into a fixed "screen" frame.
    static func renderFrames(_ e: Effect, pipeline: MTLRenderPipelineState, count: Int, event: WindowEvent,
                             placeholder: Bool, scale: CGFloat) -> [CGImage] {
        let screen = CGSize(width: 1180, height: 760)
        let winPt = CGSize(width: 640, height: 410)
        let snapshot: CGImage? = placeholder
            ? Images.placeholder(size: winPt, scale: scale, icon: NSImage(named: NSImage.folderName), title: "Untitled — Notes", corner: Images.demoCorner)
            : Images.demoWindow(size: winPt, scale: scale)
        guard let snap = snapshot, let tex = Renderer.shared.makeTexture(from: snap) else { return [] }

        let winOrigin = CGPoint(x: (screen.width - winPt.width) / 2, y: (screen.height - winPt.height) / 2)
        let screenRect = CGRect(origin: .zero, size: screen)
        let canvasPt: CGRect = {
            guard let pad = e.meta.padding else { return screenRect }
            return CGRect(origin: winOrigin, size: winPt).insetBy(dx: -pad, dy: -pad).intersection(screenRect)
        }()
        let cw = Int(canvasPt.width * scale), ch = Int(canvasPt.height * scale)
        guard let off = OffscreenRenderer(width: cw, height: ch) else { return [] }

        var u = ExitUniforms()
        u.params = EffectParameters.resolve(e.meta)
        u.size = SIMD2(Float(cw), Float(ch))
        u.win = SIMD4(Float((winOrigin.x - canvasPt.minX) * scale), Float((winOrigin.y - canvasPt.minY) * scale),
                      Float(winPt.width * scale), Float(winPt.height * scale))
        u.cursor = SIMD2(u.win.x + Float(26 * scale), u.win.y + Float(24 * scale))
        u.duration = Float(e.meta.duration)
        u.scale = Float(scale)
        u.event = Int32(event.rawValue)
        u.hasSnapshot = placeholder ? 0 : 1
        u.corner = Float(Images.demoCorner * scale)
        u.seed = 0.37
        u.shadow = CommandLine.arguments.contains("--shadow") ? 1 : 0

        var out: [CGImage] = []
        for i in 0..<count {
            let p = count == 1 ? 0.5 : Float(i) / Float(count - 1) * 0.96 + 0.02
            u.progress = p
            u.time = p * u.duration
            guard let frame = off.render(pipeline, uniforms: u, texture: tex) else { continue }
            let sw = Int(screen.width * scale), sh = Int(screen.height * scale)
            guard let ctx = CGContext(data: nil, width: sw, height: sh, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
            else { continue }
            if event == .open {
                ctx.draw(snap, in: CGRect(x: winOrigin.x * scale, y: (screen.height - winOrigin.y - winPt.height) * scale,
                                          width: winPt.width * scale, height: winPt.height * scale))
            }
            let y = (screen.height - canvasPt.maxY) * scale
            ctx.draw(frame, in: CGRect(x: canvasPt.minX * scale, y: y, width: CGFloat(cw), height: CGFloat(ch)))
            if let img = ctx.makeImage() { out.append(img) }
        }
        return out
    }

    static func renderSheet(_ effects: [Effect], frames: Int, event: WindowEvent, placeholder: Bool) -> CGImage? {
        var rows: [(String, [CGImage])] = []
        for e in effects {
            guard let ps = e.pipeline else {
                rows.append(("✗ \(e.id)", []))
                continue
            }
            rows.append((e.meta.name, renderFrames(e, pipeline: ps, count: frames, event: event, placeholder: placeholder, scale: 1)))
        }
        return Images.contactSheet(rows: rows, cell: CGSize(width: 295, height: 190))
    }
}
