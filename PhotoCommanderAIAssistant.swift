import SwiftUI
import Vision
import CoreImage
import CoreImage.CIFilterBuiltins

final class AIForegroundMaskCache: @unchecked Sendable {
    static let shared = AIForegroundMaskCache()
    private let cache = NSCache<NSString, CIImage>()
    private let lock = NSLock()
    private init() { cache.countLimit = 8 }

    func clear() { lock.lock(); cache.removeAllObjects(); lock.unlock() }

    func generateMask(for key: String, source: CIImage) -> CIImage? {
        lock.lock(); defer { lock.unlock() }
        if !key.isEmpty, let hit = cache.object(forKey: key as NSString) { return hit }

        let ext = source.extent
        guard ext.width > 1, ext.height > 1, ext.width.isFinite, ext.height.isFinite else { return nil }

        let scale = min(1.0, 1024.0 / max(ext.width, ext.height))
        let small = source
            .transformed(by: CGAffineTransform(translationX: -ext.origin.x, y: -ext.origin.y))
            .transformed(by: CGAffineTransform(scaleX: scale, y: scale))

        let handler = VNImageRequestHandler(ciImage: small, options: [:])
        let req = VNGenerateForegroundInstanceMaskRequest()
        try? handler.perform([req])
        guard let obs = req.results?.first,
              let pb = try? obs.generateScaledMaskForImage(forInstances: obs.allInstances, from: handler) else { return nil }

        let mask = CIImage(cvPixelBuffer: pb)
        if !key.isEmpty { cache.setObject(mask, forKey: key as NSString) }
        return mask
    }
}

extension LibraryStore {
    nonisolated func aiMaskCacheKey(assetID: String, recipe: EditRecipe, extent: CGRect) -> String {
        guard !assetID.isEmpty else { return "" }
        return [
            assetID,
            "\(Int(extent.width))x\(Int(extent.height))",
            "\(recipe.straightenAngle)", "\(recipe.cropZoom)",
            "\(recipe.cropX)", "\(recipe.cropY)", "\(recipe.cropW)", "\(recipe.cropH)",
            "\(recipe.lensCorrection)"
        ].joined(separator: "|")
    }
}

extension LibraryStore {
    nonisolated func applyAIForegroundBackground(to input: CIImage, recipe: EditRecipe, assetID: String?) -> CIImage {
        let hasSub = abs(recipe.aiSubjectExposure) > 0.01 || abs(recipe.aiSubjectWarmth) > 0.01 || recipe.aiSubjectClarity > 0.01
        let hasBg = abs(recipe.aiBgExposure) > 0.01 || abs(recipe.aiBgWarmth) > 0.01 || recipe.aiBgBlur > 0.01
        guard (hasSub || hasBg), let aid = assetID, let raw = AIForegroundMaskCache.shared.generateMask(for: aid, source: input) else { return input }
        let ext = input.extent
        let mask = raw.transformed(by: CGAffineTransform(scaleX: ext.width / max(1, raw.extent.width), y: ext.height / max(1, raw.extent.height))).cropped(to: ext).applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: 4.0]).cropped(to: ext)
        var sub = input
        if abs(recipe.aiSubjectExposure) > 0.01 { let f = CIFilter.exposureAdjust(); f.inputImage = sub; f.ev = Float(recipe.aiSubjectExposure); if let o = f.outputImage { sub = o } }
        if abs(recipe.aiSubjectWarmth) > 0.01 { let f = CIFilter.temperatureAndTint(); f.inputImage = sub; f.neutral = CIVector(x: CGFloat(6500 + recipe.aiSubjectWarmth * 1200), y: 0); f.targetNeutral = CIVector(x: 6500, y: 0); if let o = f.outputImage { sub = o } }
        if recipe.aiSubjectClarity > 0.01 { let f = CIFilter.unsharpMask(); f.inputImage = sub; f.radius = 8; f.intensity = Float(recipe.aiSubjectClarity * 0.55); if let o = f.outputImage { sub = o } }
        var bg = input
        if recipe.aiBgBlur > 0.01 { let f = CIFilter.gaussianBlur(); f.inputImage = bg.clampedToExtent(); f.radius = Float(recipe.aiBgBlur * 18.0); if let o = f.outputImage?.cropped(to: ext) { bg = o } }
        if abs(recipe.aiBgExposure) > 0.01 { let f = CIFilter.exposureAdjust(); f.inputImage = bg; f.ev = Float(recipe.aiBgExposure); if let o = f.outputImage { bg = o } }
        if abs(recipe.aiBgWarmth) > 0.01 { let f = CIFilter.temperatureAndTint(); f.inputImage = bg; f.neutral = CIVector(x: CGFloat(6500 + recipe.aiBgWarmth * 1200), y: 0); f.targetNeutral = CIVector(x: 6500, y: 0); if let o = f.outputImage { bg = o } }
        let b = CIFilter.blendWithMask(); b.inputImage = sub.cropped(to: ext); b.backgroundImage = bg.cropped(to: ext); b.maskImage = mask
        return b.outputImage?.cropped(to: ext) ?? input
    }
}

