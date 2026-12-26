import CoreGraphics

/// A reservation lasts from before ScreenCaptureKit starts until the upload has
/// completed or the canceled request has actually returned. Accounting covers
/// BGRA source, a possible conversion copy and the texture with its mip levels.
struct CaptureAllocation {
    let bytes: Int
    let background: Bool
    let bytesPerPixel: Int

    static func backgroundLimit(budget: Int, pressured: Bool) -> Int {
        pressured ? 0 : (budget >= 64 * 1024 * 1024 ? 2 : 1)
    }

    static func make(frame: CGRect?, budget: Int, available: Int, background: Bool,
                     multiWindow: Bool, suppliedImage: Bool) -> Self? {
        let limit = background ? min(budget / 4, 12 * 1024 * 1024) : multiWindow ? budget * 3 / 4 : budget
        let allowance = min(limit, available)
        // A supplied image is already owned by the caller. Only reserve our copy and texture.
        let pixelBytes = suppliedImage ? 10 : 14
        guard allowance >= 64 * pixelBytes else { return nil }
        let provisional = Self(bytes: allowance, background: background, bytesPerPixel: pixelBytes)
        guard let frame else {
            return Self(bytes: min(allowance, budget / 16), background: background, bytesPerPixel: pixelBytes)
        }
        guard let (width, height) = provisional.dimensions(frame: frame, scale: 2) else { return nil }
        return Self(bytes: width * height * pixelBytes, background: background, bytesPerPixel: pixelBytes)
    }

    func dimensions(frame: CGRect, scale: CGFloat) -> (width: Int, height: Int)? {
        let w = frame.width * scale, h = frame.height * scale
        guard w.isFinite, h.isFinite, w >= 8, h >= 8 else { return nil }
        let side: CGFloat = background ? 1280 : 3200
        let ratio = min(1, side / max(w, h), sqrt(CGFloat(bytes / bytesPerPixel) / (w * h)))
        let width = Int(floor(w * ratio)), height = Int(floor(h * ratio))
        guard width >= 8, height >= 8 else { return nil }
        return (width, height)
    }

    func fits(_ image: CGImage) -> Bool {
        image.width * image.height <= bytes / bytesPerPixel
    }
}

extension CaptureAllocation {
    /// Reserve the CPU card, conversion copy and mipmapped texture together.
    /// Keep the original window in logical points when reducing the pixel count.
    static func placeholder(size: CGSize, scale: CGFloat, available: Int,
                            background: Bool) -> (scale: CGFloat, bytes: Int)? {
        let width = max(40, size.width), height = max(40, size.height)
        guard size.width.isFinite, size.height.isFinite, scale.isFinite, scale > 0,
              size.width > 0, size.height > 0, available > 0 else { return nil }
        let budget = background ? min(available, 6 * 1024 * 1024) : available
        let side: CGFloat = background ? 960 : 1920
        func bytesNeeded(_ value: CGFloat) -> Int {
            Int((width * value).rounded()) * Int((height * value).rounded()) * 14
        }
        var bounded = min(scale, 2, side / max(width, height),
                          sqrt(CGFloat(budget / 14) / (width * height)))
        // Round-to-nearest in Images.draw may add a pixel. Preserve native
        // sampling for small cards where the full dimensions already fit.
        if bytesNeeded(bounded) > budget { bounded -= 1 / min(width, height) }
        guard bounded > 0, min(width, height) * bounded >= 8 else { return nil }
        let bytes = bytesNeeded(bounded)
        guard bytes <= budget else { return nil }
        return (bounded, bytes)
    }
}
