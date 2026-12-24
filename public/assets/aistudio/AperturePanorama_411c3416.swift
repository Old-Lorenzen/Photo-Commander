import SwiftUI
import Photos
import CoreImage
import CoreImage.CIFilterBuiltins
import Vision
import AppKit

enum PanoramaEngine: String, CaseIterable, Identifiable { case opencv = "OpenCV", hugin = "Hugin Pro"; var id: String { rawValue } }
enum PanoramaSaveFormat: String, CaseIterable, Identifiable { case jpg = "JPG", tiff = "TIFF", png = "PNG"; var id: String { rawValue } }
enum PanoramaDirection: String, CaseIterable, Identifiable { case auto = "Auto Detect", leftToRight = "Left → Right", rightToLeft = "Right → Left"; var id: String { rawValue } }

enum PanoramaProjection: String, CaseIterable, Identifiable {
    case cylindrical = "Cylindrical", perspective = "Perspective", spherical = "Spherical"
    var id: String { rawValue }
    var subtitle: String {
        switch self {
        case .cylindrical: return "Keeps vertical lines straight while curving horizontal lines slightly for wide single-row sweeps."
        case .perspective: return "Keeps both horizontal and vertical lines straight for buildings and architecture."
        case .spherical: return "Curves both horizontal and vertical lines to fit ultra-wide or multi-row 360° scenes."
        }
    }
}

extension LibraryStore {
    func openPanoramaPreview() {
        let sel = assets.filter { selectedAssetIDs.contains($0.localIdentifier) }.sorted { a, b in
            let d1 = a.creationDate ?? .distantPast, d2 = b.creationDate ?? .distantPast
            if abs(d1.timeIntervalSince(d2)) > 0.5 { return d1 < d2 }
            let n1 = PHAssetResource.assetResources(for: a).first?.originalFilename ?? ""
            let n2 = PHAssetResource.assetResources(for: b).first?.originalFilename ?? ""
            return n1.localizedStandardCompare(n2) == .orderedAscending
        }
        guard sel.count >= 2 else { statusText = "Select at least 2 photos"; return }
        panoramaAssets = sel
        showPanoramaSheet = true
    }

