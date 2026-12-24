import Foundation
import CoreImage

final class NeuralSubjectMaskCache: @unchecked Sendable {
    static let shared = NeuralSubjectMaskCache()
    private let lock = NSLock()
    private var key: String = ""
    private var mask: CIImage?
    func get(_ k: String) -> CIImage? { lock.lock(); defer { lock.unlock() }; return k == key ? mask : nil }
    func set(_ k: String, _ m: CIImage) { lock.lock(); defer { lock.unlock() }; key = k; mask = m }
}
import CoreImage.CIFilterBuiltins
import Vision

extension LibraryStore {
    func addAIMask(type: AIMaskType) {
        let count = recipe.aiMasks.filter { $0.type == type }.count + 1
        var layer = AIMaskLayer(name: "\(type.rawValue) \(count)", type: type)
        if type == .background { layer.inverted = true }
        recipe.aiMasks.append(layer)
        selectedMaskID = layer.id
        showMaskOverlay = true
        statusText = "Applying \(layer.name)..."
        renderPreview()
    }

    nonisolated func generateNeuralMask(for baseImage: CIImage, type: AIMaskType, inverted: Bool, feather: Double) -> CIImage? {
        let ext = baseImage.extent
        var maskCI: CIImage?

        switch type {
        case .subject, .background:
            let cacheKey = "\(selectedAsset?.localIdentifier ?? "")_\(Int(ext.width))x\(Int(ext.height))_\(recipe.flipH)_\(Int(recipe.straightenAngle.rounded()))"
            if let cached = NeuralSubjectMaskCache.shared.get(cacheKey) {
                maskCI = cached
            } else {
                let normalized = baseImage.transformed(by: CGAffineTransform(translationX: -ext.origin.x, y: -ext.origin.y))
                if let cgImg = ciContext.createCGImage(normalized, from: normalized.extent) {
                    let handler = VNImageRequestHandler(cgImage: cgImg, options: [:])
                    if #available(macOS 14.0, *) {
                        let req = VNGenerateForegroundInstanceMaskRequest()
                        try? handler.perform([req])
                        if let obs = req.results?.first,
                           let pb = try? obs.generateScaledMaskForImage(forInstances: obs.allInstances, from: handler) {
                            let rawOne = CIImage(cvPixelBuffer: pb)
                            let mono = rawOne.applyingFilter("CIColorMatrix", parameters: [
                                "inputRVector": CIVector(x: 1, y: 0, z: 0, w: 0),
                                "inputGVector": CIVector(x: 1, y: 0, z: 0, w: 0),
                                "inputBVector": CIVector(x: 1, y: 0, z: 0, w: 0),
                                "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1)
                            ])
                            let sx = ext.width / max(1, mono.extent.width)
                            let sy = ext.height / max(1, mono.extent.height)
                            let scaled = mono.transformed(by: CGAffineTransform(scaleX: sx, y: sy))
                                .transformed(by: CGAffineTransform(translationX: ext.origin.x, y: ext.origin.y))
                            NeuralSubjectMaskCache.shared.set(cacheKey, scaled)
                            maskCI = scaled
                        }
                    }
                }
            }
        case .sky:
            let skyKey = "SKY_\(Int(ext.width))x\(Int(ext.height))_\(String(format: "%.3f", feather))"
            if let c = cachedSubjectMask, cachedSubjectMaskKey == skyKey { maskCI = c } else {
                let g = CIFilter.linearGradient(); g.point0 = CGPoint(x: ext.midX, y: ext.maxY); g.point1 = CGPoint(x: ext.midX, y: ext.origin.y + ext.height * (0.35 - feather * 0.25))
                g.color0 = CIColor(red: 1, green: 1, blue: 1, alpha: 1); g.color1 = CIColor(red: 0, green: 0, blue: 0, alpha: 1)
                if let o = g.outputImage?.cropped(to: ext) { cachedSubjectMask = o; cachedSubjectMaskKey = skyKey; maskCI = o }
            }
        case .radial:
            let radKey = "RAD_\(Int(ext.width))x\(Int(ext.height))_\(String(format: "%.3f", feather))"
            if let c = cachedSubjectMask, cachedSubjectMaskKey == radKey { maskCI = c } else {
                let g = CIFilter.radialGradient(); g.center = CGPoint(x: ext.midX, y: ext.midY); let maxR = hypot(ext.width, ext.height) * 0.5
                g.radius0 = Float(maxR * max(0.1, 0.55 - feather * 0.3)); g.radius1 = Float(maxR * 0.95)
                g.color0 = CIColor(red: 1, green: 1, blue: 1, alpha: 1); g.color1 = CIColor(red: 0, green: 0, blue: 0, alpha: 1)
                if let o = g.outputImage?.cropped(to: ext) { cachedSubjectMask = o; cachedSubjectMaskKey = radKey; maskCI = o }
            }
        }

        guard var m = maskCI?.cropped(to: ext) else { return nil }
        if feather > 0.01 && (type == .subject || type == .background) {
            let blur = CIFilter.gaussianBlur()
            blur.inputImage = m
            blur.radius = Float(feather * 24.0)
            if let blurred = blur.outputImage?.cropped(to: ext) { m = blurred }
        }
        if inverted {
            m = m.applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: -1, y: 0, z: 0, w: 0),
                "inputGVector": CIVector(x: -1, y: 0, z: 0, w: 0),
                "inputBVector": CIVector(x: -1, y: 0, z: 0, w: 0),
                "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 0),
                "inputBiasVector": CIVector(x: 1, y: 1, z: 1, w: 1)
            ]).cropped(to: ext)
        }
        return m
    }
}
