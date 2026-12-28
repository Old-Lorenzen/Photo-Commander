import SwiftUI
import CoreImage
import CoreImage.CIFilterBuiltins

enum ON1FilterCategory: String, CaseIterable, Identifiable {
    case essentials = "Essentials", creative = "Creative", landscape = "Landscape"
    var id: String { rawValue }
}

enum ON1ApplyTarget: String, Codable, CaseIterable, Identifiable {
    case everything = "Everything", subject = "Subject", background = "Background", sky = "Sky"
    case highlights = "Highlights", shadows = "Shadows", foreground = "Depth Foreground", farDepth = "Depth Background"
    var id: String { rawValue }
}

enum ON1FilterKind: String, Codable, CaseIterable, Identifiable {
    case blackAndWhite = "Black & White", colorEditor = "Color Editor", colorEnhancer = "Color Enhancer", colorGrading = "Color Grading", colorMixer = "Color Mixer", curves = "Curves", depthLighting = "Depth Lighting", dynamicContrast = "Dynamic Contrast", sharpening = "Sharpening", toneEnhancer = "Tone Enhancer", vignette = "Vignette"
    case blur = "Blur", borders = "Borders", cartoon = "Cartoon", colorSplash = "Color Splash", channelMixer = "Channel Mixer", colorMatch = "Color Match", colorReplace = "Color Replace", doubleExposure = "Double Exposure", filmGrain = "Film Grain", glow = "Glow", lensBlur = "Lens Blur", luts = "LUTs", motion = "Motion", splitField = "Split Field", splitTone = "Split Tone", textures = "Textures", oilPaint = "Oil Paint", popArt = "Pop Art"
    case hdrLook = "HDR Look", photoFilter = "Photo Filter", sunFlare = "Sun Flare", sunshine = "Sunshine", tiltShift = "Tilt-Shift", weather = "Weather"
    var id: String { rawValue }

    var category: ON1FilterCategory {
        switch self {
        case .blackAndWhite, .colorEditor, .colorEnhancer, .colorGrading, .colorMixer, .curves, .depthLighting, .dynamicContrast, .sharpening, .toneEnhancer, .vignette: return .essentials
        case .blur, .borders, .cartoon, .colorSplash, .channelMixer, .colorMatch, .colorReplace, .doubleExposure, .filmGrain, .glow, .lensBlur, .luts, .motion, .splitField, .splitTone, .textures, .oilPaint, .popArt: return .creative
        case .hdrLook, .photoFilter, .sunFlare, .sunshine, .tiltShift, .weather: return .landscape
        }
    }

    var sliderLabels: (p1: String, p2: String, p3: String) {
        switch self {
        case .blackAndWhite: return ("Contrast", "Red Filter", "Warm Tone")
        case .colorEditor, .colorReplace: return ("Hue Shift", "Saturation", "Luminance")
        case .colorEnhancer, .colorMatch: return ("Vibrance", "Warmth", "Depth")
        case .colorGrading, .splitTone: return ("Highlight Hue", "Shadow Hue", "Strength")
        case .colorMixer, .channelMixer: return ("Channel Mix", "Blue Shift", "Contrast")
        case .curves: return ("S-Curve", "Fade Blacks", "Highlight Lift")
        case .depthLighting: return ("Subject Light", "Background Dim", "Warmth")
        case .dynamicContrast: return ("Small Detail", "Medium Clarity", "Shadow Pop")
        case .sharpening: return ("Amount", "Radius", "Clarity")
        case .toneEnhancer: return ("Shadow Recovery", "Highlight Save", "Midtone Punch")
        case .vignette: return ("Darkness", "Size", "Feather")
        case .blur: return ("Radius", "Soft Bloom", "Contrast")
        case .borders: return ("Border Width", "Softness", "Darkness")
        case .cartoon: return ("Ink Lines", "Color Levels", "Vibrance")
        case .colorSplash: return ("Target Hue", "Hue Range", "Color Boost")
        case .oilPaint: return ("Brush Stroke", "Impasto Detail", "Richness")
        case .popArt: return ("Dot Size", "Ink Contrast", "Color Mix")
        case .tiltShift: return ("Blur Strength", "Focus Band Y", "Vibrance")
        case .doubleExposure: return ("Ghost Blend", "Zoom Offset", "Glow")
        case .filmGrain: return ("Grain Amount", "Grain Size", "Contrast")
        case .glow: return ("Glow Amount", "Halo Radius", "Warmth")
        case .lensBlur: return ("Bokeh Radius", "Focus Zone", "Highlight Pop")
        case .luts: return ("Stock Look", "Saturation", "Contrast")
        case .motion: return ("Streak Distance", "Angle", "Fade")
        case .splitField: return ("Blur Strength", "Split Position", "Feather")
        case .textures: return ("Texture Grain", "Paper Warmth", "Vignette")
        case .hdrLook: return ("HDR Compression", "Local Detail", "Vibrance")
        case .photoFilter: return ("Filter Density", "Warm / Cool", "Luminance")
        case .sunFlare: return ("Flare Brightness", "Sun X", "Warm Glow")
        case .sunshine: return ("Sunshine Amount", "Golden Warmth", "Glow")
        case .weather: return ("Mist / Fog", "Cool Atmosphere", "Soft Contrast")
        }
    }
}

