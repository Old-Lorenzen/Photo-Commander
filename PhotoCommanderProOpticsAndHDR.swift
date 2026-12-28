import SwiftUI
import ImageIO
import CoreImage
import CoreImage.CIFilterBuiltins
import Photos

enum ProGPUFilters {
    static let defringeKernel: CIColorKernel? = CIColorKernel(source: """
    kernel vec4 defringe(__sample s, float purpleAmt, float greenAmt) {
        vec3 c = s.rgb;
        float luma = dot(c, vec3(0.2126, 0.7152, 0.0722));
        float purple = max(0.0, min(c.r, c.b) - c.g);
        if (purpleAmt > 0.001 && purple > 0.02) {
            c = mix(c, vec3(luma), clamp(purple * purpleAmt * 4.5, 0.0, 1.0));
        }
        float green = max(0.0, c.g - max(c.r, c.b));
        if (greenAmt > 0.001 && green > 0.02) {
            c = mix(c, vec3(luma), clamp(green * greenAmt * 4.5, 0.0, 1.0));
        }
        return vec4(c, s.a);
    }
    """)

    static let lumaRangeAndOpacityKernel: CIColorKernel? = CIColorKernel(source: """
    kernel vec4 lumaMask(__sample m, __sample img, float lMin, float lMax, float feather, float opacity) {
        float luma = dot(img.rgb, vec3(0.2126, 0.7152, 0.0722));
        float f = max(0.005, feather);
        float val = clamp(m.r * smoothstep(lMin - f, lMin + f, luma) * (1.0 - smoothstep(lMax - f, lMax + f, luma)) * opacity, 0.0, 1.0);
        return vec4(val, val, val, 1.0);
    }
    """)

    static let gamutWarningKernel: CIColorKernel? = CIColorKernel(source: """
    kernel vec4 gamutWarn(__sample orig, __sample proofed) {
        vec3 diff = abs(orig.rgb - proofed.rgb);
        if (max(diff.r, max(diff.g, diff.b)) > 0.035) {
            return vec4(mix(proofed.rgb, vec3(1.0, 0.12, 0.18), 0.72), orig.a);
        }
        return proofed;
    }
    """)

    static func applyDefringe(to image: CIImage, purple: Double, green: Double) -> CIImage {
        guard (purple > 0.004 || green > 0.004), let k = defringeKernel else { return image }
        return k.apply(extent: image.extent, arguments: [image, Float(purple), Float(green)]) ?? image
    }

    static func refineMask(_ mask: CIImage, image: CIImage, lumaMin: Double, lumaMax: Double, feather: Double, opacity: Double) -> CIImage {
        guard (lumaMin > 0.004 || lumaMax < 0.996 || opacity < 0.996), let k = lumaRangeAndOpacityKernel else { return mask }
        return k.apply(extent: mask.extent, arguments: [mask, image, Float(lumaMin), Float(lumaMax), Float(feather), Float(opacity)]) ?? mask
    }

    static func applySoftProofing(to image: CIImage, enabled: Bool, profileIndex: Int, gamutWarning: Bool) -> CIImage {
        guard enabled else { return image }
        let csName: CFString = profileIndex == 1 ? CGColorSpace.adobeRGB1998 : (profileIndex == 2 ? CGColorSpace.genericCMYK : (profileIndex == 3 ? CGColorSpace.displayP3 : CGColorSpace.sRGB))
        guard let targetCS = CGColorSpace(name: csName) else { return image }
        let proofed = image.matchedFromWorkingSpace(to: targetCS)?.matchedToWorkingSpace(from: targetCS) ?? image
        if gamutWarning, let k = gamutWarningKernel {
            return k.apply(extent: image.extent, arguments: [image, proofed]) ?? proofed
        }
        return proofed
    }

    static func applyAISuperResolution2x(to image: CIImage) -> CIImage {
        let f = CIFilter.lanczosScaleTransform(); f.inputImage = image; f.scale = 2.0; f.aspectRatio = 1.0
        guard let up = f.outputImage else { return image }
        let sh = CIFilter.unsharpMask(); sh.inputImage = up; sh.radius = 1.35; sh.intensity = 0.55
        return sh.outputImage?.cropped(to: up.extent) ?? up
    }
}

