import SwiftUI
import Photos
import AppKit
import ImageIO

enum FocusStackAlgorithm: String, CaseIterable, Identifiable {
    case pyramid = "Pyramid Fusion"
    case depthMap = "Depth Map"
    var id: String { rawValue }
    var cliValue: String { self == .pyramid ? "pyramid" : "depth" }
    var subtitle: String {
        self == .pyramid
            ? "Laplacian pyramid blending — preserves fine details and smooth transitions."
            : "Depth-map fusion — fast focus selection with crisp, high-contrast edges."
    }
}

extension LibraryStore {
    func openFocusStackPreview() {
        var nameMap: [String: String] = [:]
        let sel = assets.filter { selectedAssetIDs.contains($0.localIdentifier) && $0.mediaType == .image }.sorted { a, b in
            let d1 = a.creationDate ?? .distantPast, d2 = b.creationDate ?? .distantPast
            if abs(d1.timeIntervalSince(d2)) > 0.5 { return d1 < d2 }
            let n1 = nameMap[a.localIdentifier] ?? { let n = PHAssetResource.assetResources(for: a).first?.originalFilename ?? ""; nameMap[a.localIdentifier] = n; return n }()
            let n2 = nameMap[b.localIdentifier] ?? { let n = PHAssetResource.assetResources(for: b).first?.originalFilename ?? ""; nameMap[b.localIdentifier] = n; return n }()
            return n1.localizedStandardCompare(n2) == .orderedAscending
        }
        guard sel.count >= 2 else { statusText = "Select at least 2 photos to Focus Stack"; return }
        focusStackAssets = sel
        showFocusStackSheet = true
    }

    nonisolated static func runFocusStackProcess(
        assets: [PHAsset],
        algorithm: FocusStackAlgorithm,
        autoAlign: Bool,
        balanceExposure: Bool,
        maxDimension: CGFloat,
        onProgress: (@Sendable (Double, String) -> Void)? = nil
    ) -> NSImage? {
        guard assets.count >= 2 else { return nil }
        let fm = FileManager.default
        let workDir = fm.temporaryDirectory.appendingPathComponent("PhotoCommanderFocusStack_\(UUID().uuidString)")
        let inputDir = workDir.appendingPathComponent("input")
        try? fm.createDirectory(at: inputDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: workDir) }

        guard let cs = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let sharedCtx = SharedMetalContext.sharedCIContext
        let lock = NSLock()
        nonisolated(unsafe) var exportedCount = 0
        nonisolated(unsafe) var doneCount = 0
        let decodeLimit = DispatchSemaphore(value: max(2, min(4, ProcessInfo.processInfo.activeProcessorCount / 2)))
        DispatchQueue.concurrentPerform(iterations: assets.count) { idx in
            decodeLimit.wait(); defer { decodeLimit.signal() }
            let asset = assets[idx]
            autoreleasepool {
                let opts = PHImageRequestOptions()
                opts.isSynchronous = true; opts.deliveryMode = .highQualityFormat; opts.isNetworkAccessAllowed = true
                PHImageManager.default().requestImageDataAndOrientation(for: asset, options: opts) { data, _, _, _ in
                    guard let data else { return }
                    var ci: CIImage?
                    if let raw = CIRAWFilter(imageData: data, identifierHint: nil) {
                        let nat = raw.nativeSize
                        let m = max(nat.width, nat.height)
                        if m > maxDimension { raw.scaleFactor = Float(maxDimension / m) }
                        ci = raw.outputImage
                    } else if let img = CIImage(data: data, options: [.applyOrientationProperty: true]) {
                        let m = max(img.extent.width, img.extent.height)
                        ci = m > maxDimension ? img.transformed(by: CGAffineTransform(scaleX: maxDimension / m, y: maxDimension / m)) : img
                    }
                    guard let finalCI = ci else { return }
                    let fileURL = inputDir.appendingPathComponent(String(format: "frame_%03d.tif", idx))
                    if (try? sharedCtx.writeTIFFRepresentation(of: finalCI, to: fileURL, format: .RGBA16, colorSpace: cs, options: [:])) != nil {
                        lock.lock(); exportedCount += 1; lock.unlock()
                    }
                }
            }
            lock.lock(); doneCount += 1; let cur = doneCount; lock.unlock()
            onProgress?(Double(cur) / Double(assets.count) * 0.35, "Preparing frame \(cur) of \(assets.count)...")
        }
        guard exportedCount >= 2 else { return nil }