struct ON1EffectLayer: Codable, Equatable, Identifiable {
    var id: UUID = UUID()
    var kind: ON1FilterKind
    var enabled: Bool = true
    var target: ON1ApplyTarget = .everything
    var opacity: Double = 1.0
    var param1: Double = 0.5
    var param2: Double = 0.4
    var param3: Double = 0.25
}

extension LibraryStore {
    nonisolated func resolveON1TargetMask(for image: CIImage, target: ON1ApplyTarget) -> CIImage? {
        let ext = image.extent
        switch target {
        case .everything: return nil
        case .subject: return generateNeuralMask(for: image, type: .subject, inverted: false, feather: 0.2)
        case .background: return generateNeuralMask(for: image, type: .background, inverted: true, feather: 0.2)
        case .sky: return generateNeuralMask(for: image, type: .sky, inverted: false, feather: 0.3)
        case .highlights, .shadows:
            let lum = image.applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: 0.2126, y: 0.7152, z: 0.0722, w: 0),
                "inputGVector": CIVector(x: 0.2126, y: 0.7152, z: 0.0722, w: 0),
                "inputBVector": CIVector(x: 0.2126, y: 0.7152, z: 0.0722, w: 0),
                "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1)
            ])
            let curve = CIFilter.toneCurve(); curve.inputImage = lum
            if target == .highlights {
                curve.point0 = CGPoint(x: 0.0, y: 0.0); curve.point1 = CGPoint(x: 0.42, y: 0.0)
                curve.point2 = CGPoint(x: 0.62, y: 0.45); curve.point3 = CGPoint(x: 0.80, y: 0.90); curve.point4 = CGPoint(x: 1.0, y: 1.0)
            } else {
                curve.point0 = CGPoint(x: 0.0, y: 1.0); curve.point1 = CGPoint(x: 0.22, y: 0.88)
                curve.point2 = CGPoint(x: 0.42, y: 0.35); curve.point3 = CGPoint(x: 0.62, y: 0.0); curve.point4 = CGPoint(x: 1.0, y: 0.0)
            }
            return curve.outputImage?.cropped(to: ext)
        case .foreground:
            if let disp = portraitDisparityCI, disp.extent.width > 1, disp.extent.height > 1 {
                return disp.transformed(by: CGAffineTransform(scaleX: ext.width / disp.extent.width, y: ext.height / disp.extent.height)).cropped(to: ext)
            }
            return generateNeuralMask(for: image, type: .subject, inverted: false, feather: 0.35)
        case .farDepth:
            if let disp = portraitDisparityCI, disp.extent.width > 1, disp.extent.height > 1 {
                let scaled = disp.transformed(by: CGAffineTransform(scaleX: ext.width / disp.extent.width, y: ext.height / disp.extent.height)).cropped(to: ext)
                let inv = CIFilter.colorInvert(); inv.inputImage = scaled
                return inv.outputImage?.cropped(to: ext)
            }
            return generateNeuralMask(for: image, type: .background, inverted: true, feather: 0.35)
        }
    }

    nonisolated func applyON1EffectLayers(to input: CIImage, recipe: EditRecipe) -> CIImage {
        let activeLayers = recipe.effectLayers.filter { $0.enabled && $0.opacity > 0.005 }
        guard !activeLayers.isEmpty else { return input }
        var current = input
        for layer in activeLayers {
            current = applySingleON1Effect(to: current, layer: layer)
        }
        return current
    }
}

