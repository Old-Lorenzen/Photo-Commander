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
            statusText = "Ingen billeder valgt til Restore AI"
            return
        }

        let homeStudio = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Desktop/Photo Comandor")
        let bundleRes = Bundle.main.resourceURL ?? homeStudio

        let pythonURL = FileManager.default.fileExists(atPath: bundleRes.appendingPathComponent(".venv/bin/python").path) ? bundleRes.appendingPathComponent(".venv/bin/python") : homeStudio.appendingPathComponent(".venv/bin/python")
        let bundledScript = bundleRes.appendingPathComponent("run_restore.py")
        let scriptURL = FileManager.default.fileExists(atPath: bundledScript.path)
            ? bundledScript
            : homeStudio.appendingPathComponent("run_restore.py")

        let bundledWeights = bundleRes.appendingPathComponent("models/GFPGANv1.4.pth")
        let weightsURL = FileManager.default.fileExists(atPath: bundledWeights.path)
            ? bundledWeights
            : homeStudio.appendingPathComponent("models/GFPGANv1.4.pth")

        let cacheDir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
            .appendingPathComponent("ApertureStudioRestoreAI", isDirectory: true)
        try? FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)

        let total = targets.count
        rawForgeProgress = 0.05
        rawForgeLabel = total > 1 ? "Restore AI (1/\(total))..." : "Restore AI: Gendanner foto..."

        Task.detached(priority: .userInitiated) {
            var restoredCount = 0

            for (idx, asset) in targets.enumerated() {
                let safeID = asset.localIdentifier.replacingOccurrences(of: "/", with: "_")
                await MainActor.run {
                    self.rawForgeProgress = max(0.05, Double(idx) / Double(total))
                    self.rawForgeLabel = total > 1 ? "Restore AI (\(idx + 1)/\(total))..." : "Restore AI: Analyserer & gendanner..."
                }

                let opts = PHImageRequestOptions()
                opts.isNetworkAccessAllowed = true
                opts.deliveryMode = .highQualityFormat
                opts.isSynchronous = true

                var sourceImage: NSImage?
                PHImageManager.default().requestImageDataAndOrientation(for: asset, options: opts) { data, _, _, _ in
                    if let data = data {
                        sourceImage = NSImage(data: data)
                    }
                }

                guard let img = sourceImage,
                      let tiff = img.tiffRepresentation,
                      let rep = NSBitmapImageRep(data: tiff),
                      let pngData = rep.representation(using: .png, properties: [:]) else {
                    continue
                }

                let inURL = cacheDir.appendingPathComponent("\(safeID)_in.png")
                let outURL = cacheDir.appendingPathComponent("\(safeID)_restored.png")
                try? pngData.write(to: inURL)

                let proc = Process()
                proc.executableURL = pythonURL
                proc.arguments = [
                    scriptURL.path,
                    "--input", inURL.path,
                    "--output", outURL.path,
                    "--weights", weightsURL.path,
                    "--scratch", String(format: "%.2f", scratchRemoval),
                    "--defade", String(format: "%.2f", defadeColor),
                    "--face", String(format: "%.2f", faceRecovery),
                    "--upscale", "\(upscale)"
                ]
                try? proc.run()
                proc.waitUntilExit()

                try? FileManager.default.removeItem(at: inURL)

                if proc.terminationStatus == 0, FileManager.default.fileExists(atPath: outURL.path) {
                    restoredCount += 1
                    try? await PHPhotoLibrary.shared().performChanges {
                        PHAssetChangeRequest.creationRequestForAssetFromImage(atFileURL: outURL)
                    }
                }
            }

            await MainActor.run {
                self.rawForgeProgress = nil
                self.rawForgeLabel = ""
                if restoredCount > 0 {
                    self.statusText = "Restore AI completed (\(restoredCount) photo(s) saved to library)"
                    self.loadAssets()
                } else {
                    self.statusText = "Restore AI: Kunne ikke behandle billedet"
                }
            }
        }
    }
}

struct RestoreAIInspectorCard: View {
    @ObservedObject var store: LibraryStore
    @State private var isExpanded = true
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
