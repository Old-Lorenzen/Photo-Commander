#!/usr/bin/env bash
set -euo pipefail
MODE="apply"; DIR="$PWD"; BAK=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --dry-run) MODE="dry-run"; shift ;;
    --apply) MODE="apply"; shift ;;
    --rollback) MODE="rollback"; BAK="${2:-}"; shift 2 ;;
    *) DIR="$1"; shift ;;
  esac
done
if [[ "$MODE" == "rollback" ]]; then
  [[ -d "$BAK" ]] || { echo "Bad backup dir: $BAK"; exit 1; }
  [[ -d "$DIR" ]] || { echo "Dir not found: $DIR"; exit 1; }
  cp -Rv "$BAK/"* "$DIR/"
  exit 0
fi
[[ -d "$DIR" ]] || { echo "Dir not found: $DIR"; exit 1; }
command -v python3 >/dev/null || { echo "python3 required"; exit 1; }
TS="$(date +%Y%m%d_%H%M%S)"; BAK="$DIR/.pc_bak3_$TS"
[[ "$MODE" == "apply" ]] && mkdir -p "$BAK"
echo "Photo Commander R2 Patch (pc_fix3) | mode=$MODE | dir=$DIR"

python3 - "$DIR" "$MODE" "$BAK" <<'PYEOF'
import os, pathlib, shutil, sys

root, mode, bak = pathlib.Path(sys.argv[1]).resolve(), sys.argv[2], pathlib.Path(sys.argv[3])
SKIP = {".git", "DerivedData", "build", "node_modules"}
by_name = {}
for dp, dns, fns in os.walk(root):
    dns[:] = [d for d in dns if d not in SKIP and not d.startswith(".") and not d.endswith(".photoslibrary")]
    if len(pathlib.Path(dp).relative_to(root).parts) > 5:
        dns[:] = []; continue
    for fn in fns:
        if fn.endswith(".swift"):
            by_name.setdefault(fn, []).append(pathlib.Path(dp) / fn)

def apply_file(name, patches):
    paths = by_name.get(name, [])
    if not paths:
        print(f"  [SKIP-MISSING] {name}")
        return
    for p in paths:
        old = p.read_text(encoding="utf-8", errors="replace")
        cur = old
        hit, skip = [], []
        for tag, target, repl in patches:
            n = cur.count(target)
            if n == 1:
                cur = cur.replace(target, repl, 1)
                hit.append(tag)
            elif n == 0 and repl in cur:
                skip.append(f"{tag}(already)")
            elif n > 1:
                skip.append(f"{tag}(ambig={n})")
            else:
                skip.append(f"{tag}(miss)")
        if cur != old:
            print(f"  [{'APPLIED' if mode=='apply' else 'DRY-RUN'}] {p.name}: {', '.join(hit)}")
            if mode == "apply":
                dst = bak / p.relative_to(root)
                dst.parent.mkdir(parents=True, exist_ok=True)
                if not dst.exists():
                    shutil.copy2(p, dst)
                p.write_text(cur, encoding="utf-8")
        elif skip:
            print(f"  [OK/SKIP] {p.name}: {', '.join(skip)}")

