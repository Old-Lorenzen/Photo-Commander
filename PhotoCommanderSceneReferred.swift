import Foundation
import CoreImage
import CoreImage.CIFilterBuiltins

enum SceneReferredProcessor {
    private static let metalSource = """
#include <CoreImage/CoreImage.h>
using namespace metal;

static inline float2 cctToChromaticity(float kelvin, float tint) {
    float T = clamp(kelvin, 2000.0f, 15000.0f);
    float invT = 1000.0f / T;
    float invT2 = invT * invT;
    float invT3 = invT2 * invT;
    float x = (T <= 4000.0f)
        ? (-0.2661239f * invT3 - 0.2343589f * invT2 + 0.8776956f * invT + 0.179910f)
        : (-3.0258469f * invT3 + 2.1070379f * invT2 + 0.2226347f * invT + 0.240390f);
    float x2 = x * x;
    float x3 = x2 * x;
    float y = (T <= 2222.0f)
        ? (-1.1063814f * x3 - 1.34811020f * x2 + 2.18555832f * x - 0.20219683f)
        : ((T <= 4000.0f)
            ? (-0.9549476f * x3 - 1.37418593f * x2 + 2.09137015f * x - 0.16748867f)
            : (3.0817580f * x3 - 5.87338670f * x2 + 3.75112997f * x - 0.37001483f));
    float denom = -2.0f * x + 12.0f * y + 3.0f;
    float u = (4.0f * x) / max(denom, 1e-5f);
    float v = (6.0f * y) / max(denom, 1e-5f);
    v += tint * 0.00045f;
    float d2 = 6.0f * u - 16.0f * v + 12.0f;
    return float2((9.0f * u) / max(d2, 1e-5f), (4.0f * v) / max(d2, 1e-5f));
}

static inline float3 xyToXYZ(float2 xy) {
    float y = max(xy.y, 1e-4f);
    return float3(xy.x / y, 1.0f, (1.0f - xy.x - xy.y) / y);
}

static inline float3 applyCAT16WB(float3 linRGB, float warmth, float tint) {
    const float3x3 RGBtoXYZ = float3x3(
        float3(0.4124564f, 0.2126729f, 0.0193339f),
        float3(0.3575761f, 0.7151522f, 0.1191920f),
        float3(0.1804375f, 0.0721750f, 0.9503041f)
    );
    const float3x3 XYZtoRGB = float3x3(
        float3( 3.2404542f, -0.9692660f,  0.0556434f),
        float3(-1.5371385f,  1.8760108f, -0.2040259f),
        float3(-0.4985314f,  0.0415560f,  1.0572252f)
    );
    const float3x3 XYZtoCAT16 = float3x3(
        float3( 0.401288f, -0.250268f, -0.002079f),
        float3( 0.650173f,  1.204414f,  0.048952f),
        float3(-0.051461f,  0.045854f,  0.953127f)
    );
    const float3x3 CAT16toXYZ = float3x3(
        float3( 1.86206786f,  0.38752654f, -0.01584150f),
        float3(-1.01125463f,  0.62144744f, -0.03412294f),
        float3( 0.14918677f, -0.00897398f,  1.04996444f)
    );
    float2 neutralXY = cctToChromaticity(6500.0f, 0.0f);
    // recipe.warmth is the scene illuminant Kelvin (gc.white_balance.temperature + 1000):
    // adapting from it to D65 makes a gray card shot under that illuminant neutral. A lower
    // warmth (tungsten) cools the image, a higher one (shade) warms it — same direction and
    // magnitude as CITemperatureAndTint(neutral: warmth, targetNeutral: 6500) in the fast path.
    float2 srcXY = cctToChromaticity(warmth, -tint);
    float3 lmsSrc = XYZtoCAT16 * xyToXYZ(srcXY);
    float3 lmsDst = XYZtoCAT16 * xyToXYZ(neutralXY);
    float3 gain = clamp(lmsDst / max(lmsSrc, float3(1e-4f)), float3(0.35f), float3(2.8f));
    float3 xyz = RGBtoXYZ * linRGB;
    float3 lms = (XYZtoCAT16 * xyz) * gain;
    return XYZtoRGB * (CAT16toXYZ * lms);
}

static inline float3 agxHighlightRollOff(float3 lin) {
    const float3x3 agxInset = float3x3(
        float3(0.84247906f, 0.04232824f, 0.04237565f),
        float3(0.07843360f, 0.87846864f, 0.07843360f),
        float3(0.07922375f, 0.07916613f, 0.87914297f)
    );
    const float3x3 agxOutset = float3x3(
        float3( 1.19687900f, -0.05289685f, -0.05297163f),
        float3(-0.09802088f,  1.15190313f, -0.09804345f),
        float3(-0.09902974f, -0.09896118f,  1.15107367f)
    );
    float lum = max(dot(lin, float3(0.2126f, 0.7152f, 0.0722f)), 0.0f);
    if (lum <= 0.72f) return lin;
    float3 inset = max(agxInset * lin, float3(0.0f));
    float knee = 0.72f;
    float headroom = 0.28f;
    float3 over = max(inset - knee, float3(0.0f));
    float3 compressed = inset;
    compressed.r = inset.r > knee ? knee + headroom * (over.r / (over.r + headroom * 1.15f)) : inset.r;
    compressed.g = inset.g > knee ? knee + headroom * (over.g / (over.g + headroom * 1.15f)) : inset.g;
    compressed.b = inset.b > knee ? knee + headroom * (over.b / (over.b + headroom * 1.15f)) : inset.b;
    return max(agxOutset * compressed, float3(0.0f));
}

extern "C" float4 sceneReferredToneWB(
    coreimage::sample_t s,
    float warmth,
    float tint,
    float exposureEV,
    float highlightsDelta,
    float shadowsDelta,
    float blackPoint,
    float contrast
) {
    // CoreImage working color space is already linear sRGB!
    float3 lin = s.rgb;

    if (abs(warmth - 6500.0f) > 1.0f || abs(tint) > 0.05f) {
        lin = applyCAT16WB(lin, warmth, tint);
    }

    if (abs(exposureEV) > 0.001f) {
        lin *= exp2(exposureEV);
    }

    if (blackPoint > 0.0005f) {
        float bp = min(0.18f, blackPoint * 0.45f);
        lin = max(lin - bp, float3(0.0f)) / max(1.0f - bp, 0.1f);
    }

    float lum = max(dot(lin, float3(0.2126f, 0.7152f, 0.0722f)), 1e-5f);
    float ev = log2(lum / 0.1845f);

    if (abs(shadowsDelta) > 0.001f) {
        float shWeight = exp(-pow((ev + 2.6f) / 1.85f, 2.0f));
        float shGainEV = shadowsDelta * 1.65f * shWeight;
        lin *= exp2(shGainEV);
    }

    if (abs(highlightsDelta) > 0.001f) {
        float hlWeight = exp(-pow((ev - 1.65f) / 1.65f, 2.0f));
        float hlGainEV = highlightsDelta * 2.15f * hlWeight;
        lin *= exp2(hlGainEV);
    }

    if (abs(contrast - 1.0f) > 0.001f) {
        float lum2 = max(dot(lin, float3(0.2126f, 0.7152f, 0.0722f)), 1e-5f);
        float ev2 = log2(lum2 / 0.1845f);
        float targetLum = 0.1845f * exp2(ev2 * contrast);
        lin *= clamp(targetLum / lum2, 0.15f, 4.5f);
    }

    lin = agxHighlightRollOff(max(lin, float3(0.0f)));
    return float4(lin, s.a);
}

"""