extension LibraryStore {
    nonisolated func applySingleON1Effect(to input: CIImage, layer: ON1EffectLayer) -> CIImage {
        let ext = input.extent
        guard ext.width > 2, ext.height > 2 else { return input }
        let p1 = layer.param1, p2 = layer.param2, p3 = layer.param3
        var fx = input

        switch layer.kind {
        case .blackAndWhite:
            let rW = CGFloat(0.28 + p2 * 0.42), gW = CGFloat(0.58 - p2 * 0.22), bW = CGFloat(max(0.05, 1.0 - rW - gW))
            fx = fx.applyingFilter("CIColorMatrix", parameters: ["inputRVector": CIVector(x: rW, y: gW, z: bW, w: 0), "inputGVector": CIVector(x: rW, y: gW, z: bW, w: 0), "inputBVector": CIVector(x: rW, y: gW, z: bW, w: 0)])
                .applyingFilter("CIColorControls", parameters: ["inputContrast": 1.0 + p1 * 0.55, "inputSaturation": 1.0])
            if p3 > 0.01 { fx = fx.applyingFilter("CITemperatureAndTint", parameters: ["inputNeutral": CIVector(x: 6500, y: 0), "inputTargetNeutral": CIVector(x: CGFloat(6500 - p3 * 1800), y: 0)]) }
        case .colorEditor, .colorReplace:
            let ang = (layer.kind == .colorReplace ? (p1 - 0.5) * 2.0 : p1) * .pi
            if abs(ang) > 0.005 { fx = fx.applyingFilter("CIHueAdjust", parameters: ["inputAngle": ang]) }
            fx = fx.applyingFilter("CIColorControls", parameters: ["inputSaturation": max(0.0, 1.0 + p2 * 0.85), "inputBrightness": p3 * 0.12])
        case .colorEnhancer, .colorMatch:
            fx = fx.applyingFilter("CIVibrance", parameters: ["inputAmount": p1 * 1.4])
                .applyingFilter("CITemperatureAndTint", parameters: ["inputNeutral": CIVector(x: 6500, y: 0), "inputTargetNeutral": CIVector(x: CGFloat(6500 - p2 * 1600), y: 0)])
                .applyingFilter("CIColorControls", parameters: ["inputContrast": 1.0 + p3 * 0.25, "inputSaturation": 1.0 + p3 * 0.25])
        case .colorGrading, .splitTone:
            let tint = fx.applyingFilter("CIColorMonochrome", parameters: ["inputColor": CIColor(red: CGFloat(0.6 + p1 * 0.35), green: 0.52, blue: CGFloat(0.45 + p2 * 0.45)), "inputIntensity": min(0.65, p3 * 0.55)])
            let soft = CIFilter.softLightBlendMode(); soft.inputImage = tint; soft.backgroundImage = fx
            if let o = soft.outputImage?.cropped(to: ext) { fx = o }
        case .colorMixer, .channelMixer:
            let mix = CGFloat(p1 * 0.45)
            fx = fx.applyingFilter("CIColorMatrix", parameters: ["inputRVector": CIVector(x: 1.0 - mix, y: mix, z: 0, w: 0), "inputGVector": CIVector(x: mix * 0.5, y: 1.0 - mix * 0.5, z: CGFloat(p2 * 0.35), w: 0), "inputBVector": CIVector(x: 0, y: CGFloat(p2 * 0.35), z: 1.0 - CGFloat(p2 * 0.35), w: 0)])
                .applyingFilter("CIColorControls", parameters: ["inputContrast": 1.0 + p3 * 0.35])
        case .curves:
            let tc = CIFilter.toneCurve(); tc.inputImage = fx
            tc.point0 = CGPoint(x: 0.0, y: max(0.0, min(0.16, p2 * 0.14)))
            tc.point1 = CGPoint(x: 0.25, y: max(0.06, 0.25 - p1 * 0.10 + p2 * 0.06))
            tc.point2 = CGPoint(x: 0.50, y: 0.50 + p3 * 0.05)
            tc.point3 = CGPoint(x: 0.75, y: min(0.95, 0.75 + p1 * 0.11 + p3 * 0.06))
            tc.point4 = CGPoint(x: 1.0, y: 1.0)
            if let o = tc.outputImage { fx = o }
        case .depthLighting:
            let lit = fx.applyingFilter("CIExposureAdjust", parameters: ["inputEV": p1 * 0.85])
                .applyingFilter("CITemperatureAndTint", parameters: ["inputNeutral": CIVector(x: 6500, y: 0), "inputTargetNeutral": CIVector(x: CGFloat(6500 - p3 * 1200), y: 0)])
            let dim = fx.applyingFilter("CIExposureAdjust", parameters: ["inputEV": -p2 * 0.85])
            if let m = resolveON1TargetMask(for: fx, target: .foreground) {
                let bl = CIFilter.blendWithMask(); bl.inputImage = lit; bl.backgroundImage = dim; bl.maskImage = m
                if let o = bl.outputImage?.cropped(to: ext) { fx = o }
            } else { fx = lit }
        case .dynamicContrast:
            fx = fx.applyingFilter("CIUnsharpMask", parameters: ["inputRadius": 4.0, "inputIntensity": p1 * 1.1])
                .applyingFilter("CIUnsharpMask", parameters: ["inputRadius": 22.0, "inputIntensity": p2 * 0.85])
                .applyingFilter("CIHighlightShadowAdjust", parameters: ["inputShadowAmount": p3 * 0.45, "inputHighlightAmount": max(0.4, 1.0 - p3 * 0.35)])
        case .sharpening:
            fx = fx.applyingFilter("CIUnsharpMask", parameters: ["inputRadius": 1.2 + p2 * 4.5, "inputIntensity": p1 * 1.8])
                .applyingFilter("CISharpenLuminance", parameters: ["inputSharpness": p3 * 1.1])
        case .toneEnhancer:
            fx = fx.applyingFilter("CIHighlightShadowAdjust", parameters: ["inputShadowAmount": min(0.95, p1 * 0.85), "inputHighlightAmount": max(0.08, 1.0 - p2 * 0.80)])
                .applyingFilter("CIColorControls", parameters: ["inputContrast": 1.0 + p3 * 0.35])
        case .vignette:
            fx = fx.applyingFilter("CIVignette", parameters: ["inputIntensity": p1 * 2.4, "inputRadius": 0.6 + p2 * 1.8]).cropped(to: ext)
        case .blur:
            fx = fx.clampedToExtent().applyingGaussianBlur(sigma: 1.0 + p1 * 28.0).cropped(to: ext)
        case .borders:
            let inset = ext.insetBy(dx: ext.width * CGFloat(0.015 + p1 * 0.075), dy: ext.height * CGFloat(0.015 + p1 * 0.075))
            var mask = CIImage(color: CIColor(red: 1, green: 1, blue: 1, alpha: 1)).cropped(to: inset)
                .composited(over: CIImage(color: CIColor(red: 0, green: 0, blue: 0, alpha: 1)).cropped(to: ext))
            if p2 > 0.02 { mask = mask.clampedToExtent().applyingGaussianBlur(sigma: Double(max(1.0, p2 * min(ext.width, ext.height) * 0.035))).cropped(to: ext) }
            let dark = CIImage(color: CIColor(red: 0.04, green: 0.04, blue: 0.04, alpha: 1)).cropped(to: ext)
            let bl = CIFilter.blendWithMask(); bl.inputImage = fx; bl.backgroundImage = dark; bl.maskImage = mask
            if let o = bl.outputImage?.cropped(to: ext) { fx = o }
        case .cartoon:
            let norm = fx.transformed(by: CGAffineTransform(translationX: -ext.origin.x, y: -ext.origin.y))
            let rect = CGRect(origin: .zero, size: ext.size).integral
            let srgb = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
            if let cg = ciContext.createCGImage(norm.cropped(to: rect), from: rect, format: .RGBA8, colorSpace: srgb),
               let outCG = StylizeBridge.applyStylize(to: cg, mode: 1, param1: p1, param2: p2, param3: p3) {
                fx = CIImage(cgImage: outCG).transformed(by: CGAffineTransform(translationX: ext.origin.x, y: ext.origin.y)).cropped(to: ext)
            }
        case .colorSplash:
            let mono = fx.applyingFilter("CIColorControls", parameters: ["inputSaturation": 0.0, "inputContrast": 1.08])
            let vivid = fx.applyingFilter("CIVibrance", parameters: ["inputAmount": p3 * 1.5])
            let shifted = fx.applyingFilter("CIHueAdjust", parameters: ["inputAngle": -p1 * 2.0 * .pi])
            let mask = shifted.applyingFilter("CIColorMatrix", parameters: ["inputRVector": CIVector(x: 1.6, y: -0.9, z: -0.9, w: 0), "inputGVector": CIVector(x: 1.6, y: -0.9, z: -0.9, w: 0), "inputBVector": CIVector(x: 1.6, y: -0.9, z: -0.9, w: 0), "inputBiasVector": CIVector(x: CGFloat(p2 * 0.45), y: CGFloat(p2 * 0.45), z: CGFloat(p2 * 0.45), w: 0)]).applyingFilter("CIColorClamp", parameters: ["inputMinComponents": CIVector(x: 0, y: 0, z: 0, w: 0), "inputMaxComponents": CIVector(x: 1, y: 1, z: 1, w: 1)]).cropped(to: ext)
            let bl = CIFilter.blendWithMask(); bl.inputImage = vivid; bl.backgroundImage = mono; bl.maskImage = mask
            if let o = bl.outputImage?.cropped(to: ext) { fx = o }
        case .oilPaint:
            let norm = fx.transformed(by: CGAffineTransform(translationX: -ext.origin.x, y: -ext.origin.y))
            let rect = CGRect(origin: .zero, size: ext.size).integral
            let srgb = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
            if let cg = ciContext.createCGImage(norm.cropped(to: rect), from: rect, format: .RGBA8, colorSpace: srgb),
               let outCG = StylizeBridge.applyStylize(to: cg, mode: 0, param1: p1, param2: p2, param3: p3) {
                fx = CIImage(cgImage: outCG).transformed(by: CGAffineTransform(translationX: ext.origin.x, y: ext.origin.y)).cropped(to: ext)
            }
        case .popArt:
            let post = fx.applyingFilter("CIPosterize", parameters: ["inputLevels": 5.0]).applyingFilter("CIVibrance", parameters: ["inputAmount": 1.2])
            if let ht = CIFilter(name: "CICMYKHalftone") {
                ht.setValue(post, forKey: kCIInputImageKey); ht.setValue(Float(3.0 + p1 * 14.0), forKey: kCIInputWidthKey); ht.setValue(Float(0.4 + p2 * 0.55), forKey: kCIInputSharpnessKey)
                if let dots = ht.outputImage?.cropped(to: ext) { fx = post.applyingFilter("CIDissolveTransition", parameters: ["inputTargetImage": dots, "inputTime": max(0.25, 1.0 - p3 * 0.7)]).cropped(to: ext) }
            }
        case .tiltShift:
            let yMid = ext.minY + ext.height * CGFloat(0.15 + p2 * 0.70), band = ext.height * 0.14
            let topG = CIFilter.linearGradient(); topG.point0 = CGPoint(x: ext.midX, y: min(ext.maxY, yMid + band * 2.2)); topG.point1 = CGPoint(x: ext.midX, y: min(ext.maxY, yMid + band * 0.5)); topG.color0 = CIColor(red: 1, green: 1, blue: 1, alpha: 1); topG.color1 = CIColor(red: 0, green: 0, blue: 0, alpha: 1)
            let botG = CIFilter.linearGradient(); botG.point0 = CGPoint(x: ext.midX, y: max(ext.minY, yMid - band * 2.2)); botG.point1 = CGPoint(x: ext.midX, y: max(ext.minY, yMid - band * 0.5)); botG.color0 = CIColor(red: 1, green: 1, blue: 1, alpha: 1); botG.color1 = CIColor(red: 0, green: 0, blue: 0, alpha: 1)
            if let t = topG.outputImage, let b = botG.outputImage, let mx = CIFilter(name: "CIMaximumCompositing") {
                mx.setValue(t, forKey: kCIInputImageKey); mx.setValue(b, forKey: kCIInputBackgroundImageKey)
                if let m = mx.outputImage?.cropped(to: ext), let mb = CIFilter(name: "CIMaskedVariableBlur") {
                    mb.setValue(fx.clampedToExtent(), forKey: kCIInputImageKey); mb.setValue(m, forKey: "inputMask"); mb.setValue(Float(4.0 + p1 * 28.0), forKey: kCIInputRadiusKey)
                    if let o = mb.outputImage?.cropped(to: ext) { fx = o.applyingFilter("CIVibrance", parameters: ["inputAmount": p3 * 1.1]) }
                }
            }
        case .doubleExposure:
            let sc = CGFloat(1.03 + p2 * 0.14)
            let ghost = fx.transformed(by: CGAffineTransform(translationX: -ext.midX, y: -ext.midY).scaledBy(x: sc, y: sc).translatedBy(x: ext.midX + ext.width * 0.02, y: ext.midY + ext.height * 0.015))
                .clampedToExtent().applyingGaussianBlur(sigma: 2.0 + p3 * 14.0).cropped(to: ext)
            let scr = CIFilter.screenBlendMode(); scr.inputImage = ghost; scr.backgroundImage = fx
            if let o = scr.outputImage?.cropped(to: ext) {
                fx = fx.applyingFilter("CIDissolveTransition", parameters: ["inputTargetImage": o, "inputTime": min(0.85, p1 * 0.75)]).cropped(to: ext)
            }
        case .filmGrain, .textures:
            if let noise = CIFilter.randomGenerator().outputImage {
                let sc = CGFloat(layer.kind == .textures ? 1.6 : (0.6 + p2 * 1.8))
                let grain = noise.transformed(by: CGAffineTransform(scaleX: sc, y: sc)).cropped(to: ext)
                    .applyingFilter("CIColorControls", parameters: ["inputSaturation": 0.0, "inputContrast": 1.35])
                    .applyingFilter("CIColorMatrix", parameters: ["inputAVector": CIVector(x: 0, y: 0, z: 0, w: CGFloat(p1 * 0.30))])
                let ov = CIFilter.softLightBlendMode(); ov.inputImage = grain; ov.backgroundImage = fx
                if let o = ov.outputImage?.cropped(to: ext) { fx = o }
            }
        case .glow:
            let blurred = fx.clampedToExtent().applyingGaussianBlur(sigma: 8.0 + p2 * 36.0).cropped(to: ext)
                .applyingFilter("CIColorControls", parameters: ["inputSaturation": 1.0 + p3 * 0.45, "inputContrast": 1.15])
                .applyingFilter("CITemperatureAndTint", parameters: ["inputNeutral": CIVector(x: 6500, y: 0), "inputTargetNeutral": CIVector(x: CGFloat(6500 - p3 * 1600), y: 0)])
            let soft = CIFilter.softLightBlendMode(); soft.inputImage = blurred; soft.backgroundImage = fx
            let scr = CIFilter.screenBlendMode(); scr.inputImage = blurred; scr.backgroundImage = soft.outputImage ?? fx
            if let g = scr.outputImage?.cropped(to: ext) {
                fx = fx.applyingFilter("CIDissolveTransition", parameters: ["inputTargetImage": g, "inputTime": min(0.85, p1 * 0.75)]).cropped(to: ext)
            }
        case .lensBlur:
            let rg = CIFilter.radialGradient(); rg.center = CGPoint(x: ext.midX, y: ext.midY)
            let bR = min(ext.width, ext.height); rg.radius0 = Float(bR * CGFloat(0.12 + p2 * 0.25)); rg.radius1 = Float(bR * CGFloat(0.45 + p2 * 0.35))
            rg.color0 = CIColor(red: 0, green: 0, blue: 0, alpha: 1); rg.color1 = CIColor(red: 1, green: 1, blue: 1, alpha: 1)
            if let rm = rg.outputImage?.cropped(to: ext), let mb = CIFilter(name: "CIMaskedVariableBlur") {
                mb.setValue(fx.clampedToExtent(), forKey: kCIInputImageKey); mb.setValue(rm, forKey: "inputMask"); mb.setValue(Float(2.0 + p1 * 26.0), forKey: kCIInputRadiusKey)
                if let o = mb.outputImage?.cropped(to: ext) { fx = o }
            }
        case .luts:
            let shift = (0.5 - p1) * 2400.0
            fx = fx.applyingFilter("CITemperatureAndTint", parameters: ["inputNeutral": CIVector(x: 6500, y: 0), "inputTargetNeutral": CIVector(x: CGFloat(6500 + shift), y: 0)])
                .applyingFilter("CIColorControls", parameters: ["inputSaturation": 0.75 + p2 * 0.85, "inputContrast": 0.90 + p3 * 0.45])
        case .motion:
            let mb = CIFilter.motionBlur(); mb.inputImage = fx.clampedToExtent(); mb.radius = Float(2.0 + p1 * 34.0); mb.angle = Float(p2 * .pi)
            if let o = mb.outputImage?.cropped(to: ext) {
                fx = fx.applyingFilter("CIDissolveTransition", parameters: ["inputTargetImage": o, "inputTime": max(0.25, 1.0 - p3 * 0.6)]).cropped(to: ext)
            }
        case .splitField:
            let lg = CIFilter.linearGradient(); lg.point0 = CGPoint(x: ext.midX, y: ext.maxY); lg.point1 = CGPoint(x: ext.midX, y: ext.minY + ext.height * CGFloat(0.25 + p2 * 0.5))
            lg.color0 = CIColor(red: 1, green: 1, blue: 1, alpha: 1); lg.color1 = CIColor(red: 0, green: 0, blue: 0, alpha: 1)
            if let sm = lg.outputImage?.cropped(to: ext), let mb = CIFilter(name: "CIMaskedVariableBlur") {
                mb.setValue(fx.clampedToExtent(), forKey: kCIInputImageKey); mb.setValue(sm, forKey: "inputMask"); mb.setValue(Float(2.0 + p1 * 24.0), forKey: kCIInputRadiusKey)
                if let o = mb.outputImage?.cropped(to: ext) { fx = o }
            }
        case .hdrLook:
            fx = fx.applyingFilter("CIHighlightShadowAdjust", parameters: ["inputShadowAmount": min(0.95, p1 * 0.85), "inputHighlightAmount": max(0.08, 1.0 - p1 * 0.78)])
                .applyingFilter("CIUnsharpMask", parameters: ["inputRadius": 18.0, "inputIntensity": p2 * 1.35])
                .applyingFilter("CIVibrance", parameters: ["inputAmount": p3 * 0.95])
        case .photoFilter:
            let kOff = (p2 - 0.5) * 4800.0
            fx = fx.applyingFilter("CITemperatureAndTint", parameters: ["inputNeutral": CIVector(x: 6500, y: 0), "inputTargetNeutral": CIVector(x: CGFloat(6500 - kOff * p1), y: 0)])
                .applyingFilter("CIExposureAdjust", parameters: ["inputEV": (p3 - 0.25) * 0.45])
        case .sunFlare:
            let rg = CIFilter.radialGradient(); rg.center = CGPoint(x: ext.minX + ext.width * CGFloat(0.15 + p2 * 0.70), y: ext.minY + ext.height * 0.84)
            rg.radius0 = 4.0; rg.radius1 = Float(max(ext.width, ext.height) * CGFloat(0.45 + p1 * 0.45))
            rg.color0 = CIColor(red: 1.0, green: CGFloat(0.86 + p3 * 0.10), blue: CGFloat(0.62 - p3 * 0.25), alpha: CGFloat(min(0.95, p1 * 0.85)))
            rg.color1 = CIColor(red: 1.0, green: 0.65, blue: 0.25, alpha: 0.0)
            if let fl = rg.outputImage?.cropped(to: ext) {
                let scr = CIFilter.screenBlendMode(); scr.inputImage = fl; scr.backgroundImage = fx
                if let o = scr.outputImage?.cropped(to: ext) { fx = o }
            }
        case .sunshine:
            let warm = fx.applyingFilter("CITemperatureAndTint", parameters: ["inputNeutral": CIVector(x: 6500, y: 0), "inputTargetNeutral": CIVector(x: CGFloat(6500 - p2 * 2200), y: 0)])
            let glow = warm.clampedToExtent().applyingGaussianBlur(sigma: 12.0 + p3 * 22.0).cropped(to: ext)
            let scr = CIFilter.screenBlendMode(); scr.inputImage = glow; scr.backgroundImage = warm
            if let rad = scr.outputImage?.cropped(to: ext) {
                fx = fx.applyingFilter("CIDissolveTransition", parameters: ["inputTargetImage": rad, "inputTime": min(0.85, p1 * 0.65)]).cropped(to: ext)
                    .applyingFilter("CIVibrance", parameters: ["inputAmount": p1 * 0.65])
            }
        case .weather:
            let mist = CIImage(color: CIColor(red: CGFloat(0.82 - p2 * 0.12), green: CGFloat(0.85 - p2 * 0.04), blue: CGFloat(0.88 + p2 * 0.08), alpha: CGFloat(min(0.65, p1 * 0.52)))).cropped(to: ext)
            fx = mist.composited(over: fx).cropped(to: ext)
                .applyingFilter("CIColorControls", parameters: ["inputContrast": max(0.65, 1.0 - p1 * 0.24 + p3 * 0.18), "inputSaturation": max(0.4, 1.0 - p2 * 0.28)])
        }

        var result = fx.cropped(to: ext)
        if let mask = resolveON1TargetMask(for: input, target: layer.target) {
            let bl = CIFilter.blendWithMask(); bl.inputImage = result; bl.backgroundImage = input; bl.maskImage = mask
            if let mOut = bl.outputImage?.cropped(to: ext) { result = mOut }
        }
        if layer.opacity < 0.995 {
            result = input.applyingFilter("CIDissolveTransition", parameters: ["inputTargetImage": result, "inputTime": max(0.0, min(1.0, layer.opacity))]).cropped(to: ext)
        }
        return result
    }
}