apply_file("PhotoCommanderEngine.swift", [
    ("R2-01 stale-prevHeavy",
     "        let lensChanged = !prevKey.hasSuffix(\"|\\(lensKey)\")\n"
     "        let exifLensPre = self.exifInfo.lens\n"
     "        let exifSettingsPre = self.exifInfo.settings\n\n"
     "        renderQueue.async {\n"
     "            let stillSelected = assetID.isEmpty || (self.selectedAssetIDSnapshot == assetID)\n"
     "            if !stillSelected && !assetID.isEmpty {\n"
     "                DispatchQueue.main.async { self.isRendering = false }\n"
     "                return\n"
     "            }\n"
     "            var baseForTone: CIImage\n"
     "            if heavyKey == prevKey, let cached = prevHeavy {\n"
     "                baseForTone = cached\n"
     "            } else if !lensChanged, let cached = prevHeavy {\n"
     "                baseForTone = cached\n"
     "            } else {",
     "        let exifLensPre = self.exifInfo.lens\n"
     "        let exifSettingsPre = self.exifInfo.settings\n\n"
     "        renderQueue.async {\n"
     "            let stillSelected = assetID.isEmpty || (self.selectedAssetIDSnapshot == assetID)\n"
     "            if !stillSelected && !assetID.isEmpty {\n"
     "                DispatchQueue.main.async { self.isRendering = false }\n"
     "                return\n"
     "            }\n"
     "            var baseForTone: CIImage\n"
     "            if heavyKey == prevKey, let cached = prevHeavy {\n"
     "                baseForTone = cached\n"
     "            } else {"),
    ("R2-02 cross-photo-cachedHeavy",
     "self.cachedHeavyCI = self.cachedHeavyStage(forKey: self.heavyStageKey(url: effURL, recipe: recForDecode)) ?? self.cachedHeavyCI",
     "if let h = self.cachedHeavyStage(forKey: self.heavyStageKey(url: effURL, recipe: recForDecode)) { self.cachedHeavyCI = h } else { self.cachedHeavyCI = nil; self.lastHeavyKey = \"\" }"),
    ("R2-03 spot-heal-mask-dims",
     "            let mw = max(1, Int(ext.width.rounded()))\n"
     "            let mh = max(1, Int(ext.height.rounded()))\n"
     "            let maxSide = max(ext.width, ext.height)\n"
     "            let cs = CGColorSpaceCreateDeviceGray()\n"
     "            if let mCtx = CGContext(data: nil, width: mw, height: mh, bitsPerComponent: 8, bytesPerRow: mw, space: cs, bitmapInfo: CGImageAlphaInfo.none.rawValue) {\n"
     "                mCtx.setFillColor(gray: 0.0, alpha: 1.0)\n"
     "                mCtx.fill(CGRect(x: 0, y: 0, width: mw, height: mh))\n"
     "                mCtx.setFillColor(gray: 1.0, alpha: 1.0)\n"
     "                var avgR: CGFloat = 12.0\n"
     "                for spot in recipe.spots {\n"
     "                    let r = max(5.0, CGFloat(spot.radius) * maxSide)\n"
     "                    avgR = max(avgR, r)\n"
     "                    let c = CGPoint(x: CGFloat(spot.targetX) * CGFloat(mw), y: (1.0 - CGFloat(spot.targetY)) * CGFloat(mh))\n"
     "                    mCtx.fillEllipse(in: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2))\n"
     "                }\n"
     "                let srgb = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()\n"
     "                let workScale = min(1.0, 2000.0 / max(1.0, maxSide))\n"
     "                let workRect = CGRect(x: 0, y: 0, width: max(8, floor(ext.width * workScale)), height: max(8, floor(ext.height * workScale)))\n"
     "                let workCI = (workScale < 0.999)\n"
     "                    ? current.transformed(by: CGAffineTransform(translationX: -ext.origin.x, y: -ext.origin.y))\n"
     "                        .clampedToExtent()\n"
     "                        .transformed(by: CGAffineTransform(scaleX: workScale, y: workScale))\n"
     "                        .cropped(to: workRect)\n"
     "                    : current.transformed(by: CGAffineTransform(translationX: -ext.origin.x, y: -ext.origin.y)).cropped(to: workRect)\n"
     "                if let maskCG = mCtx.makeImage(),\n"
     "                   let baseCG = ciContext.createCGImage(workCI, from: workRect, format: .RGBA8, colorSpace: srgb),\n"
     "                   let healedCG = DustDetectorBridge.inpaintCGImage(baseCG, maskCGImage: maskCG, radius: Double(avgR * workScale)) {\n"
     "                    let healedCI = CIImage(cgImage: healedCG)\n"
     "                    let sx = ext.width / max(1, healedCI.extent.width)\n"
     "                    let sy = ext.height / max(1, healedCI.extent.height)\n"
     "                    let alignedHealed = healedCI.clampedToExtent()\n"
     "                        .transformed(by: CGAffineTransform(scaleX: sx, y: sy))\n"
     "                        .transformed(by: CGAffineTransform(translationX: ext.origin.x, y: ext.origin.y))\n"
     "                        .cropped(to: ext)\n"
     "                    let softMask = CIImage(cgImage: maskCG, options: [.colorSpace: NSNull()])\n"
     "                        .transformed(by: CGAffineTransform(translationX: ext.origin.x, y: ext.origin.y))\n"
     "                        .applyingGaussianBlur(sigma: 2.5)\n"
     "                        .cropped(to: ext)",
     "            let maxSide = max(ext.width, ext.height)\n"
     "            let workScale = min(1.0, 2000.0 / max(1.0, maxSide))\n"
     "            let workRect = CGRect(x: 0, y: 0, width: max(8, floor(ext.width * workScale)), height: max(8, floor(ext.height * workScale)))\n"
     "            let mw = max(8, Int(workRect.width))\n"
     "            let mh = max(8, Int(workRect.height))\n"
     "            let cs = CGColorSpaceCreateDeviceGray()\n"
     "            if let mCtx = CGContext(data: nil, width: mw, height: mh, bitsPerComponent: 8, bytesPerRow: mw, space: cs, bitmapInfo: CGImageAlphaInfo.none.rawValue) {\n"
     "                mCtx.setFillColor(gray: 0.0, alpha: 1.0)\n"
     "                mCtx.fill(CGRect(x: 0, y: 0, width: mw, height: mh))\n"
     "                mCtx.setFillColor(gray: 1.0, alpha: 1.0)\n"
     "                var avgR: CGFloat = 12.0\n"
     "                for spot in recipe.spots {\n"
     "                    let rFull = max(5.0, CGFloat(spot.radius) * maxSide)\n"
     "                    avgR = max(avgR, rFull)\n"
     "                    let r = max(2.0, rFull * workScale)\n"
     "                    let c = CGPoint(x: CGFloat(spot.targetX) * CGFloat(mw), y: (1.0 - CGFloat(spot.targetY)) * CGFloat(mh))\n"
     "                    mCtx.fillEllipse(in: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2))\n"
     "                }\n"
     "                let srgb = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()\n"
     "                let workCI = (workScale < 0.999)\n"
     "                    ? current.transformed(by: CGAffineTransform(translationX: -ext.origin.x, y: -ext.origin.y))\n"
     "                        .clampedToExtent()\n"
     "                        .transformed(by: CGAffineTransform(scaleX: workScale, y: workScale))\n"
     "                        .cropped(to: workRect)\n"
     "                    : current.transformed(by: CGAffineTransform(translationX: -ext.origin.x, y: -ext.origin.y)).cropped(to: workRect)\n"
     "                if let maskCG = mCtx.makeImage(),\n"
     "                   let baseCG = ciContext.createCGImage(workCI, from: workRect, format: .RGBA8, colorSpace: srgb),\n"
     "                   let healedCG = DustDetectorBridge.inpaintCGImage(baseCG, maskCGImage: maskCG, radius: Double(avgR * workScale)) {\n"
     "                    let healedCI = CIImage(cgImage: healedCG)\n"
     "                    let sx = ext.width / max(1, healedCI.extent.width)\n"
     "                    let sy = ext.height / max(1, healedCI.extent.height)\n"
     "                    let alignedHealed = healedCI.clampedToExtent()\n"
     "                        .transformed(by: CGAffineTransform(scaleX: sx, y: sy))\n"
     "                        .transformed(by: CGAffineTransform(translationX: ext.origin.x, y: ext.origin.y))\n"
     "                        .cropped(to: ext)\n"
     "                    let softMask = CIImage(cgImage: maskCG, options: [.colorSpace: NSNull()])\n"
     "                        .transformed(by: CGAffineTransform(scaleX: ext.width / max(1, CGFloat(mw)), y: ext.height / max(1, CGFloat(mh))))\n"
     "                        .transformed(by: CGAffineTransform(translationX: ext.origin.x, y: ext.origin.y))\n"
     "                        .applyingGaussianBlur(sigma: 2.5)\n"
     "                        .cropped(to: ext)"),
    ("R2-04 revert-preserves-meta",
     "        for asset in targets {\n"
     "            let aid = asset.localIdentifier\n"
     "            if let oldOut = rawForgeOverrides.removeValue(forKey: aid) {\n"
     "                try? FileManager.default.removeItem(at: oldOut)\n"
     "            }\n"
     "            sidecarCache.removeValue(forKey: aid)\n"
     "            editedThumbnails.removeValue(forKey: aid)\n"
     "            assetRatingsCache.removeValue(forKey: aid)\n"
     "            GridThumbCache.shared.removeObject(forKey: aid as NSString)\n"
     "            try? FileManager.default.removeItem(at: GridThumbCache.diskURL(aid))\n"
     "            EditPreviewCache.delete(for: aid)\n"
     "            SidecarFileStore.delete(aid)\n"
     "            resetVersionsForExternalChange(for: aid)\n"
     "            UserDefaults.standard.removeObject(forKey: \"ApertureSidecar_\" + aid)\n"
     "        }",
     "        var ratingsDirty = false\n"
     "        for asset in targets {\n"
     "            let aid = asset.localIdentifier\n"
     "            let isSel = (aid == selectedAsset?.localIdentifier)\n"
     "            let prevRec = loadSidecar(for: aid)\n"
     "            let keepRating = isSel ? recipe.rating : (assetRatingsCache[aid] ?? prevRec?.rating ?? 0)\n"
     "            let keepRejected = isSel ? recipe.isRejected : (prevRec?.isRejected ?? false)\n"
     "            let keepKeywords = isSel ? recipe.keywords : (prevRec?.keywords ?? [])\n"
     "            if let oldOut = rawForgeOverrides.removeValue(forKey: aid) {\n"
     "                try? FileManager.default.removeItem(at: oldOut)\n"
     "            }\n"
     "            editedThumbnails.removeValue(forKey: aid)\n"
     "            GridThumbCache.shared.removeObject(forKey: aid as NSString)\n"
     "            try? FileManager.default.removeItem(at: GridThumbCache.diskURL(aid))\n"
     "            EditPreviewCache.delete(for: aid)\n"
     "            resetVersionsForExternalChange(for: aid)\n"
     "            UserDefaults.standard.removeObject(forKey: \"ApertureSidecar_\" + aid)\n"
     "            if keepRating != 0 || keepRejected || !keepKeywords.isEmpty {\n"
     "                var preserved = EditRecipe()\n"
     "                preserved.rating = keepRating; preserved.isRejected = keepRejected; preserved.keywords = keepKeywords\n"
     "                sidecarLock.lock(); sidecarCache[aid] = preserved; sidecarLock.unlock()\n"
     "                SidecarFileStore.save(preserved, for: aid)\n"
     "                if keepRating != 0 { assetRatingsCache[aid] = keepRating } else { assetRatingsCache.removeValue(forKey: aid) }\n"
     "                ratingsDirty = true\n"
     "            } else {\n"
     "                sidecarLock.lock(); sidecarCache.removeValue(forKey: aid); sidecarLock.unlock()\n"
     "                if assetRatingsCache.removeValue(forKey: aid) != nil { ratingsDirty = true }\n"
     "                SidecarFileStore.delete(aid)\n"
     "            }\n"
     "        }\n"
     "        if ratingsDirty { UserDefaults.standard.set(assetRatingsCache, forKey: \"assetRatingsCache\") }"),
    ("R2-06a sidecarLock-2119",
     "            let latestLocal = self.sidecarCache[asset.localIdentifier] ?? preloadedSidecar ?? self.loadSidecar(for: asset.localIdentifier)\n"
     "            var recSnap = (latestLocal != nil) ? latestLocal! : (externalEditIsNewer ? EditRecipe() : EditRecipe())",
     "            let cachedSC: EditRecipe? = { self.sidecarLock.lock(); defer { self.sidecarLock.unlock() }; return self.sidecarCache[asset.localIdentifier] }()\n"
     "            let latestLocal = cachedSC ?? preloadedSidecar ?? self.loadSidecar(for: asset.localIdentifier)\n"
     "            var recSnap = latestLocal ?? EditRecipe()"),
    ("R2-06b sidecarLock-2254",
     "                    let finalRec = self.sidecarCache[asset.localIdentifier] ?? recSnap\n"
     "                    self.isLoadingAsset = true\n"
     "                    if finalRec != EditRecipe() { self.sidecarCache[asset.localIdentifier] = finalRec }",
     "                    let finalRec: EditRecipe = { self.sidecarLock.lock(); defer { self.sidecarLock.unlock() }; return self.sidecarCache[asset.localIdentifier] ?? recSnap }()\n"
     "                    self.isLoadingAsset = true\n"
     "                    if finalRec != EditRecipe() { self.sidecarLock.lock(); self.sidecarCache[asset.localIdentifier] = finalRec; self.sidecarLock.unlock() }"),
    ("R2-06c sidecarLock-2342",
     "                sidecarCache.removeValue(forKey: id); editedThumbnails.removeValue(forKey: id)",
     "                sidecarLock.lock(); sidecarCache.removeValue(forKey: id); sidecarLock.unlock(); editedThumbnails.removeValue(forKey: id)"),
    ("R2-06d sidecarLock-3417",
     "        if let aid = selectedAsset?.localIdentifier {\n            sidecarCache[aid] = clean",
     "        if let aid = selectedAsset?.localIdentifier {\n            sidecarLock.lock(); sidecarCache[aid] = clean; sidecarLock.unlock()"),
    ("R2-06e sidecarLock-3653",
     "                } else if let sel = self.selectedAsset, sel.hasAdjustments, self.sidecarCache[assetID] == nil, self.rawForgeOverrides[assetID] == nil {",
     "                } else if let sel = self.selectedAsset, sel.hasAdjustments, ({ self.sidecarLock.lock(); defer { self.sidecarLock.unlock() }; return self.sidecarCache[assetID] == nil })(), self.rawForgeOverrides[assetID] == nil {"),
    ("R2-06f sidecarLock-4912",
     "                            self.sidecarCache.removeValue(forKey: id)",
     "                            self.sidecarLock.lock(); self.sidecarCache.removeValue(forKey: id); self.sidecarLock.unlock()"),
])

