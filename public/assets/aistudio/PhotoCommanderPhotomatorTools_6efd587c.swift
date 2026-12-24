import SwiftUI
import CoreImage
import CoreImage.CIFilterBuiltins

extension LibraryStore {
    nonisolated func applySuperResolutionAndClipping(to input: CIImage, scale: Int, hiClip: Bool, shClip: Bool) -> CIImage {
        var out = input
        if scale > 1 {
            let s = CGFloat(scale)
            let lanczos = CIFilter.lanczosScaleTransform()
            lanczos.inputImage = out
            lanczos.scale = Float(s)
            lanczos.aspectRatio = 1.0
            if let up = lanczos.outputImage {
                let sharp = CIFilter.unsharpMask()
                sharp.inputImage = up
                sharp.radius = 1.4
                sharp.intensity = 0.65
                out = sharp.outputImage ?? up
            }
        }
        guard hiClip || shClip else { return out }
        let ext = out.extent
        let srgb = out.applyingFilter("CILinearToSRGBToneCurve")
        var clipped = srgb
        if hiClip, let k = ClippingKernelCache.hiKernel,
           let res = k.apply(extent: ext, arguments: [clipped]) { clipped = res }
        if shClip, let k = ClippingKernelCache.shKernel,
           let res = k.apply(extent: ext, arguments: [clipped]) { clipped = res }
        return clipped.applyingFilter("CISRGBToneCurveToLinear").cropped(to: ext)
    }
}

private enum ClippingKernelCache {
    static let hiKernel = CIColorKernel(source: "kernel vec4 hiClip(__sample s) { float m = max(s.r, max(s.g, s.b)); return m > 0.985 ? vec4(1.0, 0.12, 0.12, 1.0) : s; }")
    static let shKernel = CIColorKernel(source: "kernel vec4 shClip(__sample s) { float m = min(s.r, min(s.g, s.b)); return m < 0.015 ? vec4(0.15, 0.45, 1.0, 1.0) : s; }")
}
