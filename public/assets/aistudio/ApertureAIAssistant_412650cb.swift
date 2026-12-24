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
        if recipe.aiBgBlur > 0.01 { let f = CIFilter.gaussianBlur(); f.inputImage = bg; f.radius = Float(recipe.aiBgBlur * 18.0); if let o = f.outputImage?.cropped(to: ext) { bg = o } }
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
        statusText = "Analyserer motiv & tone (Neural Engine)..."
        Task.detached(priority: .userInitiated) {
            let avg = CIFilter.areaAverage(); avg.inputImage = src; avg.extent = src.extent
            var pix: UInt32 = 0
            let ctx = CIContext(options: [.useSoftwareRenderer: false])
            if let out = avg.outputImage {
                ctx.render(out, toBitmap: &pix, rowBytes: 4, bounds: CGRect(x: 0, y: 0, width: 1, height: 1), format: .RGBA8, colorSpace: CGColorSpaceCreateDeviceRGB())
            }
            let r = Double(pix & 0xFF) / 255.0, g = Double((pix >> 8) & 0xFF) / 255.0, b = Double((pix >> 16) & 0xFF) / 255.0
            let luma = max(0.05, 0.2126 * r + 0.7152 * g + 0.0722 * b)
            let rawEv = log2(0.45 / luma) * 0.35
            let evShift = max(-0.45, min(0.50, rawEv))
            let wbDelta = max(-350.0, min(350.0, ((b - r) / max(0.05, max(r, max(g, b)))) * 550.0))
            let hasMask = !aid.isEmpty && AIForegroundMaskCache.shared.generateMask(for: aid, source: src) != nil
            await MainActor.run {
                var rec = self.recipe
                rec.brilliance = 0.08
                rec.exposure = (evShift * 100).rounded() / 100
                rec.shadows = luma < 0.32 ? 0.16 : 0.08
                rec.highlights = luma > 0.58 ? 0.84 : 0.94
                rec.contrast = 1.03
                rec.blackPoint = 0.02
                rec.vibrance = 0.08
                rec.warmth = (6500.0 + wbDelta).rounded()
                rec.tint = 0
                if hasMask { rec.aiSubjectClarity = 0.14; rec.aiSubjectExposure = 0.06 }
                self.recipe = rec
                self.renderPreview()
                self.statusText = hasMask ? "Natural Auto Tone + Subject AI applied" : "Natural Auto Tone applied"
                completion("Natural")
            }
        }
    }
}

struct AIAssistantInspectorCard: View {
    @ObservedObject var store: LibraryStore
    @State private var expanded = false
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
