import SwiftUI
import CoreImage
import CoreImage.CIFilterBuiltins

final class AdvancedColorCubeCache: @unchecked Sendable {
    static let shared = AdvancedColorCubeCache()
    static let size = 24
    private let cache = NSCache<NSString, NSData>()
    private init() { cache.countLimit = 12 }

    func cube(slices: [ColorSlice], isolateIndex: Int?) -> Data {
        let sig = slices.map { String(format: "%d:%.4f:%.3f:%.3f:%.3f:%.3f:%.3f", $0.enabled ? 1 : 0, $0.targetHue, $0.smoothness, $0.uniformity, $0.hueShift, $0.satShift, $0.lumShift) }.joined(separator: "|") + "#\(isolateIndex ?? -1)"
        if let hit = cache.object(forKey: sig as NSString) { return hit as Data }
        let sz = Self.size; var cube = [Float](repeating: 0, count: sz * sz * sz * 4); var idx = 0
        for b in 0..<sz { let fb = Double(b) / Double(sz - 1)
            for g in 0..<sz { let fg = Double(g) / Double(sz - 1)
                for r in 0..<sz { let fr = Double(r) / Double(sz - 1)
                    var rr = fr, gg = fg, bb = fb
                    let luma = 0.2126 * fr + 0.7152 * fg + 0.0722 * fb
                    let activeList = (isolateIndex != nil && slices.indices.contains(isolateIndex!)) ? [slices[isolateIndex!]] : slices.filter { $0.enabled }
                    for sl in activeList {
                        if isolateIndex == nil && abs(sl.uniformity) <= 0.005 && abs(sl.hueShift) <= 0.005 && abs(sl.satShift) <= 0.005 && abs(sl.lumShift) <= 0.005 { continue }
                        let maxC = max(rr, gg, bb), minC = min(rr, gg, bb), delta = maxC - minC
                        guard delta > 0.0005 else { if isolateIndex != nil { rr = luma; gg = luma; bb = luma }; continue }
                        let l = (maxC + minC) * 0.5, s = min(1.0, delta / max(1e-6, 1.0 - abs(2.0 * l - 1.0)))
                        var h = maxC == rr ? 60.0 * ((gg - bb) / delta).truncatingRemainder(dividingBy: 6.0) : (maxC == gg ? 60.0 * (((bb - rr) / delta) + 2.0) : 60.0 * (((rr - gg) / delta) + 4.0))
                        if h < 0 { h += 360.0 }
                        let centerDeg = sl.targetHue * 360.0, widthDeg = max(8.0, min(90.0, 12.0 + sl.smoothness * 68.0))
                        var dist = h - centerDeg; if dist > 180.0 { dist -= 360.0 } else if dist < -180.0 { dist += 360.0 }
                        let w = abs(dist) < widthDeg ? (0.5 * (1.0 + cos(Double.pi * abs(dist) / widthDeg)) * min(1.0, s / 0.12)) : 0.0
                        if isolateIndex != nil { rr = luma + (fr - luma) * w; gg = luma + (fg - luma) * w; bb = luma + (fb - luma) * w; break }
                        guard w > 0.0001 else { continue }
                        var nH = (h - dist * sl.uniformity * 0.75 * w + sl.hueShift * 35.0 * w).truncatingRemainder(dividingBy: 360.0); if nH < 0 { nH += 360.0 }
                        let nS = max(0.0, min(1.0, s * (1.0 + sl.satShift * w))), nL = max(0.0, min(1.0, l + sl.lumShift * 0.35 * w * s))
                        let c = (1.0 - abs(2.0 * nL - 1.0)) * nS, x = c * (1.0 - abs((nH / 60.0).truncatingRemainder(dividingBy: 2.0) - 1.0)), m = nL - c * 0.5
                        let sec = min(5, Int(nH / 60.0))
                        let (r1, g1, b1): (Double, Double, Double) = sec == 0 ? (c,x,0) : sec == 1 ? (x,c,0) : sec == 2 ? (0,c,x) : sec == 3 ? (0,x,c) : sec == 4 ? (x,0,c) : (c,0,x)
                        rr = max(0, min(1, r1 + m)); gg = max(0, min(1, g1 + m)); bb = max(0, min(1, b1 + m))
                    }
                    cube[idx] = Float(rr); cube[idx+1] = Float(gg); cube[idx+2] = Float(bb); cube[idx+3] = 1.0; idx += 4
                }
            }
        }
        let d = Data(bytes: cube, count: cube.count * MemoryLayout<Float>.size); cache.setObject(d as NSData, forKey: sig as NSString); return d
    }
}