    private static let kernel: CIColorKernel? = {
        let tmpDir = FileManager.default.temporaryDirectory
        let srcURL = tmpDir.appendingPathComponent("SceneReferredToneWB.ci.metal")
        let airURL = tmpDir.appendingPathComponent("SceneReferredToneWB.air")
        let libURL = tmpDir.appendingPathComponent("SceneReferredToneWB.metallib")
        do {
            try metalSource.write(to: srcURL, atomically: true, encoding: .utf8)
            let p1 = Process()
            p1.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
            p1.arguments = ["metal", "-fcikernel", "-c", srcURL.path, "-o", airURL.path]
            try p1.run(); p1.waitUntilExit()
            guard p1.terminationStatus == 0 else { return nil }
            let p2 = Process()
            p2.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
            p2.arguments = ["metallib", "-cikernel", airURL.path, "-o", libURL.path]
            try p2.run(); p2.waitUntilExit()
            guard p2.terminationStatus == 0 else { return nil }
            let data = try Data(contentsOf: libURL)
            return try CIColorKernel(functionName: "sceneReferredToneWB", fromMetalLibraryData: data)
        } catch {
            return nil
        }
    }()

    static var isEnabled: Bool {
        if UserDefaults.standard.object(forKey: "sceneReferredToneWB") == nil { return true }
        return UserDefaults.standard.bool(forKey: "sceneReferredToneWB")
    }

    static func apply(to image: CIImage, recipe: EditRecipe) -> CIImage? {
        guard isEnabled, let k = kernel else { return nil }
        let hlDelta = recipe.highlights
        let hasWork = abs(recipe.warmth - 6500.0) > 1.0
            || abs(recipe.tint) > 0.1
            || abs(recipe.exposure) > 0.002
            || abs(hlDelta) > 0.002
            || abs(recipe.shadows) > 0.002
            || recipe.blackPoint > 0.001
            || abs(recipe.contrast - 1.0) > 0.002
        guard hasWork else { return image }
        return k.apply(
            extent: image.extent,
            arguments: [
                image,
                Float(recipe.warmth),
                Float(recipe.tint),
                Float(recipe.exposure),
                Float(hlDelta),
                Float(recipe.shadows),
                Float(recipe.blackPoint),
                Float(recipe.contrast)
            ]
        )
    }

    static func recoverDetail(original: CIImage, denoised: CIImage, amount: Double) -> CIImage {
        let strength = Float(max(0.0, min(0.65, amount * 0.45)))
        guard strength > 0.01 else { return denoised }
        let blur = CIFilter.gaussianBlur()
        blur.inputImage = original.clampedToExtent()
        blur.radius = 1.2
        guard let lowFreq = blur.outputImage?.cropped(to: original.extent) else { return denoised }
        let negLow = lowFreq.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": CIVector(x: -1, y: 0, z: 0, w: 0),
            "inputGVector": CIVector(x: 0, y: -1, z: 0, w: 0),
            "inputBVector": CIVector(x: 0, y: 0, z: -1, w: 0)
        ])
        guard let hp = CIFilter(name: "CIAdditionCompositing", parameters: [
            kCIInputImageKey: original,
            kCIInputBackgroundImageKey: negLow
        ])?.outputImage else { return denoised }
        let scaled = hp.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": CIVector(x: CGFloat(strength), y: 0, z: 0, w: 0),
            "inputGVector": CIVector(x: 0, y: CGFloat(strength), z: 0, w: 0),
            "inputBVector": CIVector(x: 0, y: 0, z: CGFloat(strength), w: 0),
            "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1)
        ])
        return scaled.applyingFilter("CIAdditionCompositing", parameters: [
            kCIInputBackgroundImageKey: denoised
        ]).cropped(to: denoised.extent)
    }
}
