import SwiftUI
import Photos
import CoreImage
import AppKit

extension LibraryStore {
    func runRestoreAI(
        grainRemoval: Double = 0.65,
        scratchRemoval: Double = 0.60,
        defadeColor: Double = 0.75,
        faceRecovery: Double = 0.85,
        upscale: Int = 1
    ) {
        if rawForgeProgress != nil { return }

        var targets: [PHAsset]
        if isAllSelected {
            targets = assets
        } else if !selectedAssetIDs.isEmpty {
            let idSet = selectedAssetIDs
            targets = assets.filter { idSet.contains($0.localIdentifier) }
        } else if let single = selectedAsset {
            targets = [single]
        } else {
            targets = []
        }

        guard !targets.isEmpty else {
            statusText = "No photos selected for Restore AI"
            return
        }

        let homeStudio = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Desktop/Photo Comandor")
        let bundleRes = Bundle.main.resourceURL ?? homeStudio
        let pythonURL = FileManager.default.fileExists(atPath: bundleRes.appendingPathComponent(".venv/bin/python").path) ? bundleRes.appendingPathComponent(".venv/bin/python") : homeStudio.appendingPathComponent(".venv/bin/python")
        let bundledScript = bundleRes.appendingPathComponent("run_restore.py")
        let scriptURL = FileManager.default.fileExists(atPath: bundledScript.path) ? bundledScript : homeStudio.appendingPathComponent("run_restore.py")
        let bundledWeights = bundleRes.appendingPathComponent("models/GFPGANv1.4.pth")
        let weightsURL = FileManager.default.fileExists(atPath: bundledWeights.path) ? bundledWeights : homeStudio.appendingPathComponent("models/GFPGANv1.4.pth")

        let cacheDir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
            .appendingPathComponent("PhotoCommanderRestoreAI", isDirectory: true)
        try? FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)

        let total = targets.count
        let activeID = selectedAsset?.localIdentifier
        isExternalTaskCancelled = false
        rawForgeProgress = 0.05
        rawForgeLabel = total > 1 ? "Restore AI (1/\(total))..." : "Restore AI: Loading full-res master..."

        DispatchQueue.global(qos: .userInitiated).async {
            var restoredCount = 0
            var lastErr = ""
            var latestRestoredNS: NSImage? = nil

            for (idx, asset) in targets.enumerated() {
                if self.isExternalTaskCancelled { break }
                let safeID = asset.localIdentifier.replacingOccurrences(of: "/", with: "_")
                DispatchQueue.main.async {
                    self.rawForgeProgress = max(0.12, (Double(idx) + 0.15) / Double(total))
                    self.rawForgeLabel = total > 1 ? "Restore AI (\(idx + 1)/\(total)): Loading..." : "Restore AI: Loading photo..."
                }

                let opts = PHImageRequestOptions()
                opts.isNetworkAccessAllowed = true
                opts.deliveryMode = .highQualityFormat
                opts.isSynchronous = true

                var sourceImage: NSImage?
                PHImageManager.default().requestImageDataAndOrientation(for: asset, options: opts) { data, _, _, _ in
                    if let data = data { sourceImage = NSImage(data: data) }
                }
                if self.isExternalTaskCancelled { break }

                guard let img = sourceImage,
                      let tiff = img.tiffRepresentation,
                      let rep = NSBitmapImageRep(data: tiff),
                      let pngData = rep.representation(using: .png, properties: [:]) else {
                    lastErr = "Could not decode image data"
                    continue
                }

                let inURL = cacheDir.appendingPathComponent("\(safeID)_in.png")
                let outURL = cacheDir.appendingPathComponent("\(safeID)_restored.png")
                try? pngData.write(to: inURL)

                DispatchQueue.main.async {
                    self.rawForgeProgress = max(0.35, (Double(idx) + 0.45) / Double(total))
                    self.rawForgeLabel = total > 1 ? "Restore AI (\(idx + 1)/\(total)): Neural Engine..." : "Restore AI: Removing grain, scratches & restoring..."
                }

                let proc = Process()
                let errPipe = Pipe()
                let outPipe = Pipe()
                proc.standardError = errPipe
                proc.standardOutput = outPipe
                proc.executableURL = pythonURL
                proc.arguments = [
                    scriptURL.path,
                    "--input", inURL.path,
                    "--output", outURL.path,
                    "--weights", weightsURL.path,
                    "--grain", String(format: "%.2f", grainRemoval),
                    "--scratch", String(format: "%.2f", scratchRemoval),
                    "--defade", String(format: "%.2f", defadeColor),
                    "--face", String(format: "%.2f", faceRecovery),
                    "--upscale", "\(upscale)"
                ]
                var errChunks = Data()
                let errSem = DispatchSemaphore(value: 0)
                DispatchQueue.global(qos: .utility).async {
                    errChunks = errPipe.fileHandleForReading.readDataToEndOfFile()
                    errSem.signal()
                }
                DispatchQueue.global(qos: .utility).async {
                    _ = outPipe.fileHandleForReading.readDataToEndOfFile()
                }
                do {
                    try proc.run()
                    DispatchQueue.main.async { self.activeExternalProcess = proc }
                    proc.waitUntilExit()
                    _ = errSem.wait(timeout: .now() + 2.0)
                } catch {
                    lastErr = error.localizedDescription
                }
                DispatchQueue.main.async { self.activeExternalProcess = nil }
                try? FileManager.default.removeItem(at: inURL)
                if self.isExternalTaskCancelled { break }

                if proc.terminationStatus == 0, FileManager.default.fileExists(atPath: outURL.path) {
                    restoredCount += 1
                    if asset.localIdentifier == activeID, let nsOut = NSImage(contentsOf: outURL) {
                        latestRestoredNS = nsOut
                    }
                    try? PHPhotoLibrary.shared().performChangesAndWait {
                        PHAssetChangeRequest.creationRequestForAssetFromImage(atFileURL: outURL)
                    }
                    try? FileManager.default.removeItem(at: outURL)
                } else {
                    lastErr = String(data: errChunks, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "Python exit \(proc.terminationStatus)"
                }
            }

            DispatchQueue.main.async {
                self.rawForgeProgress = nil
                self.rawForgeLabel = ""
                if self.isExternalTaskCancelled {
                    self.statusText = "Restore AI cancelled"
                    return
                }
                if let liveNS = latestRestoredNS, let cg = liveNS.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                    let ci = CIImage(cgImage: cg)
                    self.proxyCIImage = ci
                    self.lastHeavyKey = ""
                    self.previewImage = liveNS
                    self.metalRenderer?.update(image: ci, edr: SceneReferredProcessor.isEnabled)
                }
                if restoredCount > 0 {
                    self.statusText = "Restore AI completed (\(restoredCount) photo(s) saved to library)"
                    self.loadAssets()
                } else {
                    self.statusText = "Restore AI failed: \(lastErr.prefix(80))"
                }
            }
        }
    }
}