struct ProOpticsAndProofingCard: View {
    @ObservedObject var store: LibraryStore
    @Binding var isExpanded: Bool

    private var isActive: Bool {
        store.recipe.defringePurple > 0.004 || store.recipe.defringeGreen > 0.004 || store.recipe.softProofEnabled || store.recipe.exportSuperRes2x || store.recipe.flipH || (store.recipe.lutPath?.isEmpty == false)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Divider().opacity(0.3)
            ApplePhotosSection(
                title: L("Optics, Proofing & 2x AI"),
                systemImage: "camera.aperture",
                isActive: isActive,
                isExpanded: $isExpanded,
                onReset: {
                    store.recipe.defringePurple = 0; store.recipe.defringeGreen = 0
                    store.recipe.softProofEnabled = false; store.recipe.softProofProfile = 0; store.recipe.softProofGamutWarning = false
                    store.recipe.exportSuperRes2x = false; store.renderPreview()
                },
                onToggleActive: {
                    if isActive {
                        store.recipe.defringePurple = 0; store.recipe.defringeGreen = 0; store.recipe.softProofEnabled = false
                    } else {
                        store.recipe.softProofEnabled = true
                    }
                    store.renderPreview()
                }
            ) {
                VStack(alignment: .leading, spacing: 8) {
                    Label(L("Chromatic Aberration Defringe"), systemImage: "rays")
                        .font(.system(size: 11, weight: .semibold)).foregroundColor(.secondary)
                    ApplePhotosGraySlider(title: L("Purple Defringe"), value: $store.recipe.defringePurple, range: 0...1, defaultValue: 0, onInteractive: { store.renderPreview(isInteractive: true) }) { store.renderPreview() }
                    ApplePhotosGraySlider(title: L("Green Defringe"), value: $store.recipe.defringeGreen, range: 0...1, defaultValue: 0, onInteractive: { store.renderPreview(isInteractive: true) }) { store.renderPreview() }
                    Button(L("Apply 2x AI Super-Resolution to Preview")) { store.applyAISuperResolution2xToPreview() }
                        .buttonStyle(.bordered).controlSize(.mini).help(L("Upscale the current preview 2x with Lanczos + sharpening"))

                    Divider().opacity(0.25)
                    HStack {
                        Label(L("Soft Proofing (ICC)"), systemImage: "printer.filled.and.paper")
                            .font(.system(size: 11, weight: .semibold)).foregroundColor(.secondary)
                        Spacer()
                        Toggle("", isOn: $store.recipe.softProofEnabled)
                            .labelsHidden().toggleStyle(.switch).controlSize(.mini)
                            .onChange(of: store.recipe.softProofEnabled) { _, _ in store.renderPreview() }
                    }
                    if store.recipe.softProofEnabled {
                        Picker(L("Profile"), selection: $store.recipe.softProofProfile) {
                            Label(L("sRGB (Web & Standard)"), systemImage: "globe").tag(0)
                            Label(L("Adobe RGB (1998)"), systemImage: "photo.artframe").tag(1)
                            Label(L("CMYK Print (FOGRA)"), systemImage: "printer").tag(2)
                            Label(L("Display P3"), systemImage: "display").tag(3)
                        }
                        .controlSize(.small)
                        .onChange(of: store.recipe.softProofProfile) { _, _ in store.renderPreview() }

                        Toggle(isOn: $store.recipe.softProofGamutWarning) {
                            Label(L("Show Out-of-Gamut Warning"), systemImage: "exclamationmark.triangle.fill")
                                .font(.system(size: 11)).foregroundColor(.red)
                        }
                        .controlSize(.small)
                        .onChange(of: store.recipe.softProofGamutWarning) { _, _ in store.renderPreview() }
                    }

                    Divider().opacity(0.25)
                    HStack {
                        Label(L("Flip Horizontal"), systemImage: "arrow.left.and.right.righttriangle.left.righttriangle.right")
                            .font(.system(size: 11, weight: .semibold)).foregroundColor(.secondary)
                        Spacer()
                        Toggle("", isOn: $store.recipe.flipH)
                            .labelsHidden().toggleStyle(.switch).controlSize(.mini)
                            .onChange(of: store.recipe.flipH) { _, _ in store.renderPreview() }
                    }

                    Divider().opacity(0.25)
                    Label(L("3D LUT"), systemImage: "cube.transparent").font(.system(size: 11, weight: .semibold)).foregroundColor(.secondary)
                    HStack(spacing: 6) {
                        Text(store.recipe.lutPath.map { ($0 as NSString).lastPathComponent } ?? L("No LUT loaded"))
                            .font(.system(size: 10.5)).foregroundColor(store.recipe.lutPath == nil ? .secondary : .orange).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Button(L("Import...")) { store.importCubeLUTFromPanel() }.controlSize(.mini)
                        if store.recipe.lutPath != nil {
                            Button(action: { store.recipe.lutPath = nil; store.renderPreview() }) {
                                Image(systemName: "xmark.circle.fill").font(.system(size: 11))
                            }.buttonStyle(.plain).help(L("Remove LUT"))
                        }
                    }
                    if store.recipe.lutPath != nil {
                        ApplePhotosGraySlider(title: L("LUT Intensity"), value: $store.recipe.lutIntensity, range: 0...1, defaultValue: 0.85, onInteractive: { store.renderPreview(isInteractive: true) }) { store.renderPreview() }
                    }

                    Divider().opacity(0.25)
                    Toggle(isOn: $store.recipe.exportSuperRes2x) {
                        Label(L("2x AI Super Resolution on Export"), systemImage: "arrow.up.left.and.arrow.down.right.circle.fill")
                            .font(.system(size: 11, weight: .medium)).foregroundColor(.orange)
                    }
                    .controlSize(.small)
                }
            }
        }
    
