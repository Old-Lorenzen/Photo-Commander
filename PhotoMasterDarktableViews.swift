import SwiftUI
import Photos
import CoreImage

extension DarktableEmbeddedEngine {
    func syncSchemaValues() {
        let s = DarktableSchemaStore.shared
        s.setValue(mod: "exposure", field: "exposure", exposureEV)
        s.setValue(mod: "exposure", field: "black", -blackLevel)
        s.setValue(mod: "agx", field: "curve_contrast_around_pivot", 3.0 * contrast)
        s.setValue(mod: "sigmoid", field: "middle_grey_contrast", 1.5 * contrast)
        s.setValue(mod: "sigmoid", field: "contrast_skewness", (toneHighlights - toneShadows) * 0.5)
        s.setValue(mod: "filmicrgb", field: "white_point_source", max(0.5, 4.0 - toneHighlights * 2.5))
        s.setValue(mod: "filmicrgb", field: "black_point_source", min(-0.5, -8.0 - toneShadows * 4.0))
        // colorbalancergb schema values are updated directly by dtSchemaRow sliders
        s.setValue(mod: "diffuse", field: "sharpness", min(1.0, diffuseSharpen * 0.5))
        s.setValue(mod: "diffuse", field: "iterations", diffuseSharpen > 0.01 ? max(1.0, (diffuseSharpen * 8.0).rounded()) : 1.0)
        s.setValue(mod: "vignette", field: "scale", max(0.0, 80.0 - vignetteScale * 55.0))
    }

