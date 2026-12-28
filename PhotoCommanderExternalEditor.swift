import SwiftUI
import Photos
import UniformTypeIdentifiers

extension LibraryStore {
    func installedExternalEditors() -> [(name: String, url: URL)] {
        let appURLs = NSWorkspace.shared.urlsForApplications(toOpen: .tiff)
        let excluded = ["Preview.app", "Photo Commander.app", "Photo Commander Test.app", "Photos.app", "Finder.app", "Safari.app"]
        var seen = Set<String>()
        var result: [(String, URL)] = []
        for u in appURLs {
            let fileName = u.lastPathComponent
            if excluded.contains(fileName) { continue }
            let cleanName = u.deletingPathExtension().lastPathComponent
            if seen.insert(cleanName).inserted {
                result.append((cleanName, u))
            }
        }
        return result.sorted { $0.0.localizedCaseInsensitiveCompare($1.0) == .orderedAscending }
    }

    func editSelectedWithExternalApp(appURL: URL? = nil) {
        guard let asset = selectedAsset else { return }
        let chosenApp: URL?
        if let appURL {
            chosenApp = appURL
        } else {
            let panel = NSOpenPanel()
            panel.title = "Choose External Photo Editor"
            panel.directoryURL = URL(fileURLWithPath: "/Applications")
            panel.allowedContentTypes = [.application]
            panel.canChooseFiles = true
            panel.canChooseDirectories = false
            guard panel.runModal() == .OK else { return }
            chosenApp = panel.url
        }
        guard let targetAppURL = chosenApp else { return }

        let appName = targetAppURL.deletingPathExtension().lastPathComponent
        statusText = "Opening in \(appName)..."

        let recSnap = recipe
        let stem = (customDisplayName(for: asset) as NSString).deletingPathExtension
        let cleanStem = stem.isEmpty ? "Photo" : stem

        let req = PHContentEditingInputRequestOptions()
        req.isNetworkAccessAllowed = false
        req.canHandleAdjustmentData = { $0.formatIdentifier == "com.local.ApertureStudio" }

        asset.requestContentEditingInput(with: req) { input, _ in
            guard let input = input, let masterURL = input.fullSizeImageURL else {
                Task { @MainActor in self.statusText = "Could not access master file" }
                return
            }
            DispatchQueue.global(qos: .userInitiated).async {
                guard let fullCI = self.loadSourceImage(from: masterURL, recipe: recSnap) else { return }
                let rendered = self.renderFullEditedCIImage(fullCI: fullCI, effURL: masterURL, recipe: recSnap, assetID: asset.localIdentifier, longEdge: 0, sixteenBit: true, displayP3: true)
                let sessionDir = FileManager.default.homeDirectoryForCurrentUser
                    .appendingPathComponent("PhotoCommander/ExternalEdits/\(UUID().uuidString)", isDirectory: true)
                try? FileManager.default.createDirectory(at: sessionDir, withIntermediateDirectories: true)
                let outURL = sessionDir.appendingPathComponent("\(cleanStem).tiff")
                let cs = CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()

                do {
                    try self.ciContext.writeTIFFRepresentation(of: rendered, to: outURL, format: .RGBA16, colorSpace: cs, options: [:])
                    let attrs = try? FileManager.default.attributesOfItem(atPath: outURL.path)
                    let initialMod = (attrs?[.modificationDate] as? Date) ?? Date()

                    DispatchQueue.main.async {
                        let cfg = NSWorkspace.OpenConfiguration()
                        NSWorkspace.shared.open([outURL], withApplicationAt: targetAppURL, configuration: cfg) { _, err in
                            Task { @MainActor in
                                if let err {
                                    self.statusText = "Open failed: \(err.localizedDescription)"
                                } else {
                                    self.statusText = "Editing in \(appName) — save/export in \(appName) to auto-return"
                                    self.watchExternalEditSession(folderURL: sessionDir, originalFileURL: outURL, targetAsset: asset, appName: appName, initialModDate: initialMod)
                                }
                            }
                        }
                    }
                } catch {
                    DispatchQueue.main.async { self.statusText = "TIFF export error: \(error.localizedDescription)" }
                }
            }
        }
    }