        .onReceive(NotificationCenter.default.publisher(for: NSNotification.Name("SetAllInspectorSections"))) {
            if let open = $0.object as? Bool { isExpanded = open }
        }
    }
}

struct HDRMergePreviewSheet: View {
    @ObservedObject var store: LibraryStore
    @Binding var isPresented: Bool
    @State private var mergedImage: NSImage? = nil
    @State private var isMerging = false
    @State private var alignShots = true
    @State private var contrastWeight: Double = 1.0
    @State private var saturationWeight: Double = 1.0

    var body: some View {
        VStack(spacing: 14) {
            HStack {
                Label(L("HDR Exposure Merge (16-Bit)"), systemImage: "sun.max.trianglebadge.exclamationmark.fill")
                    .font(.headline).foregroundColor(.orange)
                Spacer()
                Button(action: { isPresented = false }) {
                    Image(systemName: "xmark.circle.fill").font(.title3).foregroundColor(.secondary)
                }.buttonStyle(.plain)
            }
            Divider()
            ZStack {
                RoundedRectangle(cornerRadius: 10).fill(Color.black.opacity(0.65)).frame(height: 360)
                if isMerging {
                    VStack(spacing: 10) {
                        ProgressView().controlSize(.regular)
                        Text(L("Aligning & Merging Exposures...")).font(.caption).foregroundColor(.secondary)
                    }
                } else if let img = mergedImage {
                    Image(nsImage: img).resizable().scaledToFit().frame(height: 348).cornerRadius(6)
                } else {
                    Text(L("Select 2 or more bracketed photos to merge HDR")).font(.caption).foregroundColor(.secondary)
                }
            }
            HStack(spacing: 14) {
                Toggle(isOn: $alignShots) {
                    Label(L("Auto-Align Handheld"), systemImage: "align.horizontal.center.fill").font(.caption)
                }.controlSize(.small)
                ApplePhotosGraySlider(title: L("Tone Contrast"), value: $contrastWeight, range: 0...2, defaultValue: 1.0) { runMerge() }
                ApplePhotosGraySlider(title: L("Color Depth"), value: $saturationWeight, range: 0...2, defaultValue: 1.0) { runMerge() }
            }
            HStack {
                Button(action: { runMerge() }) {
                    Label(L("Re-Merge"), systemImage: "arrow.clockwise")
                }.controlSize(.small).disabled(isMerging)
                Spacer()
                Button(L("Cancel")) { isPresented = false }
                Button(action: { saveMergedToLibrary() }) {
                    Label(L("Save HDR to Apple Photos"), systemImage: "square.and.arrow.down.fill")
                }
                .buttonStyle(.borderedProminent).tint(.orange)
                .disabled(mergedImage == nil || isMerging)
            }
        }
        .padding(20).frame(width: 640)
        .onAppear { runMerge() }
    }