        onProgress?(0.45, "Running Shine Stacker (\(algorithm.rawValue))...")
        let outFile = workDir.appendingPathComponent("stacked_result.tif")
        let bundledScript = Bundle.main.resourceURL?.appendingPathComponent("run_focus_stack.py").path ?? ""
        let scriptPath = fm.fileExists(atPath: bundledScript) ? bundledScript : fm.homeDirectoryForCurrentUser.appendingPathComponent("Desktop/Photo Comandor/run_focus_stack.py").path
        let bundledPy = Bundle.main.resourceURL?.appendingPathComponent("venv/bin/python").path ?? ""
        let pyPath = fm.fileExists(atPath: bundledPy) ? bundledPy : fm.homeDirectoryForCurrentUser.appendingPathComponent("Desktop/Photo Comandor/.venv/bin/python").path

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: pyPath)
        proc.arguments = [scriptPath, workDir.path, outFile.path, algorithm.cliValue, autoAlign ? "1" : "0", balanceExposure ? "1" : "0"]
        do { try proc.run() } catch { return nil }
        proc.waitUntilExit()

        onProgress?(0.95, "Loading stacked result...")
        guard proc.terminationStatus == 0,
              let data = try? Data(contentsOf: outFile),
              let resultImg = NSImage(data: data) else { return nil }
        return resultImg
    }

    func saveFocusStack(assets chosenAssets: [PHAsset], algorithm: FocusStackAlgorithm, autoAlign: Bool, balanceExposure: Bool, groupInStack: Bool = true) {
        guard chosenAssets.count >= 2 else { return }
        showFocusStackSheet = false
        isStitching = true
        statusText = "Rendering Full-Resolution Focus Stack (\(chosenAssets.count) frames)..."
        let aid = selectedAlbumID

        Task.detached(priority: .userInitiated) {
            guard let img = LibraryStore.runFocusStackProcess(
                assets: chosenAssets,
                algorithm: algorithm,
                autoAlign: autoAlign,
                balanceExposure: balanceExposure,
                maxDimension: chosenAssets.count >= 8 ? 5200 : 6800
            ),
            let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
                await MainActor.run { self.isStitching = false; self.statusText = "Focus Stack failed" }
                return
            }

            let tmpURL = FileManager.default.temporaryDirectory.appendingPathComponent("FocusStack_\(UUID().uuidString).jpg")
            guard let dst = CGImageDestinationCreateWithURL(tmpURL as CFURL, "public.jpeg" as CFString, 1, nil) else {
                await MainActor.run { self.isStitching = false; self.statusText = "Focus Stack export failed" }
                return
            }
            CGImageDestinationAddImage(dst, cg, [kCGImageDestinationLossyCompressionQuality: 0.99] as CFDictionary)
            guard CGImageDestinationFinalize(dst) else {
                try? FileManager.default.removeItem(at: tmpURL)
                await MainActor.run { self.isStitching = false; self.statusText = "Focus Stack write failed" }
                return
            }

            nonisolated(unsafe) var createdID: String?
            let sourceIDs = chosenAssets.map(\.localIdentifier)
            PHPhotoLibrary.shared().performChanges({
                if let req = PHAssetChangeRequest.creationRequestForAssetFromImage(atFileURL: tmpURL),
                   let ph = req.placeholderForCreatedAsset {
                    createdID = ph.localIdentifier
                    if aid != "ALL_PHOTOS", !aid.hasPrefix("SMART_"), !aid.hasPrefix("MEDIA_"), !aid.hasPrefix("OTHER_"),
                       let al = PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [aid], options: nil).firstObject {
                        PHAssetCollectionChangeRequest(for: al)?.addAssets([ph] as NSFastEnumeration)
                    }
                }
            }) { ok, err in
                try? FileManager.default.removeItem(at: tmpURL)
                Task { @MainActor in
                    self.isStitching = false
                    if ok {
                        try? await Task.sleep(nanoseconds: 750_000_000)
                        self.loadAssets()
                        if groupInStack, let cid = createdID { self.createResultStack(resultID: cid, sourceIDs: sourceIDs) }
                        self.statusText = "Saved \(algorithm.rawValue) Focus Stack to Apple Photos!"
                    } else {
                        self.statusText = "Focus Stack save error: \(err?.localizedDescription ?? "")"
                    }
                }
            }
        }
    }
}

struct FocusStackPreviewSheet: View {
    @ObservedObject var store: LibraryStore
    @State private var includedIDs: Set<String> = []
    @State private var algorithm: FocusStackAlgorithm = .pyramid
    @State private var autoAlign: Bool = true
    @State private var balanceExposure: Bool = true
    @State private var groupInStack: Bool = true
    @State private var previewImg: NSImage? = nil
    @State private var isWorking: Bool = false
    @State private var progress: Double = 0.0
    @State private var statusMsg: String = "Ready"
    @State private var isExpandedScreen: Bool = true
    @State private var showLoupe: Bool = false

    private var activeAssets: [PHAsset] {
        store.focusStackAssets.filter { includedIDs.contains($0.localIdentifier) }
    }

