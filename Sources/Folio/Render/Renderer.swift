import AppKit
import Metal
import simd

/// Mirrors `struct Exit` in prelude.metal. Field order matters (112 bytes).
struct ExitUniforms {
    var win: SIMD4<Float> = .zero
    var accent: SIMD4<Float> = SIMD4(0.35, 0.55, 1.0, 1)
    var size: SIMD2<Float> = .zero
    var cursor: SIMD2<Float> = .zero
    var progress: Float = 0
    var time: Float = 0
    var duration: Float = 1
    var seed: Float = 0
    var scale: Float = 2
    var event: Int32 = 0
    var hasSnapshot: Int32 = 1
    var corner: Float = 20
    var shadow: Float = 0
    var tileScale: Float = 1
    var tileOrigin: SIMD2<Float> = .zero
    var params: SIMD4<Float> = SIMD4(1, 1, 1, 0)

    // Negative values are reserved by the renderer. Only the reviewed built-ins
    // have an independent exit body. An editor copy with the same ID must take
    // the shared particle path when playback explicitly disallows a snapshot.
    static let edgeGrains: Int32 = -1
    static let independentBody: Int32 = -2

    mutating func useLightweightExit(for effect: Effect) {
        guard event != Int32(WindowEvent.open.rawValue) else { return }
        hasSnapshot = effect.exitStyle == .surface ? Self.edgeGrains : Self.independentBody
        shadow = 0
    }
}

/// Shared Metal state and texture helpers.
final class Renderer {
    static let shared = Renderer()

    let device: MTLDevice
    let queue: MTLCommandQueue
    /// Mixed shaders still declare a texture argument in their independent
    /// mode. Bind one transparent pixel instead of any real or preview pixels.
    let transparentTexture: MTLTexture?

    private init() {
        device = EffectLibrary.shared.device
        guard let q = device.makeCommandQueue() else { fatalError("Cannot create Metal command queue") }
        queue = q
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: 1, height: 1,
                                                            mipmapped: false)
        desc.usage = .shaderRead
        desc.storageMode = .shared
        transparentTexture = device.makeTexture(descriptor: desc)
        var clear: UInt32 = 0
        transparentTexture?.replace(region: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: 0,
                                    withBytes: &clear, bytesPerRow: 4)
        precondition(MemoryLayout<ExitUniforms>.stride == 112, "ExitUniforms layout mismatch")
    }

    /// Convenience for callers drawing known sRGB preview and test images.
    func makeTexture(from image: CGImage) -> MTLTexture? {
        uploadTexture(from: image)?.texture
    }

    /// Uploads premultiplied BGRA with mipmaps (top row = uv.y 0). The returned color space
    /// describes the uploaded bytes, which can differ from the source after a redraw.
    func uploadTexture(from image: CGImage) -> (texture: MTLTexture, colorSpace: CGColorSpace)? {
        let w = image.width, h = image.height
        guard w > 0, h > 0 else { return nil }
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: w, height: h, mipmapped: true)
        desc.usage = [.shaderRead]
        guard let tex = device.makeTexture(descriptor: desc) else { return nil }

        let targetAlpha = CGImageAlphaInfo.premultipliedFirst
        let csName = image.colorSpace?.name
        let compatibleCS = csName == CGColorSpace.sRGB || csName == CGColorSpace.displayP3
        let isBGRA32 = image.bitsPerComponent == 8
            && image.bitsPerPixel == 32
            && image.alphaInfo == targetAlpha
            && image.byteOrderInfo == .order32Little
            && compatibleCS

        let colorSpace: CGColorSpace
        if isBGRA32, let sourceSpace = image.colorSpace,
           let cfData = image.dataProvider?.data, let ptr = CFDataGetBytePtr(cfData),
           image.bytesPerRow >= w * 4, CFDataGetLength(cfData) >= image.bytesPerRow * h {
            colorSpace = sourceSpace
            withExtendedLifetime(cfData) {
                tex.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0, withBytes: ptr, bytesPerRow: image.bytesPerRow)
            }
        } else {
            colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
            let bytesPerRow = w * 4
            var data = [UInt8](repeating: 0, count: bytesPerRow * h)
            let ok: Bool = data.withUnsafeMutableBytes { buf in
                guard let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8,
                                          bytesPerRow: bytesPerRow, space: colorSpace,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
                else { return false }
                ctx.interpolationQuality = .high
                ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
                return true
            }
            guard ok else { return nil }
            tex.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0, withBytes: data, bytesPerRow: bytesPerRow)
        }

        if let cb = queue.makeCommandBuffer(), let blit = cb.makeBlitCommandEncoder() {
            blit.generateMipmaps(for: tex)
            blit.endEncoding()
            cb.commit()
        }
        return (tex, colorSpace)
    }

    /// Encodes one effect frame into the given pass. Returns `false` if encoder creation failed.
    @discardableResult
    func encode(_ pipeline: MTLRenderPipelineState, uniforms: ExitUniforms, texture: MTLTexture?,
                pass: MTLRenderPassDescriptor, commandBuffer: MTLCommandBuffer,
                opacity: Float = 1) -> Bool {
        guard let binding = (uniforms.hasSnapshot < 0 ? nil : texture) ?? transparentTexture else { return false }
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        pass.colorAttachments[0].storeAction = .store
        guard let enc = commandBuffer.makeRenderCommandEncoder(descriptor: pass) else { return false }
        var u = uniforms
        if u.hasSnapshot == ExitUniforms.independentBody { u.hasSnapshot = 0 }
        if uniforms.hasSnapshot < 0 || texture == nil { u.shadow = 0 }
        var visibility = opacity
        enc.setRenderPipelineState(pipeline)
        enc.setFragmentBytes(&u, length: MemoryLayout<ExitUniforms>.stride, index: 0)
        enc.setFragmentBytes(&visibility, length: MemoryLayout<Float>.stride, index: 1)
        enc.setFragmentTexture(binding, index: 0)
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        enc.endEncoding()
        return true
    }
}