    func syncAndRender(_ store: LibraryStore, interactive: Bool = true) {
        store.isDraggingAdjustment = interactive
        if store.showMaskOverlay { store.showMaskOverlay = false; store.gcObjectMaskOverlay = nil }
        let on: (String) -> Bool = { self.enabledModules.contains($0) }
        var r = store.recipe
        // If the crop module was reset/disabled, also clear crop geometry. resetModuleState()
        // runs before sync and cannot safely mutate store.recipe here.
        if !on("crop") {
            r.cropX = 0; r.cropY = 0; r.cropW = 1; r.cropH = 1; r.cropZoom = 1
            r.gc.geometry.crop = nil
            cropInset = 0
        }
        r.gc.light.exposure = (on("exposure") ? exposureEV : 0.0) + (on("graduatednd") ? gradNDExposure * 0.4 : 0.0)
        r.gc.light.tone.blacks = on("exposure") ? -blackLevel : 0.0
        if on(activeToneMapper) {
            r.gc.light.tone.contrast = contrast
            r.gc.light.tone.highlights = toneHighlights + eqHighlights * 0.5
            r.gc.light.tone.shadows = toneShadows + eqShadows * 0.5
            r.gc.light.tone.midtones = toneMidtones + eqMidtones * 0.4
        } else {
            r.gc.light.tone.contrast = 1.0; r.gc.light.tone.highlights = 0; r.gc.light.tone.shadows = 0; r.gc.light.tone.midtones = 0
        }
        if on("rgbcurve") {
            r.curveShadows = curveShadows
            r.curveMidtones = curveMidtones
            r.curveHighlights = curveHighlights
        } else {
            r.curveShadows = 0.25; r.curveMidtones = 0.50; r.curveHighlights = 0.75
        }
        if on("channelmixerrgb") && (abs(temperatureK - 5500.0) > 5.0 || abs(tintValue) > 0.5) {
            r.gc.white_balance.mode = "custom"
            r.gc.white_balance.temperature = min(12000, max(2000, temperatureK))
            r.gc.white_balance.tint = min(0.05, max(-0.05, tintValue / 2000.0))
        } else {
            r.gc.white_balance = RenderEdit.GcWhiteBalance()
        }
        let s = DarktableSchemaStore.shared
        var sx = 0.0, sy = 0.0, sLum = 0.0, mx = 0.0, my = 0.0, mLum = 0.0, hx = 0.0, hy = 0.0, hLum = 0.0
        if on("colorbalancergb") {
            let cbVib = s.value(mod: "colorbalancergb", field: "vibrance", fallback: vibrance)
            let cbChr = s.value(mod: "colorbalancergb", field: "chroma_global", fallback: chromaGlobal) + (s.value(mod: "colorbalancergb", field: "chroma_shadows", fallback: 0) + s.value(mod: "colorbalancergb", field: "chroma_midtones", fallback: 0) + s.value(mod: "colorbalancergb", field: "chroma_highlights", fallback: 0)) * 0.35
            let cbSat = s.value(mod: "colorbalancergb", field: "saturation_global", fallback: saturationGlobal) + (s.value(mod: "colorbalancergb", field: "saturation_shadows", fallback: 0) + s.value(mod: "colorbalancergb", field: "saturation_midtones", fallback: 0) + s.value(mod: "colorbalancergb", field: "saturation_highlights", fallback: 0)) * 0.35
            let cbBri = s.value(mod: "colorbalancergb", field: "brilliance_global", fallback: 0) + (s.value(mod: "colorbalancergb", field: "brilliance_shadows", fallback: brillianceShadows) + s.value(mod: "colorbalancergb", field: "brilliance_midtones", fallback: brillianceMidtones) + s.value(mod: "colorbalancergb", field: "brilliance_highlights", fallback: brillianceHighlights)) / 3.0
            let cbCon = s.value(mod: "colorbalancergb", field: "contrast", fallback: 0)
            let cbHue = s.value(mod: "colorbalancergb", field: "hue_angle", fallback: 0)
            r.gc.color.vibrance = cbVib + cbChr + (on("velvia") ? velviaStrength * 0.6 : 0.0)
            r.gc.color.saturation = cbSat + (on("colorequal") ? colorEqSat : 0.0)
            r.gc.light.tone.whites = cbBri
            r.gc.light.tone.contrast *= (1.0 + cbCon * 0.5)
            func chToXY(_ c: Double, _ hDeg: Double) -> (Double, Double) {
                let rad = (90.0 - hDeg) * .pi / 180.0
                return (c * cos(rad), -c * sin(rad))
            }
            let (gX, gY) = chToXY(s.value(mod: "colorbalancergb", field: "global_C", fallback: 0), s.value(mod: "colorbalancergb", field: "global_H", fallback: 0))
            let glY = s.value(mod: "colorbalancergb", field: "global_Y", fallback: 0)
            let (sX0, sY0) = chToXY(s.value(mod: "colorbalancergb", field: "shadows_C", fallback: 0), s.value(mod: "colorbalancergb", field: "shadows_H", fallback: 0))
            let (mX0, mY0) = chToXY(s.value(mod: "colorbalancergb", field: "midtones_C", fallback: 0), s.value(mod: "colorbalancergb", field: "midtones_H", fallback: 0))
            let (hX0, hY0) = chToXY(s.value(mod: "colorbalancergb", field: "highlights_C", fallback: 0), s.value(mod: "colorbalancergb", field: "highlights_H", fallback: 0))
            sx = sX0 + gX; sy = sY0 + gY; sLum = s.value(mod: "colorbalancergb", field: "shadows_Y", fallback: 0) + glY
            mx = mX0 + gX; my = mY0 + gY; mLum = s.value(mod: "colorbalancergb", field: "midtones_Y", fallback: 0) + glY
            hx = hX0 + gX; hy = hY0 + gY; hLum = s.value(mod: "colorbalancergb", field: "highlights_Y", fallback: 0) + glY
            if abs(cbHue) > 0.5 {
                let (hueX, hueY) = chToXY(min(0.65, abs(cbHue) / 180.0 * 0.65), cbHue >= 0 ? cbHue : 360.0 + cbHue)
                mx += hueX; my += hueY
            }
        } else {
            r.gc.color.vibrance = 0; r.gc.color.saturation = 0.0; r.gc.light.tone.whites = 0
        }
        if on("splittoning") && abs(splitWarmth) > 0.005 {
            sx += -splitWarmth * 0.25; sy += -splitWarmth * 0.15; hx += splitWarmth * 0.28; hy += splitWarmth * 0.18
        }
        r.colorBalanceEnabled = hypot(sx, sy) > 0.002 || hypot(mx, my) > 0.002 || hypot(hx, hy) > 0.002 || abs(sLum) > 0.002 || abs(mLum) > 0.002 || abs(hLum) > 0.002
        r.cbShadowsX = sx; r.cbShadowsY = sy; r.cbShadowsLum = sLum
        r.cbMidtonesX = mx; r.cbMidtonesY = my; r.cbMidtonesLum = mLum
        r.cbHighlightsX = hx; r.cbHighlightsY = hy; r.cbHighlightsLum = hLum
        r.edgeSharpen = on("diffuse") ? diffuseSharpen : 0.0
        r.definition = (on("bilat") ? localContrast : 0.0) + (on("atrous") ? atrousClarity : 0.0)
        let schemaHaze = s.value(mod: "hazeremoval", field: "strength", fallback: 0.0)
        r.dehaze = on("hazeremoval") ? (abs(hazeStrength) > 0.001 ? hazeStrength : schemaHaze) : 0.0
        r.defringePurple = on("hazeremoval") ? defringeAmount : 0.0
        r.defringeGreen = on("hazeremoval") ? defringeAmount * 0.6 : 0.0
        let activeDenoiseLuma = max(on("denoiseprofile") ? denoiseLuma : 0.0, max(on("rawdenoise") ? rawDenoiseThresh : 0.0, on("ai_denoise") ? aiDenoiseLuma : 0.0))
        let activeDenoiseChroma = on("denoiseprofile") ? denoiseChroma : 0.0
        r.gc.noise.enabled = (activeDenoiseLuma > 0.01 || activeDenoiseChroma > 0.01)
        if r.gc.noise.learned == "off" && r.gc.noise.enabled { r.gc.noise.learned = "balanced" }
        r.gc.noise.learned_strength = activeDenoiseLuma; r.gc.noise.learned_chroma_strength = activeDenoiseChroma
        if on("ashift") {
            r.straightenAngle = rotationDeg
            r.gc.geometry.angle = rotationDeg
            r.flipH = flipH
        } else {
            let preservedAngle = abs(r.gc.geometry.angle) > 0.01 ? r.gc.geometry.angle : r.straightenAngle
            r.straightenAngle = preservedAngle
            r.gc.geometry.angle = preservedAngle
        }
        if on("crop") {
            let expectedInset = max(0.0, min(0.45, (1.0 - r.cropW) * 0.5))
            let isSymmetric = abs(r.cropX - r.cropY) <= 0.001 && abs(r.cropW - r.cropH) <= 0.001
            if isSymmetric && abs(cropInset - expectedInset) > 0.002 {
                let ins = cropInset
                r.cropX = ins; r.cropY = ins; r.cropW = max(0.1, 1.0 - ins * 2.0); r.cropH = max(0.1, 1.0 - ins * 2.0)
            }
        } else if cropInset > 0.001 {
            r.cropX = 0; r.cropY = 0; r.cropW = 1; r.cropH = 1
        }
        if r.cropW < 0.999 || r.cropH < 0.999 || r.cropX > 0.001 || r.cropY > 0.001 {
            r.gc.geometry.crop = RenderEdit.GcCrop(x: r.cropX, y: r.cropY, w: r.cropW, h: r.cropH)
        } else {
            r.gc.geometry.crop = nil
        }
        r.gc.lens.enabled = on("lens"); r.gc.lens.manual = distortionK1; r.gc.lens.ca_red = caRed; r.gc.lens.ca_blue = caBlue
        r.vignette = on("vignette") ? vignetteScale : 0.0
        r.bwEnabled = on("monochrome") && bwEnabled
        let hasLight = abs(r.gc.light.exposure) > 0.001 || abs(r.gc.light.tone.contrast - 1.0) > 0.001 || abs(r.gc.light.tone.highlights) > 0.001 || abs(r.gc.light.tone.midtones) > 0.001 || abs(r.gc.light.tone.shadows) > 0.001 || abs(r.gc.light.tone.whites) > 0.001 || abs(r.gc.light.tone.blacks) > 0.001
        r.gc.light.enabled = hasLight
        store.recipe = r
        if !interactive { syncSchemaValues() }
        store.superResScale = aiUpscale2x ? 2 : 1

        // Instant local preview; run RAW C-pixelpipe only once the edit settles.
        store.renderPreview(isInteractive: interactive)
        pendingCLIWork?.cancel()
        cliGeneration &+= 1
    }