extension LibraryStore {
    func runAISceneAwareAutoEdit(completion: @escaping (String) -> Void) {
        if proxyCIImage == nil, let img = previewImage ?? originalImage, let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            proxyCIImage = CIImage(cgImage: cg)
        }
        guard let src = proxyCIImage else { return }
        let aid = selectedAsset?.localIdentifier ?? ""
        let recipeSnap = self.recipe
        statusText = "Stage 1/2: Analyzing subject & faces..."
        let ext = src.extent
        let norm = src.transformed(by: CGAffineTransform(translationX: -ext.origin.x, y: -ext.origin.y))
        let sc = min(1.0, 640.0 / max(1.0, max(norm.extent.width, norm.extent.height)))
        let small = sc < 0.99 ? norm.transformed(by: CGAffineTransform(scaleX: sc, y: sc)) : norm
        let ctx = self.ciContext
        guard let cg = ctx.createCGImage(small, from: small.extent) else { return }

        Task.detached(priority: .userInitiated) {
            // Stage 1: Vision face detection + AI subject mask
            let faceReq = VNDetectFaceRectanglesRequest()
            let handler = VNImageRequestHandler(cgImage: cg, options: [:])
            try? handler.perform([faceReq])
            let hasFaces = !(faceReq.results?.isEmpty ?? true)
            let mKey = self.aiMaskCacheKey(assetID: aid, recipe: recipeSnap, extent: src.extent)
            let hasMask = !mKey.isEmpty && AIForegroundMaskCache.shared.generateMask(for: mKey, source: src) != nil

            // Stage 2: Apple native autoAdjustmentFilters + subject/background separation
            let autoSrc = src
            let filters = autoSrc.autoAdjustmentFilters(options: [.enhance: true, .redEye: false])
            var evShift: Double = 0.0, vibShift: Double = 0.0, hiVal: Double = 1.0, shVal: Double = 0.0, contVal: Double = 1.0, tempVal: Double = 6500.0
            for f in filters {
                switch f.name {
                case "CIExposureAdjust":
                    if let ev = f.value(forKey: kCIInputEVKey) as? Double { evShift = max(-0.85, min(0.85, ev * 0.75)) }
                case "CIVibrance":
                    if let amt = f.value(forKey: "inputAmount") as? Double { vibShift = max(-0.25, min(hasFaces ? 0.18 : 0.32, amt * 0.7)) }
                case "CIHighlightShadowAdjust":
                    if let hi = f.value(forKey: "inputHighlightAmount") as? Double { hiVal = max(0.68, min(1.08, hi)) }
                    if let sh = f.value(forKey: "inputShadowAmount") as? Double { shVal = max(-0.15, min(0.32, sh * 0.7)) }
                case "CIColorControls":
                    if let c = f.value(forKey: kCIInputContrastKey) as? Double { contVal = max(0.95, min(1.08, 1.0 + (c - 1.0) * 0.5)) }
                case "CITemperatureAndTint":
                    if let vec = f.value(forKey: "inputTargetNeutral") as? CIVector, vec.count >= 2 {
                        tempVal = max(5200.0, min(7800.0, 6500.0 + (6500.0 - vec.x) * (hasFaces ? 0.25 : 0.4)))
                    }
                default: break
                }
            }

            await MainActor.run {
                var rec = self.recipe
                rec.brilliance = 0.0
                rec.exposure = (evShift * 100).rounded() / 100
                rec.shadows = (shVal * 100).rounded() / 100
                rec.highlights = ((hiVal - 1.0) * 100).rounded() / 100
                rec.contrast = (contVal * 100).rounded() / 100
                rec.blackPoint = 0.0
                rec.vibrance = (vibShift * 100).rounded() / 100
                rec.warmth = tempVal.rounded()
                rec.tint = 0
                if hasMask {
                    rec.aiSubjectClarity = hasFaces ? 0.06 : 0.14
                    rec.aiSubjectExposure = 0.08
                    rec.aiBgExposure = hiVal < 0.88 ? -0.10 : 0.0
                    rec.gc.white_balance.mode = "custom"
                    rec.gc.white_balance.temperature = max(2000.0, min(12000.0, 5500.0 + (tempVal.rounded() - 6500.0)))
                }
                self.recipe = rec
                self.renderPreview()
                let label = hasFaces ? "Portrait" : (hasMask ? "Subject" : "Scene")
                self.statusText = "2-Stage Natural Auto Tone [\(label)] applied"
                completion(label)
            }
        }
    }
}

