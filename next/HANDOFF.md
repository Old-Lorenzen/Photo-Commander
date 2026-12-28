# Aperture Studio — Session Handoff & Context (`~/ApertureStudio/next`)

## Project Location & Build
- **Source Root:** `~/ApertureStudio/`
- **Build & Launch Script:** `~/ApertureStudio/build.sh`
- **Portable Test Packager:** `python3 ~/ApertureStudio/package_test_app.py` (outputs `~/Downloads/Aperture Studio Test.app` and `~/Downloads/ApertureStudio-Test.zip`)

## Key Source Files
- `ApertureMain.swift` — Main SwiftUI workspace, Grid (`FastGridCellView`), Toolbar, Menu Bar shortcuts, Sheets, and `⌘/` Shortcuts Cheatsheet HUD.
- `ApertureEngine.swift` — `LibraryStore`, `MTLDevice` + `MTLCommandQueue` 16-bit half-float (`RGBAh`) `CIContext`, two-tier RAW/heavy image cache, background `selectAsset` + `PHCachingImageManager` neighbor prefetching, O(1) `isAllSelected` (`⌘A`), and native `NSSavePanel` / `NSOpenPanel` Export (`JPG`, `16-bit TIFF`, `PNG` with Display P3 / sRGB).
- `ApertureViews.swift` — `AdjustmentsInspectorView` with non-destructive `stashedRecipes` bypass/restore toggles across all 11 adjustment sections, filmstrip scrubbers, tone curve, masks, and metadata inspector.
- `ApertureCollections.swift` — Albums, Smart Albums, and calibrated 16×16 percentile shadow-protecting `autoEnhance()` (`⌘U`).
- `ApertureVisionAndAlbums.swift` — Apple Vision ML features (`autoStackSimilarWithML` `⌥⌘K`, `smartAutoCropWithSaliency` `⌥⌘C`, `addAIMask(type: .subject)` `⇧⌘M`), instant KVC `filename` lookup cache.
- `AperturePhotoKitTools.swift` — Native `NSSharingServicePicker` (`⌥⌘S`), thread-safe single-file JPEG drag-to-Desktop (`UTType.jpeg`), and PhotoKit revert/unmodified export tools.
- `WaveletDenoiseBridge.mm` & `LensfunBridge.mm` — Multi-core Apple Silicon GCD (`dispatch_apply`) à-trous wavelet denoiser and Lensfun optical profile correction.

## Completed in This Session
1. **Apple Vision ML Suite:** Smart Saliency Auto-Crop (`⌥⌘C`), AI Subject Mask (`⇧⌘M`), and ML Auto-Stack Similar & Pick Best (`⌥⌘K`).
2. **Full-Resolution Edited Export (`⌘E`):** Native Finder Save/Folder dialog with format selector (`JPG` + quality slider, `16-bit TIFF`, `PNG`) and `Display P3` / `sRGB` profile toggle, baking 100% of active edits.
3. **Metal GPU & Multi-Core C++ Optimization:** Explicit `MTLDevice`/`MTLCommandQueue` `RGBAh` `CIContext`, two-tier RAW/heavy cache, 256px histogram sampling, and multi-core `dispatch_apply` Wavelet Denoise.
4. **Calibrated Auto Enhance (`⌘U`):** 16×16 GPU percentile luminance analysis that lifts deep shadows (protecting dark fur/coats) without crushing blacks or oversaturating foliage/sky.
5. **Non-Destructive Section Checkmarks:** All 11 adjustment cards stash and restore their exact slider/curve/brush/mask values when toggled off and back on.
6. **Instant Navigation & `⌘A` Select All:** Background RAW/EXIF/Lensfun loading, `< 15 ms` opportunistic previews + neighbor prefetch, O(1) `isAllSelected` flag, and zero-XPC `albumTree` context menus.

## Suggested Next Steps
- Ensure batch actions (`stampToSelectedAssets`, `shareSelectedAssets`, `showExportDialog`, `deleteSelectedAssets`, `addSelectedAssetsToAlbum`) all check `isAllSelected ? assets : assets.filter { selectedAssetIDs.contains($0.localIdentifier) }` so bulk actions after `⌘A` process every item in the album.
- Optional: Add soft-proofing / gamut warning overlay or custom export presets (e.g., Web 2048px sRGB, Full-Res Print TIFF).