apply_file("PhotoMasterDarktableViews.swift", [
    ("R2-05 resetAll-double-wipe",
     "            EditPreviewCache.delete(for: aid)\n"
     "            if clean.rating == 0 && !clean.isRejected && clean.keywords.isEmpty {\n"
     "                SidecarFileStore.delete(aid)\n"
     "            } else {\n"
     "                store.saveSidecar(for: aid, overrideRecipe: clean)\n"
     "            }\n"
     "            NotificationCenter.default.post(name: NSNotification.Name(\"RefreshAssetThumb\"), object: aid)",
     "            EditPreviewCache.delete(for: aid)\n"
     "            NotificationCenter.default.post(name: NSNotification.Name(\"RefreshAssetThumb\"), object: aid)"),
])

apply_file("PhotoCommanderExportPresets.swift", [
    ("R2-07a preset-fmt-orig", "            formatRaw: \"JPEG\", jpegQuality: 0.92,", "            formatRaw: \"JPG\", jpegQuality: 0.92,"),
    ("R2-07b preset-fmt-web",  "            formatRaw: \"JPEG\", jpegQuality: 0.85,", "            formatRaw: \"JPG\", jpegQuality: 0.85,"),
    ("R2-07c preset-fmt-prf",  "            formatRaw: \"JPEG\", jpegQuality: 0.82,", "            formatRaw: \"JPG\", jpegQuality: 0.82,"),
    ("R2-08 no-tiff-preview",
     "            if rec != EditRecipe(), let tiff = img.tiffRepresentation, let ci = CIImage(data: tiff) {\n"
     "                let (mergedRec, _) = store.mergedRecipeWithGcLight(rec)\n"
     "                let filtered = store.applyGcLensCorrection(to: store.applyFilters(to: ci, recipe: mergedRec, masterURL: nil), recipe: rec, exifLens: \"\", settingsText: \"\")",
     "            var _r = CGRect(origin: .zero, size: img.size)\n"
     "            if rec != EditRecipe(), let _cg = img.cgImage(forProposedRect: &_r, context: nil, hints: nil) {\n"
     "                let ci = CIImage(cgImage: _cg)\n"
     "                let (mergedRec, _) = store.mergedRecipeWithGcLight(rec)\n"
     "                let filtered = store.applyGcLensCorrection(to: store.applyFilters(to: ci, recipe: mergedRec, masterURL: nil), recipe: rec, exifLens: \"\", settingsText: \"\")"),
])

