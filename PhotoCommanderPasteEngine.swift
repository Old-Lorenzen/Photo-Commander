import SwiftUI
import Photos
import CoreImage

extension LibraryStore {
    @MainActor
    func performFastStampToSelectedAssets() {
        guard var lifted = liftedRecipe else { statusText = "Nothing copied yet"; return }
        lifted.spots = []
        lifted.strokes = []
        lifted.straightenAngle = 0
        lifted.cropX = 0
        lifted.cropY = 0
        lifted.cropW = 1
        lifted.cropH = 1
        lifted.cropZoom = 1

        var targets = isAllSelected ? assets : assets.filter { selectedAssetIDs.contains($0.localIdentifier) }
        if targets.isEmpty, let sel = selectedAsset { targets = [sel] }
        guard !targets.isEmpty else { statusText = "No photo selected"; return }

        let activeID = selectedAsset?.localIdentifier
        var sidecarPairs: [(id: String, recipe: EditRecipe)] = []
        var mergedByID: [String: EditRecipe] = [:]

        for asset in targets {
            let aid = asset.localIdentifier
            let existing = (aid == activeID) ? recipe : (loadSidecar(for: aid) ?? EditRecipe())
            var merged = lifted
            merged.rating = existing.rating
            merged.isRejected = existing.isRejected
            merged.keywords = existing.keywords
            merged.spots = existing.spots
            merged.strokes = existing.strokes
            merged.straightenAngle = existing.straightenAngle
            merged.flipH = existing.flipH
            merged.cropX = existing.cropX
            merged.cropY = existing.cropY
            merged.cropW = existing.cropW
            merged.cropH = existing.cropH
            merged.cropZoom = existing.cropZoom
            mergedByID[aid] = merged
            sidecarPairs.append((aid, merged))
        }

        saveSidecarsBatch(sidecarPairs)

        if let activeID, let activeMerged = mergedByID[activeID] {
            recipe = activeMerged
            DarktableEmbeddedEngine.shared.loadFromRecipe(activeMerged)
            renderPreview(isInteractive: false)
        }

        let total = targets.count
        statusText = total == 1 ? "Pasted adjustments ✓" : "Pasted adjustments to \(total) photos ✓"

        let shouldCommit = self.autoSaveEnabled
        let overridesSnap = self.rawForgeOverrides
        let exifLensSnap = self.exifInfo.lens
        let exifSettingsSnap = self.exifInfo.settings

        Task.detached(priority: .utility) { [weak self] in
            guard let self else { return }
            let srgb = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
            let items = targets.filter { !($0.localIdentifier == activeID && total == 1) }
            let counter = ManagedAtomicCounter()
            await withTaskGroup(of: Void.self) { group in
                var i = 0
                func next() {
                    guard i < items.count else { return }
                    let asset = items[i]; i += 1
                    group.addTask {
                        if Task.isCancelled { return }
                        let aid = asset.localIdentifier
                        guard let mergedRecipe = mergedByID[aid] else { return }
                        let input: PHContentEditingInput? = await withCheckedContinuation { c in
                            let r = PHContentEditingInputRequestOptions()
                            // Never force-download a cloud-only original when pasting; sidecar stays saved.
                            r.isNetworkAccessAllowed = false
                            r.canHandleAdjustmentData = { $0.formatIdentifier == "com.local.ApertureStudio" }
                            asset.requestContentEditingInput(with: r) { inp, _ in c.resume(returning: inp) }
                        }
                        guard let input, let url = input.fullSizeImageURL else { return }
                        let effURL = overridesSnap[aid] ?? url
                        var thumbOut: NSImage?
                        var outToCommit: PHContentEditingOutput?
                        autoreleasepool {
                            guard let fullCI = self.loadSourceImage(from: effURL, recipe: mergedRecipe) else { return }
                            var gc = mergedRecipe.gc; gc.lens.enabled = false
                            if abs(mergedRecipe.straightenAngle) > 0.01 && abs(gc.geometry.angle) < 0.01 { gc.geometry.angle = mergedRecipe.straightenAngle }
                            if mergedRecipe.flipH { gc.geometry.flip = true }
                            if mergedRecipe.cropW < 0.999 || mergedRecipe.cropH < 0.999 || mergedRecipe.cropX > 0.001 || mergedRecipe.cropY > 0.001 {
                                gc.geometry.crop = RenderEdit.GcCrop(x: mergedRecipe.cropX, y: mergedRecipe.cropY, w: mergedRecipe.cropW, h: mergedRecipe.cropH)
                            }
                            let (effRec, _) = self.mergedRecipeWithGcLight(mergedRecipe)
                            var rendered = RenderBridge.shared.render(url: effURL, edit: gc, longEdge: shouldCommit ? 0 : 640, sixteenBit: false, displayP3: false)
                                ?? self.applyFastGPUStages(to: fullCI, recipe: effRec, assetKey: effURL.path, forceExport: true)
                            rendered = self.applyGcLensCorrection(to: rendered, recipe: mergedRecipe, exifLens: exifLensSnap, settingsText: exifSettingsSnap)
                            if rendered.extent.origin != .zero && !rendered.extent.isInfinite {
                                rendered = rendered.transformed(by: CGAffineTransform(translationX: -rendered.extent.origin.x, y: -rendered.extent.origin.y))
                            }
                            let tSc = min(1.0, 320.0 / max(1.0, max(rendered.extent.width, rendered.extent.height)))
                            let smallCI = tSc < 0.99 ? rendered.transformed(by: CGAffineTransform(scaleX: tSc, y: tSc)) : rendered
                            if smallCI.extent.width.isFinite && smallCI.extent.height.isFinite && !smallCI.extent.isEmpty,
                               let cg = self.ciContext.createCGImage(smallCI, from: smallCI.extent, format: .RGBA8, colorSpace: srgb) {
                                thumbOut = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
                            }
                            if shouldCommit {
                                let out = PHContentEditingOutput(contentEditingInput: input)
                                if let data = try? JSONEncoder().encode(mergedRecipe) {
                                    out.adjustmentData = PHAdjustmentData(formatIdentifier: "com.local.ApertureStudio", formatVersion: "2.0", data: data)
                                }
                                try? self.ciContext.writeJPEGRepresentation(of: rendered, to: out.renderedContentURL, colorSpace: srgb, options: [kCGImageDestinationLossyCompressionQuality as CIImageRepresentationOption: 0.95])
                                outToCommit = out
                            }
                        }
                        if let thumbOut {
                            await MainActor.run {
                                self.editedThumbnails[aid] = thumbOut
                                GridThumbCache.shared.setObject(thumbOut, forKey: aid as NSString)
                                NotificationCenter.default.post(name: NSNotification.Name("RefreshAssetThumb"), object: aid)
                            }
                        }
                        if let outToCommit {
                            await MainActor.run { self.selfSaveAssetIDs[aid] = Date() }
                            let _: Bool = await withCheckedContinuation { c in
                                PHPhotoLibrary.shared().performChanges({ PHAssetChangeRequest(for: asset).contentEditingOutput = outToCommit }) { ok, _ in c.resume(returning: ok) }
                            }
                        }
                        let n = counter.increment()
                        if total > 1 { await MainActor.run { self.statusText = "Syncing pasted edits (\(n)/\(total))..." } }
                    }
                }
                for _ in 0..<min(3, items.count) { next() }
                while await group.next() != nil {
                    if Task.isCancelled { break }
                    next()
                }
            }
            if total > 1 { await MainActor.run { self.statusText = "Pasted edits to \(total) photos ✓" } }
        }
    }
}
