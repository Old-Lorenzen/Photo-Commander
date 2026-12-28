import Foundation
import CoreImage
import CoreImage.CIFilterBuiltins
import Vision
import AppKit

final class SkyReplacementEngine: @unchecked Sendable {
    static let shared = SkyReplacementEngine()
    private let maskCache = NSCache<NSString, CIImage>()
    private let customSkyCache = NSCache<NSString, CIImage>()
    private let ciCtx = CIContext(options: [.useSoftwareRenderer: false])

    private init() {
        maskCache.countLimit = 24
        customSkyCache.countLimit = 8
    }

    func invalidateCache() {
        maskCache.removeAllObjects()
    }

    func apply(to input: CIImage, settings: SkyReplacementSettings, assetKey: String) -> CIImage {
        guard settings.enabled, settings.preset != .none else { return input }
        let ext = input.extent
        guard ext.width > 16, ext.height > 16, !ext.isInfinite else { return input }

        let norm = (ext.origin != .zero)
            ? input.transformed(by: CGAffineTransform(translationX: -ext.origin.x, y: -ext.origin.y))
            : input
        let w = norm.extent.width
        let h = norm.extent.height

        let baseMask = skyMask(for: norm, assetKey: assetKey)
        let shiftedMask = refineSkyMask(baseMask, width: w, height: h, horizonShift: settings.horizonShift, feather: settings.edgeFeather)

        var skyLayer = buildSkyImage(width: w, height: h, settings: settings)
        if settings.flipHorizontal {
            skyLayer = skyLayer
                .transformed(by: CGAffineTransform(translationX: w, y: 0).scaledBy(x: -1, y: 1))
                .cropped(to: CGRect(x: 0, y: 0, width: w, height: h))
        }

        if abs(settings.skyBrightness) > 0.005 {
            let ex = CIFilter.exposureAdjust()
            ex.inputImage = skyLayer
            ex.ev = Float(settings.skyBrightness)
            if let o = ex.outputImage { skyLayer = o }
        }
        if abs(settings.skyWarmth) > 5.0 {
            let wt = CIFilter.temperatureAndTint()
            wt.inputImage = skyLayer
            wt.neutral = CIVector(x: 6500, y: 0)
            wt.targetNeutral = CIVector(x: CGFloat(max(2500.0, min(12000.0, 6500.0 - settings.skyWarmth))), y: 0)
            if let o = wt.outputImage { skyLayer = o }
        }
        if abs(settings.skySaturation - 1.0) > 0.005 {
            let cc = CIFilter.colorControls()
            cc.inputImage = skyLayer
            cc.saturation = Float(settings.skySaturation)
            if let o = cc.outputImage { skyLayer = o }
        }

        var fg = norm
        if settings.foregroundRelight > 0.01 {
            let relight = settings.foregroundRelight
            let tintKelvin: Double
            let relightEV: Double
            switch settings.preset {
            case .goldenSunset: tintKelvin = -1400 * relight; relightEV = -0.15 * relight
            case .pastelTwilight: tintKelvin = -650 * relight; relightEV = -0.25 * relight
            case .dramaticStorm: tintKelvin = 950 * relight; relightEV = -0.35 * relight
            case .starryNight: tintKelvin = 1800 * relight; relightEV = -0.85 * relight
            case .alpineMorning: tintKelvin = 450 * relight; relightEV = 0.08 * relight
            default: tintKelvin = -settings.skyWarmth * 0.35 * relight; relightEV = settings.skyBrightness * 0.15 * relight
            }
            if abs(tintKelvin) > 10 {
                let wt = CIFilter.temperatureAndTint()
                wt.inputImage = fg
                wt.neutral = CIVector(x: 6500, y: 0)
                wt.targetNeutral = CIVector(x: CGFloat(max(3000.0, min(11000.0, 6500.0 + tintKelvin))), y: 0)
                if let o = wt.outputImage { fg = o }
            }
            if abs(relightEV) > 0.01 {
                let ex = CIFilter.exposureAdjust()
                ex.inputImage = fg
                ex.ev = Float(relightEV)
                if let o = ex.outputImage { fg = o }
            }
        }

        let blend = CIFilter.blendWithMask()
        blend.inputImage = skyLayer.cropped(to: CGRect(x: 0, y: 0, width: w, height: h))
        blend.backgroundImage = fg
        blend.maskImage = shiftedMask
        var composited = blend.outputImage?.cropped(to: CGRect(x: 0, y: 0, width: w, height: h)) ?? fg

        if settings.atmosphereBlend > 0.01 {
            let sw = settings.preset.swatchColors.bottom
            let clearColor = CIColor(red: CGFloat(sw.0), green: CGFloat(sw.1), blue: CGFloat(sw.2), alpha: 0.0)
            let hazeColor = CIColor(red: CGFloat(sw.0), green: CGFloat(sw.1), blue: CGFloat(sw.2), alpha: CGFloat(settings.atmosphereBlend * 0.45))
            let horizonY = h * CGFloat(max(0.15, min(0.85, settings.horizonShift + 0.5)))
            let bandHalf = h * 0.22
            let fullRect = CGRect(x: 0, y: 0, width: w, height: h)
            let lower = CIFilter.linearGradient()
            lower.point0 = CGPoint(x: 0, y: max(0, horizonY - bandHalf))
            lower.point1 = CGPoint(x: 0, y: horizonY)
            lower.color0 = clearColor
            lower.color1 = hazeColor
            let upper = CIFilter.linearGradient()
            upper.point0 = CGPoint(x: 0, y: horizonY)
            upper.point1 = CGPoint(x: 0, y: min(h, horizonY + bandHalf))
            upper.color0 = hazeColor
            upper.color1 = clearColor
            if let lImg = lower.outputImage?.cropped(to: CGRect(x: 0, y: 0, width: w, height: horizonY)),
               let uImg = upper.outputImage?.cropped(to: CGRect(x: 0, y: horizonY, width: w, height: max(0, h - horizonY))) {
                let band = uImg.composited(over: lImg).cropped(to: fullRect)
                composited = band.composited(over: composited).cropped(to: fullRect)
            }
        }

        return (ext.origin != .zero)
            ? composited.transformed(by: CGAffineTransform(translationX: ext.origin.x, y: ext.origin.y))
            : composited
    }