    func loadFromRecipe(_ r: EditRecipe) {
        exposureEV = r.gc.light.exposure
        blackLevel = max(0.0, -r.gc.light.tone.blacks)
        contrast = r.gc.light.tone.contrast
        toneHighlights = r.gc.light.tone.highlights
        toneMidtones = r.gc.light.tone.midtones
        toneShadows = r.gc.light.tone.shadows
        eqShadows = 0; eqMidtones = 0; eqHighlights = 0
        curveShadows = r.curveShadows
        curveMidtones = r.curveMidtones
        curveHighlights = r.curveHighlights
        if r.gc.white_balance.mode == "custom", let t = r.gc.white_balance.temperature {
            temperatureK = t
            tintValue = (r.gc.white_balance.tint ?? 0.0) * 2000.0
        } else {
            temperatureK = 5500.0
            tintValue = 0.0
        }
        vibrance = r.gc.color.vibrance
        chromaGlobal = 0.0
        saturationGlobal = r.gc.color.saturation
        brillianceShadows = r.gc.light.tone.whites
        brillianceMidtones = r.gc.light.tone.whites
        brillianceHighlights = r.gc.light.tone.whites
        let schema = DarktableSchemaStore.shared
        for mod in schema.modules {
            for f in mod.fields { schema.setValue(mod: mod.id, field: f.name, f.default) }
        }
        schema.setValue(mod: "colorbalancergb", field: "vibrance", r.gc.color.vibrance)
        schema.setValue(mod: "colorbalancergb", field: "saturation_global", r.gc.color.saturation)
        schema.setValue(mod: "colorbalancergb", field: "brilliance_global", r.gc.light.tone.whites)
        func xyToCH(_ x: Double, _ y: Double) -> (Double, Double) {
            let c = hypot(x, y)
            if c < 0.001 { return (0.0, 0.0) }
            var deg = 90.0 - atan2(-y, x) * 180.0 / .pi
            if deg < 0 { deg += 360.0 }
            if deg >= 360.0 { deg -= 360.0 }
            return (min(1.0, c), deg)
        }
        let (sC, sH) = xyToCH(r.cbShadowsX, r.cbShadowsY)
        let (mC, mH) = xyToCH(r.cbMidtonesX, r.cbMidtonesY)
        let (hC, hH) = xyToCH(r.cbHighlightsX, r.cbHighlightsY)
        schema.setValue(mod: "colorbalancergb", field: "shadows_C", sC)
        schema.setValue(mod: "colorbalancergb", field: "shadows_H", sH)
        schema.setValue(mod: "colorbalancergb", field: "shadows_Y", r.cbShadowsLum)
        schema.setValue(mod: "colorbalancergb", field: "midtones_C", mC)
        schema.setValue(mod: "colorbalancergb", field: "midtones_H", mH)
        schema.setValue(mod: "colorbalancergb", field: "midtones_Y", r.cbMidtonesLum)
        schema.setValue(mod: "colorbalancergb", field: "highlights_C", hC)
        schema.setValue(mod: "colorbalancergb", field: "highlights_H", hH)
        schema.setValue(mod: "colorbalancergb", field: "highlights_Y", r.cbHighlightsLum)
        colorEqSat = 0; velviaStrength = 0
        splitWarmth = r.colorBalanceEnabled ? (r.cbHighlightsX / 0.28) : 0.0
        diffuseSharpen = r.edgeSharpen
        localContrast = r.definition
        atrousClarity = 0.0
        denoiseLuma = 0.0
        let noiseActive = r.gc.noise.enabled && r.gc.noise.learned != "off"
        denoiseChroma = noiseActive ? r.gc.noise.learned_chroma_strength : 0.0
        rawDenoiseThresh = 0.0
        aiDenoiseLuma = noiseActive ? r.gc.noise.learned_strength : 0.0
        hazeStrength = r.dehaze
        schema.setValue(mod: "hazeremoval", field: "strength", r.dehaze)
        defringeAmount = r.defringePurple
        rotationDeg = abs(r.gc.geometry.angle) > 0.01 ? r.gc.geometry.angle : r.straightenAngle
        flipH = r.flipH
        let isSymmetricInset = abs(r.cropX - r.cropY) < 0.001 && abs((1.0 - r.cropW) * 0.5 - r.cropX) < 0.001 && abs((1.0 - r.cropH) * 0.5 - r.cropY) < 0.001
        cropInset = isSymmetricInset ? r.cropX : 0.0
        distortionK1 = r.gc.lens.manual
        caRed = r.gc.lens.ca_red
        caBlue = r.gc.lens.ca_blue
        vignetteScale = r.vignette
        gradNDExposure = 0.0
        bwEnabled = r.bwEnabled
        aiUpscale2x = false
        historyEntries.removeAll()
        if abs(curveShadows - 0.25) > 0.002 || abs(curveMidtones - 0.50) > 0.002 || abs(curveHighlights - 0.75) > 0.002 {
            enabledModules.insert("rgbcurve")
        } else {
            enabledModules.remove("rgbcurve")
        }
        if r.gc.lens.enabled { enabledModules.insert("lens") } else { enabledModules.remove("lens") }
        if bwEnabled { enabledModules.insert("monochrome") } else { enabledModules.remove("monochrome") }
        if vignetteScale > 0.005 { enabledModules.insert("vignette") } else { enabledModules.remove("vignette") }
        if abs(splitWarmth) > 0.005 { enabledModules.insert("splittoning") } else { enabledModules.remove("splittoning") }
        if abs(hazeStrength) > 0.005 || defringeAmount > 0.005 { enabledModules.insert("hazeremoval") } else { enabledModules.remove("hazeremoval") }
        if abs(rotationDeg) > 0.01 || flipH { enabledModules.insert("ashift") } else { enabledModules.remove("ashift") }
        let hasAnyCrop = r.cropX > 0.001 || r.cropY > 0.001 || r.cropW < 0.999 || r.cropH < 0.999
        if hasAnyCrop { enabledModules.insert("crop") } else { enabledModules.remove("crop") }
        syncSchemaValues()
    }