    private static let watchTaskLock = NSLock()
    nonisolated(unsafe) private static var activeWatchTask: Task<Void, Never>?

    private func watchExternalEditSession(folderURL: URL, originalFileURL: URL, targetAsset: PHAsset, appName: String, initialModDate: Date) {
        Self.watchTaskLock.lock(); defer { Self.watchTaskLock.unlock() }
        Self.activeWatchTask?.cancel()
        Self.activeWatchTask = Task.detached(priority: .userInitiated) {
            let validExts = Set(["tif", "tiff", "jpg", "jpeg", "png", "heic", "psd"])
            var lastCommittedMod = initialModDate
            for tick in 0..<1200 {
                if Task.isCancelled { break }
                let delayNs: UInt64 = tick < 240 ? 500_000_000 : 2_000_000_000
                do { try await Task.sleep(nanoseconds: delayNs) } catch { break }
                if Task.isCancelled { break }
                guard let items = try? FileManager.default.contentsOfDirectory(at: folderURL, includingPropertiesForKeys: [.contentModificationDateKey], options: [.skipsHiddenFiles]) else { continue }
                // Pick newest image file in this session folder (catches both in-place overwrite and ON1 Save-As/Export into same folder)
                var newestURL: URL? = nil
                var newestDate = lastCommittedMod
                for item in items where validExts.contains(item.pathExtension.lowercased()) {
                    if let mod = (try? item.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate,
                       mod.timeIntervalSince(newestDate) > 0.3 {
                        newestDate = mod
                        newestURL = item
                    }
                }
                if let savedURL = newestURL {
                    lastCommittedMod = newestDate
                    try? await Task.sleep(nanoseconds: 600_000_000)
                    await MainActor.run {
                        self.commitExternalEditAutomatically(fileURL: savedURL, onto: targetAsset, appName: appName)
                    }
                }
            }
        }
    }

    @MainActor
    func commitExternalEditAutomatically(fileURL: URL, onto asset: PHAsset, appName: String) {
        statusText = "Syncing edit from \(appName)..."
        let req = PHContentEditingInputRequestOptions()
        req.isNetworkAccessAllowed = false
        req.canHandleAdjustmentData = { _ in false }

        asset.requestContentEditingInput(with: req) { input, _ in
            guard let input = input else { return }
            let output = PHContentEditingOutput(contentEditingInput: input)
            let adjPayload = "ExternalEdit:\(appName):\(Date().timeIntervalSince1970)".data(using: .utf8) ?? Data()
            output.adjustmentData = PHAdjustmentData(formatIdentifier: "com.local.ApertureStudio.external", formatVersion: "1.0", data: adjPayload)

            guard let ci = CIImage(contentsOf: fileURL, options: [.applyOrientationProperty: true]) else { return }
            let cs = CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()
            do {
                try self.ciContext.writeJPEGRepresentation(of: ci, to: output.renderedContentURL, colorSpace: cs, options: [kCGImageDestinationLossyCompressionQuality as CIImageRepresentationOption: 0.96])
            } catch {
                return
            }

            PHPhotoLibrary.shared().performChanges({
                let changeReq = PHAssetChangeRequest(for: asset)
                changeReq.contentEditingOutput = output
            }) { success, err in
                Task { @MainActor in
                    if success {
                        self.selfSaveAssetIDs[asset.localIdentifier] = Date()
                        let aid = asset.localIdentifier
                        let oldRec = (self.selectedAsset?.localIdentifier == aid) ? self.recipe : (self.loadSidecar(for: aid) ?? EditRecipe())
                        var cleanRec = EditRecipe()
                        cleanRec.keywords = oldRec.keywords
                        cleanRec.rating = oldRec.rating
                        self.saveSidecar(for: aid, overrideRecipe: cleanRec)
                        EditPreviewCache.delete(for: aid)
                        GridThumbCache.shared.removeObject(forKey: aid as NSString)
                        try? FileManager.default.removeItem(at: GridThumbCache.diskURL(aid))
                        if self.selectedAsset?.localIdentifier == aid {
                            self.recipe = cleanRec
                            let fresh = PHAsset.fetchAssets(withLocalIdentifiers: [aid], options: nil).firstObject ?? asset
                            self.selectAsset(fresh)
                        }
                        NSApp.activate(ignoringOtherApps: true)
                        self.statusText = "Updated automatically from \(appName)"
                    } else {
                        self.statusText = "Sync failed: \(err?.localizedDescription ?? "Unknown")"
                    }
                }
            }
        }
    }

    func editSelectedWithDarktable() {
        guard let asset = selectedAsset else { return }
        let dtBin = Bundle.main.bundlePath + "/Contents/Helpers/DarktableEngine.app/Contents/MacOS/darktable"
        let cliBin = Bundle.main.bundlePath + "/Contents/Helpers/DarktableEngine.app/Contents/MacOS/raw-render-cli"
        guard FileManager.default.fileExists(atPath: dtBin) else {
            statusText = "External Studio engine not found inside Photo Commander.app/Contents/Helpers"
            return
        }
        statusText = "Preparing RAW master for RAW Studio Engine..."
        let resources = PHAssetResource.assetResources(for: asset)
        guard let targetRes = resources.first(where: { $0.type == .alternatePhoto || UTType($0.uniformTypeIdentifier)?.conforms(to: .rawImage) == true })
                ?? resources.first(where: { $0.type == .photo }) else {
            statusText = "No original image resource found"
            return
        }
        let sessionDir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("PhotoCommander/ExternalEdits/DT_\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: sessionDir, withIntermediateDirectories: true)
        let rawURL = sessionDir.appendingPathComponent(targetRes.originalFilename)
        let xmpURL = URL(fileURLWithPath: rawURL.path + ".xmp")
        let renderedTIFF = sessionDir.appendingPathComponent("darktable_output.tif")
        let resOpts = PHAssetResourceRequestOptions()
        resOpts.isNetworkAccessAllowed = false
        PHAssetResourceManager.default().writeData(for: targetRes, toFile: rawURL, options: resOpts) { err in
            if let err {
                Task { @MainActor in self.statusText = "RAW export failed: \(err.localizedDescription)" }
                return
            }
            let savedXMP = FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("PhotoCommander/DarktableXMP/\(asset.localIdentifier.replacingOccurrences(of: "/", with: "_")).xmp")
            if FileManager.default.fileExists(atPath: savedXMP.path) {
                try? FileManager.default.copyItem(at: savedXMP, to: xmpURL)
            }
            Task { @MainActor in
                self.statusText = "Editing RAW in RAW Studio Engine (close window to sync back)"
            }
            DispatchQueue.global(qos: .userInitiated).async {
                let dtCfgDir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("PhotoCommander/DarktableConfig", isDirectory: true)
                try? FileManager.default.createDirectory(at: dtCfgDir, withIntermediateDirectories: true)
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: dtBin)
                proc.arguments = ["--library", ":memory:", "--configdir", dtCfgDir.path, "--conf", "ui_last/header_visible=false", rawURL.path]
                try? proc.run()
                proc.waitUntilExit()
                guard FileManager.default.fileExists(atPath: xmpURL.path) else {
                    Task { @MainActor in self.statusText = "External Studio closed without saving edits" }
                    return
                }
                try? FileManager.default.createDirectory(at: savedXMP.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? FileManager.default.removeItem(at: savedXMP)
                try? FileManager.default.copyItem(at: xmpURL, to: savedXMP)
                let cli = Process()
                cli.executableURL = URL(fileURLWithPath: cliBin)
                cli.arguments = [rawURL.path, xmpURL.path, renderedTIFF.path, "--core", "--library", ":memory:"]
                try? cli.run()
                cli.waitUntilExit()
                if FileManager.default.fileExists(atPath: renderedTIFF.path) {
                    Task { @MainActor in
                        self.commitExternalEditAutomatically(fileURL: renderedTIFF, onto: asset, appName: "RAW Studio Engine")
                    }
                }
            }
        }
    }

    @MainActor
    func revertSelectedToOriginalMaster() {
        revertToOriginal()
    }
}
