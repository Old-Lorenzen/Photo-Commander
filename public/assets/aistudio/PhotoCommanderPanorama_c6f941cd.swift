import SwiftUI
import Photos
import CoreImage
import CoreImage.CIFilterBuiltins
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

    nonisolated static func decodePanoramaFrames(from assets: [PHAsset], maxDimension: CGFloat, onProgress: (@Sendable (Double, String) -> Void)? = nil) -> [CIImage] {
        let workingCS = CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()
        let sharedCtx = CIContext(options: [.useSoftwareRenderer: false, .workingColorSpace: workingCS])
        let count = assets.count
        var slots = Array<CIImage?>(repeating: nil, count: count)
        var anchorTemp: Float?; var anchorTint: Float?
        let mid = count / 2
        let order = [mid] + (0..<count).filter { $0 != mid }
        for (step, idx) in order.enumerated() {
            let asset = assets[idx]
            onProgress?(Double(step) / Double(max(1, count)) * 0.40, "Decoding frame \(step + 1) of \(count)...")
            autoreleasepool {
                var decoded: CIImage?
                let opts = PHImageRequestOptions(); opts.isSynchronous = true; opts.deliveryMode = .highQualityFormat; opts.resizeMode = .none; opts.isNetworkAccessAllowed = true
                PHImageManager.default().requestImageDataAndOrientation(for: asset, options: opts) { data, dataUTI, _, _ in
                    guard let data else { return }
                    if let raw = CIRAWFilter(imageData: data, identifierHint: dataUTI) ?? CIRAWFilter(imageData: data) {
                        if idx == mid { anchorTemp = raw.neutralTemperature; anchorTint = raw.neutralTint }
                        else if let t = anchorTemp, let tint = anchorTint { raw.neutralTemperature = t; raw.neutralTint = tint }
                        raw.boostAmount = 1.0; raw.boostShadowAmount = 0.35
                        if let out = raw.outputImage {
                            let m = max(out.extent.width, out.extent.height)
                            decoded = m > maxDimension ? out.transformed(by: CGAffineTransform(scaleX: maxDimension / m, y: maxDimension / m)) : out
                        }
                    }
                    if decoded == nil, let ci = CIImage(data: data, options: [.applyOrientationProperty: true]) {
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
                if let cg = sharedCtx.createCGImage(ci, from: ci.extent, format: .RGBA8, colorSpace: workingCS) { slots[idx] = CIImage(cgImage: cg) }
            }
        }
        return slots.compactMap { $0 }
    }

    nonisolated static func buildPanoramaCI(from assets: [PHAsset], cachedFrames: [CIImage]? = nil, engine: PanoramaEngine = .opencv, projection: PanoramaProjection, direction: PanoramaDirection = .auto, autoCrop: Bool, levelExposure: Bool, maxDimension: CGFloat, onProgress: (@Sendable (Double, String) -> Void)? = nil) -> CIImage? {
        let workingCS = CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()
        var images = cachedFrames ?? decodePanoramaFrames(from: assets, maxDimension: maxDimension, onProgress: onProgress)
        if direction == .rightToLeft { images.reverse() }
        guard images.count >= 2 else { onProgress?(0, "Only decoded \(images.count) of \(assets.count) frames"); return nil }
        if engine == .hugin { return runHuginPipeline(images: images, workingCS: workingCS, projection: projection, autoCrop: autoCrop, levelExposure: levelExposure, onProgress: onProgress) }
        onProgress?(0.44, "Preparing buffers for OpenCV stitcher...")
        let ctx = CIContext(options: [.useSoftwareRenderer: false, .workingColorSpace: workingCS])
        let cgList = images.compactMap { ctx.createCGImage($0, from: $0.extent, format: .RGBA8, colorSpace: workingCS) }
        let modeInt = projection == .cylindrical ? 0 : (projection == .perspective ? 1 : 2)
        guard let stitchedCG = PanoramaBridge.stitchCGImages(cgList as [Any], projectionMode: modeInt, levelExposure: levelExposure, autoCrop: autoCrop, progress: { pct, msg in onProgress?(pct, msg) }) else { return nil }
        onProgress?(0.96, "Finalizing panorama...")
        var comp = CIImage(cgImage: stitchedCG)
        if let hs = CIFilter(name: "CIHighlightShadowAdjust") { hs.setValue(comp, forKey: kCIInputImageKey); hs.setValue(0.32, forKey: "inputShadowAmount"); hs.setValue(1.0, forKey: "inputHighlightAmount"); if let out = hs.outputImage { comp = out } }
        return comp.transformed(by: CGAffineTransform(translationX: -comp.extent.origin.x, y: -comp.extent.origin.y))
    }

    nonisolated private static func huginTool(_ n: String) -> URL? {
        if let u = Bundle.main.resourceURL?.appendingPathComponent("Hugin/\(n)"), FileManager.default.isExecutableFile(atPath: u.path) { return u }
        let d = URL(fileURLWithPath: NSString(string: "~/Desktop/Photo Comandor/bin/\(n)").expandingTildeInPath)
        return FileManager.default.isExecutableFile(atPath: d.path) ? d : nil
    }

    nonisolated private static func execHugin(_ u: URL, _ args: [String], _ cwd: URL) -> (Bool, String) {
        let p = Process(); p.executableURL = u; p.arguments = args; p.currentDirectoryURL = cwd
        var env = ProcessInfo.processInfo.environment
        let binDir = u.deletingLastPathComponent().path
        let huginLib = "\(binDir)/lib"
        let fwDir = Bundle.main.privateFrameworksPath ?? huginLib
        let devLib = URL(fileURLWithPath: NSString(string: "~/Desktop/Photo Comandor/bin/lib").expandingTildeInPath).path
        env["PATH"] = "\(binDir):\(env["PATH"] ?? "/usr/bin:/bin")"
        env["DYLD_FALLBACK_LIBRARY_PATH"] = "\(huginLib):\(fwDir):\(devLib):/opt/homebrew/lib:/usr/local/lib"
        env["OMP_NUM_THREADS"] = "\(max(2, ProcessInfo.processInfo.activeProcessorCount))"
        p.environment = env
        let outPipe = Pipe(); let errPipe = Pipe()
        p.standardOutput = outPipe; p.standardError = errPipe
        do {
            try p.run()
            var outData = Data(); var errData = Data()
            let group = DispatchGroup()
            group.enter(); DispatchQueue.global(qos: .utility).async { outData = outPipe.fileHandleForReading.readDataToEndOfFile(); group.leave() }
            group.enter(); DispatchQueue.global(qos: .utility).async { errData = errPipe.fileHandleForReading.readDataToEndOfFile(); group.leave() }
            p.waitUntilExit(); group.wait()
            let err = String(data: errData, encoding: .utf8) ?? ""
            let out = String(data: outData, encoding: .utf8) ?? ""
            let tail = (err + "\n" + out).trimmingCharacters(in: .whitespacesAndNewlines)
            if p.terminationStatus != 0 {
                print("Hugin tool failed: \(u.lastPathComponent) status=\(p.terminationStatus) \(tail.suffix(500))")
                return (false, String(tail.suffix(300)))
            }
            return (true, "")
        } catch {
            let msg = "launch failed: \(error.localizedDescription)"
            print("Hugin tool \(u.lastPathComponent) \(msg)")
            return (false, msg)
        }
    }

    @discardableResult nonisolated private static func runHuginTool(_ u: URL, _ args: [String], _ cwd: URL, _ label: String, _ onProgress: (@Sendable (Double, String) -> Void)?) -> Bool {
        let (ok, err) = execHugin(u, args, cwd)
        if !ok { onProgress?(0, "Hugin: \(label) failed\(err.isEmpty ? "" : " — \(err)")") }
        return ok
    }

    nonisolated private static func runHuginPipeline(images: [CIImage], workingCS: CGColorSpace, projection: PanoramaProjection, autoCrop: Bool, levelExposure: Bool, onProgress: (@Sendable (Double, String) -> Void)?) -> CIImage? {
        guard let g = huginTool("pto_gen"), let f = huginTool("cpfind"), let o = huginTool("autooptimiser"), let m = huginTool("pano_modify"), let n = huginTool("nona"), let v = huginTool("verdandi") else {
            onProgress?(0, "Hugin tools missing (check Resources/Hugin or ~/Desktop/Photo Comandor/bin)")
            return nil
        }
        let wd = FileManager.default.temporaryDirectory.appendingPathComponent("Hugin_\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: wd, withIntermediateDirectories: true); defer { try? FileManager.default.removeItem(at: wd) }
        let isPreview = (images.map { max($0.extent.width, $0.extent.height) }.max() ?? 0) <= 2000
        onProgress?(0.45, isPreview ? "Preparing preview frames..." : "Writing 16-bit TIFFs...")
        let ctx = CIContext(options: [.useSoftwareRenderer: false, .workingColorSpace: workingCS])
        let inputs: [String] = images.enumerated().compactMap { i, ci in
            if isPreview {
                let fn = String(format: "f_%03d.jpg", i)
                return (try? ctx.writeJPEGRepresentation(of: ci, to: wd.appendingPathComponent(fn), colorSpace: workingCS, options: [kCGImageDestinationLossyCompressionQuality as CIImageRepresentationOption: 0.90])) != nil ? fn : nil
            } else {
                let fn = String(format: "f_%03d.tif", i)
                return (try? ctx.writeTIFFRepresentation(of: ci, to: wd.appendingPathComponent(fn), format: .RGBA16, colorSpace: workingCS, options: [:])) != nil ? fn : nil
            }
        }
        guard inputs.count >= 2 else { return nil }
        let cores = "\(max(2, ProcessInfo.processInfo.activeProcessorCount))"
        onProgress?(0.52, "Hugin: Generating project..."); guard runHuginTool(g, ["-f", "35", "-o", "p.pto"] + inputs, wd, "pto_gen", onProgress) else { return nil }
        onProgress?(0.58, "Hugin: Matching control points..."); guard runHuginTool(f, ["--multirow", "--sieve2size", "1", "--ncores", cores, "--sieve1width", "320", "--sieve1height", "240", "-o", "p.pto", "p.pto"], wd, "cpfind", onProgress) else { return nil }
        onProgress?(0.68, "Hugin: Optimizing alignment...")
        let opt = levelExposure ? ["-a", "-m", "-l", "-o", "p.pto", "p.pto"] : ["-a", "-m", "-o", "p.pto", "p.pto"]
        guard runHuginTool(o, opt, wd, "autooptimiser", onProgress) else { return nil }
        onProgress?(0.74, "Hugin: Framing canvas...")
        let targetProj = projection == .perspective ? "0" : (projection == .cylindrical ? "4" : "2")
        if !runHuginTool(m, ["--projection=\(targetProj)", "--center", "--fov=AUTO", "--canvas=AUTO", "--output-uncropped-tiff", "-o", "p.pto", "p.pto"], wd, "pano_modify", onProgress) {
            guard runHuginTool(m, ["--projection=4", "--center", "--fov=110", "--canvas=AUTO", "--output-uncropped-tiff", "-o", "p.pto", "p.pto"], wd, "pano_modify fallback", onProgress) else { return nil }
        }
        let limit = isPreview ? 1800 : 6500
        if var ptoTxt = try? String(contentsOf: wd.appendingPathComponent("p.pto"), encoding: .utf8),
           let pLine = ptoTxt.components(separatedBy: .newlines).first(where: { $0.hasPrefix("p ") }) {
            let parts = pLine.split(separator: " ")
            let cw = max(1, Int(parts.first(where: { $0.hasPrefix("w") })?.dropFirst() ?? "") ?? limit)
            let ch = max(1, Int(parts.first(where: { $0.hasPrefix("h") })?.dropFirst() ?? "") ?? limit)
            let maxSide = max(cw, ch)
            let sc = min(1.0, Double(limit) / Double(maxSide))
            let nw = max(400, Int((Double(cw) * sc).rounded()))
            let nh = max(400, Int((Double(ch) * sc).rounded()))
            _ = runHuginTool(m, ["--canvas=\(nw)x\(nh)", "--output-uncropped-tiff", "-o", "p.pto", "p.pto"], wd, "pano_modify canvas", onProgress)
            if let t2 = try? String(contentsOf: wd.appendingPathComponent("p.pto"), encoding: .utf8),
               let p2 = t2.components(separatedBy: .newlines).first(where: { $0.hasPrefix("p ") }) {
                let pt2 = p2.split(separator: " ")
                let h2 = Int(pt2.first(where: { $0.hasPrefix("h") })?.dropFirst() ?? "") ?? nh
                if h2 > limit * 2 {
                    let fixedP = "p f4 w\(Int(Double(limit) * 0.8)) h\(limit) v80 n\"TIFF_m c:LZW r:UNCROP\""
                    ptoTxt = t2.replacingOccurrences(of: p2, with: fixedP)
                    try? ptoTxt.write(to: wd.appendingPathComponent("p.pto"), atomically: true, encoding: .utf8)
                }
            }
        }
        onProgress?(0.80, "Hugin: Warping frames...")
        guard runHuginTool(n, ["-m", "TIFF_m", "-z", "PACKBITS", "-t", cores, "-o", "rem", "p.pto"], wd, "nona", onProgress) else { return nil }
        // nona uses the project's `n` prefix (usually TIFF_m), not necessarily `-o rem`.
        // Search broadly for every TIFF in the working dir and exclude input frames/out.tif.
        let inputSet = Set(inputs)
        let rems = ((try? FileManager.default.contentsOfDirectory(atPath: wd.path)) ?? []).filter { name in
            guard (name.hasSuffix(".tif") || name.hasSuffix(".tiff")) else { return false }
            guard !inputSet.contains(name), name != "out.tif", !name.hasPrefix("out.") else { return false }
            return true
        }.sorted()
        guard !rems.isEmpty else { onProgress?(0, "Hugin: 0 frames warped"); return nil }
        onProgress?(0.90, "Hugin: Blending seams...")
        guard runHuginTool(v, ["--seam=blend", "-o", "out.tif"] + rems, wd, "verdandi", onProgress) else { return nil }
        guard var comp = CIImage(contentsOf: wd.appendingPathComponent("out.tif"), options: [.applyOrientationProperty: false]) else { onProgress?(0, "Hugin: verdandi produced no output"); return nil }
        if let hs = CIFilter(name: "CIHighlightShadowAdjust") { hs.setValue(comp, forKey: kCIInputImageKey); hs.setValue(0.32, forKey: "inputShadowAmount"); hs.setValue(1.0, forKey: "inputHighlightAmount"); if let out = hs.outputImage { comp = out } }
        return comp.transformed(by: CGAffineTransform(translationX: -comp.extent.origin.x, y: -comp.extent.origin.y))
    }

    func saveStitchedPanorama(engine: PanoramaEngine = .opencv, projection: PanoramaProjection, direction: PanoramaDirection = .auto, autoCrop: Bool, levelExposure: Bool, groupInStack: Bool = true, format: PanoramaSaveFormat = .jpg, onProgress: (@Sendable (Double, String) -> Void)? = nil, onFinished: (@MainActor () -> Void)? = nil) {
        let sel = panoramaAssets; guard sel.count >= 2 else { return }
        let sourceIDs = sel.map(\.localIdentifier); isStitching = true; statusText = "Rendering \(projection.rawValue) Panorama..."; let aid = selectedAlbumID
        Task.detached(priority: .userInitiated) {
            let ctx = CIContext(options: [.useSoftwareRenderer: false])
            guard let ci = LibraryStore.buildPanoramaCI(from: sel, engine: engine, projection: projection, direction: direction, autoCrop: autoCrop, levelExposure: levelExposure, maxDimension: 8000, onProgress: { pct, msg in
                onProgress?(pct * 0.92, msg); Task { @MainActor in self.statusText = "\(msg) (\(Int((pct * 92).rounded()))%)" }
            }), let cs = CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpace(name: CGColorSpace.sRGB) else {
                await MainActor.run { self.isStitching = false; self.statusText = "Panorama stitching failed."; onFinished?() }; return
            }
            onProgress?(0.94, "Writing \(format.rawValue) master..."); let ext = format == .tiff ? "tif" : (format == .png ? "png" : "jpg")
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("Pano_\(UUID().uuidString).\(ext)")
            if format == .tiff { try? ctx.writeTIFFRepresentation(of: ci, to: url, format: .RGBA16, colorSpace: cs, options: [:]) }
            else if format == .png { try? ctx.writePNGRepresentation(of: ci, to: url, format: .RGBA8, colorSpace: cs, options: [:]) }
            else { try? ctx.writeJPEGRepresentation(of: ci, to: url, colorSpace: cs, options: [kCGImageDestinationLossyCompressionQuality as CIImageRepresentationOption: 0.99]) }
            onProgress?(0.98, "Saving to Apple Photos..."); nonisolated(unsafe) var createdID: String?
            PHPhotoLibrary.shared().performChanges({
                if let req = PHAssetChangeRequest.creationRequestForAssetFromImage(atFileURL: url), let ph = req.placeholderForCreatedAsset {
                    createdID = ph.localIdentifier
                    if aid != "ALL_PHOTOS", !aid.hasPrefix("SMART_"), let al = PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [aid], options: nil).firstObject { PHAssetCollectionChangeRequest(for: al)?.addAssets([ph] as NSFastEnumeration) }
                }
            }) { ok, err in
                try? FileManager.default.removeItem(at: url); let savedID = createdID
                Task { @MainActor in
                    onProgress?(1.0, "Done!"); self.isStitching = false; self.showPanoramaSheet = false
                    if ok {
                        if let cid = savedID, let newAsset = PHAsset.fetchAssets(withLocalIdentifiers: [cid], options: nil).firstObject {
                            if !self.assets.contains(where: { $0.localIdentifier == cid }) {
                                self.assets.insert(newAsset, at: 0)
                                self.filteredGridAssets.insert(newAsset, at: 0)
                            }
                            if groupInStack { self.createResultStack(resultID: cid, sourceIDs: sourceIDs) }
                        } else {
                            self.loadAssets()
                        }
                        self.statusText = "Saved \(projection.rawValue) Panorama!"
                    }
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
    @State private var decodedPreviewFrames: [CIImage]? = nil
    @State private var busy = false
    @State private var isExporting = false
    @State private var progress: Double = 0.0
    @State private var progressText: String = "Starting..."
    @State private var showLoupe: Bool = false
    @State private var previewTask: Task<Void, Never>? = nil

    private func cacheKey() -> String {
        "\(store.panoramaAssets.map(\.localIdentifier).joined(separator: ","))|\(engine.rawValue)|\(projection.rawValue)|\(direction.rawValue)|\(autoCrop)|\(levelExposure)"
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Text("Panorama Merge Preview (\(store.panoramaAssets.count) Frames • \(Int(previewImg?.size.width ?? 0))×\(Int(previewImg?.size.height ?? 0)))").font(.headline)
                Spacer()
                Button(action: { showLoupe.toggle() }) { Label("Loupe", systemImage: "loupe").font(.caption) }.buttonStyle(.bordered).controlSize(.small).disabled(previewImg == nil || isExporting)
                Picker("", selection: $saveFormat) { ForEach(PanoramaSaveFormat.allCases) { Text($0.rawValue).tag($0) } }.labelsHidden().pickerStyle(.segmented).frame(width: 145).controlSize(.small).disabled(isExporting)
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
                        Image(nsImage: img).resizable().scaledToFit().padding(16).overlay { if showLoupe { PhotoCommanderLoupeOverlay(image: img, isPresented: $showLoupe) } }
                    } else { Text(progressText).foregroundColor(.orange) }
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
        let a = store.panoramaAssets, e = engine, p = projection, d = direction, c = autoCrop, l = levelExposure, cached = decodedPreviewFrames
        busy = true; progress = 0.02; progressText = "Preparing \(a.count) frames..."
        previewTask?.cancel()
        previewTask = Task.detached(priority: .userInitiated) {
            let frames = cached ?? LibraryStore.decodePanoramaFrames(from: a, maxDimension: 1500, onProgress: { f, m in Task { @MainActor in progress = f; progressText = m } })
            let ctx = CIContext(options: [.useSoftwareRenderer: false])
            let out: NSImage?
            if let ci = LibraryStore.buildPanoramaCI(from: a, cachedFrames: frames, engine: e, projection: p, direction: d, autoCrop: c, levelExposure: l, maxDimension: 1500, onProgress: { f, m in Task { @MainActor in progress = f; progressText = m } }),
               let cg = ctx.createCGImage(ci, from: ci.extent) {
                out = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
            } else { out = nil }
            await MainActor.run {
                if self.decodedPreviewFrames == nil && !frames.isEmpty { self.decodedPreviewFrames = frames }
                if let out { previewCache[key] = out }; previewImg = out; busy = false
            }
        }
    }
}
