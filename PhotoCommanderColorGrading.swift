import SwiftUI
import CoreImage
import CoreImage.CIFilterBuiltins
import UniformTypeIdentifiers

final class CubeLUTCache: @unchecked Sendable {
    static let shared = CubeLUTCache()
    private var cache: [String: (dimension: Int, data: Data)] = [:]
    private let lock = NSLock()
    func loadCube(at path: String) -> (dimension: Int, data: Data)? {
        lock.lock(); if let hit = cache[path] { lock.unlock(); return hit }; lock.unlock()
        guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { return nil }
        var dim = 0; var floats: [Float] = []
        for raw in text.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") || line.hasPrefix("TITLE") || line.hasPrefix("DOMAIN_") { continue }
            if line.hasPrefix("LUT_3D_SIZE") {
                let parts = line.split(whereSeparator: { $0.isWhitespace })
                if parts.count >= 2, let d = Int(parts[1]), d >= 2, d <= 65 { dim = d; floats.reserveCapacity(d * d * d * 4) }
                continue
            }
            let nums = line.split(whereSeparator: { $0.isWhitespace }).compactMap { Float($0) }
            if nums.count >= 3 { floats.append(contentsOf: [nums[0], nums[1], nums[2], 1.0]) }
        }
        guard dim > 0, floats.count == dim * dim * dim * 4 else { return nil }
        let data = floats.withUnsafeBufferPointer { Data(buffer: $0) }
        lock.lock(); if cache.count >= 16, let k = cache.keys.first { cache.removeValue(forKey: k) }; cache[path] = (dim, data); lock.unlock()
        return (dim, data)
    }
}

struct CreativeLookPreset: Identifiable {
    let id: String; let name: String; let tempShift: Double; let tintShift: Double
    let contrast: Double; let saturation: Double; let vibrance: Double; let fade: Double
    let shHue: Double; let shSat: Double; let hiHue: Double; let hiSat: Double
    static let all: [CreativeLookPreset] = [
        CreativeLookPreset(id: "None", name: "None (Original)", tempShift: 0, tintShift: 0, contrast: 1.0, saturation: 1.0, vibrance: 0, fade: 0, shHue: 0.6, shSat: 0, hiHue: 0.1, hiSat: 0),
        CreativeLookPreset(id: "Golden Sunset", name: "Golden Sunset", tempShift: 950, tintShift: 8, contrast: 1.08, saturation: 1.14, vibrance: 0.25, fade: 0.02, shHue: 0.08, shSat: 0.14, hiHue: 0.11, hiSat: 0.28),
        CreativeLookPreset(id: "Teal & Orange", name: "Teal & Orange", tempShift: 350, tintShift: -4, contrast: 1.14, saturation: 1.12, vibrance: 0.20, fade: 0.0, shHue: 0.54, shSat: 0.32, hiHue: 0.09, hiSat: 0.30),
        CreativeLookPreset(id: "Portra 400", name: "Kodak Portra 400", tempShift: 450, tintShift: 6, contrast: 0.96, saturation: 1.05, vibrance: 0.18, fade: 0.04, shHue: 0.58, shSat: 0.08, hiHue: 0.12, hiSat: 0.16),
        CreativeLookPreset(id: "Velvia Vivid", name: "Fuji Velvia Vivid", tempShift: 150, tintShift: 5, contrast: 1.18, saturation: 1.28, vibrance: 0.30, fade: 0.0, shHue: 0.72, shSat: 0.12, hiHue: 0.08, hiSat: 0.12),
        CreativeLookPreset(id: "Nordic Matte", name: "Nordic Matte", tempShift: -450, tintShift: -3, contrast: 0.94, saturation: 0.84, vibrance: 0.10, fade: 0.07, shHue: 0.58, shSat: 0.20, hiHue: 0.52, hiSat: 0.10),
        CreativeLookPreset(id: "Noir Contrast", name: "Noir High Contrast", tempShift: 0, tintShift: 0, contrast: 1.32, saturation: 0.0, vibrance: 0.0, fade: 0.02, shHue: 0.6, shSat: 0, hiHue: 0.1, hiSat: 0),
        CreativeLookPreset(id: "Warm Editorial", name: "Warm Editorial", tempShift: 600, tintShift: 4, contrast: 1.05, saturation: 0.94, vibrance: 0.15, fade: 0.03, shHue: 0.09, shSat: 0.12, hiHue: 0.11, hiSat: 0.20),
        CreativeLookPreset(id: "Moody Forest", name: "Moody Forest", tempShift: -300, tintShift: -8, contrast: 1.12, saturation: 0.88, vibrance: 0.16, fade: 0.04, shHue: 0.44, shSat: 0.24, hiHue: 0.14, hiSat: 0.12),
        CreativeLookPreset(id: "Bleach Bypass", name: "Bleach Bypass", tempShift: -150, tintShift: 0, contrast: 1.26, saturation: 0.58, vibrance: 0.0, fade: 0.01, shHue: 0.58, shSat: 0.14, hiHue: 0.12, hiSat: 0.10)
    ]
}

