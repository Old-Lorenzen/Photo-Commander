import SwiftUI
import CoreImage
import CoreImage.CIFilterBuiltins

enum ActiveCanvasPicker: Equatable {
    case none, whiteBalance, hslColor, targetColorSlice, blackPoint, whitePoint, toneCurveTAT, colorWheelShadow, colorWheelMidtone, colorWheelHighlight, radialCenter, linearHorizon
}

private nonisolated(unsafe) var _metalRendererKey: UInt8 = 0
extension LibraryStore {
    var metalRenderer: MetalLiveRenderer? {
        if let r = objc_getAssociatedObject(self, &_metalRendererKey) as? MetalLiveRenderer { return r }
        let r = MetalLiveRenderer(sharedContext: ciContext)
        objc_setAssociatedObject(self, &_metalRendererKey, r, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        return r
    }
    var activeCanvasPicker: ActiveCanvasPicker {
        get {
            if isPickingWhiteBalance { return .whiteBalance }
            if isPickingHSLColor { return .hslColor }
            if isPickingTargetColor { return .targetColorSlice }
            return customCanvasPicker
        }
        set {
            isPickingWhiteBalance = (newValue == .whiteBalance)
            isPickingHSLColor = (newValue == .hslColor)
            isPickingTargetColor = (newValue == .targetColorSlice)
            customCanvasPicker = (newValue == .whiteBalance || newValue == .hslColor || newValue == .targetColorSlice) ? .none : newValue
            if newValue != .none { activeBrushTool = 0 }
        }
    }
    func sampleNormalizedRGB(at normPoint: CGPoint) -> (r: Double, g: Double, b: Double, luma: Double)? {
        let clamped = CGPoint(x: max(0.0, min(1.0, normPoint.x)), y: max(0.0, min(1.0, normPoint.y)))
        guard let rawSrc = proxyCIImage else { return nil }
        let src = geometryForPicker(source: rawSrc, recipe: recipe)
        let ext = src.extent
        let px = ext.origin.x + clamped.x * ext.width
        let py = ext.origin.y + (1.0 - clamped.y) * ext.height
        let sampleRect = CGRect(x: px - 3, y: py - 3, width: 7, height: 7).intersection(ext)
        guard !sampleRect.isNull, !sampleRect.isEmpty else { return nil }
        let avg = CIFilter.areaAverage(); avg.inputImage = src; avg.extent = sampleRect
        guard let out = avg.outputImage else { return nil }
        var pix: UInt32 = 0
        let srgb = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        ciContext.render(out, toBitmap: &pix, rowBytes: 4, bounds: CGRect(x: 0, y: 0, width: 1, height: 1), format: .RGBA8, colorSpace: srgb)
        let r = Double(pix & 0xFF) / 255.0, g = Double((pix >> 8) & 0xFF) / 255.0, b = Double((pix >> 16) & 0xFF) / 255.0
        return (r, g, b, 0.2126 * r + 0.7152 * g + 0.0722 * b)
    }
    func handleCanvasPicker(at normPoint: CGPoint, isDragging: Bool) {
        let mode = activeCanvasPicker
        if mode != .none { isDraggingAdjustment = isDragging }
        switch mode {
        case .none: break
        case .whiteBalance: pickWhiteBalance(at: normPoint, isDragging: isDragging)
        case .hslColor: pickHSLColor(at: normPoint, isDragging: isDragging)
        case .targetColorSlice: pickTargetColor(at: normPoint, isDragging: isDragging)
        case .blackPoint:
            if !isDragging { activeCanvasPicker = .none }
            guard let s = sampleNormalizedRGB(at: normPoint) else { return }
            recipe.blackPoint = max(0.0, min(0.30, min(s.r, min(s.g, s.b)) * 0.95))
            renderPreview(isInteractive: isDragging)
            statusText = String(format: "Black Point Picker: %.1f%%", recipe.blackPoint * 100)
        case .whitePoint:
            if !isDragging { activeCanvasPicker = .none }
            guard let s = sampleNormalizedRGB(at: normPoint) else { return }
            let maxChannel = max(0.05, max(s.r, max(s.g, s.b)))
            recipe.exposure = max(-3.0, min(3.0, log2(0.96 / maxChannel)))
            renderPreview(isInteractive: isDragging)
            statusText = String(format: "White Point Picker: %+.2f EV", recipe.exposure)
        case .toneCurveTAT:
            if !isDragging { activeCanvasPicker = .none }
            guard let s = sampleNormalizedRGB(at: normPoint) else { return }
            if s.luma < 0.36 { recipe.curveShadows = max(0.05, min(0.45, s.luma + 0.06)) }
            else if s.luma < 0.68 { recipe.curveMidtones = max(0.25, min(0.75, s.luma + 0.05)) }
            else { recipe.curveHighlights = max(0.55, min(0.95, min(0.94, s.luma + 0.04))) }
            renderPreview(isInteractive: isDragging)
            statusText = String(format: "Tone Curve Sampled (Luma %.0f%%)", s.luma * 100)
        case .colorWheelShadow, .colorWheelMidtone, .colorWheelHighlight:
            if !isDragging { activeCanvasPicker = .none }
            guard let s = sampleNormalizedRGB(at: normPoint) else { return }
            let avg = (s.r + s.g + s.b) / 3.0
            let dr = (avg - s.r) * 2.2, dg = (avg - s.g) * 2.2, db = (avg - s.b) * 2.2
            let wx = max(-0.85, min(0.85, (db - dg) * 0.866)), wy = max(-0.85, min(0.85, -(dr - 0.5 * (dg + db))))
            if mode == .colorWheelShadow { recipe.wheelShadowX = wx; recipe.wheelShadowY = wy; statusText = "Shadow Cast Neutralized" }
            else if mode == .colorWheelMidtone { recipe.wheelMidX = wx; recipe.wheelMidY = wy; statusText = "Midtone Cast Neutralized" }
            else { recipe.wheelHighX = wx; recipe.wheelHighY = wy; statusText = "Highlight Cast Neutralized" }
            renderPreview(isInteractive: isDragging)
        case .radialCenter:
            if !isDragging { activeCanvasPicker = .none }
            recipe.radGradActive = true; recipe.radGradX = max(0.0, min(1.0, normPoint.x)); recipe.radGradY = max(0.0, min(1.0, normPoint.y))
            renderPreview(isInteractive: isDragging)
            statusText = String(format: "Radial Center: %.0f%%, %.0f%%", recipe.radGradX * 100, recipe.radGradY * 100)
        case .linearHorizon:
            if !isDragging { activeCanvasPicker = .none }
            recipe.linGradActive = true; recipe.linGradBottomY = max(0.1, min(1.0, normPoint.y)); Task { @MainActor in DarktableEmbeddedEngine.shared.enabledModules.insert("graduatednd") }
            renderPreview(isInteractive: isDragging)
            statusText = String(format: "Sky Horizon: %.0f%%", recipe.linGradBottomY * 100)
        }
    }
}

struct CanvasPickerButton: View {
    @ObservedObject var store: LibraryStore
    let target: ActiveCanvasPicker
    var label: String? = nil
    var helpText: String = "Sample directly from image"
    private var isSelected: Bool { store.activeCanvasPicker == target }
    var body: some View {
        Button(action: { store.activeCanvasPicker = isSelected ? .none : target }) {
            HStack(spacing: 4) {
                Image(systemName: "eyedropper").font(.system(size: 10.5, weight: .semibold))
                if let label { Text(label).font(.system(size: 10.5, weight: .semibold)) }
            }
            .foregroundColor(isSelected ? .black : .primary)
            .padding(.horizontal, label == nil ? 6 : 8)
            .frame(height: 22)
            .background(RoundedRectangle(cornerRadius: 5).fill(isSelected ? Color.orange : Color.white.opacity(0.10)))
        }.buttonStyle(.plain).help(helpText)
    }
}

