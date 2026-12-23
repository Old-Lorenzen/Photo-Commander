# Aperture Studio — Handoff Documentation
**Updated:** December 2, 2026  
**Project Folder:** `~/ApertureStudio/`  
**Compiled App:** `/Applications/Aperture Studio.app` (via `~/ApertureStudio/build.sh`)  
**Portable Test Build:** `~/Downloads/Aperture Studio Test.app` & `~/Downloads/ApertureStudio-Test.zip`

---

## 1. Architecture & Source Files
- **`ApertureModels.swift`**: Core data models (`EditRecipe` including `portraitBokehAmount`, `BrushEffect` with `.dodge` and `.burn`, `AIMaskLayer`, `ExifInfo`).
- **`ApertureEngine.swift`**: Central `LibraryStore` (`@MainActor`), Apple Photos loading, Core Image / Metal GPU pipeline (`applyFastGPUStages` with iPhone Portrait Depth `CIMaskedVariableBlur`), RAW development (`CIRAWFilter`), Lensfun, Wavelet Denoise, and live RGB Histogram rendering. Proxy resolution up to **8000 px** for panoramas and **3200 px** for standard photos.
- **`ApertureViews.swift`**: `ThumbnailView`, `MetadataInspectorView` (`PhotoKitMetadataToolsSection`), `AdjustmentsInspectorView` (`LiveHistogramCard`, `InteractiveToneCurveView`, individual slider reset buttons, `Portrait Depth Bokeh`, `Auto-Straighten Horizon`, direct **Dodge (+)** & **Burn (-)** buttons, brush size controls `0.5%–30%`, and orange toggle buttons for `Spot Heal` and `Adjustment Brush`), plus `ApertureLoupeOverlay`.
- **`ApertureMain.swift`**: Main window with sidebar, grid/places map, filmstrip, top toolbar (including direct **Dodge** & **Burn** buttons), `apertureCenterControlBar` (dedicated Loupe toggle), and grid context menu (`Rename Photo(s)...`, `Stitch Panorama`, `Focus Stack`, `Add to Album ▸`, `Remove from Current Album`, `Export Unmodified Originals`, `Hide / Unhide`, `Revert to Original`, `Delete in Apple Photos`, `Photo Stacks`).
- **`ApertureStacks.swift`**: Photo stacking (`PhotoStack`), including `createResultStack(resultID:sourceIDs:)` which places stitched panoramas and focus-stacked results as the top pick of a collapsed stack.
- **`AperturePanorama.swift` & `PanoramaBridge.mm`**: OpenCV 5 panorama stitching (`INTER_LANCZOS4`, `GraphCutSeamFinder`, 2-band `MultiBandBlender`, automatic black-border removal via `findLargestInteriorRect`, sharpening pass), **instant preview cache** (`Cylindrical` / `Perspective` / `Spherical`), centered Full/Half Screen preview sheet, built-in **Aperture Loupe**, and export as **JPG**, **TIFF (16-bit)**, or **PNG**.
- **`ApertureFocusStack.swift` & `run_focus_stack.py`**: Focus stacking powered by **Shine Stacker (`shinestacker-1.18.2`)** in `~/ApertureStudio/.venv` (and bundled in `Contents/Resources/venv` for portable builds). Supports **Pyramid Fusion** and **Depth Map**, auto-alignment, exposure/color balancing, per-frame inclusion toggles, Full/Half Screen preview sheet, built-in **Aperture Loupe**, full-resolution export, and automatic stack grouping.
- **`AperturePhotoKitTools.swift`**:
  - `LivePhotoLibraryObserver`: Debounced live iCloud sync (3s debounce; pauses while editing or auto-saving so the viewer never flickers).
  - `deleteSelectedInApplePhotos()`, `toggleHiddenInApplePhotos()`, `revertSelectedToOriginalInApplePhotos()`, `exportUnmodifiedOriginals()`, `deleteAlbumInApplePhotos(collectionID:)`.
  - `updateSelectedAssetDate(_:)` & `updateSelectedAssetLocation(latitude:longitude:)`.
  - `BurstPickerSheet`: Review iPhone burst sequences, mark keepers, and delete unselected shots in Apple Photos.
  - `LivePhotoPlayerView` & `updateLivePhotoKeyFrame(normalizedTime:)`: Play Live Photos and update their key frame.
- **`ApertureVisionAndAlbums.swift`**:
  - `regularUserAlbums()`, `addSelectedAssetsToAlbum(collectionID:)`, `removeSelectedAssetsFromCurrentAlbum()`.
  - `renameSelectedAssets(baseName:startNumber:)` & `customDisplayName(for:)`: Single and sequential batch renaming (`Name_001`, `Name_002`...).
  - `extractLiveTextFromSelectedAsset`: Apple Vision OCR (`VNRecognizeTextRequest` for `da-DK` & `en-US`) with automatic clipboard copy and preview sheet.
  - `autoStraightenHorizon()`: Apple Vision horizon leveling (`VNDetectHorizonRequest`).
  - `BrushCursorOverlay`: Live brush ring cursor showing exact `brushRadius` and `+` / `−` indicator for Dodge & Burn.
  - `LiveHistogramCard` & `InteractiveToneCurveView`: Always-visible RGB histogram and draggable tone curve with presets (`Linear`, `S-Curve`, `Punch`).
- **C++/ObjC++ Bridges**: `LensfunBridge.mm` (checks bundled `Contents/Resources/lensfun/version_1` first), `WaveletDenoiseBridge.mm`, `PanoramaBridge.mm`, `DustDetectorBridge.mm`.
- **Python Scripts & Packaging**: `run_rawforge.py`, `run_focus_stack.py`, `sync_photos_index.py`, `package_test_app.py`.

---

## 2. Keyboard Shortcuts
- **`G`**: Grid Browser | **`V`**: Places Map | **`F`**: Full Screen | **`H`**: Histogram & EXIF HUD
- **`M`**: Before / After | **`\`**: Split Compare | **`Z`**: 100% Zoom
- **`X`**: Spot Healing Brush | **`B`**: Adjustment Brush | **`[`** / **`]`**: Decrease / Increase Brush Size (`0.5%–30%`)
- **Aperture Loupe**: Scroll wheel = smooth zoom (`0% → 400%`); `Ctrl + Click` / Right-click = step through `0% → 100% → 200% → 300% → 400%`.

---

## 3. Build & Packaging Commands
```bash
# Build main app to /Applications/Aperture Studio.app
~/ApertureStudio/build.sh

# Build self-contained portable test app + ZIP in ~/Downloads
python3 ~/ApertureStudio/package_test_app.py
```