apply_file("PhotoCommanderBookStudio.swift", [
    ("R2-09 no-tiff-book",
     "                if recipe != EditRecipe(), let tiff = img.tiffRepresentation, let ci = CIImage(data: tiff) {\n"
     "                    let (mergedRec, _) = store.mergedRecipeWithGcLight(recipe)\n"
     "                    let filtered = store.applyGcLensCorrection(to: store.applyFilters(to: ci, recipe: mergedRec, masterURL: nil), recipe: recipe, exifLens: \"\", settingsText: \"\")",
     "                var _r = CGRect(origin: .zero, size: img.size)\n"
     "                if recipe != EditRecipe(), let _cg = img.cgImage(forProposedRect: &_r, context: nil, hints: nil) {\n"
     "                    let ci = CIImage(cgImage: _cg)\n"
     "                    let (mergedRec, _) = store.mergedRecipeWithGcLight(recipe)\n"
     "                    let filtered = store.applyGcLensCorrection(to: store.applyFilters(to: ci, recipe: mergedRec, masterURL: nil), recipe: recipe, exifLens: \"\", settingsText: \"\")"),
])

apply_file("PhotoCommanderMain.swift", [
    ("R2-10a shortcut-grid",
     "Button(\"Library (Grid)\") { NotificationCenter.default.post(name: NSNotification.Name(\"MenuAction\"), object: \"tab0\") }.keyboardShortcut(\"1\", modifiers: [.command, .option])",
     "Button(\"Library (Grid)\") { NotificationCenter.default.post(name: NSNotification.Name(\"MenuAction\"), object: \"tab0\") }.keyboardShortcut(\"1\", modifiers: [.command, .option, .control])"),
    ("R2-10b shortcut-map",
     "Button(\"Places Map\") { NotificationCenter.default.post(name: NSNotification.Name(\"MenuAction\"), object: \"tab1\") }.keyboardShortcut(\"2\", modifiers: [.command, .option])",
     "Button(\"Places Map\") { NotificationCenter.default.post(name: NSNotification.Name(\"MenuAction\"), object: \"tab1\") }.keyboardShortcut(\"2\", modifiers: [.command, .option, .control])"),
    ("R2-11 guard-trash-del-key",
     "if flags.isEmpty && (ev.keyCode == 51 || ev.keyCode == 117) { store.deleteSelectedAssets(); return nil }",
     "if flags.isEmpty && (ev.keyCode == 51 || ev.keyCode == 117) { if store.selectedAlbumID != \"RECENTLY_DELETED\" { store.deleteSelectedAssets() }; return nil }"),
])

