import SwiftUI
import CoreImage
import CoreImage.CIFilterBuiltins

extension LibraryStore {
    nonisolated func applyGradientMasks(to input: CIImage, recipe: EditRecipe) -> CIImage {
        var out = input
        let ext = input.extent

        // 1. Linear Gradient Mask (e.g. graduated ND sky filter)
        if recipe.linGradActive {
            let y0 = ext.origin.y + CGFloat(1.0 - recipe.linGradTopY) * ext.height
            let y1 = ext.origin.y + CGFloat(1.0 - recipe.linGradBottomY) * ext.height
            let grad = CIFilter.linearGradient()
            grad.point0 = CGPoint(x: ext.midX, y: y0)
            grad.point1 = CGPoint(x: ext.midX, y: y1)
            grad.color0 = CIColor(red: 1, green: 1, blue: 1, alpha: 1)
            grad.color1 = CIColor(red: 0, green: 0, blue: 0, alpha: 0)
            if let mask = grad.outputImage?.cropped(to: ext) {
                var adj = out.applyingFilter("CIExposureAdjust", parameters: [kCIInputEVKey: recipe.linGradExposure]).cropped(to: ext)
                if abs(recipe.linGradWarmth) > 10 {
                    let tt = CIFilter.temperatureAndTint()
                    tt.inputImage = adj
                    tt.neutral = CIVector(x: 6500, y: 0)
                    tt.targetNeutral = CIVector(x: CGFloat(6500.0 - recipe.linGradWarmth), y: 0)
                    if let tOut = tt.outputImage?.cropped(to: ext) { adj = tOut }
                }
                let blend = CIFilter.blendWithMask()
                blend.inputImage = adj; blend.backgroundImage = out; blend.maskImage = mask
                if let res = blend.outputImage?.cropped(to: ext) { out = res }
            }
        }

        // 2. Radial Gradient Mask (subject spotlight or soft radial vignette)
        if recipe.radGradActive {
            let cx = ext.origin.x + CGFloat(recipe.radGradX) * ext.width
            let cy = ext.origin.y + CGFloat(1.0 - recipe.radGradY) * ext.height
            let rOuter = max(20.0, CGFloat(recipe.radGradRadius) * max(ext.width, ext.height))
            let grad = CIFilter.radialGradient()
            grad.center = CGPoint(x: cx, y: cy)
            grad.radius0 = Float(rOuter * 0.35)
            grad.radius1 = Float(rOuter)
            grad.color0 = recipe.radGradInvert ? CIColor(red: 0, green: 0, blue: 0, alpha: 0) : CIColor(red: 1, green: 1, blue: 1, alpha: 1)
            grad.color1 = recipe.radGradInvert ? CIColor(red: 1, green: 1, blue: 1, alpha: 1) : CIColor(red: 0, green: 0, blue: 0, alpha: 0)
            if let mask = grad.outputImage?.cropped(to: ext) {
                let adj = out.applyingFilter("CIExposureAdjust", parameters: [kCIInputEVKey: recipe.radGradExposure]).cropped(to: ext)
                let blend = CIFilter.blendWithMask()
                blend.inputImage = adj; blend.backgroundImage = out; blend.maskImage = mask
                if let res = blend.outputImage?.cropped(to: ext) { out = res }
            }
        }
        return out
    }
}

struct GradientMasksCard: View {
    @ObservedObject var store: LibraryStore
    @State private var expanded = false
    @State private var stashed: (Bool, Bool)? = nil

    var body: some View {
        ApplePhotosSection(title: "Gradient Masks (Linear & Radial)", systemImage: "rectangle.topthird.inset.filled", isActive: store.recipe.linGradActive || store.recipe.radGradActive, isExpanded: $expanded, onReset: {
            stashed = nil; store.recipe.linGradActive = false; store.recipe.linGradBottomY = 0.55; store.recipe.linGradExposure = -0.65; store.recipe.linGradWarmth = 0; store.recipe.radGradActive = false; store.recipe.radGradInvert = false; store.recipe.radGradRadius = 0.45; store.recipe.radGradExposure = -0.55; store.recipe.radGradX = 0.5; store.recipe.radGradY = 0.5; store.renderPreview()
        }, onToggleActive: {
            if store.recipe.linGradActive || store.recipe.radGradActive {
                stashed = (store.recipe.linGradActive, store.recipe.radGradActive)
                store.recipe.linGradActive = false; store.recipe.radGradActive = false
            } else if let s = stashed {
                store.recipe.linGradActive = s.0; store.recipe.radGradActive = s.1
            }
            store.renderPreview()
        }) {
            VStack(alignment: .leading, spacing: 8) {
                HStack { Toggle("Linear Sky Gradient (ND)", isOn: $store.recipe.linGradActive); Spacer(); CanvasPickerButton(store: store, target: .linearHorizon) }
                    .toggleStyle(.switch).controlSize(.small)
                    .onChange(of: store.recipe.linGradActive) { _, _ in store.renderPreview() }
                if store.recipe.linGradActive {
                    ApplePhotosGraySlider(title: "Himmel-højde", value: $store.recipe.linGradBottomY, range: 0.1...1.0, defaultValue: 0.55, onInteractive: { store.renderPreview(isInteractive: true) }, onCommit: { store.renderPreview() })
                    ApplePhotosGraySlider(title: "Himmel Exposure", value: $store.recipe.linGradExposure, range: -3.0...2.0, defaultValue: -0.65, onInteractive: { store.renderPreview(isInteractive: true) }, onCommit: { store.renderPreview() })
                    ApplePhotosGraySlider(title: "Himmel Warmth", value: $store.recipe.linGradWarmth, range: -2500...2500, defaultValue: 0, onInteractive: { store.renderPreview(isInteractive: true) }, onCommit: { store.renderPreview() })
                }
                Divider().opacity(0.3)
                HStack { Toggle("Radial Spotlight / Vignette", isOn: $store.recipe.radGradActive); Spacer(); CanvasPickerButton(store: store, target: .radialCenter) }
                    .toggleStyle(.switch).controlSize(.small)
                    .onChange(of: store.recipe.radGradActive) { _, _ in store.renderPreview() }
                if store.recipe.radGradActive {
                    Toggle("Invertér (Mørkn kanter)", isOn: $store.recipe.radGradInvert)
                        .toggleStyle(.checkbox).controlSize(.small)
                        .onChange(of: store.recipe.radGradInvert) { _, _ in store.renderPreview() }
                    ApplePhotosGraySlider(title: "Radius", value: $store.recipe.radGradRadius, range: 0.15...1.0, defaultValue: 0.45, onInteractive: { store.renderPreview(isInteractive: true) }, onCommit: { store.renderPreview() })
                    ApplePhotosGraySlider(title: "Radial Exposure", value: $store.recipe.radGradExposure, range: -3.0...2.0, defaultValue: -0.55, onInteractive: { store.renderPreview(isInteractive: true) }, onCommit: { store.renderPreview() })
                }
            }
        }
    
        .onReceive(NotificationCenter.default.publisher(for: NSNotification.Name("SetAllInspectorSections"))) {
            if let open = $0.object as? Bool { expanded = open }
        }
    }
}