    nonisolated static func buildPanoramaCI(from assets: [PHAsset], engine: PanoramaEngine = .opencv, projection: PanoramaProjection, direction: PanoramaDirection = .auto, autoCrop: Bool, levelExposure: Bool, maxDimension: CGFloat, onProgress: (@Sendable (Double, String) -> Void)? = nil) -> CIImage? {
        let orderedAssets = direction == .rightToLeft ? Array(assets.reversed()) : assets
        let workingCS = CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()
        var anchorTemp: Float?; var anchorTint: Float?
        let opts = PHImageRequestOptions(); opts.isSynchronous = true; opts.deliveryMode = .highQualityFormat; opts.resizeMode = .none; opts.isNetworkAccessAllowed = true
        let midIdx = orderedAssets.count / 2
        let decodeOrder = [midIdx] + (0..<orderedAssets.count).filter { $0 != midIdx }
        var decodedSlots = Array<CIImage?>(repeating: nil, count: orderedAssets.count)

        for (step, idx) in decodeOrder.enumerated() {
            let asset = orderedAssets[idx]
            onProgress?(Double(step) / Double(max(1, orderedAssets.count)) * 0.40, "Decoding frame \(step + 1) of \(orderedAssets.count)...")
            autoreleasepool {
                PHImageManager.default().requestImageDataAndOrientation(for: asset, options: opts) { data, dataUTI, _, _ in
                    var decoded: CIImage?
                    if let data {
                        if let raw = CIRAWFilter(imageData: data, identifierHint: dataUTI) {
                            if idx == midIdx { anchorTemp = raw.neutralTemperature; anchorTint = raw.neutralTint }
                            else if let t = anchorTemp, let tint = anchorTint { raw.neutralTemperature = t; raw.neutralTint = tint }
                            raw.boostAmount = 1.0; raw.boostShadowAmount = 0.35
                            if let out = raw.outputImage {
                                let m = max(out.extent.width, out.extent.height)
                                if m > maxDimension { raw.scaleFactor = Float(maxDimension / m) }
                                decoded = raw.outputImage
                            }
                        } else if let ci = CIImage(data: data, options: [.applyOrientationProperty: true]) {
                            let m = max(ci.extent.width, ci.extent.height)
                            decoded = m > maxDimension ? ci.transformed(by: CGAffineTransform(scaleX: maxDimension / m, y: maxDimension / m)) : ci
                        }
                    }
                    if decoded == nil {
                        let fOpts = PHImageRequestOptions(); fOpts.isSynchronous = true; fOpts.deliveryMode = .highQualityFormat; fOpts.resizeMode = .exact; fOpts.isNetworkAccessAllowed = true
                        PHImageManager.default().requestImage(for: asset, targetSize: CGSize(width: maxDimension, height: maxDimension), contentMode: .aspectFit, options: fOpts) { nsImg, _ in
                            if let cg = nsImg?.cgImage(forProposedRect: nil, context: nil, hints: nil) { decoded = CIImage(cgImage: cg) }
                        }
                    }
                    guard var ci = decoded, ci.extent.width > 50, ci.extent.height > 50 else { return }
                    ci = ci.transformed(by: CGAffineTransform(translationX: -ci.extent.origin.x, y: -ci.extent.origin.y))
                    decodedSlots[idx] = ci.insertingIntermediate(cache: true)
                }
            }
        }

        let images = decodedSlots.compactMap { $0 }
        guard images.count >= 2 else { return nil }
        if engine == .hugin { return runHuginPipeline(images: images, workingCS: workingCS, projection: projection, autoCrop: autoCrop, levelExposure: levelExposure, onProgress: onProgress) }

        onProgress?(0.44, "Rendering 16-bit buffers for OpenCV stitcher...")
        let ctx = CIContext(options: [.useSoftwareRenderer: false, .workingColorSpace: workingCS])
        let cgList = images.compactMap { ctx.createCGImage($0, from: $0.extent, format: .RGBA16, colorSpace: workingCS) }
        let modeInt = projection == .cylindrical ? 0 : (projection == .perspective ? 1 : 2)
        guard let stitchedCG = PanoramaBridge.stitchCGImages(cgList as [Any], projectionMode: modeInt, levelExposure: levelExposure, autoCrop: autoCrop, progress: { pct, msg in onProgress?(pct, msg) }) else { return nil }
        onProgress?(0.96, "Finalizing 16-bit panorama...")
        var comp = CIImage(cgImage: stitchedCG)
        if let hs = CIFilter(name: "CIHighlightShadowAdjust") { hs.setValue(comp, forKey: kCIInputImageKey); hs.setValue(0.32, forKey: "inputShadowAmount"); hs.setValue(1.0, forKey: "inputHighlightAmount"); if let out = hs.outputImage { comp = out } }
        if let exp = CIFilter(name: "CIExposureAdjust") { exp.setValue(comp, forKey: kCIInputImageKey); exp.setValue(0.65, forKey: kCIInputEVKey); if let out = exp.outputImage { comp = out } }
        return comp.transformed(by: CGAffineTransform(translationX: -comp.extent.origin.x, y: -comp.extent.origin.y))
    }
    nonisolated private static func huginTool(_ n: String) -> URL? {
        if let u = Bundle.main.resourceURL?.appendingPathComponent("Hugin/\(n)"), FileManager.default.isExecutableFile(atPath: u.path) { return u }
        let d = URL(fileURLWithPath: NSString(string: "~/Desktop/Photo Comandor/bin/\(n)").expandingTildeInPath)
        return FileManager.default.isExecutableFile(atPath: d.path) ? d : nil
    }

    @discardableResult nonisolated private static func execHugin(_ u: URL, _ args: [String], _ cwd: URL) -> Bool {
        let p = Process(); p.executableURL = u; p.arguments = args; p.currentDirectoryURL = cwd
        var env = ProcessInfo.processInfo.environment
        let binDir = u.deletingLastPathComponent().path
        let huginLib = "\(binDir)/lib"
        let fwDir = Bundle.main.privateFrameworksPath ?? huginLib
        env["PATH"] = "\(binDir):\(env["PATH"] ?? "/usr/bin:/bin")"
        env["DYLD_FALLBACK_LIBRARY_PATH"] = "\(huginLib):\(fwDir):/opt/homebrew/lib:/usr/local/lib"
        p.environment = env; p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
        do { try p.run(); p.waitUntilExit(); return p.terminationStatus == 0 } catch { return false }
    }