extension EditRecipe {
    var effectiveColorSlices: [ColorSlice] {
        if !colorSlices.isEmpty { return colorSlices }
        return [ColorSlice(enabled: true, targetHue: skinTargetHue, smoothness: skinSmoothness, uniformity: skinUniformity, hueShift: skinHueShift, satShift: skinSatShift, lumShift: skinLumShift)]
    }
}

extension LibraryStore {
    nonisolated func applyPrecisionAndColorTools(to input: CIImage, recipe: EditRecipe, focusMask: Bool, rangeMask: Bool = false, selectedSliceIdx: Int = 0) -> CIImage {
        var out = input; var ext = out.extent
        if abs(recipe.keystoneVertical) > 0.004 || abs(recipe.keystoneHorizontal) > 0.004 {
            let vShift = CGFloat(recipe.keystoneVertical) * ext.width * 0.18; let hShift = CGFloat(recipe.keystoneHorizontal) * ext.height * 0.18
            let persp = CIFilter.perspectiveTransform(); persp.inputImage = out
            persp.topLeft = CGPoint(x: ext.minX + max(0, vShift), y: ext.maxY - max(0, hShift))
            persp.topRight = CGPoint(x: ext.maxX - max(0, vShift), y: ext.maxY - max(0, -hShift))
            persp.bottomLeft = CGPoint(x: ext.minX + max(0, -vShift), y: ext.minY + max(0, hShift))
            persp.bottomRight = CGPoint(x: ext.maxX - max(0, -vShift), y: ext.minY + max(0, -hShift))
            if let pOut = persp.outputImage { out = pOut.transformed(by: CGAffineTransform(translationX: ext.origin.x - pOut.extent.origin.x, y: ext.origin.y - pOut.extent.origin.y)); ext = out.extent }
        }
        if abs(recipe.lumaContrast) > 0.005 {
            let contrasted = out.applyingFilter("CIColorControls", parameters: [kCIInputContrastKey: 1.0 + recipe.lumaContrast * 0.45, kCIInputBrightnessKey: -recipe.lumaContrast * 0.18, kCIInputSaturationKey: 1.0]).cropped(to: ext)
            let blend = CIFilter.luminosityBlendMode(); blend.inputImage = contrasted; blend.backgroundImage = out
            if let lOut = blend.outputImage?.cropped(to: ext) { out = lOut }
        }
        let slices = recipe.effectiveColorSlices
        let hasColor = slices.contains { $0.enabled && (abs($0.uniformity) > 0.005 || abs($0.hueShift) > 0.005 || abs($0.satShift) > 0.005 || abs($0.lumShift) > 0.005) }
        if rangeMask || hasColor {
            let iso: Int? = rangeMask ? min(max(0, selectedSliceIdx), max(0, slices.count - 1)) : nil
            let data = AdvancedColorCubeCache.shared.cube(slices: slices, isolateIndex: iso)
            if let f = CIFilter(name: "CIColorCube") {
                let gammaIn = out.applyingFilter("CIGammaAdjust", parameters: ["inputPower": 1.0 / 2.2])
                f.setValue(AdvancedColorCubeCache.size, forKey: "inputCubeDimension"); f.setValue(data, forKey: "inputCubeData"); f.setValue(gammaIn, forKey: kCIInputImageKey)
                if let rawRes = f.outputImage?.cropped(to: ext) {
                    out = rawRes.applyingFilter("CIGammaAdjust", parameters: ["inputPower": 2.2])
                }
            }
        }
        if focusMask {
            let edges = out.applyingFilter("CIEdges", parameters: [kCIInputIntensityKey: 4.5])
                .applyingFilter("CIColorThreshold", parameters: ["inputThreshold": 0.42])
                .cropped(to: ext)
            let greenTint = CIImage(color: CIColor(red: 0.1, green: 0.95, blue: 0.25, alpha: 0.75)).cropped(to: ext)
            let blend = CIFilter.blendWithMask()
            blend.inputImage = greenTint.composited(over: out)
            blend.backgroundImage = out
            blend.maskImage = edges
            if let fOut = blend.outputImage?.cropped(to: ext) { out = fOut }
        }
        return out
    }
}