    func resetAll(_ store: LibraryStore) {
        pendingCLIWork?.cancel(); cliGeneration &+= 1; lastCLIKey = ""
        exposureEV = 0; blackLevel = 0; contrast = 1.0; toneHighlights = 0; toneMidtones = 0; toneShadows = 0
        eqShadows = 0; eqMidtones = 0; eqHighlights = 0; curveShadows = 0.25; curveMidtones = 0.50; curveHighlights = 0.75; temperatureK = 5500; tintValue = 0
        vibrance = 0; chromaGlobal = 0; saturationGlobal = 0; brillianceShadows = 0; brillianceMidtones = 0; brillianceHighlights = 0
        colorEqHue = 0; colorEqSat = 0; velviaStrength = 0; splitWarmth = 0; diffuseSharpen = 0; localContrast = 0; atrousClarity = 0
        denoiseLuma = 0; denoiseChroma = 0; rawDenoiseThresh = 0; aiDenoiseLuma = 0; hazeStrength = 0; defringeAmount = 0; hotPixels = false
        rotationDeg = 0; flipH = false; cropInset = 0; distortionK1 = 0; caRed = 0; caBlue = 0
        vignetteScale = 0; filmGrain = 0; bloomStrength = 0; gradNDExposure = 0; bwEnabled = false; aiUpscale2x = false
        aiDenoiseNIND = false; aiRawDenoise = false; aiSubjectMask = false; aiSkyMask = false
        activeToneMapper = "agx"
        enabledModules = ["exposure", "agx", "colorbalancergb", "channelmixerrgb", "diffuse", "denoiseprofile", "lens", "demosaic", "colorin", "colorout"]
        historyEntries.removeAll(); statusLine = "RAW C-Engine + AI Ready"
        DarktableSchemaStore.shared.modules.forEach { mod in
            mod.fields.forEach { DarktableSchemaStore.shared.setValue(mod: mod.id, field: $0.name, $0.default) }
        }
        var clean = EditRecipe()
        clean.rating = store.recipe.rating
        clean.isRejected = store.recipe.isRejected
        clean.keywords = store.recipe.keywords
        store.recipe = clean
        var hadDenoise = false
        if let aid = store.selectedAsset?.localIdentifier {
            if let oldOut = store.rawForgeOverrides.removeValue(forKey: aid) {
                try? FileManager.default.removeItem(at: oldOut)
                store.lastRawKey = ""
                hadDenoise = true
            }
            store.resetVersionsForExternalChange(for: aid)
            UserDefaults.standard.set(store.rawForgeOverrides.mapValues { $0.path }, forKey: "rawForgeOverridesMap")
            store.editedThumbnails.removeValue(forKey: aid)
            EditPreviewCache.delete(for: aid)
            NotificationCenter.default.post(name: NSNotification.Name("RefreshAssetThumb"), object: aid)
        }
        store.revertToOriginal()
    }