apply_file("PhotoCommanderModels.swift", [
    ("R2-12a asset-unwrap",
     "let fallbackDim = (asset != nil && asset!.pixelWidth > 0) ? \"\\(asset!.pixelWidth) × \\(asset!.pixelHeight)\" : \"—\"",
     "let fallbackDim = asset.flatMap { $0.pixelWidth > 0 ? \"\\($0.pixelWidth) × \\($0.pixelHeight)\" : nil } ?? \"—\""),
    ("R2-12b focal35-unwrap",
     "if let f = focal { parts.append(focal35 != nil && focal35! > 0 && Int(round(f)) != focal35! ? \"\\(Int(round(f)))mm (\\(focal35!)mm eq)\" : \"\\(Int(round(f)))mm\") }",
     "if let f = focal { if let f35 = focal35, f35 > 0, Int(round(f)) != f35 { parts.append(\"\\(Int(round(f)))mm (\\(f35)mm eq)\") } else { parts.append(\"\\(Int(round(f)))mm\") } }"),
])

apply_file("PhotoCommanderCollections.swift", [
    ("R2-13 targetColl-unwrap",
     "        let targetAlbum: PHAssetCollection? = (targetCollectionID != nil && targetCollectionID != \"ALL_PHOTOS\" && !(targetCollectionID!.hasPrefix(\"SMART_\")))\n"
     "            ? PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [targetCollectionID!], options: nil).firstObject : nil\n"
     "        let targetFolder: PHCollectionList? = (targetCollectionID != nil && isFolderID(targetCollectionID!))\n"
     "            ? PHCollectionList.fetchCollectionLists(withLocalIdentifiers: [targetCollectionID!], options: nil).firstObject : nil",
     "        let targetAlbum: PHAssetCollection? = targetCollectionID.flatMap { id in (id != \"ALL_PHOTOS\" && !id.hasPrefix(\"SMART_\")) ? PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [id], options: nil).firstObject : nil }\n"
     "        let targetFolder: PHCollectionList? = targetCollectionID.flatMap { id in isFolderID(id) ? PHCollectionList.fetchCollectionLists(withLocalIdentifiers: [id], options: nil).firstObject : nil }"),
])