struct ON1EffectsBrowserPopover: View {
    @ObservedObject var store: LibraryStore
    @Binding var isPresented: Bool
    @State private var selectedTarget: ON1ApplyTarget = .everything
    @State private var selectedKind: ON1FilterKind = .blackAndWhite
    @State private var searchQuery: String = ""
    @State private var splitPos: CGFloat = 0.5
    @State private var previewBA: (before: NSImage?, after: NSImage?) = (nil, nil); @State private var previewGen = 0

    private func filteredKinds(for cat: ON1FilterCategory) -> [ON1FilterKind] {
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return ON1FilterKind.allCases.filter { $0.category == cat && (q.isEmpty || $0.rawValue.lowercased().contains(q)) }
    }

    private func refreshSamplePreview() {
        guard let base = store.proxyCIImage else { return }
        previewGen &+= 1; let gen = previewGen, kind = selectedKind, target = selectedTarget
        let srgb = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        DispatchQueue.global(qos: .userInitiated).async {
            let maxDim = max(base.extent.width, base.extent.height)
            let sc = min(1.0, 460.0 / max(1.0, maxDim))
            let small = sc < 0.99 ? base.transformed(by: CGAffineTransform(scaleX: sc, y: sc)) : base
            let norm = small.transformed(by: CGAffineTransform(translationX: -small.extent.origin.x, y: -small.extent.origin.y))
            let rect = CGRect(x: 0, y: 0, width: max(8, norm.extent.width.rounded()), height: max(8, norm.extent.height.rounded())).integral
            let afterCI = store.applySingleON1Effect(to: norm.cropped(to: rect), layer: ON1EffectLayer(kind: kind, target: target))
            let bCG = store.ciContext.createCGImage(norm.cropped(to: rect), from: rect, format: .RGBA8, colorSpace: srgb)
            let aCG = store.ciContext.createCGImage(afterCI, from: rect, format: .RGBA8, colorSpace: srgb)
            DispatchQueue.main.async { guard gen == previewGen else { return }
                previewBA = (bCG.map { NSImage(cgImage: $0, size: NSSize(width: $0.width, height: $0.height)) }, aCG.map { NSImage(cgImage: $0, size: NSSize(width: $0.width, height: $0.height)) })
            }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Image(systemName: "sparkles.rectangle.stack.fill").foregroundColor(.orange)
                Text("Effects & Filters").font(.system(size: 13, weight: .bold))
                Spacer()
                Button("Add \(selectedKind.rawValue)") {
                    store.recipe.effectLayers.append(ON1EffectLayer(kind: selectedKind, target: selectedTarget))
                    store.renderPreview(); isPresented = false
                }.buttonStyle(.borderedProminent).tint(.orange).controlSize(.small)
                Button(action: { isPresented = false }) { Image(systemName: "xmark.circle.fill").foregroundColor(.secondary) }.buttonStyle(.plain)
            }.padding(.horizontal, 14).padding(.vertical, 9).background(Color(white: 0.14))
            Divider().opacity(0.35)
            HStack(alignment: .top, spacing: 0) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Apply To:").font(.system(size: 11, weight: .bold)).padding(.bottom, 4)
                    ForEach(ON1ApplyTarget.allCases) { t in
                        Button(action: { selectedTarget = t; refreshSamplePreview() }) {
                            HStack(spacing: 6) {
                                Image(systemName: selectedTarget == t ? "checkmark.square.fill" : "square").foregroundColor(selectedTarget == t ? .orange : .secondary)
                                Text(t.rawValue).font(.system(size: 11)).lineLimit(1); Spacer()
                            }.padding(.vertical, 2.5).contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    }
                    Spacer()
                }.padding(12).frame(width: 150).background(Color(white: 0.125))
                Divider().opacity(0.3)
                VStack(spacing: 0) {
                    HStack(alignment: .top, spacing: 8) {
                        ForEach(ON1FilterCategory.allCases) { cat in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(cat.rawValue).font(.system(size: 11, weight: .bold)).padding(.bottom, 4)
                                ScrollView(.vertical, showsIndicators: false) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        ForEach(filteredKinds(for: cat)) { k in
                                            Button(action: { selectedKind = k; refreshSamplePreview() }) {
                                                Text(k.rawValue).font(.system(size: 11, weight: selectedKind == k ? .semibold : .regular))
                                                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 6).padding(.vertical, 3)
                                                    .background(selectedKind == k ? Color.white.opacity(0.16) : Color.clear, in: RoundedRectangle(cornerRadius: 4))
                                            }.buttonStyle(.plain)
                                        }
                                    }
                                }
                            }.frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }.padding(10)
                    HStack(spacing: 6) {
                        Image(systemName: "magnifyingglass").font(.system(size: 11)).foregroundColor(.secondary)
                        TextField("Search filters...", text: $searchQuery).textFieldStyle(.plain).font(.system(size: 11))
                    }.padding(.horizontal, 10).padding(.vertical, 6).background(Color(white: 0.11), in: RoundedRectangle(cornerRadius: 6)).padding(10)
                }.frame(width: 400)
                Divider().opacity(0.3)
                VStack(alignment: .leading, spacing: 8) {
                    HStack { Text("Before").font(.caption2.bold()).foregroundColor(.secondary); Spacer(); Text("After").font(.caption2.bold()).foregroundColor(.orange) }
                    GeometryReader { geo in
                        let w = max(1, geo.size.width), h = max(1, geo.size.height)
                        ZStack {
                            Color.black
                            if let a = previewBA.after { Image(nsImage: a).resizable().scaledToFill().frame(width: w, height: h).clipped() }
                            if let b = previewBA.before { Image(nsImage: b).resizable().scaledToFill().frame(width: w, height: h).clipped().mask(HStack(spacing: 0) { Rectangle().frame(width: w * splitPos); Spacer(minLength: 0) }) }
                            Rectangle().fill(Color.white.opacity(0.85)).frame(width: 1.5, height: h).position(x: w * splitPos, y: h * 0.5)
                        }.clipShape(RoundedRectangle(cornerRadius: 6)).contentShape(Rectangle())
                        .gesture(DragGesture(minimumDistance: 0).onChanged { splitPos = max(0.05, min(0.95, $0.location.x / w)) })
                    }.frame(height: 155)
                    Text("\(selectedKind.category.rawValue)  \(selectedKind.rawValue)").font(.system(size: 11, weight: .semibold))
                    Text("Target: \(selectedTarget.rawValue)").font(.system(size: 10)).foregroundColor(.secondary)
                    Spacer()
                    Button(action: {
                        store.recipe.effectLayers.append(ON1EffectLayer(kind: selectedKind, target: selectedTarget))
                        store.renderPreview(); isPresented = false
                    }) { Label("Apply to Stack", systemImage: "plus.circle.fill").frame(maxWidth: .infinity) }
                    .buttonStyle(.borderedProminent).tint(.orange).controlSize(.small)
                }.padding(12).frame(width: 220).background(Color(white: 0.13))
            }
        }.frame(width: 770, height: 390).background(Color(white: 0.15)).onAppear { refreshSamplePreview() }
    }
}

