import SwiftUI
import CoreImage
import CoreImage.CIFilterBuiltins
import AppKit
import UniformTypeIdentifiers

final class StyleMatchLUTCache: @unchecked Sendable {
    static let shared = StyleMatchLUTCache()
    private let lock = NSLock()
    private var cache: [String: Data] = [:]

    func cubeData(for path: String, contrastWeight: Double, skinProtect: Double) -> Data? {
        guard !path.isEmpty, FileManager.default.fileExists(atPath: path) else { return nil }
        let key = "\(path)|\(String(format: "%.2f", contrastWeight))|\(String(format: "%.2f", skinProtect))"
        lock.lock()
        if let existing = cache[key] {
            lock.unlock()
            return existing
        }
        lock.unlock()

        guard let nsImg = NSImage(contentsOfFile: path),
              let cg = nsImg.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }

        let sampleSize = 64
        var rgba = [UInt8](repeating: 0, count: sampleSize * sampleSize * 4)
        guard let ctx = CGContext(
            data: &rgba,
            width: sampleSize,
            height: sampleSize,
            bitsPerComponent: 8,
            bytesPerRow: sampleSize * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: sampleSize, height: sampleSize))

        var sumR = 0.0, sumG = 0.0, sumB = 0.0
        var sqR = 0.0, sqG = 0.0, sqB = 0.0
        let count = Double(sampleSize * sampleSize)
        for i in stride(from: 0, to: rgba.count, by: 4) {
            let r = Double(rgba[i]) / 255.0
            let g = Double(rgba[i + 1]) / 255.0
            let b = Double(rgba[i + 2]) / 255.0
            sumR += r; sumG += g; sumB += b
            sqR += r * r; sqG += g * g; sqB += b * b
        }
        let meanR = sumR / count, meanG = sumG / count, meanB = sumB / count
        let stdR = max(0.08, sqrt(max(0.0, sqR / count - meanR * meanR)))
        let stdG = max(0.08, sqrt(max(0.0, sqG / count - meanG * meanG)))
        let stdB = max(0.08, sqrt(max(0.0, sqB / count - meanB * meanB)))
        let neutralStd = 0.24

        let dim = 32
        var floats = [Float](repeating: 0, count: dim * dim * dim * 4)
        var idx = 0
        for bIdx in 0..<dim {
            let b = Double(bIdx) / Double(dim - 1)
            for gIdx in 0..<dim {
                let g = Double(gIdx) / Double(dim - 1)
                for rIdx in 0..<dim {
                    let r = Double(rIdx) / Double(dim - 1)
                    let scaleR = 1.0 + ((stdR / neutralStd) - 1.0) * contrastWeight
                    let scaleG = 1.0 + ((stdG / neutralStd) - 1.0) * contrastWeight
                    let scaleB = 1.0 + ((stdB / neutralStd) - 1.0) * contrastWeight

                    var nr = (r - 0.5) * scaleR + meanR
                    var ng = (g - 0.5) * scaleG + meanG
                    var nb = (b - 0.5) * scaleB + meanB

                    // Skin tone protection (varm hudtone-akse)
                    if skinProtect > 0.01 {
                        let warmth = max(0.0, min(1.0, (r - b) * 2.2))
                        let mid = 1.0 - min(1.0, abs((r + g + b) / 3.0 - 0.55) * 2.5)
                        let mask = warmth * mid * skinProtect * 0.75
                        nr = nr * (1.0 - mask) + r * mask
                        ng = ng * (1.0 - mask) + g * mask
                        nb = nb * (1.0 - mask) + b * mask
                    }

                    floats[idx] = Float(max(0.0, min(1.0, nr)))
                    floats[idx + 1] = Float(max(0.0, min(1.0, ng)))
                    floats[idx + 2] = Float(max(0.0, min(1.0, nb)))
                    floats[idx + 3] = 1.0
                    idx += 4
                }
            }
        }
        let data = floats.withUnsafeBufferPointer { Data(buffer: $0) }
        lock.lock()
        if cache.count >= 12 { cache.removeAll() }
        cache[key] = data
        lock.unlock()
        return data
    }
}

