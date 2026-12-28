import SwiftUI
import CoreImage
import CoreImage.CIFilterBuiltins

extension LibraryStore {
    nonisolated func applyThreeWayColorWheels(to input: CIImage, recipe: EditRecipe) -> CIImage {
        let hasSh = hypot(recipe.wheelShadowX, recipe.wheelShadowY) > 0.005 || abs(recipe.wheelShadowLuma) > 0.005
        let hasMd = hypot(recipe.wheelMidX, recipe.wheelMidY) > 0.005 || abs(recipe.wheelMidLuma) > 0.005
        let hasHi = hypot(recipe.wheelHighX, recipe.wheelHighY) > 0.005 || abs(recipe.wheelHighLuma) > 0.005
        guard hasSh || hasMd || hasHi else { return input }

        let ext = input.extent
        func wheelTint(_ x: Double, _ y: Double, _ luma: Double, strength: Double) -> (CGFloat, CGFloat, CGFloat) {
            let ang = atan2(-y, x)
            let mag = min(1.0, hypot(x, y)) * strength
            let r = CGFloat(1.0 + luma * 0.25 + cos(ang) * mag)
            let g = CGFloat(1.0 + luma * 0.25 + cos(ang - 2.094395) * mag)
            let b = CGFloat(1.0 + luma * 0.25 + cos(ang + 2.094395) * mag)
            return (max(0.2, r), max(0.2, g), max(0.2, b))
        }

        let sh = wheelTint(recipe.wheelShadowX, recipe.wheelShadowY, recipe.wheelShadowLuma, strength: 0.35)
        let md = wheelTint(recipe.wheelMidX, recipe.wheelMidY, recipe.wheelMidLuma, strength: 0.30)
        let hi = wheelTint(recipe.wheelHighX, recipe.wheelHighY, recipe.wheelHighLuma, strength: 0.35)

        let lum = input.applyingFilter("CIColorMatrix", parameters: ["inputRVector": CIVector(x: 0.2126, y: 0.7152, z: 0.0722, w: 0), "inputGVector": CIVector(x: 0.2126, y: 0.7152, z: 0.0722, w: 0), "inputBVector": CIVector(x: 0.2126, y: 0.7152, z: 0.0722, w: 0)])

        // Shadow tint pass
        var out = input
        if hasSh {
            let mat = CIFilter.colorMatrix()
            mat.inputImage = out
            mat.rVector = CIVector(x: sh.0, y: 0, z: 0, w: 0)
            mat.gVector = CIVector(x: 0, y: sh.1, z: 0, w: 0)
            mat.bVector = CIVector(x: 0, y: 0, z: sh.2, w: 0)
            let invLum = lum.applyingFilter("CIColorInvert")
            let shMask = invLum.applyingFilter("CIColorControls", parameters: [kCIInputContrastKey: 1.8, kCIInputBrightnessKey: -0.15])
            if let tinted = mat.outputImage {
                let blend = CIFilter.blendWithMask()
                blend.inputImage = tinted; blend.backgroundImage = out; blend.maskImage = shMask
                if let res = blend.outputImage?.cropped(to: ext) { out = res }
            }
        }
        // Midtone tint pass (luminance bell mask)
        if hasMd {
            let mat = CIFilter.colorMatrix()
            mat.inputImage = out
            mat.rVector = CIVector(x: md.0, y: 0, z: 0, w: 0)
            mat.gVector = CIVector(x: 0, y: md.1, z: 0, w: 0)
            mat.bVector = CIVector(x: 0, y: 0, z: md.2, w: 0)
            let lo = lum.applyingFilter("CIColorControls", parameters: [kCIInputContrastKey: 1.8, kCIInputBrightnessKey: -0.15])
            let hi = lum.applyingFilter("CIColorInvert").applyingFilter("CIColorControls", parameters: [kCIInputContrastKey: 1.8, kCIInputBrightnessKey: -0.15])
            let mdMask = lo.applyingFilter("CIMultiplyCompositing", parameters: [kCIInputBackgroundImageKey: hi]).applyingFilter("CIColorControls", parameters: [kCIInputContrastKey: 2.2])
            if let tinted = mat.outputImage {
                let blend = CIFilter.blendWithMask()
                blend.inputImage = tinted; blend.backgroundImage = out; blend.maskImage = mdMask
                if let res = blend.outputImage?.cropped(to: ext) { out = res }
            }
        }
        // Highlight tint pass
        if hasHi {
            let mat = CIFilter.colorMatrix()
            mat.inputImage = out
            mat.rVector = CIVector(x: hi.0, y: 0, z: 0, w: 0)
            mat.gVector = CIVector(x: 0, y: hi.1, z: 0, w: 0)
            mat.bVector = CIVector(x: 0, y: 0, z: hi.2, w: 0)
            let hiMask = lum.applyingFilter("CIColorControls", parameters: [kCIInputContrastKey: 1.8, kCIInputBrightnessKey: -0.15])
            if let tinted = mat.outputImage {
                let blend = CIFilter.blendWithMask()
                blend.inputImage = tinted; blend.backgroundImage = out; blend.maskImage = hiMask
                if let res = blend.outputImage?.cropped(to: ext) { out = res }
            }
        }
        return out
    }
}

struct SingleColorWheelView: View {
    let title: String
    var pickerTarget: ActiveCanvasPicker? = nil
    var store: LibraryStore? = nil
    @Binding var x: Double
    @Binding var y: Double
    @Binding var luma: Double
    let onInteractive: () -> Void
    let onCommit: () -> Void
    @State private var isDraggingLuma: Bool = false