    func resetModuleState(_ moduleID: String) {
        switch moduleID {
        case "exposure": exposureEV = 0; blackLevel = 0
        case "agx", "filmicrgb", "sigmoid": contrast = 1.0; toneHighlights = 0; toneMidtones = 0; toneShadows = 0
        case "toneequal": eqShadows = 0; eqMidtones = 0; eqHighlights = 0
        case "rgbcurve": curveShadows = 0.25; curveMidtones = 0.50; curveHighlights = 0.75
        case "channelmixerrgb": temperatureK = 5500; tintValue = 0
        case "colorbalancergb": vibrance = 0; chromaGlobal = 0; saturationGlobal = 0; brillianceShadows = 0; brillianceMidtones = 0; brillianceHighlights = 0
        case "colorequal", "velvia": colorEqSat = 0; velviaStrength = 0
        case "splittoning": splitWarmth = 0
        case "diffuse": diffuseSharpen = 0
        case "bilat", "atrous": localContrast = 0; atrousClarity = 0
        case "denoiseprofile": denoiseLuma = 0; denoiseChroma = 0
        case "rawdenoise": rawDenoiseThresh = 0
        case "ai_denoise": aiDenoiseLuma = 0
        case "hazeremoval": hazeStrength = 0; defringeAmount = 0
        case "ashift": rotationDeg = 0; flipH = false
        case "crop":
            cropInset = 0
            // Also clear the actual crop geometry; otherwise reset leaves a hidden crop active.
            // syncAndRender() copies store.recipe before applying module state.
        case "lens": distortionK1 = 0; caRed = 0; caBlue = 0
        case "vignette": vignetteScale = 0
        case "graduatednd": gradNDExposure = 0
        case "monochrome": bwEnabled = false
        case "ai_upscale": aiUpscale2x = false
        default: break
        }
    }
}