extension LibraryStore {
    nonisolated func applyStyleAndFilmLab(to input: CIImage, recipe: EditRecipe) -> CIImage {
        var current = input
        let extent = current.extent

        // A: AI Style Match (3D CIColorCube Color Transfer)
        if recipe.styleMatchStrength > 0.005,
           let cubeData = StyleMatchLUTCache.shared.cubeData(
               for: recipe.styleMatchPath,
               contrastWeight: recipe.styleMatchContrast,
               skinProtect: recipe.styleMatchSkinProtect
           ) {
            let srgbCS = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
            let gammaIn = current.applyingFilter("CIGammaAdjust", parameters: ["inputPower": 1.0 / 2.2])
            let cube = CIFilter.colorCubeWithColorSpace()
            cube.inputImage = gammaIn
            cube.cubeDimension = 32
            cube.cubeData = cubeData
            cube.colorSpace = srgbCS
            if let rawStyled = cube.outputImage {
                let styled = rawStyled.applyingFilter("CIGammaAdjust", parameters: ["inputPower": 2.2])
                let alpha = CGFloat(max(0.0, min(1.0, recipe.styleMatchStrength)))
                let blend = CIFilter.dissolveTransition()
                blend.inputImage = current
                blend.targetImage = styled
                blend.time = Float(alpha)
                if let out = blend.outputImage { current = out.cropped(to: extent) }
            }
        }

        // B1: Analog Film Halation (physical red/orange highlight glow around strong light sources)
        if recipe.filmHalationAmount > 0.005 {
            let threshold = CIFilter.colorClamp()
            threshold.inputImage = current
            threshold.minComponents = CIVector(x: 0.78, y: 0.78, z: 0.78, w: 0.0)
            threshold.maxComponents = CIVector(x: 1.0, y: 1.0, z: 1.0, w: 1.0)
            if let brights = threshold.outputImage {
                let tint = CIFilter.colorMatrix()
                tint.inputImage = brights
                tint.rVector = CIVector(x: 1.0, y: 0.35, z: 0.1, w: 0)
                tint.gVector = CIVector(x: 0.22, y: 0.08, z: 0.0, w: 0)
                tint.bVector = CIVector(x: 0.02, y: 0.0, z: 0.0, w: 0)
                if let warmGlow = tint.outputImage {
                    let blur = CIFilter.gaussianBlur()
                    blur.inputImage = warmGlow.clampedToExtent()
                    blur.radius = Float(max(2.0, recipe.filmHalationRadius))
                    if let blurred = blur.outputImage?.cropped(to: extent) {
                        let screen = CIFilter.screenBlendMode()
                        let fade = CIFilter.colorMatrix()
                        fade.inputImage = blurred
                        let amt = CGFloat(recipe.filmHalationAmount * 1.4)
                        fade.rVector = CIVector(x: amt, y: 0, z: 0, w: 0)
                        fade.gVector = CIVector(x: 0, y: amt, z: 0, w: 0)
                        fade.bVector = CIVector(x: 0, y: 0, z: amt, w: 0)
                        screen.inputImage = fade.outputImage ?? blurred
                        screen.backgroundImage = current
                        if let out = screen.outputImage { current = out.cropped(to: extent) }
                    }
                }
            }
        }

        // B2: Analog Film Grain (organisk 35mm/120mm filmkorn)
        if recipe.filmGrainAmount > 0.005, let noise = CIFilter.randomGenerator().outputImage {
            let scale = CGFloat(max(0.6, recipe.filmGrainSize))
            let scaledNoise = noise.transformed(by: CGAffineTransform(scaleX: scale, y: scale)).cropped(to: extent)
            let mono = CIFilter.colorControls()
            mono.inputImage = scaledNoise
            mono.saturation = 0.0
            mono.contrast = 1.25
            if let grainGray = mono.outputImage {
                let opacity = CIFilter.colorMatrix()
                opacity.inputImage = grainGray
                opacity.aVector = CIVector(x: 0, y: 0, z: 0, w: CGFloat(recipe.filmGrainAmount * 0.24))
                if let grainAlpha = opacity.outputImage {
                    let overlay = CIFilter.softLightBlendMode()
                    overlay.inputImage = grainAlpha
                    overlay.backgroundImage = current
                    if let out = overlay.outputImage { current = out.cropped(to: extent) }
                }
            }
        }

        return current
    }
}

struct StyleAndFilmLabCard: View {
    @ObservedObject var store: LibraryStore
    @Binding var isExpanded: Bool
    @State private var modeAB: Int = 0 // 0 = A (Style Match), 1 = B (Film Halation & Grain), 2 = A + B

    private var isActive: Bool {
        store.recipe.styleMatchStrength > 0.005 || store.recipe.filmHalationAmount > 0.005 || store.recipe.filmGrainAmount > 0.005
    }