    var body: some View {
        VStack(spacing: 5) {
            HStack {
                Text(title).font(.system(size: 10.5, weight: .semibold)).foregroundColor(.secondary)
                if let st = store, let pt = pickerTarget { CanvasPickerButton(store: st, target: pt) }
                Spacer()
                if hypot(x, y) > 0.005 || abs(luma) > 0.005 {
                    Button(action: { x = 0; y = 0; luma = 0; onCommit() }) {
                        Image(systemName: "arrow.counterclockwise").font(.system(size: 9))
                    }.buttonStyle(.plain).foregroundColor(.orange)
                }
            }
            GeometryReader { geo in
                let sz = min(geo.size.width, geo.size.height)
                let r = sz * 0.5
                ZStack {
                    Circle()
                        .fill(AngularGradient(gradient: Gradient(colors: [.red, .yellow, .green, .cyan, .blue, .purple, .red]), center: .center))
                        .overlay(Circle().fill(RadialGradient(gradient: Gradient(colors: [.white, .clear]), center: .center, startRadius: 0, endRadius: r)))
                        .overlay(Circle().stroke(Color.white.opacity(0.25), lineWidth: 1))
                    Circle()
                        .fill(Color.white)
                        .frame(width: 10, height: 10)
                        .overlay(Circle().stroke(Color.black, lineWidth: 1.5))
                        .offset(x: CGFloat(x) * (r - 6), y: CGFloat(y) * (r - 6))
                }
                .frame(width: sz, height: sz)
                .contentShape(Circle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { v in
                            let dx = (v.location.x - r) / max(1, r - 6)
                            let dy = (v.location.y - r) / max(1, r - 6)
                            let dist = hypot(dx, dy)
                            if dist > 1.0 { x = dx / dist; y = dy / dist } else { x = dx; y = dy }
                            onInteractive()
                        }
                        .onEnded { _ in onCommit() }
                )
            }
            .frame(width: 82, height: 82)
            Slider(value: $luma, in: -1...1, onEditingChanged: { ed in isDraggingLuma = ed; if !ed { onCommit() } })
                .controlSize(.mini)
                .onChange(of: luma) { _, _ in if isDraggingLuma { onInteractive() } }
        }
    }
}

struct ThreeWayColorEditorCard: View {
    @ObservedObject var store: LibraryStore
    @Binding var expanded: Bool
    @State private var stashed: EditRecipe? = nil

    private var isActive: Bool {
        hypot(store.recipe.wheelShadowX, store.recipe.wheelShadowY) > 0.005 || abs(store.recipe.wheelShadowLuma) > 0.005 ||
        hypot(store.recipe.wheelMidX, store.recipe.wheelMidY) > 0.005 || abs(store.recipe.wheelMidLuma) > 0.005 ||
        hypot(store.recipe.wheelHighX, store.recipe.wheelHighY) > 0.005 || abs(store.recipe.wheelHighLuma) > 0.005
    }

    var body: some View {
        ApplePhotosSection(title: "3-Way Color Editor", systemImage: "circle.hexagongrid.fill", isActive: isActive, isExpanded: $expanded, onReset: {
            stashed = nil
            store.recipe.wheelShadowX = 0; store.recipe.wheelShadowY = 0; store.recipe.wheelShadowLuma = 0
            store.recipe.wheelMidX = 0; store.recipe.wheelMidY = 0; store.recipe.wheelMidLuma = 0
            store.recipe.wheelHighX = 0; store.recipe.wheelHighY = 0; store.recipe.wheelHighLuma = 0
            store.renderPreview()
        }, onToggleActive: {
            if isActive {
                stashed = store.recipe
                store.recipe.wheelShadowX = 0; store.recipe.wheelShadowY = 0; store.recipe.wheelShadowLuma = 0
                store.recipe.wheelMidX = 0; store.recipe.wheelMidY = 0; store.recipe.wheelMidLuma = 0
                store.recipe.wheelHighX = 0; store.recipe.wheelHighY = 0; store.recipe.wheelHighLuma = 0
            } else if let r = stashed {
                store.recipe.wheelShadowX = r.wheelShadowX; store.recipe.wheelShadowY = r.wheelShadowY; store.recipe.wheelShadowLuma = r.wheelShadowLuma
                store.recipe.wheelMidX = r.wheelMidX; store.recipe.wheelMidY = r.wheelMidY; store.recipe.wheelMidLuma = r.wheelMidLuma
                store.recipe.wheelHighX = r.wheelHighX; store.recipe.wheelHighY = r.wheelHighY; store.recipe.wheelHighLuma = r.wheelHighLuma
            }
            store.renderPreview()
        }) {
            HStack(spacing: 8) {
                SingleColorWheelView(title: "Shadows", pickerTarget: .colorWheelShadow, store: store, x: $store.recipe.wheelShadowX, y: $store.recipe.wheelShadowY, luma: $store.recipe.wheelShadowLuma, onInteractive: { store.renderPreview(isInteractive: true) }, onCommit: { store.renderPreview(isInteractive: false) })
                SingleColorWheelView(title: "Midtones", pickerTarget: .colorWheelMidtone, store: store, x: $store.recipe.wheelMidX, y: $store.recipe.wheelMidY, luma: $store.recipe.wheelMidLuma, onInteractive: { store.renderPreview(isInteractive: true) }, onCommit: { store.renderPreview(isInteractive: false) })
                SingleColorWheelView(title: "Highlights", pickerTarget: .colorWheelHighlight, store: store, x: $store.recipe.wheelHighX, y: $store.recipe.wheelHighY, luma: $store.recipe.wheelHighLuma, onInteractive: { store.renderPreview(isInteractive: true) }, onCommit: { store.renderPreview(isInteractive: false) })
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSNotification.Name("SetAllInspectorSections"))) { note in
            if let open = note.object as? Bool { expanded = open }
        }
    }
}