apply_file("PhotoComandorToneCurveMath.swift", [
    ("R2-14 curve-unwrap",
     "        guard !pts.isEmpty else { return x }\n"
     "        if x <= pts.first![0] { return pts.first![1] }\n"
     "        if x >= pts.last![0] { return pts.last![1] }",
     "        guard let first = pts.first, let last = pts.last else { return x }\n"
     "        if x <= first[0] { return first[1] }\n"
     "        if x >= last[0] { return last[1] }"),
])

apply_file("PhotoCommanderLibraryDoctorView.swift", [
    ("R2-15 stale-thumb-copy",
     "Text(\"This overwrites all existing thumbnails in resources/derivatives/ with fresh 1024px previews. Close Apple Photos first.\")",
     "Text(\"This clears and rebuilds cached 640px JPEG thumbnails in Caches/PhotoCommander/Thumbs.\")"),
])

apply_file("RenderBridge.swift", [
    ("R2-16a session-deinit",
     "    private var session: UnsafeMutableRawPointer? = nil\n"
     "    private var autoEVCache:",
     "    private var session: UnsafeMutableRawPointer? = nil\n"
     "    deinit { lock.lock(); if let old = session { gc_session_free(old); session = nil }; lock.unlock() }\n"
     "    private var autoEVCache:"),
])