    private func skyMask(for image: CIImage, assetKey: String) -> CIImage {
        let w = Int(image.extent.width)
        let h = Int(image.extent.height)
        let key = "\(assetKey)_\(w)x\(h)" as NSString
        if let cached = maskCache.object(forKey: key) { return cached }

        let maxSide = max(CGFloat(w), CGFloat(h))
        let sc = min(1.0, 384.0 / max(1.0, maxSide))
        let sw = max(32, Int((CGFloat(w) * sc).rounded()))
        let sh = max(32, Int((CGFloat(h) * sc).rounded()))
        let small = image.transformed(by: CGAffineTransform(scaleX: CGFloat(sw) / CGFloat(w), y: CGFloat(sh) / CGFloat(h)))
            .cropped(to: CGRect(x: 0, y: 0, width: sw, height: sh))

        let srgb = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        var rgba = [UInt8](repeating: 0, count: sw * sh * 4)
        ciCtx.render(small, toBitmap: &rgba, rowBytes: sw * 4, bounds: CGRect(x: 0, y: 0, width: sw, height: sh), format: .RGBA8, colorSpace: srgb)

        var personAlpha = [UInt8](repeating: 0, count: sw * sh)
        if let cgSmall = ciCtx.createCGImage(small, from: small.extent, format: .RGBA8, colorSpace: srgb) {
            let req = VNGeneratePersonSegmentationRequest()
            req.qualityLevel = .balanced
            req.outputPixelFormat = kCVPixelFormatType_OneComponent8
            let handler = VNImageRequestHandler(cgImage: cgSmall, options: [:])
            if (try? handler.perform([req])) != nil, let pb = req.results?.first?.pixelBuffer {
                CVPixelBufferLockBaseAddress(pb, .readOnly)
                let pw = CVPixelBufferGetWidth(pb), ph = CVPixelBufferGetHeight(pb), bpr = CVPixelBufferGetBytesPerRow(pb)
                if let base = CVPixelBufferGetBaseAddress(pb) {
                    let ptr = base.assumingMemoryBound(to: UInt8.self)
                    for y in 0..<sh {
                        let py = min(ph - 1, y * ph / sh)
                        for x in 0..<sw { personAlpha[y * sw + x] = ptr[py * bpr + min(pw - 1, x * pw / sw)] }
                    }
                }
                CVPixelBufferUnlockBaseAddress(pb, .readOnly)
            }
        }

        var prob = [Float](repeating: 0, count: sw * sh)
        for y in 0..<sh {
            let yNorm = Float(y) / Float(max(1, sh - 1))
            let heightPrior = max(0.0, min(1.0, (0.78 - yNorm) / 0.55))
            if heightPrior <= 0.01 { continue }
            for x in 0..<sw {
                let idx = y * sw + x
                if personAlpha[idx] > 90 { continue }
                let k = idx * 4
                let r = Float(rgba[k]) / 255.0, g = Float(rgba[k + 1]) / 255.0, b = Float(rgba[k + 2]) / 255.0
                let luma = 0.299 * r + 0.587 * g + 0.114 * b
                let blueDom = max(0.0, (b - max(r, g) * 0.85) * 2.2)
                let brightSky = max(0.0, (luma - 0.42) * 1.8)
                var grad: Float = 0
                if x > 0 && x + 1 < sw && y > 0 && y + 1 < sh {
                    let dx = abs(Float(rgba[(idx + 1) * 4]) - Float(rgba[(idx - 1) * 4])) + abs(Float(rgba[(idx + 1) * 4 + 2]) - Float(rgba[(idx - 1) * 4 + 2]))
                    let dy = abs(Float(rgba[(idx + sw) * 4]) - Float(rgba[(idx - sw) * 4])) + abs(Float(rgba[(idx + sw) * 4 + 2]) - Float(rgba[(idx - sw) * 4 + 2]))
                    grad = (dx + dy) / 510.0
                }
                let smoothFactor = max(0.0, min(1.0, 1.0 - grad * 4.5))
                let rawScore = min(1.0, (blueDom * 0.65 + brightSky * 0.55) * (0.45 + 0.55 * smoothFactor)) * heightPrior
                prob[idx] = rawScore > 0.28 ? min(1.0, (rawScore - 0.25) * 1.6) : 0.0
            }
        }

        var visited = [Bool](repeating: false, count: sw * sh)
        var queue = [Int]()
        queue.reserveCapacity(sw * 8)
        for x in 0..<sw where prob[x] > 0.15 { visited[x] = true; queue.append(x) }
        var head = 0
        while head < queue.count {
            let cur = queue[head]; head += 1
            let cx = cur % sw, cy = cur / sw
            for nb in [cx > 0 ? cur - 1 : -1, cx + 1 < sw ? cur + 1 : -1, cy > 0 ? cur - sw : -1, cy + 1 < sh ? cur + sw : -1] where nb >= 0 && !visited[nb] && prob[nb] > 0.12 {
                visited[nb] = true; queue.append(nb)
            }
        }

        var maskBytes = [UInt8](repeating: 0, count: sw * sh)
        for i in 0..<(sw * sh) where visited[i] { maskBytes[i] = UInt8(min(255, max(0, Int((prob[i] * 255.0).rounded())))) }
        guard let provider = CGDataProvider(data: Data(maskBytes) as CFData),
              let cgMask = CGImage(width: sw, height: sh, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: sw, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue), provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent) else {
            return CIImage(color: .black).cropped(to: CGRect(x: 0, y: 0, width: w, height: h))
        }
        let fullMask = CIImage(cgImage: cgMask)
            .transformed(by: CGAffineTransform(scaleX: CGFloat(w) / CGFloat(sw), y: CGFloat(h) / CGFloat(sh)))
            .cropped(to: CGRect(x: 0, y: 0, width: w, height: h))
            .insertingIntermediate(cache: true)
        maskCache.setObject(fullMask, forKey: key)
        return fullMask
    }

    private func refineSkyMask(_ mask: CIImage, width w: CGFloat, height h: CGFloat, horizonShift: Double, feather: Double) -> CIImage {
        var m = mask
        let shiftPx = CGFloat(horizonShift) * h * 0.45
        if abs(shiftPx) > 0.5 {
            m = m.clampedToExtent().transformed(by: CGAffineTransform(translationX: 0, y: -shiftPx)).cropped(to: CGRect(x: 0, y: 0, width: w, height: h))
        }
        let sigma = max(1.0, CGFloat(feather) * max(w, h) * 0.018)
        return m.clampedToExtent().applyingGaussianBlur(sigma: sigma).cropped(to: CGRect(x: 0, y: 0, width: w, height: h))
    }

    private func buildSkyImage(width w: CGFloat, height h: CGFloat, settings: SkyReplacementSettings) -> CIImage {
        let rect = CGRect(x: 0, y: 0, width: w, height: h)
        if settings.preset == .customImage, !settings.customSkyPath.isEmpty {
            let url = URL(fileURLWithPath: settings.customSkyPath)
            let attrs = try? FileManager.default.attributesOfItem(atPath: settings.customSkyPath)
            let stamp = "\((attrs?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0)_\(attrs?[.size] as? Int ?? 0)"
            let key = "\(settings.customSkyPath)|\(stamp)" as NSString
            let srcSky: CIImage? = customSkyCache.object(forKey: key) ?? {
                guard let ci = CIImage(contentsOf: url, options: [.applyOrientationProperty: true]) else { return nil }
                customSkyCache.setObject(ci, forKey: key); return ci
            }()
            if let srcSky, srcSky.extent.width > 1, srcSky.extent.height > 1 {
                let sc = max(w / srcSky.extent.width, h / srcSky.extent.height)
                let scaled = srcSky.transformed(by: CGAffineTransform(translationX: -srcSky.extent.minX, y: -srcSky.extent.minY)).transformed(by: CGAffineTransform(scaleX: sc, y: sc))
                return scaled.transformed(by: CGAffineTransform(translationX: -(scaled.extent.width - w) * 0.5, y: -(scaled.extent.height - h) * 0.5)).cropped(to: rect)
            }
        }
        let sw = settings.preset.swatchColors
        let grad = CIFilter.linearGradient()
        grad.point0 = CGPoint(x: w * 0.5, y: h * 0.30); grad.point1 = CGPoint(x: w * 0.5, y: h)
        grad.color0 = CIColor(red: sw.bottom.0, green: sw.bottom.1, blue: sw.bottom.2, alpha: 1.0)
        grad.color1 = CIColor(red: sw.top.0, green: sw.top.1, blue: sw.top.2, alpha: 1.0)
        var sky = grad.outputImage?.cropped(to: rect) ?? CIImage(color: .blue).cropped(to: rect)
        if let noise = CIFilter(name: "CIRandomGenerator")?.outputImage {
            let stretched = noise.transformed(by: CGAffineTransform(scaleX: max(2.5, w / 280.0), y: max(1.2, h / 520.0))).cropped(to: rect).clampedToExtent().applyingGaussianBlur(sigma: max(8.0, min(w, h) * 0.024)).cropped(to: rect)
            let cloudAlpha: CGFloat = (settings.preset == .clearBlue) ? 0.14 : (settings.preset == .dramaticStorm ? 0.36 : 0.24)
            let cloudTint = stretched.applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: 0.3, y: 0.3, z: 0.3, w: 0), "inputGVector": CIVector(x: 0.3, y: 0.3, z: 0.3, w: 0),
                "inputBVector": CIVector(x: 0.3, y: 0.3, z: 0.3, w: 0), "inputAVector": CIVector(x: 0, y: 0, z: 0, w: cloudAlpha)
            ])
            sky = cloudTint.composited(over: sky).cropped(to: rect)
        }
        return sky
    }
}