    private func pickReferenceImage() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.title = "Select Reference Photo for AI Style Match"
        if panel.runModal() == .OK, let url = panel.url {
            store.recipe.styleMatchPath = url.path
            if store.recipe.styleMatchStrength < 0.05 {
                store.recipe.styleMatchStrength = 0.75
            }
            store.renderPreview()
        }
    }

    var body: some View {
        ApplePhotosSection(
            title: "Style & Film Lab (A/B)",
            systemImage: "film.stack",
            isActive: isActive,
            isExpanded: $isExpanded,
            onReset: {
                store.recipe.styleMatchStrength = 0.0
                store.recipe.styleMatchContrast = 0.5
                store.recipe.styleMatchSkinProtect = 0.5
                store.recipe.filmHalationAmount = 0.0
                store.recipe.filmHalationRadius = 18.0
                store.recipe.filmGrainAmount = 0.0
                store.recipe.filmGrainSize = 1.2
                store.renderPreview()
            },
            onAuto: {
                if modeAB == 0 {
                    if store.recipe.styleMatchPath.isEmpty {
                        pickReferenceImage()
                    } else {
                        store.recipe.styleMatchStrength = 0.75
                        store.renderPreview()
                    }
                } else {
                    store.recipe.filmHalationAmount = 0.42
                    store.recipe.filmHalationRadius = 20.0
                    store.recipe.filmGrainAmount = 0.30
                    store.recipe.filmGrainSize = 1.25
                    store.renderPreview()
                }
            },
            onToggleActive: nil
        ) {
            VStack(alignment: .leading, spacing: 8) {
                Picker("", selection: $modeAB) {
                    Text("A: Style Match").tag(0)
                    Text("B: Film & Glow").tag(1)
                    Text("A + B").tag(2)
                }
                .pickerStyle(.segmented)

                if modeAB == 0 || modeAB == 2 {
                    HStack(spacing: 8) {
                        if !store.recipe.styleMatchPath.isEmpty, let thumb = NSImage(contentsOfFile: store.recipe.styleMatchPath) {
                            Image(nsImage: thumb)
                                .resizable()
                                .aspectRatio(contentMode: .fill)
                                .frame(width: 38, height: 28)
                                .cornerRadius(4)
                                .clipped()
                        } else {
                            RoundedRectangle(cornerRadius: 4)
                                .fill(Color.white.opacity(0.08))
                                .frame(width: 38, height: 28)
                                .overlay(Image(systemName: "photo").font(.system(size: 11)).foregroundColor(.secondary))
                        }

                        Button(action: pickReferenceImage) {
                            Text(store.recipe.styleMatchPath.isEmpty ? "Select Reference Photo..." : URL(fileURLWithPath: store.recipe.styleMatchPath).lastPathComponent)
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .frame(maxWidth: .infinity)
                        }
                        .controlSize(.small)
                    }
                    .onDrop(of: [.fileURL], isTargeted: nil) { providers in
                        if let provider = providers.first {
                            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                                if let url {
                                    DispatchQueue.main.async {
                                        store.recipe.styleMatchPath = url.path
                                        if store.recipe.styleMatchStrength < 0.05 { store.recipe.styleMatchStrength = 0.75 }
                                        store.renderPreview()
                                    }
                                }
                            }
                            return true
                        }
                        return false
                    }

                    ApplePhotosGraySlider(title: "Style Styrke", value: $store.recipe.styleMatchStrength, range: 0...1, defaultValue: 0, onInteractive: { store.renderPreview(isInteractive: true) }) { store.renderPreview() }
                    ApplePhotosGraySlider(title: "Kontrast-match", value: $store.recipe.styleMatchContrast, range: 0...1, defaultValue: 0.5, onInteractive: { store.renderPreview(isInteractive: true) }) { store.renderPreview() }
                    ApplePhotosGraySlider(title: "Skin Protect", value: $store.recipe.styleMatchSkinProtect, range: 0...1, defaultValue: 0.5, onInteractive: { store.renderPreview(isInteractive: true) }) { store.renderPreview() }
                }

                if modeAB == 1 || modeAB == 2 {
                    if modeAB == 2 { Divider().opacity(0.35) }
                    ApplePhotosGraySlider(title: "Halation Glow", value: $store.recipe.filmHalationAmount, range: 0...1, defaultValue: 0, onInteractive: { store.renderPreview(isInteractive: true) }) { store.renderPreview() }
                    ApplePhotosGraySlider(title: "Halation Radius", value: $store.recipe.filmHalationRadius, range: 4...45, defaultValue: 18, onInteractive: { store.renderPreview(isInteractive: true) }) { store.renderPreview() }
                    ApplePhotosGraySlider(title: "Filmkorn", value: $store.recipe.filmGrainAmount, range: 0...1, defaultValue: 0, onInteractive: { store.renderPreview(isInteractive: true) }) { store.renderPreview() }
                    ApplePhotosGraySlider(title: "Grain Size", value: $store.recipe.filmGrainSize, range: 0.7...2.5, defaultValue: 1.2, onInteractive: { store.renderPreview(isInteractive: true) }) { store.renderPreview() }
                }
            }
        }
    
        .onReceive(NotificationCenter.default.publisher(for: NSNotification.Name("SetAllInspectorSections"))) {
            if let open = $0.object as? Bool { isExpanded = open }
        }
    }
}