extension LibraryStore {
    nonisolated func applyCreativeLooksAndGrading(to input: CIImage, recipe: EditRecipe) -> CIImage {
        var current = input; let ext = input.extent
        if recipe.creativeLookName != "None", let p = CreativeLookPreset.all.first(where: { $0.id == recipe.creativeLookName }), recipe.creativeLookIntensity > 0.005 {
            let a = recipe.creativeLookIntensity; var g = current
            if abs(p.tempShift) > 1 || abs(p.tintShift) > 0.5 {
                let tt = CIFilter.temperatureAndTint(); tt.inputImage = g
                tt.neutral = CIVector(x: 6500, y: 0); tt.targetNeutral = CIVector(x: CGFloat(6500 - p.tempShift * a), y: CGFloat(-p.tintShift * a))
                if let o = tt.outputImage { g = o }
            }
            let cc = CIFilter.colorControls(); cc.inputImage = g
            cc.contrast = Float(1.0 + (p.contrast - 1.0) * a); cc.saturation = Float(1.0 + (p.saturation - 1.0) * a); cc.brightness = Float(p.fade * 0.35 * a)
            if let o = cc.outputImage { g = o }
            if abs(p.vibrance) > 0.01 { let v = CIFilter.vibrance(); v.inputImage = g; v.amount = Float(p.vibrance * a); if let o = v.outputImage { g = o } }
            if p.shSat > 0.005 || p.hiSat > 0.005 { g = applySplitTone(to: g, shHue: p.shHue, shSat: p.shSat * a, hiHue: p.hiHue, hiSat: p.hiSat * a, balance: 0) }
            current = g.cropped(to: ext)
        }
        if let path = recipe.lutPath, !path.isEmpty, recipe.lutIntensity > 0.005, let cube = CubeLUTCache.shared.loadCube(at: path), let f = CIFilter(name: "CIColorCubeWithColorSpace") {
            let cs = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
            let gammaIn = current.applyingFilter("CIGammaAdjust", parameters: ["inputPower": 1.0 / 2.2])
            f.setValue(gammaIn, forKey: kCIInputImageKey); f.setValue(cube.dimension, forKey: "inputCubeDimension"); f.setValue(cube.data, forKey: "inputCubeData"); f.setValue(cs, forKey: "inputColorSpace")
            if let rawLo = f.outputImage?.cropped(to: ext) {
                let lo = rawLo.applyingFilter("CIGammaAdjust", parameters: ["inputPower": 2.2])
                if recipe.lutIntensity >= 0.995 { current = lo }
                else {
                    let af = CIFilter.colorMatrix(); af.inputImage = lo; af.aVector = CIVector(x: 0, y: 0, z: 0, w: CGFloat(recipe.lutIntensity))
                    if let fd = af.outputImage { let c = CIFilter.sourceOverCompositing(); c.inputImage = fd; c.backgroundImage = current; if let b = c.outputImage?.cropped(to: ext) { current = b } }
                }
            }
        }
        if recipe.gradeShadowSat > 0.005 || recipe.gradeHighlightSat > 0.005 {
            current = applySplitTone(to: current, shHue: recipe.gradeShadowHue, shSat: recipe.gradeShadowSat, hiHue: recipe.gradeHighlightHue, hiSat: recipe.gradeHighlightSat, balance: recipe.gradeBalance).cropped(to: ext)
        }
        return current
    }
    nonisolated private func applySplitTone(to input: CIImage, shHue: Double, shSat: Double, hiHue: Double, hiSat: Double, balance: Double) -> CIImage {
        let ext = input.extent
        let sc = NSColor(calibratedHue: CGFloat(shHue), saturation: CGFloat(min(1, shSat)), brightness: 0.5, alpha: 1)
        let hc = NSColor(calibratedHue: CGFloat(hiHue), saturation: CGFloat(min(1, hiSat)), brightness: 0.5, alpha: 1)
        var sr: CGFloat = 0.5, sg: CGFloat = 0.5, sb: CGFloat = 0.5, sa: CGFloat = 1, hr: CGFloat = 0.5, hg: CGFloat = 0.5, hb: CGFloat = 0.5, ha: CGFloat = 1
        sc.getRed(&sr, green: &sg, blue: &sb, alpha: &sa); hc.getRed(&hr, green: &hg, blue: &hb, alpha: &ha)
        let luma = input.applyingFilter("CIColorMatrix", parameters: ["inputRVector": CIVector(x: 0.2126, y: 0.7152, z: 0.0722, w: 0), "inputGVector": CIVector(x: 0.2126, y: 0.7152, z: 0.0722, w: 0), "inputBVector": CIVector(x: 0.2126, y: 0.7152, z: 0.0722, w: 0)])
        let mid = 0.5 - balance * 0.25
        let mask = luma.applyingFilter("CIColorClamp", parameters: ["inputMinComponents": CIVector(x: CGFloat(max(0.05, mid - 0.15)), y: CGFloat(max(0.05, mid - 0.15)), z: CGFloat(max(0.05, mid - 0.15)), w: 0), "inputMaxComponents": CIVector(x: CGFloat(min(0.95, mid + 0.35)), y: CGFloat(min(0.95, mid + 0.35)), z: CGFloat(min(0.95, mid + 0.35)), w: 1)])
        let shOv = CIImage(color: CIColor(red: sr, green: sg, blue: sb, alpha: CGFloat(shSat * 0.55))).cropped(to: ext).applyingFilter("CISoftLightBlendMode", parameters: [kCIInputBackgroundImageKey: input])
        let hiOv = CIImage(color: CIColor(red: hr, green: hg, blue: hb, alpha: CGFloat(hiSat * 0.55))).cropped(to: ext).applyingFilter("CISoftLightBlendMode", parameters: [kCIInputBackgroundImageKey: shOv])
        let b = CIFilter.blendWithMask(); b.inputImage = hiOv; b.backgroundImage = shOv; b.maskImage = mask
        return b.outputImage?.cropped(to: ext) ?? input
    }
    func importCubeLUTFromPanel() {
        let p = NSOpenPanel(); p.title = "Import 3D .cube LUT"; p.allowedContentTypes = [UTType(filenameExtension: "cube") ?? .data]
        guard p.runModal() == .OK, let u = p.url, CubeLUTCache.shared.loadCube(at: u.path) != nil else { return }
        recipe.lutPath = u.path; if recipe.lutIntensity < 0.05 { recipe.lutIntensity = 0.85 }; renderPreview(); statusText = "Loaded 3D LUT: \(u.lastPathComponent)"
    }
}

