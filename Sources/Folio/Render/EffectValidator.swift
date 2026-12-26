import CoreGraphics
import Foundation
import Metal

/// Compiles, renders test frames, and benchmarks a Metal effect shader off-screen.
enum EffectValidator {
    struct Report {
        let problems: [String]
        let frameMs: Double?
        let canvasWidth: Int
        let canvasHeight: Int
        var passed: Bool { problems.isEmpty }
    }

    /// Runs the full shader check suite (compile, seamless frame 0, clean transparent frame 1,
    /// mid-frame activity, and Retina GPU frame time). Thread-safe.
    /// The editor can supply an existing pipeline for this exact source revision.
    static func validateDetailed(_ code: String, pipeline existingPipeline: MTLRenderPipelineState? = nil,
                                 budgetMs: Double = 8.0) -> Report {
        let pipeline: MTLRenderPipelineState
        if let existingPipeline {
            pipeline = existingPipeline
        } else {
            let result = EffectLibrary.shared.compile(source: code, fileName: "effect.metal")
            guard let compiled = result.pipeline else {
                return Report(problems: ["Compile failed:\n" + (result.error ?? "unknown error")],
                              frameMs: nil, canvasWidth: 0, canvasHeight: 0)
            }
            pipeline = compiled
        }
        let meta = EffectMeta.parse(source: code, fallbackName: "effect")
        let isOpen = meta.events == [.open]
        var problems: [String] = []

        // Small test canvas: 360x230 pt window at 1x with the effect's padding.
        let winPt = CGSize(width: 360, height: 230)
        let screenPt = CGSize(width: 900, height: 620)
        let pad = meta.padding ?? 1000
        let canvasW = Int(min(screenPt.width, winPt.width + 2 * pad))
        let canvasH = Int(min(screenPt.height, winPt.height + 2 * pad))
        guard let snap = Images.demoWindow(size: winPt, scale: 1),
              let tex = Renderer.shared.makeTexture(from: snap),
              let off = OffscreenRenderer(width: canvasW, height: canvasH) else {
            return Report(problems: [T("Could not create off-screen Metal validation canvas (\(canvasW)×\(canvasH)).",
                                       "无法创建离屏 Metal 校验画布（\(canvasW)×\(canvasH)）。")],
                          frameMs: nil, canvasWidth: canvasW, canvasHeight: canvasH)
        }

        var u = ExitUniforms()
        u.params = EffectParameters.resolve(meta)
        u.size = SIMD2(Float(canvasW), Float(canvasH))
        let wx = (CGFloat(canvasW) - winPt.width) / 2, wy = (CGFloat(canvasH) - winPt.height) / 2
        u.win = SIMD4(Float(wx), Float(wy), Float(winPt.width), Float(winPt.height))
        u.cursor = SIMD2(Float(wx + 26), Float(wy + 24))
        u.duration = Float(meta.duration)
        u.scale = 1
        u.seed = 0.42
        u.corner = Float(Images.demoCorner)
        u.event = Int32(isOpen ? WindowEvent.open.rawValue : WindowEvent.close.rawValue)

        func frame(_ p: Float, withImage: Bool = true) -> [UInt8]? {
            u.progress = p
            u.time = p * u.duration
            return off.renderBytes(pipeline, uniforms: u, texture: withImage ? tex : nil)
        }

        // Expected first frame: the window, untouched, on a transparent canvas.
        var expected = [UInt8](repeating: 0, count: canvasW * canvasH * 4)
        expected.withUnsafeMutableBytes { buf in
            guard let ctx = CGContext(data: buf.baseAddress, width: canvasW, height: canvasH, bitsPerComponent: 8,
                                      bytesPerRow: canvasW * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
            else { return }
            ctx.draw(snap, in: CGRect(x: wx, y: CGFloat(canvasH) - wy - winPt.height, width: winPt.width, height: winPt.height))
        }

        func meanDiff(_ a: [UInt8], _ b: [UInt8]) -> Double {
            var sum = 0
            for i in 0..<min(a.count, b.count) { sum += abs(Int(a[i]) - Int(b[i])) }
            return Double(sum) / Double(max(a.count, 1)) / 255
        }
        func alphaStats(_ a: [UInt8]) -> (mean: Double, max: UInt8) {
            var sum = 0, mx: UInt8 = 0
            var i = 3
            while i < a.count { sum += Int(a[i]); mx = max(mx, a[i]); i += 4 }
            return (Double(sum) / Double(max(a.count / 4, 1)) / 255, mx)
        }
        func lightStats(_ a: [UInt8]) -> Double {
            var sum = 0
            for i in stride(from: 0, to: a.count, by: 4) { sum += Int(a[i]) + Int(a[i + 1]) + Int(a[i + 2]) }
            return Double(sum) / Double(max(a.count / 4 * 3, 1)) / 255
        }

        guard let f0 = frame(0), let fMid = frame(0.45), let f1 = frame(1) else {
            return Report(problems: ["Rendering failed on the GPU (possible infinite loop or out-of-bounds access)."],
                          frameMs: nil, canvasWidth: canvasW, canvasHeight: canvasH)
        }

        if isOpen {
            let a0 = alphaStats(f0), a1 = alphaStats(f1)
            if a0.max > 8 || lightStats(f0) > 0.004 {
                problems.append(T("At progress 0 the canvas must be fully transparent for open effects.",
                                  "打开特效在 progress == 0 时必须完全透明。"))
            }
            if a1.max > 8 || lightStats(f1) > 0.004 {
                problems.append(T("At progress 1 the canvas must be fully transparent.",
                                  "在 progress == 1 时画布必须完全透明。"))
            }
            if alphaStats(fMid).mean > 0.35 {
                problems.append(T("Mid-way the canvas is too opaque (mean alpha \(String(format: "%.2f", alphaStats(fMid).mean))).",
                                  "动画中段不透明度过高（平均 alpha \(String(format: "%.2f", alphaStats(fMid).mean))），打开特效不应遮挡窗口。"))
            }
            if lightStats(fMid) < 0.002 && alphaStats(fMid).mean < 0.002 {
                problems.append(T("Mid-way nothing visible is drawn.", "动画中段没有绘制可见内容。"))
            }
        } else {
            let d0 = meanDiff(f0, expected)
            if meta.declaredExit != .independent && d0 > 0.006 {
                problems.append(T(String(format: "At progress 0 the output differs from the untouched window (diff %.3f). Return sampleWindow(tex, u, p) for a seamless start.", d0),
                                  String(format: "在 progress == 0 时画面与原窗口不一致（误差 %.3f），需返回 sampleWindow(tex, u, p) 保证无缝衔接。", d0)))
            }
            let a1 = alphaStats(f1)
            if a1.max > 6 || lightStats(f1) > 0.004 {
                problems.append(T("At progress 1 the canvas is not fully transparent (max alpha \(a1.max)/255).",
                                  "在 progress == 1 时画布未完全透明（最大 alpha \(a1.max)/255）。"))
            }
            if meanDiff(fMid, f0) < 0.002 {
                problems.append(T("At progress 0.45 the output still looks untouched.", "在 progress == 0.45 时几乎没有可见变化。"))
            }
            if let declared = meta.declaredExit {
                if declared == .independent && meta.samplesTexture {
                    problems.append(T("Independent exits must not sample the window.",
                                      "纯粒子退场不能采样窗口纹理。"))
                }
                // Compare a colorful window and a transparent binding, including
                // the very first visible frame and the fully transparent end.
                u.hasSnapshot = 0
                for t: Float in [0, 0.45, 1] {
                    guard let plain = frame(t, withImage: false), let withImage = frame(t),
                          plain.elementsEqual(withImage) else {
                        problems.append(T("The lightweight exit depends on the window image.",
                                          "轻量退场仍依赖窗口画面，或渲染失败。"))
                        break
                    }
                    let alpha = alphaStats(plain)
                    if t < 1 && (alpha.max < 24 || alpha.mean > 0.35) {
                        problems.append(T("Lightweight exits need visible details on a mostly transparent canvas.",
                                          "轻量退场的首帧和中段需要有可见细节，并保留大部分透明区域。"))
                        break
                    }
                    if t == 1 && (alpha.max > 6 || lightStats(plain) > 0.004) {
                        problems.append(T("The lightweight exit must end fully transparent.",
                                          "轻量退场的末帧必须完全透明。"))
                    }
                }
                u.hasSnapshot = 1
            }
        }

        // Retina GPU benchmark.
        let bigW = Int(min(2560, 1440 + 2 * pad * 2)), bigH = Int(min(1600, 920 + 2 * pad * 2))
        var measuredMs: Double?
        if let big = OffscreenRenderer(width: bigW, height: bigH) {
            var ub = u
            ub.size = SIMD2(Float(bigW), Float(bigH))
            ub.scale = 2
            ub.win = SIMD4(Float(bigW - 1440) / 2, Float(bigH - 920) / 2, 1440, 920)
            ub.corner = Float(Images.demoCorner * 2)
            if let ms = big.benchmark(pipeline, uniforms: ub, texture: tex, frames: 12) {
                measuredMs = ms
                if ms > budgetMs {
                    problems.append(T(String(format: "Too slow: %.1f ms/frame at %dx%d (budget %.0f ms).", ms, bigW, bigH, budgetMs),
                                      String(format: "帧耗时过高：在 %dx%d 下平均 %.1f ms/帧（预算 %.0f ms）。", bigW, bigH, ms, budgetMs)))
                }
            } else {
                problems.append(T("GPU benchmark command buffer failed on the Metal device.",
                                  "Metal GPU 性能基准测速执行失败。"))
            }
        } else {
            problems.append(T("Could not create Retina GPU benchmark target (\(bigW)×\(bigH)).",
                              "无法创建 Retina GPU 测速渲染目标（\(bigW)×\(bigH)）。"))
        }
        return Report(problems: problems, frameMs: measuredMs, canvasWidth: bigW, canvasHeight: bigH)
    }

    static func validate(_ code: String, budgetMs: Double = 8.0) -> [String] {
        validateDetailed(code, budgetMs: budgetMs).problems
    }
}
