import SwiftUI
import Photos
import CoreImage
import CoreImage.CIFilterBuiltins
import AppKit

enum PanoramaEngine: String, CaseIterable, Identifiable { case hugin = "Panorama Pro"; var id: String { rawValue } }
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
    nonisolated static let panoWorkingCS: CGColorSpace = CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()
    nonisolated static let sharedPanoContext: CIContext = CIContext(options: [.useSoftwareRenderer: false, .workingColorSpace: panoWorkingCS, .cacheIntermediates: false])

    func openPanoramaPreview() {
        let filtered = isAllSelected ? assets : assets.filter { selectedAssetIDs.contains($0.localIdentifier) }
        var nameMap: [String: String] = [:]
        let sel = filtered.sorted { a, b in
            let d1 = a.creationDate ?? .distantPast, d2 = b.creationDate ?? .distantPast
            if abs(d1.timeIntervalSince(d2)) > 0.5 { return d1 < d2 }
            let n1 = nameMap[a.localIdentifier] ?? { let n = PHAssetResource.assetResources(for: a).first?.originalFilename ?? ""; nameMap[a.localIdentifier] = n; return n }()
            let n2 = nameMap[b.localIdentifier] ?? { let n = PHAssetResource.assetResources(for: b).first?.originalFilename ?? ""; nameMap[b.localIdentifier] = n; return n }()
            return n1.localizedStandardCompare(n2) == .orderedAscending
        }
        guard sel.count >= 2 else { statusText = "Select at least 2 photos"; return }
        panoramaAssets = sel
        showPanoramaSheet = true
    }

    nonisolated static func extractFocal35mm(from assets: [PHAsset]) -> Int {
        guard !assets.isEmpty else { return 35 }
        let midAsset = assets[assets.count / 2]
        var focal35 = 35
        let opts = PHImageRequestOptions(); opts.isSynchronous = true; opts.deliveryMode = .fastFormat; opts.isNetworkAccessAllowed = false
        PHImageManager.default().requestImageDataAndOrientation(for: midAsset, options: opts) { data, _, _, _ in
            guard let data, let src = CGImageSourceCreateWithData(data as CFData, nil),
                  let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [String: Any],
                  let exif = props[kCGImagePropertyExifDictionary as String] as? [String: Any] else { return }
            if let f35 = (exif[kCGImagePropertyExifFocalLenIn35mmFilm as String] as? NSNumber)?.intValue, f35 >= 8, f35 <= 800 {
                focal35 = f35
            } else if let fl = (exif[kCGImagePropertyExifFocalLength as String] as? NSNumber)?.doubleValue, fl >= 8, fl <= 800 {
                focal35 = Int(fl.rounded())
            }
        }
        return focal35
    }

    nonisolated static func decodePanoramaFrames(from assets: [PHAsset], maxDimension: CGFloat, isCancelled: (@Sendable () -> Bool)? = nil, onProgress: (@Sendable (Double, String) -> Void)? = nil) -> [CIImage] {
        let workingCS = panoWorkingCS
        let sharedCtx = sharedPanoContext
        let count = assets.count
        guard count > 0 else { return [] }
        let lock = NSLock()
        nonisolated(unsafe) var slots = Array<CIImage?>(repeating: nil, count: count)
        nonisolated(unsafe) var anchorTemp: Float?
        nonisolated(unsafe) var anchorTint: Float?
        nonisolated(unsafe) var doneCount = 0
        let mid = count / 2

        @Sendable func decodeOne(_ idx: Int, isAnchor: Bool) {
            if isCancelled?() == true { return }
            let asset = assets[idx]
            autoreleasepool {
                var decoded: CIImage?
                let opts = PHImageRequestOptions(); opts.isSynchronous = true; opts.deliveryMode = .highQualityFormat; opts.resizeMode = .none; opts.isNetworkAccessAllowed = true
                PHImageManager.default().requestImageDataAndOrientation(for: asset, options: opts) { data, dataUTI, _, _ in
                    guard let data, isCancelled?() != true else { return }
                    if let raw = CIRAWFilter(imageData: data, identifierHint: dataUTI) ?? CIRAWFilter(imageData: data) {
                        if isAnchor {
                            lock.lock(); anchorTemp = raw.neutralTemperature; anchorTint = raw.neutralTint; lock.unlock()
                        } else {
                            lock.lock(); let t = anchorTemp; let tint = anchorTint; lock.unlock()
                            if let t, let tint { raw.neutralTemperature = t; raw.neutralTint = tint }
                        }
                        raw.boostAmount = 1.0; raw.boostShadowAmount = 0.35
                        let nat = raw.nativeSize
                        let natMax = max(nat.width, nat.height)
                        if natMax > maxDimension { raw.scaleFactor = Float(maxDimension / natMax) }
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
                if decoded == nil, isCancelled?() != true {
                    let fOpts = PHImageRequestOptions(); fOpts.isSynchronous = true; fOpts.deliveryMode = .highQualityFormat; fOpts.resizeMode = .exact; fOpts.isNetworkAccessAllowed = true
                    PHImageManager.default().requestImage(for: asset, targetSize: CGSize(width: maxDimension, height: maxDimension), contentMode: .aspectFit, options: fOpts) { nsImg, _ in
                        if let cg = nsImg?.cgImage(forProposedRect: nil, context: nil, hints: nil) { decoded = CIImage(cgImage: cg) }
                    }
                }
                guard var ci = decoded, ci.extent.width > 50, ci.extent.height > 50 else { return }
                ci = ci.transformed(by: CGAffineTransform(translationX: -ci.extent.origin.x, y: -ci.extent.origin.y))
                if let cg = sharedCtx.createCGImage(ci, from: ci.extent, format: .RGBA8, colorSpace: workingCS) {
                    lock.lock(); slots[idx] = CIImage(cgImage: cg); lock.unlock()
                }
            }
            lock.lock(); doneCount += 1; let cur = doneCount; lock.unlock()
            onProgress?(Double(cur) / Double(max(1, count)) * 0.40, "Decoding frame \(cur) of \(count)...")
        }

        onProgress?(0.02, "Decoding anchor frame 1 of \(count)...")
        decodeOne(mid, isAnchor: true)
        let others = (0..<count).filter { $0 != mid }
        if !others.isEmpty && isCancelled?() != true {
            let decodeLimit = DispatchSemaphore(value: max(2, min(4, ProcessInfo.processInfo.activeProcessorCount / 2)))
            DispatchQueue.concurrentPerform(iterations: others.count) { i in
                decodeLimit.wait(); defer { decodeLimit.signal() }
                if isCancelled?() == true { return }
                decodeOne(others[i], isAnchor: false)
            }
        }
        return slots.compactMap { $0 }
    }

    nonisolated static func buildPanoramaCI(from assets: [PHAsset], cachedFrames: [CIImage]? = nil, engine: PanoramaEngine = .hugin, projection: PanoramaProjection, direction: PanoramaDirection = .auto, autoCrop: Bool, levelExposure: Bool, maxDimension: CGFloat, isCancelled: (@Sendable () -> Bool)? = nil, onProgress: (@Sendable (Double, String) -> Void)? = nil) -> CIImage? {
        let workingCS = panoWorkingCS
        let safePerFrameMax = assets.count >= 8 ? min(maxDimension, 4200) : min(maxDimension, 5600)
        var images = cachedFrames ?? decodePanoramaFrames(from: assets, maxDimension: safePerFrameMax, isCancelled: isCancelled, onProgress: onProgress)
        if isCancelled?() == true { return nil }
        if direction == .rightToLeft { images.reverse() }
        guard images.count >= 2 else { onProgress?(0, "Only decoded \(images.count) of \(assets.count) frames"); return nil }
        if engine == .hugin {
            let focal35 = extractFocal35mm(from: assets)
            return runHuginPipeline(images: images, focal35mm: focal35, workingCS: workingCS, projection: projection, autoCrop: autoCrop, levelExposure: levelExposure, isCancelled: isCancelled, onProgress: onProgress)
        }
        onProgress?(0.44, "Preparing frames for Apple Vision stitcher...")
        let ctx = sharedPanoContext
        let cgList = images.compactMap { $0.cgImage ?? ctx.createCGImage($0, from: $0.extent, format: .RGBA8, colorSpace: workingCS) }
        if isCancelled?() == true { return nil }
        let modeInt = projection == .cylindrical ? 0 : (projection == .perspective ? 1 : 2)
        guard let stitchedCG = PanoramaBridge.stitchCGImages(cgList as [Any], projectionMode: modeInt, levelExposure: levelExposure, autoCrop: autoCrop, progress: { pct, msg in onProgress?(pct, msg) }) else { return nil }
        onProgress?(0.96, "Finalizing panorama...")
        let comp = CIImage(cgImage: stitchedCG)
        return comp.transformed(by: CGAffineTransform(translationX: -comp.extent.origin.x, y: -comp.extent.origin.y))
    }

    nonisolated private static func huginTool(_ n: String) -> URL? {
        if let u = Bundle.main.resourceURL?.appendingPathComponent("Hugin/\(n)"), FileManager.default.isExecutableFile(atPath: u.path) { return u }
        let local = URL(fileURLWithPath: "/Volumes/Master Foto Drive/Photo Commander/bin/\(n)")
        if FileManager.default.isExecutableFile(atPath: local.path) { return local }
        let pm = URL(fileURLWithPath: "/Applications/Photo Master.app/Contents/Resources/Hugin/\(n)")
        return FileManager.default.isExecutableFile(atPath: pm.path) ? pm : nil
    }

    nonisolated private static func execHugin(_ u: URL, _ args: [String], _ cwd: URL) -> (Bool, String) {
        let p = Process(); p.executableURL = u; p.arguments = args; p.currentDirectoryURL = cwd
        var env = ProcessInfo.processInfo.environment
        let binDir = u.deletingLastPathComponent().path
        let huginLib = "\(binDir)/lib"
        let fwDir = Bundle.main.privateFrameworksPath ?? huginLib
        let devLib = "/Volumes/Master Foto Drive/Photo Commander/bin/lib"
        env["PATH"] = "\(binDir):\(env["PATH"] ?? "/usr/bin:/bin")"
        env["DYLD_FALLBACK_LIBRARY_PATH"] = "\(huginLib):\(fwDir):\(devLib):/Applications/Photo Master.app/Contents/Frameworks:/opt/homebrew/lib:/usr/local/lib"
        env["OMP_NUM_THREADS"] = "\(max(2, ProcessInfo.processInfo.activeProcessorCount))"
        p.environment = env
        let outPipe = Pipe(); let errPipe = Pipe()
        p.standardOutput = outPipe; p.standardError = errPipe
        do {
            try p.run()
            let g = DispatchGroup()
            nonisolated(unsafe) var outData = Data()
            nonisolated(unsafe) var errData = Data()
            g.enter()
            DispatchQueue.global(qos: .utility).async {
                outData = outPipe.fileHandleForReading.readDataToEndOfFile()
                g.leave()
            }
            g.enter()
            DispatchQueue.global(qos: .utility).async {
                errData = errPipe.fileHandleForReading.readDataToEndOfFile()
                g.leave()
            }
            p.waitUntilExit()
            g.wait()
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
        if !ok { onProgress?(0, "Panorama: \(label) failed\(err.isEmpty ? "" : " — \(err)")") }
        return ok
    }

    nonisolated private static func runHuginPipeline(images: [CIImage], focal35mm: Int, workingCS: CGColorSpace, projection: PanoramaProjection, autoCrop: Bool, levelExposure: Bool, isCancelled: (@Sendable () -> Bool)? = nil, onProgress: (@Sendable (Double, String) -> Void)?) -> CIImage? {
        guard let g = huginTool("pto_gen"), let f = huginTool("cpfind"), let o = huginTool("autooptimiser"), let m = huginTool("pano_modify"), let n = huginTool("nona"), let v = huginTool("verdandi") else {
            onProgress?(0, "Hugin tools missing")
            return nil
        }
        if isCancelled?() == true { return nil }
        let c = huginTool("cpclean")
        let wd = FileManager.default.temporaryDirectory.appendingPathComponent("Hugin_\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: wd, withIntermediateDirectories: true); defer { try? FileManager.default.removeItem(at: wd) }
        let isPreview = (images.map { max($0.extent.width, $0.extent.height) }.max() ?? 0) <= 2000
        onProgress?(0.45, isPreview ? "Preparing preview frames..." : "Preparing full-resolution frames...")
        let ctx = LibraryStore.sharedPanoContext
        let inputs: [String] = images.enumerated().compactMap { i, ci in
            if isCancelled?() == true { return nil }
            let fn = String(format: "f_%03d.jpg", i)
            let q: CGFloat = isPreview ? 0.92 : 0.97
            return (try? ctx.writeJPEGRepresentation(of: ci, to: wd.appendingPathComponent(fn), colorSpace: workingCS, options: [kCGImageDestinationLossyCompressionQuality as CIImageRepresentationOption: q])) != nil ? fn : nil
        }
        guard inputs.count >= 2, isCancelled?() != true else { return nil }
        let cores = "\(max(2, ProcessInfo.processInfo.activeProcessorCount))"
        let fClamped = max(10.0, min(400.0, Double(focal35mm)))
        let hfovDeg = 2.0 * atan(18.0 / fClamped) * 180.0 / .pi
        let hfovStr = String(format: "%.2f", max(5.0, min(140.0, hfovDeg)))
        onProgress?(0.50, "Hugin: Generating project (\(Int(fClamped))mm / \(hfovStr)° FOV)...")
        guard runHuginTool(g, ["-p", "0", "-f", hfovStr, "-o", "p.pto"] + inputs, wd, "pto_gen", onProgress), isCancelled?() != true else { return nil }
        onProgress?(0.56, "Hugin: Matching control points...")
        let celesteURL = f.deletingLastPathComponent().appendingPathComponent("celeste.model")
        var cpArgs = isPreview ? ["--linearmatch", "--linearmatchlen", "2", "--sieve1width", "640", "--sieve1height", "480", "--ncores", cores] : ["--linearmatch", "--linearmatchlen", "2", "--sieve1width", "800", "--sieve1height", "600", "--ncores", cores]
        if !isPreview && FileManager.default.fileExists(atPath: celesteURL.path) {
            cpArgs += ["--celeste", "--svmmodel", celesteURL.path]
        }
        cpArgs += ["-o", "p.pto", "p.pto"]
        guard runHuginTool(f, cpArgs, wd, "cpfind", onProgress), isCancelled?() != true else { return nil }
        if let c {
            onProgress?(0.63, "Hugin: Pruning outlier points...")
            _ = runHuginTool(c, ["-o", "p.pto", "p.pto"], wd, "cpclean", onProgress)
        }
        guard isCancelled?() != true else { return nil }
        onProgress?(0.69, "Hugin: Optimizing geometry & lens...")
        let optArgs = levelExposure ? ["-a", "-m", "-o", "p.pto", "p.pto"] : ["-a", "-o", "p.pto", "p.pto"]
        guard runHuginTool(o, optArgs, wd, "autooptimiser", onProgress), isCancelled?() != true else { return nil }
        onProgress?(0.75, "Hugin: Framing & straightening canvas...")
        let projCode = projection == .perspective ? "0" : (projection == .cylindrical ? "1" : "2")
        let limit = isPreview ? 1600 : 8000
        var modArgs = ["--projection=\(projCode)", "--center", "--fov=AUTO", "--canvas=AUTO"]
        if autoCrop && !isPreview { modArgs.append("--crop=AUTO") }
        modArgs += ["-o", "p.pto", "p.pto"]
        if !runHuginTool(m, modArgs, wd, "pano_modify", onProgress) {
            modArgs[0] = "--projection=1"
            guard runHuginTool(m, modArgs, wd, "pano_modify fallback", onProgress) else { return nil }
        }
        let ptoURL = wd.appendingPathComponent("p.pto")
        if var ptoTxt = try? String(contentsOf: ptoURL, encoding: .utf8),
           let pLine = ptoTxt.components(separatedBy: .newlines).first(where: { $0.hasPrefix("p ") }) {
            let tokens = pLine.split(separator: " ").map(String.init)
            let wVal = Int(tokens.first(where: { $0.hasPrefix("w") && Int($0.dropFirst()) != nil })?.dropFirst() ?? "") ?? limit
            let hVal = Int(tokens.first(where: { $0.hasPrefix("h") && Int($0.dropFirst()) != nil })?.dropFirst() ?? "") ?? limit
            let maxSide = max(1, max(wVal, hVal))
            if maxSide > limit {
                let sc = Double(limit) / Double(maxSide)
                let nw = max(400, Int((Double(wVal) * sc).rounded()))
                let nh = max(200, Int((Double(hVal) * sc).rounded()))
                let newTokens = tokens.map { tok -> String in
                    if tok.hasPrefix("w") && Int(tok.dropFirst()) != nil { return "w\(nw)" }
                    if tok.hasPrefix("h") && Int(tok.dropFirst()) != nil { return "h\(nh)" }
                    if tok.hasPrefix("S") {
                        let nums = tok.dropFirst().split(separator: ",").compactMap { Double($0) }
                        if nums.count == 4 {
                            let s0 = max(0, min(nw - 1, Int((nums[0] * sc).rounded())))
                            let s1 = max(s0 + 1, min(nw, Int((nums[1] * sc).rounded())))
                            let s2 = max(0, min(nh - 1, Int((nums[2] * sc).rounded())))
                            let s3 = max(s2 + 1, min(nh, Int((nums[3] * sc).rounded())))
                            return "S\(s0),\(s1),\(s2),\(s3)"
                        }
                    }
                    return tok
                }
                ptoTxt = ptoTxt.replacingOccurrences(of: pLine, with: newTokens.joined(separator: " "))
                try? ptoTxt.write(to: ptoURL, atomically: true, encoding: .utf8)
            }
        }
        guard isCancelled?() != true else { return nil }
        onProgress?(0.81, "Hugin: Warping frames...")
        guard runHuginTool(n, ["-m", "TIFF_m", "-z", "NONE", "-t", cores, "-o", "rem", "p.pto"], wd, "nona", onProgress), isCancelled?() != true else { return nil }
        let rems = ((try? FileManager.default.contentsOfDirectory(atPath: wd.path)) ?? []).filter { $0.hasPrefix("rem") && ($0.hasSuffix(".tif") || $0.hasSuffix(".tiff")) }.sorted()
        guard !rems.isEmpty else { onProgress?(0, "Hugin: 0 frames warped"); return nil }
        onProgress?(0.90, "Hugin: Blending seams...")
        let seamMode = "--seam=blend"
        let is360 = ((try? String(contentsOf: ptoURL, encoding: .utf8)) ?? "").contains("v360")
        var vArgs = [seamMode]
        if !isPreview { vArgs.append("--bigtiff") }
        if is360 { vArgs.append("--wrap") }
        vArgs += ["-o", "out.tif"] + rems
        guard runHuginTool(v, vArgs, wd, "verdandi", onProgress),
              let comp = CIImage(contentsOf: wd.appendingPathComponent("out.tif"), options: [.applyOrientationProperty: false]) else {
            onProgress?(0, "Hugin: verdandi produced no output")
            return nil
        }
        return comp.transformed(by: CGAffineTransform(translationX: -comp.extent.origin.x, y: -comp.extent.origin.y))
    }

    func saveStitchedPanorama(engine: PanoramaEngine = .hugin, projection: PanoramaProjection, direction: PanoramaDirection = .auto, autoCrop: Bool, levelExposure: Bool, groupInStack: Bool = true, format: PanoramaSaveFormat = .jpg, onProgress: (@Sendable (Double, String) -> Void)? = nil, onFinished: (@MainActor () -> Void)? = nil) {
        let sel = panoramaAssets; guard sel.count >= 2 else { return }
        let sourceIDs = sel.map(\.localIdentifier)
        isStitching = true
        panoramaProgress = 0.0
        showPanoramaSheet = false
        statusText = "Panorama: Decoding \(sel.count) frames..."
        let aid = selectedAlbumID
        Task.detached(priority: .utility) {
            let cs = LibraryStore.panoWorkingCS
            let ctx = LibraryStore.sharedPanoContext
            guard let ci = LibraryStore.buildPanoramaCI(from: sel, engine: engine, projection: projection, direction: direction, autoCrop: autoCrop, levelExposure: levelExposure, maxDimension: 6000, onProgress: { pct, msg in
                onProgress?(pct * 0.92, msg)
                Task { @MainActor in self.panoramaProgress = pct * 0.92; self.statusText = "Panorama: \(msg)" }
            }) else {
                await MainActor.run { self.isStitching = false; self.panoramaProgress = nil; self.statusText = "Panorama stitching failed."; onFinished?() }; return
            }
            onProgress?(0.94, "Writing \(format.rawValue) master..."); let ext = format == .tiff ? "tif" : (format == .png ? "png" : "jpg")
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("Pano_\(UUID().uuidString).\(ext)")
            do {
                if format == .tiff { try ctx.writeTIFFRepresentation(of: ci, to: url, format: .RGBA16, colorSpace: cs, options: [:]) }
                else if format == .png { try ctx.writePNGRepresentation(of: ci, to: url, format: .RGBA8, colorSpace: cs, options: [:]) }
                else { try ctx.writeJPEGRepresentation(of: ci, to: url, colorSpace: cs, options: [kCGImageDestinationLossyCompressionQuality as CIImageRepresentationOption: 0.99]) }
            } catch {
                try? FileManager.default.removeItem(at: url)
                let msg = error.localizedDescription
                await MainActor.run { self.isStitching = false; self.panoramaProgress = nil; self.statusText = "Panorama write error: \(msg)"; onFinished?() }
                return
            }
            onProgress?(0.98, "Saving to Apple Photos..."); nonisolated(unsafe) var createdID: String?
            PHPhotoLibrary.shared().performChanges({
                if let req = PHAssetChangeRequest.creationRequestForAssetFromImage(atFileURL: url), let ph = req.placeholderForCreatedAsset {
                    createdID = ph.localIdentifier
                    if aid != "ALL_PHOTOS", !aid.hasPrefix("SMART_"), let al = PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [aid], options: nil).firstObject { PHAssetCollectionChangeRequest(for: al)?.addAssets([ph] as NSFastEnumeration) }
                }
            }) { ok, err in
                try? FileManager.default.removeItem(at: url); let savedID = createdID
                Task { @MainActor in
                    onProgress?(1.0, "Done!"); self.isStitching = false; self.panoramaProgress = 1.0
                    if ok {
                        if let cid = savedID, let newAsset = PHAsset.fetchAssets(withLocalIdentifiers: [cid], options: nil).firstObject {
                            if !self.assets.contains(where: { $0.localIdentifier == cid }) {
                                self.assets.insert(newAsset, at: 0)
                                if !self.filteredGridAssets.isEmpty && self.exactRatingFilter < 0 {
                                    self.filteredGridAssets.insert(newAsset, at: 0)
                                }
                                self.gridListRevision &+= 1
                            }
                            if groupInStack { self.createResultStack(resultID: cid, sourceIDs: sourceIDs) }
                        } else {
                            self.loadAssets()
                        }
                        self.statusText = "Saved \(projection.rawValue) Panorama!"
                    }
                    else { self.panoramaProgress = nil; self.statusText = "Panorama save error: \(err?.localizedDescription ?? "Unknown")" }
                    onFinished?()
                }
            }
        }
    }
}
struct PanoramaPreviewSheet: View {
    @ObservedObject var store: LibraryStore
    @State private var engine: PanoramaEngine = .hugin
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
        let dirKey = direction == .rightToLeft ? "rtl" : "ltr"
        return "\(store.panoramaAssets.map(\.localIdentifier).joined(separator: ","))|\(engine.rawValue)|\(projection.rawValue)|\(dirKey)|\(autoCrop)|\(levelExposure)"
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
                    previewTask?.cancel()
                    store.saveStitchedPanorama(engine: engine, projection: projection, direction: direction, autoCrop: autoCrop, levelExposure: levelExposure, groupInStack: groupInStack, format: saveFormat)
                }.buttonStyle(.borderedProminent).tint(.orange).disabled(busy || isExporting || previewImg == nil || store.isStitching)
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
        .onAppear { run() }
        .onDisappear { previewTask?.cancel(); previewTask = nil; decodedPreviewFrames = nil; previewCache.removeAll() }
        .onChange(of: engine) { run() }.onChange(of: projection) { run() }.onChange(of: direction) { run() }.onChange(of: autoCrop) { run() }.onChange(of: levelExposure) { run() }
    }

    func run() {
        let key = cacheKey()
        if let hit = previewCache[key] { previewTask?.cancel(); previewImg = hit; busy = false; return }
        let a = store.panoramaAssets, e = engine, p = projection, d = direction, c = autoCrop, l = levelExposure, cached = decodedPreviewFrames
        busy = true; progress = 0.02; progressText = "Preparing \(a.count) frames..."
        previewTask?.cancel()
        previewTask = Task.detached(priority: .userInitiated) {
            let frames = cached ?? LibraryStore.decodePanoramaFrames(from: a, maxDimension: 1000, isCancelled: { Task.isCancelled }, onProgress: { f, m in
                guard !Task.isCancelled else { return }
                Task { @MainActor in guard self.cacheKey() == key else { return }; progress = f; progressText = m }
            })
            guard !Task.isCancelled else { return }
            let out: NSImage?
            if let ci = LibraryStore.buildPanoramaCI(from: a, cachedFrames: frames, engine: e, projection: p, direction: d, autoCrop: c, levelExposure: l, maxDimension: 1000, isCancelled: { Task.isCancelled }, onProgress: { f, m in
                guard !Task.isCancelled else { return }
                Task { @MainActor in guard self.cacheKey() == key else { return }; progress = f; progressText = m }
            }),
               let cg = ci.cgImage ?? LibraryStore.sharedPanoContext.createCGImage(ci, from: ci.extent, format: .RGBA8, colorSpace: LibraryStore.panoWorkingCS) {
                out = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
            } else { out = nil }
            guard !Task.isCancelled else { return }
            await MainActor.run {
                if self.decodedPreviewFrames == nil && !frames.isEmpty { self.decodedPreviewFrames = frames }
                guard self.cacheKey() == key else { return }
                if let out { previewCache[key] = out }; previewImg = out; busy = false
            }
        }
    }
}