private struct DTActiveModuleIDKey: EnvironmentKey {
    static let defaultValue: String? = nil
}
extension EnvironmentValues {
    var dtModuleID: String? {
        get { self[DTActiveModuleIDKey.self] }
        set { self[DTActiveModuleIDKey.self] = newValue }
    }
}

struct DarktableModuleCard<Content: View>: View {
    let id: String; let title: String; @ObservedObject var dt: DarktableEmbeddedEngine; let store: LibraryStore; var forceShow: Bool = false
    @ObservedObject var schema = DarktableSchemaStore.shared
    @ObservedObject var vis = DarktableModuleVisibilityStore.shared
    @State private var expanded = true
    @ViewBuilder let content: () -> Content
    var isOn: Bool { dt.enabledModules.contains(id) }
    private var version: Int? { schema.spec(for: id)?.version }

    private func toggleModule() {
        if isOn { dt.enabledModules.remove(id) } else { dt.enabledModules.insert(id) }
        dt.syncAndRender(store, interactive: false)
    }

    private func resetModule() {
        if let spec = schema.spec(for: id) {
            for f in spec.fields { schema.setValue(mod: id, field: f.name, f.default) }
        }
        dt.resetModuleState(id)
        dt.enabledModules.remove(id)
        dt.syncAndRender(store, interactive: false)
    }

    var body: some View {
        if vis.isVisible(id) && (forceShow || !dt.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || true) {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 7) {
                Button(action: toggleModule) {
                    Image(systemName: isOn ? "power.circle.fill" : "power.circle")
                        .font(.system(size: 14))
                        .foregroundColor(isOn ? Color.orange : Color.secondary.opacity(0.7))
                }
                .buttonStyle(.plain)
                .help(isOn ? "Disable \(title)" : "Enable \(title)")

                HStack(spacing: 5) {
                    Text(title).font(.system(size: 11.5, weight: .semibold)).lineLimit(1)
                    if let v = version {
                        Text("v\(v)").font(.system(size: 8.5, weight: .medium, design: .monospaced))
                            .foregroundColor(.secondary.opacity(0.8))
                            .padding(.horizontal, 4).padding(.vertical, 1)
                            .background(Color.white.opacity(0.06), in: Capsule())
                    }
                }
                .foregroundColor(isOn ? .primary : .secondary)

                Spacer(minLength: 0)

                Menu {
                    Button("Reset \(title) Parameters") { resetModule() }
                    Button(isOn ? "Disable Module" : "Enable Module") { toggleModule() }
                    Button("Hide Module") {
                        vis.setVisible(id, false)
                        store.statusText = "Hid \(title) — restore anytime in Settings → Edit Modules"
                    }
                    Divider()
                    Text("RAW Engine pixelpipe module").font(.caption2)
                } label: {
                    Image(systemName: "ellipsis.circle").font(.system(size: 12)).foregroundColor(.secondary)
                }
                .menuStyle(.borderlessButton)
                .fixedSize()

                Button { withAnimation(.easeOut(duration: 0.14)) { expanded.toggle() } } label: {
                    Image(systemName: expanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 10, weight: .semibold)).foregroundColor(.secondary)
                }.buttonStyle(.plain)
            }
            if expanded {
                Divider().overlay(Color.white.opacity(0.07))
                content().environment(\.dtModuleID, id).opacity(isOn ? 1.0 : 0.48)
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 7)
        .background(Color(white: 0.175), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).stroke(Color.white.opacity(0.08), lineWidth: 0.8))
    }
}

}
