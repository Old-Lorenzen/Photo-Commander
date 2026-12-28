# Photo Commander — Engineering Handoff (Dec 20, 2026)

## 1. Project & Build Architecture
- **Primary Source Folder:** `~/Desktop/Photo Comandor`
- **Built App Bundle:** `/Applications/Photo Commander.app` (executable: `Contents/MacOS/PhotoCommander`, module: `PhotoCommander`, bundle ID: `com.local.ApertureStudio` preserved for PhotoKit/iCloud edit compatibility).
- **Unified Rendering Pipeline (`librendercore_ffi.dylib` / `RenderBridge` / `RenderEdit`):**
  - All adjustments (Light, White Balance, Detail, Parametric Curve, Color & Tint, Color Mixer, Color Grading, B&W, Geometry/Crop/Straighten/Flip, Lens Correction, Vignette, Film Grain, Noise Reduction, AI Masks, Generative Remove, and Auto Dust) render through `RenderBridge.shared.render(...)` (`1100px` interactive drag, `2200px` commit, `0` full-res for Apple Photos auto-save & export).
  - `AgX` tone curve removed across models and UI (`Per channel` only).
- **Dynamic Library Linking (`build.sh`):**
  - Compiled with `-Xlinker -headerpad_max_install_names` and `-L. -lrendercore_ffi`.
  - `build.sh` embeds `./librendercore_ffi.dylib` into `Contents/Frameworks/librendercore_ffi.dylib` and rewrites `otool -L` (`libgreycard_ffi.dylib` / `librendercore_ffi.dylib`) to `@executable_path/../Frameworks/librendercore_ffi.dylib` before `codesign`.
  - **Rebuild command:** `cd ~/Desktop/"Photo Commander" && ./build.sh`

## 2. Features & Fixes Completed
1. **Zero Grid & Filmstrip Scroll Jumping:**
   - Removed background `selectedAsset = assets.first` overwrites (`PhotoCommanderVisionAndAlbums.swift`, `PhotoCommanderEngine.swift`).
   - Removed `NSCollectionView.selectionIndexPaths = [ip]` auto-scroll on click (`PhotoCommanderNativeGrid.swift`) and preserved `NSScrollView` bounds across `reloadData()` in both `NativePhotoGridView` and `NativeFilmstripView`.
2. **AI Models & Local Denoise Cache Detection:**
   - Unified denoise model IDs to `greycard-denoise-fast-v19`, `greycard-denoise-balanced-v15`, and `greycard-denoise-best-v20` and updated `isModelInstalled(_:)` to check `~/Library/Caches/greycard/models/<id>` for `.onnx` files so pre-downloaded models show green **`in the store`**.
3. **Automatic Sensor Dust Removal (`Auto Dust`):**
   - Added **Auto Dust (`wand.and.stars`)** button in the top-left toolbar (`PhotoCommanderToolbar.swift`, between `✨` AI and `+` Create) supporting both single-photo (`autoDetectDust()`) and multi-selected batch (`batchAutoDetectDust()`) modes.
   - Wired `autoDetectDust()` and `batchAutoDetectDust()` in `PhotoCommanderEngine.swift` to emit `RenderEdit.GcPatch` items into `recipe.gc.retouch.patches` and added **Auto Dust** + **Dust Sensitivity** controls inside the Generative Remove inspector section (`PhotoCommanderViews.swift`).
4. **Automatic Visual Look Up + Whole-Library Indexer + Top-Bar `(i)` Sparkle Badge:**
   - Added `scanEntireLibraryVisualLookup()` and `triggerAutoVisualLookup()` (`PhotoCommanderEngine.swift` with `import SQLite3`), scanning `Photos.sqlite` (`ZASSET` / `ZDETECTEDFACE` / `ZPERSON`) + background `VNClassifyImageRequest` across the library and persisting results to `~/Library/Caches/PhotoCommander/visual_lookup_index.json`.
   - Added Apple Photos–style **`(i)` + sparkle** badge in the top-right toolbar (`PhotoCommanderToolbar.swift`) with a quick-summary popover and **Open Full Info Panel** action (`OpenVisualLookUpInspector` supporting both Left Sidebar and Right Inspector layouts).
5. **Searchable Keyboard Shortcuts Window (`⌘/`):**
   - Added `ShortcutsWindowController` & `KeyboardShortcutsCheatSheetView` (`PhotoCommanderHelpView.swift`) listing all 31 shortcuts with live filtering, accessible via **Help → Keyboard Shortcuts... (`⌘/`)** and **Projects → Keyboard Shortcuts...**.

## 3. Critical Naming Rules (Do Not Break)
- **Keep C ABI `@_silgen_name("gc_...")` symbols untouched** so Swift binds to `librendercore_ffi.dylib`.
- **Keep `greycard-denoise-*` model IDs and `~/Library/Caches/greycard/models` cache path** so downloaded ONNX denoise weights remain recognized.
- **Keep `com.local.ApertureStudio` as `PHAdjustmentData.formatIdentifier`** so existing iCloud/Apple Photos edits continue to round-trip cleanly.