struct RestoreAIInspectorCard: View {
    @ObservedObject var store: LibraryStore
    @Binding var isExpanded: Bool
    @State private var grainRemoval: Double = 0.65
    @State private var scratchRemoval: Double = 0.60
    @State private var defadeColor: Double = 0.75
    @State private var faceRecovery: Double = 0.85
    @State private var upscaleFactor: Int = 1

    private var isActive: Bool {
        grainRemoval > 0.01 || scratchRemoval > 0.01 || defadeColor > 0.01 || faceRecovery > 0.01 || upscaleFactor > 1
    }

    var body: some View {
        ApplePhotosSection(
            title: "Restore AI",
            systemImage: "wand.and.sparkles",
            isActive: isActive,
            isExpanded: $isExpanded,
            onReset: {
                grainRemoval = 0
                scratchRemoval = 0
                defadeColor = 0
                faceRecovery = 0
                upscaleFactor = 1
            },
            onAuto: {
                store.runRestoreAI(
                    grainRemoval: 0.70,
                    scratchRemoval: 0.65,
                    defadeColor: 0.80,
                    faceRecovery: 0.90,
                    upscale: 2
                )
            },
            onToggleActive: nil
        ) {
            VStack(alignment: .leading, spacing: 8) {
                ApplePhotosGraySlider(title: "Grain & Noise", value: $grainRemoval, range: 0...1, defaultValue: 0.65, onInteractive: {}) {}
                ApplePhotosGraySlider(title: "Scratches & Dust", value: $scratchRemoval, range: 0...1, defaultValue: 0.60, onInteractive: {}) {}
                ApplePhotosGraySlider(title: "Farve & De-fade", value: $defadeColor, range: 0...1, defaultValue: 0.75, onInteractive: {}) {}
                ApplePhotosGraySlider(title: "Ansigter (GFPGAN)", value: $faceRecovery, range: 0...1, defaultValue: 0.85, onInteractive: {}) {}

                HStack {
                    Text("Opskalering")
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                    Spacer()
                    Picker("", selection: $upscaleFactor) {
                        Text("1x").tag(1)
                        Text("2x").tag(2)
                        Text("4x").tag(4)
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 130)
                }

                Button {
                    store.runRestoreAI(
                        grainRemoval: grainRemoval,
                        scratchRemoval: scratchRemoval,
                        defadeColor: defadeColor,
                        faceRecovery: faceRecovery,
                        upscale: upscaleFactor
                    )
                } label: {
                    HStack {
                        Image(systemName: "sparkles")
                        Text(store.rawForgeProgress != nil ? "Gendanner..." : "Restore Photo (AI)")
                            .fontWeight(.semibold)
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(.orange)
                .controlSize(.small)
                .disabled(store.selectedAsset == nil || store.rawForgeProgress != nil)
            }
        }
    
        .onReceive(NotificationCenter.default.publisher(for: NSNotification.Name("SetAllInspectorSections"))) {
            if let open = $0.object as? Bool { isExpanded = open }
        }
    }
}