struct CaptureOneColorWheelView: View {
    @Binding var targetHue: Double
    var smoothness: Double
    var onChanged: (Bool) -> Void

    var body: some View {
        GeometryReader { geo in
            let sz = min(geo.size.width, geo.size.height)
            let r = sz * 0.5
            let center = CGPoint(x: geo.size.width * 0.5, y: geo.size.height * 0.5)
            let halfDeg = max(10.0, min(85.0, 12.0 + smoothness * 68.0))
            let a1 = Angle.degrees(targetHue * 360.0 - halfDeg)
            let a2 = Angle.degrees(targetHue * 360.0 + halfDeg)

            ZStack {
                Circle()
                    .fill(AngularGradient(gradient: Gradient(colors: stride(from: 0.0, through: 1.0, by: 0.05).map { Color(hue: $0, saturation: 0.9, brightness: 0.95) }), center: .center))
                    .opacity(0.18)

                Path { p in
                    p.move(to: center)
                    p.addArc(center: center, radius: r - 2, startAngle: a1, endAngle: a2, clockwise: false)
                    p.closeSubpath()
                }
                .fill(AngularGradient(gradient: Gradient(colors: stride(from: 0.0, through: 1.0, by: 0.05).map { Color(hue: $0, saturation: 0.92, brightness: 0.96) }), center: .center))
                .opacity(0.65)

                Circle()
                    .strokeBorder(AngularGradient(gradient: Gradient(colors: stride(from: 0.0, through: 1.0, by: 0.05).map { Color(hue: $0, saturation: 0.95, brightness: 0.98) }), center: .center), lineWidth: 3.5)

                Path { p in
                    let rad1 = CGFloat(a1.radians), rad2 = CGFloat(a2.radians)
                    p.move(to: CGPoint(x: center.x + cos(rad1) * (r - 2), y: center.y + sin(rad1) * (r - 2)))
                    p.addLine(to: center)
                    p.addLine(to: CGPoint(x: center.x + cos(rad2) * (r - 2), y: center.y + sin(rad2) * (r - 2)))
                }
                .stroke(Color.white.opacity(0.75), lineWidth: 1.2)

                let midRad = CGFloat(Angle.degrees(targetHue * 360.0).radians)
                Circle()
                    .fill(Color(hue: targetHue, saturation: 0.85, brightness: 1.0))
                    .frame(width: 7, height: 7)
                    .overlay(Circle().stroke(Color.white, lineWidth: 1))
                    .position(x: center.x + cos(midRad) * (r * 0.56), y: center.y + sin(midRad) * (r * 0.56))
            }
            .contentShape(Circle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { v in
                let dx = v.location.x - center.x, dy = v.location.y - center.y
                var deg = atan2(dy, dx) * 180.0 / .pi
                if deg < 0 { deg += 360.0 }
                targetHue = deg / 360.0
                onChanged(true)
            }.onEnded { _ in onChanged(false) })
        }
        .frame(width: 126, height: 126)
    }
}

struct PrecisionAndColorEditorCard: View {
    @ObservedObject var store: LibraryStore
    @Binding var expanded: Bool
    @State private var stashed: EditRecipe? = nil
    @State private var colorTab: Int = 0 // 0: Basic, 1: Advanced, 2: Skin Tone

