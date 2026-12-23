import SwiftUI
import CoreImage
import CoreImage.CIFilterBuiltins

extension LibraryStore {
    nonisolated func applyTextureAndHSL(to input: CIImage, recipe: EditRecipe) -> CIImage {
        var out = input
        let ext = input.extent
        if abs(recipe.dehaze) > 0.005 {
            let d = recipe.dehaze
            out = out.applyingFilter("CIColorControls", parameters: [
                kCIInputContrastKey: 1.0 + d * 0.42,
                kCIInputBrightnessKey: -d * 0.08,
                kCIInputSaturationKey: 1.0 + max(0.0, d) * 0.28 + min(0.0, d) * 0.20
            ]).cropped(to: ext)
            if d > 0 {
                out = out.applyingFilter("CIGammaAdjust", parameters: ["inputPower": 1.0 + d * 0.22]).cropped(to: ext)
            }
        }
        if abs(recipe.texture) > 0.005 {
            let fine = out.clampedToExtent().applyingGaussianBlur(sigma: 1.6).cropped(to: ext)
            let med  = out.clampedToExtent().applyingGaussianBlur(sigma: 5.5).cropped(to: ext)
            let negMed = med.applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: -1, y: 0, z: 0, w: 0),
                "inputGVector": CIVector(x: 0, y: -1, z: 0, w: 0),
                "inputBVector": CIVector(x: 0, y: 0, z: -1, w: 0)
            ])
            if let diff = CIFilter(name: "CIAdditionCompositing") {
                diff.setValue(fine, forKey: kCIInputImageKey)
                diff.setValue(negMed, forKey: kCIInputBackgroundImageKey)
                if let det = diff.outputImage?.cropped(to: ext) {
                    let a = CGFloat(recipe.texture * 0.85)
                    let sc = det.applyingFilter("CIColorMatrix", parameters: [
                        "inputRVector": CIVector(x: a, y: 0, z: 0, w: 0),
                        "inputGVector": CIVector(x: 0, y: a, z: 0, w: 0),
                        "inputBVector": CIVector(x: 0, y: 0, z: a, w: 0)
                    ])
                    if let add = CIFilter(name: "CIAdditionCompositing") {
                        add.setValue(sc, forKey: kCIInputImageKey); add.setValue(out, forKey: kCIInputBackgroundImageKey)
                        if let res = add.outputImage?.cropped(to: ext) { out = res }
                    }
                }
            }
        }
        let hues = recipe.hslHue.count == 8 ? recipe.hslHue : Array(repeating: 0.0, count: 8)
        let sats = recipe.hslSat.count == 8 ? recipe.hslSat : Array(repeating: 0.0, count: 8)
        let lums = recipe.hslLum.count == 8 ? recipe.hslLum : Array(repeating: 0.0, count: 8)
        guard hues.contains(where: { abs($0) > 0.005 }) || sats.contains(where: { abs($0) > 0.005 }) || lums.contains(where: { abs($0) > 0.005 }) else { return out }
        let data = HSLCubeCache.shared.cubeData(hues: hues, sats: sats, lums: lums)
        if let f = CIFilter(name: "CIColorCube") {
            let srgbIn = out.applyingFilter("CILinearToSRGBToneCurve")
            f.setValue(HSLCubeCache.size, forKey: "inputCubeDimension")
            f.setValue(data, forKey: "inputCubeData")
            f.setValue(srgbIn, forKey: kCIInputImageKey)
            if let res = f.outputImage?.applyingFilter("CISRGBToneCurveToLinear").cropped(to: ext) { return res }
        }
        return out
    }
}

final class HSLCubeCache: @unchecked Sendable {
    static let shared = HSLCubeCache()
    static let size = 24
    private let cache = NSCache<NSString, NSData>()
    private init() { cache.countLimit = 8 }

    func cubeData(hues: [Double], sats: [Double], lums: [Double]) -> Data {
        let fmt: ([Double]) -> String = { $0.map { String(format: "%.4f", $0) }.joined(separator: ",") }
        let key = "\(fmt(hues))|\(fmt(sats))|\(fmt(lums))" as NSString
        if let hit = cache.object(forKey: key) { return hit as Data }
        let data = Self.buildCubeHSL(hues: hues, sats: sats, lums: lums)
        cache.setObject(data as NSData, forKey: key)
        return data
    }

    static func buildCubeHSL(hues: [Double], sats: [Double], lums: [Double]) -> Data {
        let size = HSLCubeCache.size
        var cube = [Float](repeating: 0, count: size * size * size * 4)
        let centers: [Double] = [0, 30, 60, 120, 180, 240, 280, 320]
        let widths:  [Double] = [30, 25, 35, 55, 45, 45, 35, 35]
        var idx = 0
        for b in 0..<size {
            let fb = Double(b) / Double(size - 1)
            for g in 0..<size {
                let fg = Double(g) / Double(size - 1)
                for r in 0..<size {
                    let fr = Double(r) / Double(size - 1)
                    var rr = fr, gg = fg, bb = fb
                    let maxC = max(fr, fg, fb), minC = min(fr, fg, fb), delta = maxC - minC
                    if delta > 0.0001 {
                        let l = (maxC + minC) * 0.5
                        let s = min(1.0, delta / max(1e-6, 1.0 - abs(2.0 * l - 1.0)))
                        var h: Double
                        if maxC == fr { h = 60.0 * ((fg - fb) / delta).truncatingRemainder(dividingBy: 6.0) }
                        else if maxC == fg { h = 60.0 * (((fb - fr) / delta) + 2.0) }
                        else { h = 60.0 * (((fr - fg) / delta) + 4.0) }
                        if h < 0 { h += 360.0 }

                        var dH = 0.0, dS = 0.0, dL = 0.0
                        for c in 0..<8 {
                            var dist = abs(h - centers[c]); if dist > 180.0 { dist = 360.0 - dist }
                            if dist < widths[c] {
                                let w = 0.5 * (1.0 + cos(Double.pi * dist / widths[c]))
                                dH += hues[c] * 30.0 * w; dS += sats[c] * w; dL += lums[c] * 0.35 * w
                            }
                        }
                        var nH = (h + dH).truncatingRemainder(dividingBy: 360.0); if nH < 0 { nH += 360.0 }
                        let nS = max(0.0, min(1.0, s * (1.0 + dS)))
                        let nL = max(0.0, min(1.0, l + dL * s))

                        let c = (1.0 - abs(2.0 * nL - 1.0)) * nS
                        let x = c * (1.0 - abs((nH / 60.0).truncatingRemainder(dividingBy: 2.0) - 1.0))
                        let m = nL - c * 0.5
                        let sector = min(5, Int(nH / 60.0))
                        let (r1, g1, b1): (Double, Double, Double)
                        switch sector {
                        case 0: (r1, g1, b1) = (c, x, 0)
                        case 1: (r1, g1, b1) = (x, c, 0)
                        case 2: (r1, g1, b1) = (0, c, x)
                        case 3: (r1, g1, b1) = (0, x, c)
                        case 4: (r1, g1, b1) = (x, 0, c)
                        default: (r1, g1, b1) = (c, 0, x)
                        }
                        rr = max(0, min(1, r1 + m)); gg = max(0, min(1, g1 + m)); bb = max(0, min(1, b1 + m))
                    }
                    cube[idx] = Float(rr); cube[idx + 1] = Float(gg); cube[idx + 2] = Float(bb); cube[idx + 3] = 1.0
                    idx += 4
                }
            }
        }
        return Data(bytes: cube, count: cube.count * MemoryLayout<Float>.size)
    }
}