    nonisolated private static func runHuginPipeline(images: [CIImage], workingCS: CGColorSpace, projection: PanoramaProjection, autoCrop: Bool, levelExposure: Bool, onProgress: (@Sendable (Double, String) -> Void)?) -> CIImage? {
        guard let g = huginTool("pto_gen"), let f = huginTool("cpfind"), let o = huginTool("autooptimiser"), let m = huginTool("pano_modify"), let n = huginTool("nona"), let v = huginTool("verdandi") else { return nil }
        let wd = FileManager.default.temporaryDirectory.appendingPathComponent("Hugin_\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: wd, withIntermediateDirectories: true); defer { try? FileManager.default.removeItem(at: wd) }
        let isPreview = (images.map { max($0.extent.width, $0.extent.height) }.max() ?? 0) <= 2000
        onProgress?(0.45, isPreview ? "Preparing preview frames..." : "Writing 16-bit TIFFs...")
        let ctx = CIContext(options: [.useSoftwareRenderer: false, .workingColorSpace: workingCS])
        let inputs: [String] = images.enumerated().compactMap { i, ci in
            if isPreview {
                let fn = String(format: "f_%03d.jpg", i)
                return (try? ctx.writeJPEGRepresentation(of: ci, to: wd.appendingPathComponent(fn), colorSpace: workingCS, options: [kCGImageDestinationLossyCompressionQuality as CIImageRepresentationOption: 0.92])) != nil ? fn : nil
            } else {
                let fn = String(format: "f_%03d.tif", i)
                return (try? ctx.writeTIFFRepresentation(of: ci, to: wd.appendingPathComponent(fn), format: .RGBA16, colorSpace: workingCS, options: [:])) != nil ? fn : nil
            }
        }
        guard inputs.count >= 2 else { return nil }
        onProgress?(0.52, "Hugin: Generating project...")
        guard execHugin(g, ["-f", "50", "-o", "p.pto"] + inputs, wd) else { return nil }
        onProgress?(0.58, "Hugin: Matching control points...")
        guard execHugin(f, ["--multirow", "--sieve1width", "640", "--sieve1height", "480", "-o", "p.pto", "p.pto"], wd) else { return nil }
        onProgress?(0.68, "Hugin: Optimizing alignment...")
        let opt = levelExposure ? ["-a", "-m", "-l", "-s", "-o", "p.pto", "p.pto"] : ["-a", "-l", "-s", "-o", "p.pto", "p.pto"]
        let pj = projection == .perspective ? "0" : (projection == .cylindrical ? "1" : "2")
        guard execHugin(o, opt, wd) else { return nil }
        onProgress?(0.74, "Hugin: Framing canvas...")
        let maxW = Int(images.map { $0.extent.width }.max() ?? 1600) * images.count
        let cappedW = isPreview ? min(max(1800, maxW), 3200) : min(max(3000, maxW), 14000)
        guard execHugin(m, ["--projection=\(pj)", "--fov=AUTO", "--canvas=\(cappedW)xAUTO", autoCrop ? "--crop=AUTO" : "--crop=NONE", "-o", "p.pto", "p.pto"], wd) else { return nil }
        onProgress?(0.80, "Hugin: Warping frames...")
        guard execHugin(n, ["-m", "TIFF_m", "-z", "NONE", "-o", "rem", "p.pto"], wd) else { return nil }
        let rems = ((try? FileManager.default.contentsOfDirectory(atPath: wd.path)) ?? []).filter { $0.hasPrefix("rem") && $0.hasSuffix(".tif") }.sorted()
        onProgress?(0.90, "Hugin: Blending seams...")
        guard !rems.isEmpty, execHugin(v, ["--seam=blend", "-o", "out.tif"] + rems, wd), var comp = CIImage(contentsOf: wd.appendingPathComponent("out.tif"), options: [.applyOrientationProperty: false]) else { return nil }
        if let hs = CIFilter(name: "CIHighlightShadowAdjust") { hs.setValue(comp, forKey: kCIInputImageKey); hs.setValue(0.32, forKey: "inputShadowAmount"); hs.setValue(1.0, forKey: "inputHighlightAmount"); if let out = hs.outputImage { comp = out } }
        return comp.transformed(by: CGAffineTransform(translationX: -comp.extent.origin.x, y: -comp.extent.origin.y))
    }

    func saveStitchedPanorama(engine: PanoramaEngine = .opencv, projection: PanoramaProjection, direction: PanoramaDirection = .auto, autoCrop: Bool, levelExposure: Bool, groupInStack: Bool = true, format: PanoramaSaveFormat = .jpg, onProgress: (@Sendable (Double, String) -> Void)? = nil, onFinished: (@MainActor () -> Void)? = nil) {
        let sel = panoramaAssets; guard sel.count >= 2 else { return }
        let sourceIDs = sel.map(\.localIdentifier); isStitching = true; statusText = "Rendering \(projection.rawValue) Panorama..."; let aid = selectedAlbumID
        Task.detached(priority: .userInitiated) {
            let ctx = CIContext(options: [.useSoftwareRenderer: false])
            guard let ci = LibraryStore.buildPanoramaCI(from: sel, engine: engine, projection: projection, direction: direction, autoCrop: autoCrop, levelExposure: levelExposure, maxDimension: 100000, onProgress: { pct, msg in
                onProgress?(pct * 0.92, msg); Task { @MainActor in self.statusText = "\(msg) (\(Int((pct * 92).rounded()))%)" }
            }), let cs = CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpace(name: CGColorSpace.sRGB) else {
                await MainActor.run { self.isStitching = false; self.statusText = "Panorama stitching failed."; onFinished?() }; return
            }
            onProgress?(0.94, "Writing \(format.rawValue) master..."); let ext = format == .tiff ? "tif" : (format == .png ? "png" : "jpg")
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("Pano_\(UUID().uuidString).\(ext)")
            if format == .tiff { try? ctx.writeTIFFRepresentation(of: ci, to: url, format: .RGBA16, colorSpace: cs, options: [:]) }
            else if format == .png { try? ctx.writePNGRepresentation(of: ci, to: url, format: .RGBA8, colorSpace: cs, options: [:]) }
            else { try? ctx.writeJPEGRepresentation(of: ci, to: url, colorSpace: cs, options: [kCGImageDestinationLossyCompressionQuality as CIImageRepresentationOption: 0.99]) }
            onProgress?(0.98, "Saving to Apple Photos..."); var createdID: String?
            PHPhotoLibrary.shared().performChanges({
                if let req = PHAssetChangeRequest.creationRequestForAssetFromImage(atFileURL: url), let ph = req.placeholderForCreatedAsset {
                    createdID = ph.localIdentifier
                    if aid != "ALL_PHOTOS", !aid.hasPrefix("SMART_"), let al = PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [aid], options: nil).firstObject { PHAssetCollectionChangeRequest(for: al)?.addAssets([ph] as NSFastEnumeration) }
                }
            }) { ok, err in
                try? FileManager.default.removeItem(at: url); let savedID = createdID
                Task { @MainActor in
                    onProgress?(1.0, "Done!"); self.isStitching = false; self.showPanoramaSheet = false
                    if ok { try? await Task.sleep(nanoseconds: 750_000_000); self.loadAssets(); if groupInStack, let cid = savedID { self.createResultStack(resultID: cid, sourceIDs: sourceIDs) }; self.statusText = "Saved \(projection.rawValue) Panorama!" }
                    else { self.statusText = "Panorama save error: \(err?.localizedDescription ?? "Unknown")" }
                    onFinished?()
                }
            }
        }
    }
}
struct PanoramaPreviewSheet: View {
    @ObservedObject var store: LibraryStore
    @State private var engine: PanoramaEngine = .opencv
    @State private var projection: PanoramaProjection = .cylindrical
    @State private var direction: PanoramaDirection = .auto
    @State private var autoCrop = true
    @State private var levelExposure = true
    @State private var groupInStack = true
    @State private var saveFormat: PanoramaSaveFormat = .jpg
    @State private var previewImg: NSImage?
    @State private var previewCache: [String: NSImage] = [:]
    @State private var busy = false
    @State private var isExporting = false
    @State private var progress: Double = 0.0
    @State private var progressText: String = "Starting..."
    @State private var showLoupe: Bool = false