    private static let defaultPalette: [ColorSlice] = [
        ColorSlice(enabled: true, targetHue: 0.86, smoothness: 0.22), // Magenta
        ColorSlice(enabled: true, targetHue: 0.67, smoothness: 0.22), // Blue
        ColorSlice(enabled: true, targetHue: 0.52, smoothness: 0.22), // Cyan
        ColorSlice(enabled: true, targetHue: 0.34, smoothness: 0.22), // Green
        ColorSlice(enabled: true, targetHue: 0.14, smoothness: 0.22), // Yellow
        ColorSlice(enabled: true, targetHue: 0.02, smoothness: 0.22)  // Red
    ]

    private var slices: [ColorSlice] {
        let cur = store.recipe.effectiveColorSlices
        return cur.count <= 1 ? Self.defaultPalette : cur
    }
    private var safeIndex: Int { min(max(0, store.selectedColorSliceIndex), max(0, slices.count - 1)) }
    private var isActive: Bool {
        store.showFocusMask || store.showColorRangeMask || abs(store.recipe.lumaContrast) > 0.005 || abs(store.recipe.keystoneVertical) > 0.004 || abs(store.recipe.keystoneHorizontal) > 0.004 ||
        slices.contains { $0.enabled && (abs($0.uniformity) > 0.005 || abs($0.hueShift) > 0.005 || abs($0.satShift) > 0.005 || abs($0.lumShift) > 0.005) }
    }
    private func ensureInit() {
        if store.recipe.colorSlices.count <= 1 { store.recipe.colorSlices = Self.defaultPalette }
        if store.selectedColorSliceIndex >= store.recipe.colorSlices.count { store.selectedColorSliceIndex = 0 }
    }
    private func syncLegacy() {
        let idx = safeIndex
        guard store.recipe.colorSlices.indices.contains(idx) else { return }
        let f = store.recipe.colorSlices[idx]
        store.recipe.skinTargetHue = f.targetHue; store.recipe.skinSmoothness = f.smoothness; store.recipe.skinUniformity = f.uniformity; store.recipe.skinHueShift = f.hueShift; store.recipe.skinSatShift = f.satShift; store.recipe.skinLumShift = f.lumShift
    }
    private func bind<T>(_ kp: WritableKeyPath<ColorSlice, T>, _ fb: T) -> Binding<T> {
        Binding(get: { let c = slices; let i = safeIndex; return c.indices.contains(i) ? c[i][keyPath: kp] : fb },
                set: { ensureInit(); let i = safeIndex; guard store.recipe.colorSlices.indices.contains(i) else { return }; store.recipe.colorSlices[i][keyPath: kp] = $0; syncLegacy() })
    }
    private func c1Slider(_ title: String, value: Binding<Double>, range: ClosedRange<Double>, displayScale: Double) -> some View {
        HStack(spacing: 6) {
            Text(title).font(.system(size: 11)).foregroundColor(.white.opacity(0.85)).frame(width: 72, alignment: .trailing)
            Slider(value: value, in: range) { editing in
                store.renderPreview(isInteractive: editing)
            }
            .controlSize(.mini).tint(.white.opacity(0.75))
            Text(String(format: "%.0f", value.wrappedValue * displayScale))
                .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                .foregroundColor(.white).frame(width: 34, height: 18)
                .background(RoundedRectangle(cornerRadius: 3).fill(Color.black.opacity(0.55)))
        }
    }

