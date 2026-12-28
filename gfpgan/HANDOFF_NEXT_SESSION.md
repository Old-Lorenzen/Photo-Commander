# Photo Commander (formerly Aperture Studio) — Handoff & Workflow Rules

## 1. Workflow & Terminal Preferences (CRITICAL — FOLLOW EVERY TIME)
- **Execution Environment:** We do ALL editing, searching, building, and testing via **macOS Terminal** commands (`zsh` + `python3` / `sed` / `cat`).
- **Small Split Blocks ONLY:** Never send huge multi-hundred-line terminal paste blocks—the macOS terminal paste buffer truncates long pastes and hangs at `heredoc>`. Always split code changes into **short ~40–60 line chunks**.
- **Always Use `pbcopy`:** Whenever you ask me to inspect code, files, logs, or compiler errors, pipe the output to `| pbcopy` so I can paste it straight back with `Cmd + V`.

## 2. Project Overview & Paths
- **App Name:** `Photo Commander` (builds to `/Applications/Photo Commander.app` via `~/ApertureStudio/build.sh`; tests via `~/ApertureStudio/run_tests.sh`; DMG via `~/ApertureStudio/package_dmg.sh`).
- **Source Folder & Internal IDs:** Keep source in `~/ApertureStudio/`, `CFBundleIdentifier` = `com.local.ApertureStudio`, `CFBundleExecutable` = `ApertureStudio`, and sidecar paths in `~/ApertureStudio/Sidecars` so Apple Photos adjustment history and macOS TCC permissions stay intact.
- **Photo Library:** `/Volumes/Master Foto Drive/Lorenzens Fotobibliotek.photoslibrary` (fallback `~/Pictures/Photos Library.photoslibrary`).
- **Stack:** SwiftUI + AppKit (`swiftc -O -target arm64-apple-macos27.2 -parse-as-library`), Metal `MTKView` (`ApertureMetalCanvas.swift`), CoreImage (`CIRAWFilter`, `RGBAh`), PhotoKit, `ImageCaptureCore` (`ApertureTetheredCapture.swift`), Objective-C++ bridges (`LensfunBridge.mm`, `DustDetectorBridge.mm`, `WaveletDenoiseBridge.mm`, `PanoramaBridge.mm`, `HDRMergeBridge.mm`), SQLite3, and `.venv` Python AI workers (`run_denoise.py`, `run_cleanup.py`, `run_restore.py`, `run_focus_stack.py`).

## 3. Completed in Last Session
1. **Renamed App to Photo Commander:** Moved bundle to `/Applications/Photo Commander.app`, updated `Info.plist`, `build.sh`, `package_dmg.sh`, and user-facing strings.
2. **Removed Redundant UI Tools:** Deleted dead `ApertureInteractiveCrop.swift`, stripped unused `InteractiveHistogramCard` from `AperturePhotomatorTools.swift` (kept `applySuperResolutionAndClipping`), removed `HSLSelectiveColorCard` (kept `applyTextureAndHSL` for `dehaze` & `texture`; `PrecisionAndColorEditorCard` 3D LUT slices supersede HSL), and removed unused `CreativeLooksAndGradingView`.
3. **Rearrangeable Capture One–Style Toolbar (`PhotoCommanderToolbar.swift`):** Built `.toolbar(id: "PhotoCommanderMainToolbar")` with `Cmd+Drag` reordering, `Right-Click -> Customize Toolbar...`, and a dark graphite center cursor capsule (`cursorCapsule` split into `primaryCursorTools` & `retouchCursorTools` for fast Swift type-checking).
4. **Pro Studio EV Grid Histogram & Dark Edit Cards (`PhotoCommanderStudioSidebar.swift` + `ApertureViews.swift`):** Added `StudioEVHistogramView` (`-2` to `+2` EV grid + green/red dynamic range bar + clipping toggles) and restyled `ApplePhotosSection` with `ALL-CAPS` headers, active indicator dot, reset, and `•••` menu.
5. **Adjustment Panel Font Size Setting (`ApertureMain.swift` -> `ApertureSettingsView`):** Added `@AppStorage("pcAdjustmentFontSize")` (`6 pt`, `8 pt`, `10 pt`, `12 pt` segmented picker) under **Settings (`⌘,`) -> Appearance**.

## 4. Next Up
- Build a Capture One Pro–inspired **Tethered Capture Inspector panel** (using `ApertureTetheredCapture.swift` `ImageCaptureCore` backend) with live EV histogram, next capture naming/location, auto-copy adjustments, and camera HUD + shutter button.