struct ON1EffectsStackSection: View {
    @ObservedObject var store: LibraryStore
    @State private var showBrowser: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "sparkles.rectangle.stack.fill").font(.system(size: 11)).foregroundColor(.orange)
                Text("EFFECTS STACK (\(store.recipe.effectLayers.count))").font(.system(size: 10, weight: .bold)).foregroundColor(.white.opacity(0.85))
                Spacer()
                Button(action: { showBrowser = true }) { Label("Add Filter", systemImage: "plus").font(.system(size: 10, weight: .bold)) }
                    .buttonStyle(.borderedProminent).tint(.orange).controlSize(.mini)
                    .popover(isPresented: $showBrowser, arrowEdge: .leading) { ON1EffectsBrowserPopover(store: store, isPresented: $showBrowser) }
            }.padding(.horizontal, 8).padding(.vertical, 6).background(Color(white: 0.18), in: RoundedRectangle(cornerRadius: 6))

            ForEach($store.recipe.effectLayers) { $layer in let idx = store.recipe.effectLayers.firstIndex(where: { $0.id == layer.id })
                let labels = layer.kind.sliderLabels
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 6) {
                        Toggle("", isOn: $layer.enabled).toggleStyle(.switch).labelsHidden().controlSize(.mini).tint(.orange)
                            .onChange(of: layer.enabled) { _, _ in store.renderPreview() }
                        Text(layer.kind.rawValue).font(.system(size: 11, weight: .semibold)).foregroundColor(layer.enabled ? .white : .secondary).lineLimit(1)
                        Spacer()
                        Picker("", selection: $layer.target) {
                            ForEach(ON1ApplyTarget.allCases) { t in Text(t.rawValue).tag(t) }
                        }.labelsHidden().pickerStyle(.menu).controlSize(.mini).onChange(of: layer.target) { _, _ in store.renderPreview() }
                        Button(action: { guard let idx, idx > 0 else { return }; store.recipe.effectLayers.swapAt(idx, idx - 1); store.renderPreview() }) { Image(systemName: "chevron.up").font(.system(size: 9)) }.buttonStyle(.plain).disabled((idx ?? 0) == 0)
                        Button(action: { guard let idx, idx + 1 < store.recipe.effectLayers.count else { return }; store.recipe.effectLayers.swapAt(idx, idx + 1); store.renderPreview() }) { Image(systemName: "chevron.down").font(.system(size: 9)) }.buttonStyle(.plain).disabled((idx ?? 0) + 1 >= store.recipe.effectLayers.count)
                        Button(action: { let tid = layer.id; store.recipe.effectLayers.removeAll { $0.id == tid }; store.renderPreview() }) { Image(systemName: "trash").font(.system(size: 9.5)).foregroundColor(.red.opacity(0.85)) }.buttonStyle(.plain)
                    }
                    if layer.enabled {
                        ApplePhotosGraySlider(title: "Opacity", value: $layer.opacity, range: 0...1, defaultValue: 1.0, onInteractive: { store.renderPreview(isInteractive: true) }) { store.renderPreview() }
                        ApplePhotosGraySlider(title: labels.p1, value: $layer.param1, range: 0...1, defaultValue: 0.5, onInteractive: { store.renderPreview(isInteractive: true) }) { store.renderPreview() }
                        ApplePhotosGraySlider(title: labels.p2, value: $layer.param2, range: 0...1, defaultValue: 0.4, onInteractive: { store.renderPreview(isInteractive: true) }) { store.renderPreview() }
                        ApplePhotosGraySlider(title: labels.p3, value: $layer.param3, range: 0...1, defaultValue: 0.25, onInteractive: { store.renderPreview(isInteractive: true) }) { store.renderPreview() }
                    }
                }.padding(8).background(Color(white: 0.175), in: RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(layer.enabled ? Color.orange.opacity(0.28) : Color.white.opacity(0.06), lineWidth: 1))
            }
        }
    }
}