    private func cacheKey(eng: PanoramaEngine, proj: PanoramaProjection, dir: PanoramaDirection, crop: Bool, level: Bool) -> String {
        "\(store.panoramaAssets.map(\.localIdentifier).joined(separator: ","))|\(eng.rawValue)|\(proj.rawValue)|\(dir.rawValue)|\(crop)|\(level)"
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Text("Panorama Merge Preview (\(store.panoramaAssets.count) Frames • \(Int(previewImg?.size.width ?? 0))×\(Int(previewImg?.size.height ?? 0)))").font(.headline)
                Spacer()
                Button(action: { showLoupe.toggle() }) { Label("Loupe", systemImage: "loupe").font(.caption) }
                    .buttonStyle(.bordered).controlSize(.small).disabled(previewImg == nil || isExporting)
                Picker("", selection: $saveFormat) { ForEach(PanoramaSaveFormat.allCases) { Text($0.rawValue).tag($0) } }
                    .labelsHidden().pickerStyle(.segmented).frame(width: 145).controlSize(.small).disabled(isExporting)
                Button("Cancel") { store.showPanoramaSheet = false }.disabled(isExporting)
                Button("Merge & Save (\(saveFormat.rawValue))") {
                    isExporting = true; busy = true; progress = 0.02; progressText = "Merging full resolution..."
                    store.saveStitchedPanorama(engine: engine, projection: projection, direction: direction, autoCrop: autoCrop, levelExposure: levelExposure, groupInStack: groupInStack, format: saveFormat, onProgress: { f, m in Task { @MainActor in progress = f; progressText = m } }, onFinished: { isExporting = false; busy = false })
                }.buttonStyle(.borderedProminent).tint(.orange).disabled(busy || isExporting || previewImg == nil)
            }.padding(14).background(Color(white: 0.14))
            HStack(spacing: 0) {
                ZStack {
                    Color(white: 0.09)
                    if busy || isExporting {
                        VStack(spacing: 10) {
                            HStack {
                                ProgressView().controlSize(.small)
                                Text(progressText).font(.subheadline.monospacedDigit()).foregroundColor(.white)
                                Spacer()
                                Text("\(Int((progress * 100).rounded()))%").font(.subheadline.bold().monospacedDigit()).foregroundColor(.orange)
                            }
                            ProgressView(value: progress, total: 1.0).progressViewStyle(.linear).tint(.orange)
                        }.padding(20).frame(width: 390).background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12))
                    } else if let img = previewImg {
                        Image(nsImage: img).resizable().scaledToFit().padding(16)
                            .overlay { if showLoupe { ApertureLoupeOverlay(image: img, isPresented: $showLoupe) } }
                    } else {
                        Text("Could not decode selected frames").foregroundColor(.orange)
                    }
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
                VStack(alignment: .leading, spacing: 12) {
                    Text("STITCHER ENGINE").font(.caption2.bold()).foregroundColor(.orange)
                    Picker("", selection: $engine) { ForEach(PanoramaEngine.allCases) { Text($0.rawValue).tag($0) } }.labelsHidden().pickerStyle(.segmented).controlSize(.small).disabled(isExporting)
                    Divider()
                    Text("PROJECTION").font(.caption2.bold()).foregroundColor(.orange)
                    ForEach(PanoramaProjection.allCases) { m in
                        Button(action: { projection = m }) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(m.rawValue).font(.subheadline.bold()).foregroundColor(projection == m ? .orange : .white)
                                Text(m.subtitle).font(.caption2).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
                            }.padding(8).frame(maxWidth: .infinity, alignment: .leading).background(projection == m ? Color.orange.opacity(0.15) : Color.clear, in: RoundedRectangle(cornerRadius: 8))
                        }.buttonStyle(.plain).disabled(isExporting)
                    }
                    Divider()
                    Picker("", selection: $direction) { ForEach(PanoramaDirection.allCases) { Text($0.rawValue).tag($0) } }.labelsHidden().pickerStyle(.segmented).controlSize(.small).disabled(isExporting)
                    Toggle("Auto Crop Edges", isOn: $autoCrop).font(.caption).disabled(isExporting)
                    Toggle("Level Exposure", isOn: $levelExposure).font(.caption).disabled(isExporting)
                    Toggle("Group with Source Photos", isOn: $groupInStack).font(.caption).disabled(isExporting)
                    Spacer()
                }.padding(14).frame(width: 295).background(Color(white: 0.13))
            }
        }
        .frame(width: (NSScreen.main?.visibleFrame.width ?? 1440) * 0.92, height: (NSScreen.main?.visibleFrame.height ?? 900) * 0.90)
        .onAppear { run() }.onChange(of: engine) { run() }.onChange(of: projection) { run() }.onChange(of: direction) { run() }.onChange(of: autoCrop) { run() }.onChange(of: levelExposure) { run() }
    }

    func run() {
        let key = cacheKey(eng: engine, proj: projection, dir: direction, crop: autoCrop, level: levelExposure)
        if let hit = previewCache[key] { previewImg = hit; busy = false; return }
        let a = store.panoramaAssets, e = engine, p = projection, d = direction, c = autoCrop, l = levelExposure
        busy = true; progress = 0.02; progressText = "Preparing \(a.count) frames..."
        Task.detached(priority: .userInitiated) {
            let ctx = CIContext(options: [.useSoftwareRenderer: false])
            let out: NSImage?
            if let ci = LibraryStore.buildPanoramaCI(from: a, engine: e, projection: p, direction: d, autoCrop: c, levelExposure: l, maxDimension: (e == .hugin ? 1400 : 2400), onProgress: { f, m in Task { @MainActor in progress = f; progressText = m } }),
               let cg = ctx.createCGImage(ci, from: ci.extent) {
                out = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
            } else { out = nil }
            await MainActor.run { if let out { previewCache[key] = out }; previewImg = out; busy = false }
        }
    }
}

