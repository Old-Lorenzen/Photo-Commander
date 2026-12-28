# Aperture Studio — Komplet Projekt- & Handoff-dokumentation
**Opdateret:** 2. december 2026  
**Placering:** `~/ApertureStudio/` → Kompileres til `/Applications/Aperture Studio.app` via `~/ApertureStudio/build.sh`

---

## 1. Arkitektur & Alle Swift / C++ / Python-filer
- **`ApertureModels.swift`**: Datamodeller (`EditRecipe` inkl. `portraitBokehAmount`, `BrushEffect` med `.dodge` og `.burn`, `AIMaskLayer`, `ExifInfo`).
- **`ApertureEngine.swift`**: Central `LibraryStore` (`@MainActor`), Apple Photos indlæsning, Core Image / Metal GPU-rendering (`applyFastGPUStages` inkl. iPhone Portrait Depth `CIMaskedVariableBlur`), RAW-udvikling (`CIRAWFilter`), Lensfun og Wavelet Denoise. Proxy-opløsning op til **8000 px** for panoramaer og **3200 px** for øvrige fotos.
- **`ApertureViews.swift`**: `ThumbnailView`, `MetadataInspectorView` (med `PhotoKitMetadataToolsSection`), `AdjustmentsInspectorView` (individuel slider-nulstilling, `Portrait Depth Bokeh`, `Auto-Straighten Horizon (Vision)`, direkte **Dodge (+)** & **Burn (-)** penselknapper, **Smaller ([) / Larger (])** størrelsesstyring `0.5%–30%` og tydelige orange toggle-knapper til `Spot Heal` og `Adjustment Brush`) samt `ApertureLoupeOverlay`.
- **`ApertureMain.swift`**: Hovedvindue med sidebar, grid/kort, filmstrip, top-toolbar (inkl. direkte **Dodge** & **Burn** ikoner), `apertureCenterControlBar` (inkl. dedikeret Loupe-knap) og højreklik-kontekstmenu (`Stitch Panorama`, `Focus Stack`, `Add to Album ▸`, `Remove from Current Album`, `Export Unmodified Originals`, `Hide / Unhide`, `Revert to Original`, `Delete in Apple Photos`, `Photo Stacks`).
- **`ApertureStacks.swift`**: Foto-gruppering (`PhotoStack`), inkl. `createResultStack(resultID:sourceIDs:)` der automatisk placerer det færdige Focus Stack- eller Panorama-resultat øverst i en sammenklappet stak.
- **`AperturePanorama.swift` & `PanoramaBridge.mm`**: OpenCV 5 panorama-stitching med `INTER_LANCZOS4`, `GraphCutSeamFinder`, 2-bånds `MultiBandBlender`, automatisk fjernelse af sorte projektionskanter (`findLargestInteriorRect`), skarpheds-boost, **instant preview-cache** (`Cylindrical` / `Perspective` / `Spherical`), Full/Half Screen centreret vindue, indbygget **Aperture Loupe** og eksport som **JPG**, **TIFF (16-bit)** eller **PNG**.
- **`ApertureFocusStack.swift` & `run_focus_stack.py`**: Fuldt integreret Focus Stacking via **Shine Stacker (`shinestacker-1.18.2`)** i `~/ApertureStudio/.venv`. Understøtter **Pyramid Fusion** og **Depth Map**, auto-alignment, eksponerings-/farvebalance, fravalg af enkelte billeder, Full/Half Screen vindue, indbygget **Aperture Loupe**, 100% fuld opløsning ved lagring og automatisk stak-gruppering.
- **`AperturePhotoKitTools.swift`**:
  - `LivePhotoLibraryObserver`: Dæmpet live iCloud-synkronisering (3 sek. debounce; pauser automatisk under redigering og auto-save, så billedet ikke blinker).
  - `deleteSelectedInApplePhotos()`, `toggleHiddenInApplePhotos()`, `revertSelectedToOriginalInApplePhotos()`, `exportUnmodifiedOriginals()`, `deleteAlbumInApplePhotos(collectionID:)`.
  - `updateSelectedAssetDate(_:)` & `updateSelectedAssetLocation(latitude:longitude:)`: Redigering af dato/tid og GPS direkte i Apple Photos.
  - `BurstPickerSheet`: Gennemse og udvælg favoritter fra iPhone Burst-serier og slet resten.
  - `LivePhotoPlayerView` & `updateLivePhotoKeyFrame(normalizedTime:)`: Afspilning og opdatering af nøglebillede på iPhone Live Photos.
- **`ApertureVisionAndAlbums.swift`**:
  - `regularUserAlbums()`, `addSelectedAssetsToAlbum(collectionID:)`, `removeSelectedAssetsFromCurrentAlbum()`.
  - `extractLiveTextFromSelectedAsset`: Apple Vision OCR (`VNRecognizeTextRequest` på dansk/engelsk) med automatisk kopiering til udklipsholder + tekst-popup.
  - `autoStraightenHorizon()`: Apple Vision horisont-detektion (`VNDetectHorizonRequest`) der automatisk retter skæve horisonter op.
  - `BrushCursorOverlay`: Levende pensel-cirkel på billedet under musemarkøren, som viser den nøjagtige størrelse og `+` / `−` indikator for Dodge & Burn.
- **C++/ObjC++ Bridges**: `LensfunBridge.mm`, `WaveletDenoiseBridge.mm`, `PanoramaBridge.mm`, `DustDetectorBridge.mm`.
- **Python-scripts (`~/ApertureStudio/.venv/bin/python`)**: `run_rawforge.py`, `run_focus_stack.py`, `sync_photos_index.py`.

---

## 2. Hurtige Genveje i Appen
- **`G`**: Grid-oversigt | **`V`**: Places Map | **`F`**: Full Screen | **`H`**: Histogram & EXIF HUD
- **`M`**: Before / After | **`\`**: Split Compare | **`Z`**: 100% Zoom
- **`X`**: Spot Healing Brush | **`B`**: Adjustment Brush | **`[`** / **`]`**: Gør pensel mindre / større (`0.5%–30%`)
- **Aperture Loupe**: Scroll fremad = zoom ind (`0% → 400%`), `Ctrl + klik` / højreklik = spring i `100%`-trin (`0% → 100% → 200% → 300% → 400%`).

---

## 3. Byg & Kør
```bash
~/ApertureStudio/build.sh
open "/Applications/Aperture Studio.app"
```