    private func runMerge() {
        let targetIDs = store.isAllSelected ? store.assets.map(\.localIdentifier) : (store.selectedAssetIDs.isEmpty ? (store.selectedAsset.map { [$0.localIdentifier] } ?? []) : Array(store.selectedAssetIDs))
        let chosen = store.assets.filter { targetIDs.contains($0.localIdentifier) }
        guard chosen.count >= 2 else { return }
        isMerging = true
        let align = alignShots, cw = Float(contrastWeight), sw = Float(saturationWeight)
        DispatchQueue.global(qos: .userInitiated).async {
            let group = DispatchGroup()
            var urls: [URL] = []
            let lock = NSLock()
            let tmpDir = FileManager.default.temporaryDirectory
            for (idx, asset) in chosen.prefix(7).enumerated() {
                group.enter()
                let opts = PHImageRequestOptions(); opts.isSynchronous = false; opts.deliveryMode = .highQualityFormat; opts.isNetworkAccessAllowed = true
                PHImageManager.default().requestImageDataAndOrientation(for: asset, options: opts) { data, _, _, _ in
                    if let data, let ns = NSImage(data: data),
                       let cg = ns.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                        let u = tmpDir.appendingPathComponent("hdr_\(idx)_\(UUID().uuidString).tif")
                        if let dst = CGImageDestinationCreateWithURL(u as CFURL, "public.tiff" as CFString, 1, nil) {
                            CGImageDestinationAddImage(dst, cg, nil)
                            if CGImageDestinationFinalize(dst) { lock.lock(); urls.append(u); lock.unlock() }
                        }
                    }
                    group.leave()
                }
            }
            group.wait()
            let result = HDRMergeBridge.mergeHDR(fromPaths: urls.map(\.path).sorted(), alignShots: align, contrastWeight: cw, saturationWeight: sw, exposureWeight: 0.5)
            for u in urls { try? FileManager.default.removeItem(at: u) }
            DispatchQueue.main.async { self.mergedImage = result; self.isMerging = false }
        }
    }

    private func saveMergedToLibrary() {
        guard let img = mergedImage, let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return }
        let outURL = FileManager.default.temporaryDirectory.appendingPathComponent("HDR_Merge_\(Int(Date().timeIntervalSince1970)).jpg")
        guard let dst = CGImageDestinationCreateWithURL(outURL as CFURL, "public.jpeg" as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(dst, cg, [kCGImageDestinationLossyCompressionQuality: 0.95] as CFDictionary)
        guard CGImageDestinationFinalize(dst) else { return }
        PHPhotoLibrary.shared().performChanges({
            PHAssetChangeRequest.creationRequestForAssetFromImage(atFileURL: outURL)
        }) { ok, _ in
            DispatchQueue.main.async {
                try? FileManager.default.removeItem(at: outURL)
                if ok { store.statusText = L("HDR saved to Apple Photos!"); store.loadAssets(); isPresented = false }
            }
        }
    }
}


extension LibraryStore {
    func applyAISuperResolution2xToPreview() {
        if superResScale >= 2 {
            statusText = "2x AI super-resolution is already active"
            return
        }
        guard let img = proxyCIImage ?? (previewImage ?? originalImage).flatMap({ $0.cgImage(forProposedRect: nil, context: nil, hints: nil) }).map({ CIImage(cgImage: $0) }) else {
            statusText = "Open a photo before applying 2x super-resolution"
            return
        }
        superResScale = 2
        let out = ProGPUFilters.applyAISuperResolution2x(to: img)
        proxyCIImage = out
        metalRenderer?.update(image: out, edr: SceneReferredProcessor.isEnabled)
        statusText = "2x AI super-resolution applied to preview"
    }
}