/// Renders effects into images without a window (thumbnails, contact sheets, AI checks).
final class OffscreenRenderer {
    let width: Int
    let height: Int
    private let target: MTLTexture

    init?(width: Int, height: Int) {
        self.width = width
        self.height = height
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
        desc.usage = [.renderTarget, .shaderRead]
        desc.storageMode = .shared
        guard let t = Renderer.shared.device.makeTexture(descriptor: desc) else { return nil }
        target = t
    }

    /// Renders one frame and returns raw premultiplied BGRA bytes.
    func renderBytes(_ pipeline: MTLRenderPipelineState, uniforms: ExitUniforms, texture: MTLTexture?,
                     opacity: Float = 1,
                     watch: ((MTLCommandBuffer) -> Void)? = nil) -> [UInt8]? {
        let r = Renderer.shared
        guard let cb = r.queue.makeCommandBuffer() else { return nil }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        guard r.encode(pipeline, uniforms: uniforms, texture: texture, pass: pass,
                       commandBuffer: cb, opacity: opacity) else { return nil }
        watch?(cb)
        cb.commit()
        cb.waitUntilCompleted()
        if let err = cb.error {
            log.error("offscreen render failed: \(err.localizedDescription, privacy: .public)")
            return nil
        }
        let bytesPerRow = width * 4
        var data = [UInt8](repeating: 0, count: bytesPerRow * height)
        target.getBytes(&data, bytesPerRow: bytesPerRow, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        return data
    }

    /// Renders one frame and returns it as a CGImage (premultiplied, sRGB).
    func render(_ pipeline: MTLRenderPipelineState, uniforms: ExitUniforms, texture: MTLTexture?,
                watch: ((MTLCommandBuffer) -> Void)? = nil) -> CGImage? {
        guard let data = renderBytes(pipeline, uniforms: uniforms, texture: texture, watch: watch) else { return nil }
        let bytesPerRow = width * 4
        guard let provider = CGDataProvider(data: Data(data) as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: bytesPerRow,
                       space: CGColorSpace(name: CGColorSpace.sRGB)!,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    /// Measures average GPU time per frame in milliseconds (with 2 warmup frames so cold GPU clocks don't skew the first shader).
    /// Returns `nil` if any command buffer could not be created or failed on the GPU.
    func benchmark(_ pipeline: MTLRenderPipelineState, uniforms: ExitUniforms, texture: MTLTexture?, frames: Int = 30) -> Double? {
        let r = Renderer.shared
        let count = max(frames, 1)
        for w in 0..<2 {
            guard let cb = r.queue.makeCommandBuffer() else { return nil }
            var u = uniforms
            u.progress = w == 0 ? 0.3 : 0.6
            u.time = u.progress * u.duration
            let pass = MTLRenderPassDescriptor()
            pass.colorAttachments[0].texture = target
            r.encode(pipeline, uniforms: u, texture: texture, pass: pass, commandBuffer: cb)
            cb.commit()
            cb.waitUntilCompleted()
            guard cb.status == .completed else { return nil }
        }
        var total: Double = 0
        for i in 0..<count {
            guard let cb = r.queue.makeCommandBuffer() else { return nil }
            var u = uniforms
            u.progress = Float(i) / Float(max(count - 1, 1))
            u.time = u.progress * u.duration
            let pass = MTLRenderPassDescriptor()
            pass.colorAttachments[0].texture = target
            r.encode(pipeline, uniforms: u, texture: texture, pass: pass, commandBuffer: cb)
            cb.commit()
            cb.waitUntilCompleted()
            guard cb.status == .completed else { return nil }
            total += (cb.gpuEndTime - cb.gpuStartTime) * 1000
        }
        return total / Double(count)
    }
}