struct AIAssistantInspectorCard: View {
    @ObservedObject var store: LibraryStore
    @Binding var expanded: Bool
    private var isActive: Bool {
        abs(store.recipe.aiSubjectExposure) > 0.01 || abs(store.recipe.aiSubjectWarmth) > 0.01 || store.recipe.aiSubjectClarity > 0.01 || abs(store.recipe.aiBgExposure) > 0.01 || abs(store.recipe.aiBgWarmth) > 0.01 || store.recipe.aiBgBlur > 0.01
    }
    var body: some View {
        ApplePhotosSection(title: "AI Assistant (Neural Engine)", systemImage: "sparkles", isActive: isActive, isExpanded: $expanded, onReset: {
            store.recipe.aiSubjectExposure = 0; store.recipe.aiSubjectWarmth = 0; store.recipe.aiSubjectClarity = 0
            store.recipe.aiBgExposure = 0; store.recipe.aiBgWarmth = 0; store.recipe.aiBgBlur = 0; store.renderPreview()
        }) {
            VStack(alignment: .leading, spacing: 10) {
                Button(action: { store.runAISceneAwareAutoEdit { _ in } }) {
                    Label("Natural Auto Tone", systemImage: "wand.and.stars").font(.system(size: 11.5, weight: .semibold)).frame(maxWidth: .infinity)
                }.buttonStyle(.borderedProminent).tint(.accentColor).controlSize(.small)
                Divider().opacity(0.35)
                Text("AI FORGRUND (MOTIV)").font(.caption2.bold()).foregroundColor(.secondary)
                ApplePhotosGraySlider(title: "Subject Exposure", value: $store.recipe.aiSubjectExposure, range: -1.5...1.5, defaultValue: 0.0, onInteractive: { store.renderPreview(isInteractive: true) }, onCommit: { store.renderPreview(isInteractive: false) })
                ApplePhotosGraySlider(title: "Subject Warmth", value: $store.recipe.aiSubjectWarmth, range: -1...1, defaultValue: 0.0, onInteractive: { store.renderPreview(isInteractive: true) }, onCommit: { store.renderPreview(isInteractive: false) })
                ApplePhotosGraySlider(title: "Subject Clarity", value: $store.recipe.aiSubjectClarity, range: 0...1, defaultValue: 0.0, onInteractive: { store.renderPreview(isInteractive: true) }, onCommit: { store.renderPreview(isInteractive: false) })
                Divider().opacity(0.35)
                Text("AI BAGGRUND / HIMMEL").font(.caption2.bold()).foregroundColor(.secondary)
                ApplePhotosGraySlider(title: "Background Exposure", value: $store.recipe.aiBgExposure, range: -1.5...1.5, defaultValue: 0.0, onInteractive: { store.renderPreview(isInteractive: true) }, onCommit: { store.renderPreview(isInteractive: false) })
                ApplePhotosGraySlider(title: "Background Warmth", value: $store.recipe.aiBgWarmth, range: -1...1, defaultValue: 0.0, onInteractive: { store.renderPreview(isInteractive: true) }, onCommit: { store.renderPreview(isInteractive: false) })
                ApplePhotosGraySlider(title: "Background Blur", value: $store.recipe.aiBgBlur, range: 0...1, defaultValue: 0.0, onInteractive: { store.renderPreview(isInteractive: true) }, onCommit: { store.renderPreview(isInteractive: false) })
            }
        }
    
        .onReceive(NotificationCenter.default.publisher(for: NSNotification.Name("SetAllInspectorSections"))) {
            if let open = $0.object as? Bool { expanded = open }
        }
    }
}
