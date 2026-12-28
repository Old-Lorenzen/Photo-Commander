import SwiftUI
import ImageIO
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

        let fm = FileManager.default
        let homeStudio = fm.homeDirectoryForCurrentUser.appendingPathComponent("Desktop/Photo Comandor")
        let bundleRes = Bundle.main.resourceURL ?? homeStudio
        let projectRoot = URL(fileURLWithPath: "/Volumes/Master Foto Drive/Photo Commander")
        let pythonCandidates = [
            bundleRes.appendingPathComponent("venv/bin/python"),
            bundleRes.appendingPathComponent(".venv/bin/python"),
            homeStudio.appendingPathComponent(".venv/bin/python"),
            projectRoot.appendingPathComponent(".venv/bin/python")
        ]
        let scriptCandidates = [
            bundleRes.appendingPathComponent("run_restore.py"),
            homeStudio.appendingPathComponent("run_restore.py"),
            projectRoot.appendingPathComponent("run_restore.py")
        ]
        let weightsCandidates = [
            bundleRes.appendingPathComponent("Models/GFPGANv1.4.pth"),
            bundleRes.appendingPathComponent("models/GFPGANv1.4.pth"),
            projectRoot.appendingPathComponent("Models/GFPGANv1.4.pth"),
            projectRoot.appendingPathComponent("models/GFPGANv1.4.pth"),
            homeStudio.appendingPathComponent("Models/GFPGANv1.4.pth"),
            homeStudio.appendingPathComponent("models/GFPGANv1.4.pth")
        ]
        guard let pythonURL = pythonCandidates.first(where: { fm.fileExists(atPath: $0.path) }),
              let scriptURL = scriptCandidates.first(where: { fm.fileExists(atPath: $0.path) }),
              let weightsURL = weightsCandidates.first(where: { fm.fileExists(atPath: $0.path) }) else {
            statusText = "Natural Restore unavailable: Python runtime, script or GFPGAN weights missing"
            return
        }

        let cacheDir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
            .appendingPathComponent("PhotoCommanderRestoreAI", isDirectory: true)
        try? FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)

        // GFPGAN resolves facexlib helper weights at "gfpgan/weights" relative to cwd.
        // Pin the process cwd to our writable cache dir and seed the helpers locally.
        let helperDir = cacheDir.appendingPathComponent("gfpgan/weights", isDirectory: true)
        try? fm.createDirectory(at: helperDir, withIntermediateDirectories: true)
        let home = fm.homeDirectoryForCurrentUser
        for helper in ["detection_Resnet50_Final.pth", "parsing_parsenet.pth"] {
            let dst = helperDir.appendingPathComponent(helper)
            guard !fm.fileExists(atPath: dst.path) else { continue }
            let sources = [
                home.appendingPathComponent("Documents/Standardprojekt/gfpgan/weights/\(helper)"),
                home.appendingPathComponent("Library/Caches/greycard/gfpgan/weights/\(helper)")
            ]
            if let src = sources.first(where: { fm.fileExists(atPath: $0.path) }) {
                try? fm.copyItem(at: src, to: dst)
            }
        }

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
                // Never force-download a cloud-only original during Restore AI.
                opts.isNetworkAccessAllowed = false
                opts.deliveryMode = .highQualityFormat
                opts.isSynchronous = true

                var sourceImage: NSImage?
                PHImageManager.default().requestImageDataAndOrientation(for: asset, options: opts) { data, _, _, _ in
                    if let data = data { sourceImage = NSImage(data: data) }
                }
                if self.isExternalTaskCancelled { break }

                let inURL = cacheDir.appendingPathComponent("\(safeID)_in.png")
                let outURL = cacheDir.appendingPathComponent("\(safeID)_restored.png")
                guard let img = sourceImage,
                      let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil),
                      let dst = CGImageDestinationCreateWithURL(inURL as CFURL, "public.png" as CFString, 1, nil) else {
                    lastErr = "Could not decode image data"
                    continue
                }
                CGImageDestinationAddImage(dst, cg, nil)
                guard CGImageDestinationFinalize(dst) else {
                    lastErr = "Could not encode image data"
                    continue
                }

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
                proc.currentDirectoryURL = cacheDir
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
                let outSem = DispatchSemaphore(value: 0)
                var didLaunch = false
                var launchError = ""
                do {
                    try proc.run()
                    didLaunch = true
                    DispatchQueue.main.async { self.activeExternalProcess = proc }
                    DispatchQueue.global(qos: .utility).async {
                        errChunks = errPipe.fileHandleForReading.readDataToEndOfFile()
                        errSem.signal()
                    }
                    DispatchQueue.global(qos: .utility).async {
                        _ = outPipe.fileHandleForReading.readDataToEndOfFile()
                        outSem.signal()
                    }
                    proc.waitUntilExit()
                    _ = errSem.wait(timeout: .now() + 2.0)
                    _ = outSem.wait(timeout: .now() + 2.0)
                } catch {
                    launchError = error.localizedDescription
                }
                DispatchQueue.main.async { self.activeExternalProcess = nil }
                try? FileManager.default.removeItem(at: inURL)
                if self.isExternalTaskCancelled { break }

                if didLaunch && proc.terminationStatus == 0, FileManager.default.fileExists(atPath: outURL.path) {
                    restoredCount += 1
                    if asset.localIdentifier == activeID, let nsOut = NSImage(contentsOf: outURL) {
                        latestRestoredNS = nsOut
                    }
                    try? PHPhotoLibrary.shared().performChangesAndWait {
                        PHAssetChangeRequest.creationRequestForAssetFromImage(atFileURL: outURL)
                    }
                    try? FileManager.default.removeItem(at: outURL)
                } else {
                    let stderrText = String(data: errChunks, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    lastErr = didLaunch ? (stderrText.isEmpty ? "Python exit \(proc.terminationStatus)" : stderrText) : "Could not launch Natural Restore: \(launchError)"
                }
            }

            DispatchQueue.main.async {
                self.rawForgeProgress = nil
                self.rawForgeLabel = ""
                if self.isExternalTaskCancelled {
                    self.statusText = "Restore AI cancelled"
                    return
                }
                // Never write a restored preview onto a different photo selected during the run.
                if let liveNS = latestRestoredNS,
                   self.selectedAsset?.localIdentifier == activeID,
                   let cg = liveNS.cgImage(forProposedRect: nil, context: nil, hints: nil) {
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
                ApplePhotosGraySlider(title: "Color & De-fade", value: $defadeColor, range: 0...1, defaultValue: 0.75, onInteractive: {}) {}
                ApplePhotosGraySlider(title: "Faces (GFPGAN)", value: $faceRecovery, range: 0...1, defaultValue: 0.85, onInteractive: {}) {}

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
                        Text(store.rawForgeProgress != nil ? "Restoring..." : "Restore Photo (AI)")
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