    var body: some View {
        let cur = slices; let idx = safeIndex; let active = cur[idx]
        ApplePhotosSection(title: L("Color Editor & Precision"), systemImage: "viewfinder.circle.fill", isActive: isActive, isExpanded: $expanded, onReset: {
            stashed = nil; store.showFocusMask = false; store.showColorRangeMask = false; store.recipe.lumaContrast = 0; store.recipe.keystoneVertical = 0; store.recipe.keystoneHorizontal = 0; store.recipe.colorSlices = Self.defaultPalette; store.selectedColorSliceIndex = 0; syncLegacy(); store.renderPreview()
        }, onToggleActive: {
            if isActive { stashed = store.recipe; store.showFocusMask = false; store.showColorRangeMask = false; store.recipe.lumaContrast = 0; store.recipe.keystoneVertical = 0; store.recipe.keystoneHorizontal = 0; ensureInit(); for i in store.recipe.colorSlices.indices { store.recipe.colorSlices[i].uniformity = 0; store.recipe.colorSlices[i].hueShift = 0; store.recipe.colorSlices[i].satShift = 0; store.recipe.colorSlices[i].lumShift = 0 }; syncLegacy() }
            else if let r = stashed { store.recipe.lumaContrast = r.lumaContrast; store.recipe.keystoneVertical = r.keystoneVertical; store.recipe.keystoneHorizontal = r.keystoneHorizontal; store.recipe.colorSlices = r.effectiveColorSlices; syncLegacy() }
            store.renderPreview()
        }) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 0) {
                    ForEach([(0, "Basic"), (1, "Advanced"), (2, "Skin Tone")], id: \.0) { tIdx, label in
                        Button(action: {
                            colorTab = tIdx
                            if tIdx == 2 { ensureInit(); store.recipe.colorSlices[idx].targetHue = 0.07; syncLegacy(); store.renderPreview() }
                        }) {
                            Text(L(label))
                                .font(.system(size: 11, weight: colorTab == tIdx ? .semibold : .regular))
                                .foregroundColor(colorTab == tIdx ? .orange : .white.opacity(0.65))
                                .frame(maxWidth: .infinity).padding(.vertical, 5)
                                .background(colorTab == tIdx ? Color.white.opacity(0.08) : Color.clear)
                        }.buttonStyle(.plain)
                    }
                }
                .overlay(Rectangle().frame(height: 1).foregroundColor(.white.opacity(0.12)), alignment: .bottom)

                ZStack(alignment: .bottomTrailing) {
                    CaptureOneColorWheelView(targetHue: bind(\.targetHue, 0.52), smoothness: active.smoothness) { interactive in
                        store.renderPreview(isInteractive: interactive)
                    }
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 4)