apply_file("PhotoMasterDarktableXMP.swift", [
    ("R2-16b per-asset-xmp",
     "        let xmpURL = workDir.appendingPathComponent(\"active_stack.xmp\")\n"
     "        let outTIF = workDir.appendingPathComponent(\"\\(asset.localIdentifier.replacingOccurrences(of: \"/\", with: \"_\")).tif\")",
     "        let safeAssetID = asset.localIdentifier.replacingOccurrences(of: \"/\", with: \"_\")\n"
     "        let xmpURL = workDir.appendingPathComponent(\"stack_\\(safeAssetID).xmp\")\n"
     "        let outTIF = workDir.appendingPathComponent(\"\\(safeAssetID).tif\")"),
])

print("\n=== Post-patch verification ===")
for label, fname, pat in [
    ("stale !lensChanged", "PhotoCommanderEngine.swift", "!lensChanged"),
    ("formatRaw: \"JPEG\"", "PhotoCommanderExportPresets.swift", 'formatRaw: "JPEG"'),
    ("targetCollectionID!", "PhotoCommanderCollections.swift", "targetCollectionID!"),
    ("pts.first!", "PhotoComandorToneCurveMath.swift", "pts.first!"),
    ("asset!.pixelWidth", "PhotoCommanderModels.swift", "asset!.pixelWidth"),
    ("focal35!", "PhotoCommanderModels.swift", "focal35!"),
    ("active_stack.xmp", "PhotoMasterDarktableXMP.swift", "active_stack.xmp"),
    ("1024px previews", "PhotoCommanderLibraryDoctorView.swift", "1024px previews"),
]:
    c = sum(p.read_text(encoding="utf-8", errors="replace").count(pat) for p in by_name.get(fname, []))
    print(f"  {label:22s}: {c} remaining")
PYEOF
echo "Backup: $BAK"
echo "Rollback: bash pc_fix3.sh --rollback \"$BAK\""