    var body: some View {
        VStack(spacing: 14) {
            HStack {
                Label("Focus Stack Studio (Shine Stacker)", systemImage: "square.3.layers.3d.down.forward")
                    .font(.headline).foregroundColor(.orange)
                Spacer()
                Text("\(activeAssets.count) of \(store.focusStackAssets.count) frames selected")
                    .font(.caption.monospacedDigit()).foregroundColor(.secondary)
                Button(action: { showLoupe.toggle() }) {
                    Label("Loupe", systemImage: "loupe")
                        .font(.caption)
                        .foregroundColor(showLoupe ? .orange : .primary)
                }
                .buttonStyle(.bordered).controlSize(.small)
                .disabled(previewImg == nil)
                Button(action: { isExpandedScreen.toggle() }) {
                    Label(isExpandedScreen ? "Half Screen" : "Full Screen", systemImage: isExpandedScreen ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                        .font(.caption)
                }
                .buttonStyle(.bordered).controlSize(.small)
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(store.focusStackAssets, id: \.localIdentifier) { asset in
                        let isInc = includedIDs.contains(asset.localIdentifier)
                        ZStack(alignment: .topTrailing) {
                            ThumbnailView(asset: asset)
                                .frame(width: 78, height: 64)
                                .opacity(isInc ? 1.0 : 0.35)
                                .overlay(RoundedRectangle(cornerRadius: 6).stroke(isInc ? Color.orange : Color.white.opacity(0.15), lineWidth: isInc ? 2 : 1))
                            Image(systemName: isInc ? "checkmark.circle.fill" : "circle")
                                .font(.system(size: 13))
                                .foregroundColor(isInc ? .orange : .white.opacity(0.6))
                                .background(Circle().fill(Color.black.opacity(0.7))).padding(4)
                        }
                        .onTapGesture {
                            if isInc {
                                if includedIDs.count > 2 { includedIDs.remove(asset.localIdentifier) }
                            } else {
                                includedIDs.insert(asset.localIdentifier)
                            }
                        }
                    }
                }.padding(.vertical, 4)
            }

            ZStack {
                RoundedRectangle(cornerRadius: 8).fill(Color.black.opacity(0.85))
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.white.opacity(0.12), lineWidth: 1))
                if let img = previewImg {
                    Image(nsImage: img).resizable().scaledToFit().padding(8)
                        .overlay {
                            if showLoupe {
                                PhotoCommanderLoupeOverlay(image: img, isPresented: $showLoupe)
                            }
                        }
                } else if !isWorking {
                    VStack(spacing: 8) {
                        Image(systemName: "camera.metering.multispot").font(.system(size: 32)).foregroundColor(.secondary)
                        Text("Click 'Render Preview' to inspect stacked depth of field").font(.caption).foregroundColor(.secondary)
                    }
                }
                if isWorking {
                    VStack(spacing: 10) {
                        ProgressView(value: progress).frame(width: 240).tint(.orange)
                        Text(statusMsg).font(.caption).foregroundColor(.white)
                    }.padding(18).background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 10))
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Method:").font(.subheadline.weight(.medium))
                    Picker("", selection: $algorithm) {
                        ForEach(FocusStackAlgorithm.allCases) { a in Text(a.rawValue).tag(a) }
                    }.pickerStyle(.segmented).frame(width: 280)
                    Spacer()
                }
                Text(algorithm.subtitle).font(.caption).foregroundColor(.secondary)
                HStack(spacing: 18) {
                    Toggle("Auto-Align Frames", isOn: $autoAlign)
                    Toggle("Match Exposure & Color", isOn: $balanceExposure)
                    Toggle("Group with source photos", isOn: $groupInStack)
                    Spacer()
                    Button("Render Preview") { generatePreview() }.disabled(isWorking || activeAssets.count < 2)
                }.font(.subheadline)
            }

            Divider()

            HStack {
                Button("Cancel") { store.showFocusStackSheet = false }
                Spacer()
                Button("Save Focus Stack to Library") {
                    store.saveFocusStack(assets: activeAssets, algorithm: algorithm, autoAlign: autoAlign, balanceExposure: balanceExposure, groupInStack: groupInStack)
                }.buttonStyle(.borderedProminent).tint(.orange).disabled(isWorking || activeAssets.count < 2)
            }
        }
        .padding(20).frame(width: (NSScreen.main?.visibleFrame.width ?? 1440) * (isExpandedScreen ? 0.94 : 0.56), height: (NSScreen.main?.visibleFrame.height ?? 900) * (isExpandedScreen ? 0.92 : 0.68))
        .onAppear {
            includedIDs = Set(store.focusStackAssets.map(\.localIdentifier))
            generatePreview()
        }
    }

    private func generatePreview() {
        let chosen = activeAssets
        guard chosen.count >= 2 else { return }
        isWorking = true; progress = 0.05; statusMsg = "Starting preview..."
        let algo = algorithm; let align = autoAlign; let bal = balanceExposure
        Task.detached(priority: .userInitiated) {
            let res = LibraryStore.runFocusStackProcess(assets: chosen, algorithm: algo, autoAlign: align, balanceExposure: bal, maxDimension: 2400) { p, msg in
                Task { @MainActor in self.progress = p; self.statusMsg = msg }
            }
            await MainActor.run {
                self.isWorking = false
                if let res { self.previewImg = res; self.statusMsg = "Preview ready" }
                else { self.statusMsg = "Preview failed — try another algorithm" }
            }
        }
    }
}