                    Button(action: {
                        store.isPickingTargetColor.toggle()
                        if store.isPickingTargetColor { store.isPickingWhiteBalance = false; store.isPickingHSLColor = false; store.activeBrushTool = 0 }
                    }) {
                        Image(systemName: "eyedropper")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundColor(store.isPickingTargetColor ? .black : .orange)
                            .padding(6)
                            .background(RoundedRectangle(cornerRadius: 5).fill(store.isPickingTargetColor ? Color.orange : Color.white.opacity(0.10)))
                    }.buttonStyle(.plain).help(L("Pick Color from Image"))
                }

                c1Slider(L("Smoothness"), value: bind(\.smoothness, 0.22), range: 0.02...1.0, displayScale: 100)
                c1Slider(L("Hue"), value: bind(\.hueShift, 0.0), range: -1.0...1.0, displayScale: 35)
                c1Slider(L("Saturation"), value: bind(\.satShift, 0.0), range: -1.0...1.0, displayScale: 100)
                c1Slider(L("Lightness"), value: bind(\.lumShift, 0.0), range: -1.0...1.0, displayScale: 100)
                if colorTab == 2 {
                    c1Slider(L("Uniformity"), value: bind(\.uniformity, 0.0), range: -1.0...1.0, displayScale: 100)
                }

                HStack(spacing: 4) {
                    Spacer().frame(width: 44)
                    Text("ΔH").frame(width: 42); Text("ΔS").frame(width: 42); Text("ΔL").frame(width: 42)
                    Spacer()
                    if colorTab == 1 {
                        Button(action: { ensureInit(); store.recipe.colorSlices.append(ColorSlice(targetHue: (active.targetHue + 0.12).truncatingRemainder(dividingBy: 1.0))); store.selectedColorSliceIndex = store.recipe.colorSlices.count - 1; syncLegacy(); store.renderPreview() }) {
                            Image(systemName: "plus").font(.system(size: 10, weight: .bold))
                        }.buttonStyle(.plain)
                    }
                }
                .font(.system(size: 10, weight: .semibold)).foregroundColor(.secondary)

                VStack(spacing: 1) {
                    ForEach(Array(cur.enumerated()), id: \.element.id) { i, sl in
                        HStack(spacing: 6) {
                            Toggle("", isOn: Binding(get: { sl.enabled }, set: { v in ensureInit(); store.recipe.colorSlices[i].enabled = v; syncLegacy(); store.renderPreview() }))
                                .toggleStyle(.checkbox).labelsHidden().controlSize(.mini).tint(.orange)
                            Circle().fill(Color(hue: sl.targetHue, saturation: 0.85, brightness: 0.92)).frame(width: 12, height: 12)
                                .overlay(Circle().stroke(Color.white.opacity(0.45), lineWidth: 0.8))
                            Text(String(format: "%.1f", sl.hueShift * 35.0)).frame(width: 42)
                            Text(String(format: "%.1f", sl.satShift * 100.0)).frame(width: 42)
                            Text(String(format: "%.1f", sl.lumShift * 100.0)).frame(width: 42)
                            Spacer()
                        }
                        .font(.system(size: 10.5, weight: i == idx ? .bold : .regular, design: .monospaced))
                        .foregroundColor(i == idx ? .white : .white.opacity(0.75))
                        .padding(.horizontal, 6).padding(.vertical, 3.5)
                        .background(RoundedRectangle(cornerRadius: 4).fill(i == idx ? Color.white.opacity(0.24) : Color.clear))
                        .contentShape(Rectangle())
                        .onTapGesture { store.selectedColorSliceIndex = i; if store.showColorRangeMask { store.renderPreview() } }
                    }
                }
                .background(RoundedRectangle(cornerRadius: 5).fill(Color.black.opacity(0.32)))

                Toggle(isOn: $store.showColorRangeMask) {
                    Text(L("View selected color range")).font(.system(size: 11))
                }
                .toggleStyle(.checkbox).controlSize(.small).tint(.orange)
                .onChange(of: store.showColorRangeMask) { _, _ in store.renderPreview() }

                let afterHue = (active.targetHue + active.hueShift * 0.1 + 1.0).truncatingRemainder(dividingBy: 1.0)
                let afterSat = max(0.05, min(1.0, 0.78 * (1.0 + active.satShift * 0.6)))
                let afterBri = max(0.15, min(1.0, 0.75 + active.lumShift * 0.25))
                HStack(spacing: 2) {
                    Rectangle().fill(Color(hue: active.targetHue, saturation: 0.78, brightness: 0.75)).frame(height: 22)
                    Rectangle().fill(Color(hue: afterHue, saturation: afterSat, brightness: afterBri)).frame(height: 22)
                }
                .clipShape(RoundedRectangle(cornerRadius: 4))
                .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color.white.opacity(0.25), lineWidth: 0.8))

                Divider().opacity(0.3)
                Toggle(L("Focus Mask"), isOn: $store.showFocusMask).toggleStyle(.switch).controlSize(.small).onChange(of: store.showFocusMask) { _, _ in store.renderPreview() }
                ApplePhotosGraySlider(title: L("Luma Curve"), value: $store.recipe.lumaContrast, range: -1...1, defaultValue: 0, onInteractive: { store.renderPreview(isInteractive: true) }, onCommit: { store.renderPreview() })
                ApplePhotosGraySlider(title: L("Vertical Keystone"), value: $store.recipe.keystoneVertical, range: -1...1, defaultValue: 0, onInteractive: { store.renderPreview(isInteractive: true) }, onCommit: { store.renderPreview() })
                ApplePhotosGraySlider(title: L("Horizontal Keystone"), value: $store.recipe.keystoneHorizontal, range: -1...1, defaultValue: 0, onInteractive: { store.renderPreview(isInteractive: true) }, onCommit: { store.renderPreview() })
            }
        }.onReceive(NotificationCenter.default.publisher(for: NSNotification.Name("SetAllInspectorSections"))) { if let open = $0.object as? Bool { expanded = open } }
    }
}