struct PanoramaPreviewSheet: View {
    @ObservedObject var store: LibraryStore
    @State private var engine: PanoramaEngine = .opencv
    @State private var projection: PanoramaProjection = .cylindrical
    @State private var direction: PanoramaDirection = .auto
    @State private var autoCrop = true
    @State private var levelExposure = true
    @State private var groupInStack = true
    @State private var saveFormat: PanoramaSaveFormat = .jpg
    @State private var previewImg: NSImage?
    @State private var previewCache: [String: NSImage] = [:]
    @State private var busy = false
    @State private var isExporting = false
    @State private var progress: Double = 0.0
    @State private var progressText: String = "Starting..."
    @State private var showLoupe: Bool = false

    private func cacheKey() -> String {
        "\(store.panoramaAssets.map(\.localIdentifier).joined(separator: ","))|\(engine.rawValue)|\(projection.rawValue)|\(direction.rawValue)|\(autoCrop)|\(levelExposure)"
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Text("Panorama Merge Preview (\(store.panoramaAssets.count) Frames • \(Int(previewImg?.size.width ?? 0))×\(Int(previewImg?.size.height ?? 0)))").font(.headline)
                Spacer()
                Button(action: { showLoupe.toggle() }) { Label("Loupe", systemImage: "loupe").font(.caption) }
                    .buttonStyle(.bordered).controlSize(.small).disabled(previewImg == nil || isExporting)
                Picker("", selection: $saveFormat) { ForEach(PanoramaSaveFormat.allCases) { Text($0.rawValue).tag($0) } }
                    .labelsHidden().pickerStyle(.segmented).frame(width: 145).controlSize(.small).disabled(isExporting)
                Button("Cancel") { store.showPanoramaSheet = false }.disabled(isExporting)
                Button("Merge & Save (\(saveFormat.rawValue))") {
                    isExporting = true; busy = true; progress = 0.02; progressText = "Merging full resolution..."
                    store.saveStitchedPanorama(engine: engine, projection: projection, direction: direction, autoCrop: autoCrop, levelExposure: levelExposure, groupInStack: groupInStack, format: saveFormat, onProgress: { f, m in Task { @MainActor in progress = f; progressText = m } }, onFinished: { isExporting = false; busy = false })
                }.buttonStyle(.borderedProminent).tint(.orange).disabled(busy || isExporting || previewImg == nil)
            }.padding(14).background(Color(white: 0.14))
            HStack(spacing: 0) {
                ZStack {
                    Color(white: 0.09)
                    if busy || isExporting {
                        VStack(spacing: 10) {
                            HStack { ProgressView().controlSize(.small); Text(progressText).font(.subheadline.monospacedDigit()).foregroundColor(.white); Spacer(); Text("\(Int((progress * 100).rounded()))%").font(.subheadline.bold().monospacedDigit()).foregroundColor(.orange) }
                            ProgressView(value: progress, total: 1.0).progressViewStyle(.linear).tint(.orange)
                        }.padding(20).frame(width: 390).background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12))
                    } else if let img = previewImg {
                        Image(nsImage: img).resizable().scaledToFit().padding(16).overlay { if showLoupe { ApertureLoupeOverlay(image: img, isPresented: $showLoupe) } }
                    } else {
                        Text("Could not decode selected frames").foregroundColor(.orange)
                    }
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
                VStack(alignment: .leading, spacing: 12) {
                    Text("STITCHER ENGINE").font(.caption2.bold()).foregroundColor(.orange)
                    Picker("", selection: $engine) { ForEach(PanoramaEngine.allCases) { Text($0.rawValue).tag($0) } }.labelsHidden().pickerStyle(.segmented).controlSize(.small).disabled(isExporting)
                    Divider()
                    Text("PROJECTION").font(.caption2.bold()).foregroundColor(.orange)
                    ForEach(PanoramaProjection.allCases) { m in
                        Button(action: { projection = m }) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(m.rawValue).font(.subheadline.bold()).foregroundColor(projection == m ? .orange : .white)
                                Text(m.subtitle).font(.caption2).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
                            }.padding(8).frame(maxWidth: .infinity, alignment: .leading).background(projection == m ? Color.orange.opacity(0.15) : Color.clear, in: RoundedRectangle(cornerRadius: 8))
                        }.buttonStyle(.plain).disabled(isExporting)
                    }
                    Divider()
                    Picker("", selection: $direction) { ForEach(PanoramaDirection.allCases) { Text($0.rawValue).tag($0) } }.labelsHidden().pickerStyle(.segmented).controlSize(.small).disabled(isExporting)
                    Toggle("Auto Crop Edges", isOn: $autoCrop).font(.caption).disabled(isExporting)
                    Toggle("Level Exposure", isOn: $levelExposure).font(.caption).disabled(isExporting)
                    Toggle("Group with Source Photos", isOn: $groupInStack).font(.caption).disabled(isExporting)
                    Spacer()
                }.padding(14).frame(width: 295).background(Color(white: 0.13))
            }
        }
        .frame(width: (NSScreen.main?.visibleFrame.width ?? 1440) * 0.92, height: (NSScreen.main?.visibleFrame.height ?? 900) * 0.90)
        .onAppear { run() }.onChange(of: engine) { run() }.onChange(of: projection) { run() }.onChange(of: direction) { run() }.onChange(of: autoCrop) { run() }.onChange(of: levelExposure) { run() }
    }

    func run() {
        let key = cacheKey()
        if let hit = previewCache[key] { previewImg = hit; busy = false; return }
        let a = store.panoramaAssets, e = engine, p = projection, d = direction, c = autoCrop, l = levelExposure
        busy = true; progress = 0.02; progressText = "Preparing \(a.count) frames..."
        Task.detached(priority: .userInitiated) {
            let ctx = CIContext(options: [.useSoftwareRenderer: false])
            let out: NSImage?
            if let ci = LibraryStore.buildPanoramaCI(from: a, engine: e, projection: p, direction: d, autoCrop: c, levelExposure: l, maxDimension: (e == .hugin ? 1400 : 2400), onProgress: { f, m in Task { @MainActor in progress = f; progressText = m } }),
               let cg = ctx.createCGImage(ci, from: ci.extent) {
                out = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
            } else { out = nil }
            await MainActor.run { if let out { previewCache[key] = out }; previewImg = out; busy = false }
        }
    }
}