struct UserEditPreset: Codable, Identifiable, Equatable {
    var id: UUID = UUID()
    var name: String
    var recipe: EditRecipe
}

extension LibraryStore {
    private var userPresetsKey: String { "PhotoCommanderUserEditPresets_v1" }

    func loadUserPresets() -> [UserEditPreset] {
        guard let data = UserDefaults.standard.data(forKey: userPresetsKey),
              let decoded = try? JSONDecoder().decode([UserEditPreset].self, from: data) else { return [] }
        return decoded
    }

    func saveCurrentRecipeAsUserPreset(name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        var list = loadUserPresets()
        var cleanRecipe = recipe
        cleanRecipe.keywords = []
        cleanRecipe.rating = 0
        cleanRecipe.isRejected = false

        if let idx = list.firstIndex(where: { $0.name.caseInsensitiveCompare(trimmed) == .orderedSame }) {
            list[idx].recipe = cleanRecipe
        } else {
            list.append(UserEditPreset(name: trimmed, recipe: cleanRecipe))
        }
        if let data = try? JSONEncoder().encode(list) {
            UserDefaults.standard.set(data, forKey: userPresetsKey)
        }
        statusText = "Saved preset '\(trimmed)'"
    }

    func applyUserPreset(_ preset: UserEditPreset) {
        var applied = preset.recipe
        applied.keywords = recipe.keywords
        applied.rating = recipe.rating
        applied.isRejected = recipe.isRejected
        applied.cropX = recipe.cropX; applied.cropY = recipe.cropY; applied.cropW = recipe.cropW; applied.cropH = recipe.cropH; applied.cropZoom = recipe.cropZoom
        applied.straightenAngle = recipe.straightenAngle; applied.flipH = recipe.flipH
        applied.spots = recipe.spots; applied.strokes = recipe.strokes
        applied.gc.geometry = recipe.gc.geometry; applied.gc.retouch = recipe.gc.retouch
        recipe = applied
        renderPreview()
        statusText = "Applied preset '\(preset.name)'"
    }

    func applyUserPreset(_ preset: PhotoCommanderCustomPreset) {
        var applied = preset.recipe
        applied.keywords = recipe.keywords
        applied.rating = recipe.rating
        applied.isRejected = recipe.isRejected
        applied.cropX = recipe.cropX; applied.cropY = recipe.cropY; applied.cropW = recipe.cropW; applied.cropH = recipe.cropH; applied.cropZoom = recipe.cropZoom
        applied.straightenAngle = recipe.straightenAngle; applied.flipH = recipe.flipH
        applied.spots = recipe.spots; applied.strokes = recipe.strokes
        applied.gc.geometry = recipe.gc.geometry; applied.gc.retouch = recipe.gc.retouch
        recipe = applied
        renderPreview()
        statusText = "Applied preset '\(preset.name)'"
    }

    func deleteUserPreset(_ id: UUID) {
        var list = loadUserPresets()
        list.removeAll { $0.id == id }
        if let data = try? JSONEncoder().encode(list) {
            UserDefaults.standard.set(data, forKey: userPresetsKey)
        }
        statusText = "Deleted custom preset"
    }
}
