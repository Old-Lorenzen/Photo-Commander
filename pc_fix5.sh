#!/usr/bin/env bash
set -euo pipefail
MODE="dry-run"; DIR="$PWD"; BAK=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --apply) MODE="apply"; shift ;;
    --dry-run) MODE="dry-run"; shift ;;
    --rollback) MODE="rollback"; BAK="${2:-}"; shift 2 ;;
    *) DIR="$1"; shift ;;
  esac
done
if [[ "$MODE" == "rollback" ]]; then
  [[ -n "$BAK" && -d "$BAK" ]] || { echo "Bad backup dir: $BAK"; exit 1; }
  cp -Rv "$BAK/"* "$DIR/"
  echo "Rollback complete from: $BAK"
  exit 0
fi
[[ -d "$DIR" ]] || { echo "Dir not found: $DIR"; exit 1; }
command -v python3 >/dev/null || { echo "python3 required"; exit 1; }
TS="$(date +%Y%m%d_%H%M%S)"; BAK="$DIR/.pc_bak5_$TS"
[[ "$MODE" == "apply" ]] && mkdir -p "$BAK"
echo "Photo Commander Patch R4 (Architecture + Concurrency + I/O) | mode=$MODE | dir=$DIR"

python3 - "$DIR" "$MODE" "$BAK" <<'PYEOF'
import os, pathlib, shutil, sys

root = pathlib.Path(sys.argv[1]).resolve()
mode = sys.argv[2]
bak = pathlib.Path(sys.argv[3])

SKIP_EXACT = {".git", "DerivedData", "build", "node_modules", "_AutoPatchBackup", "_perf_backup"}
def skip_dir(d):
    return (d in SKIP_EXACT or d.startswith(".") or d.endswith(".photoslibrary")
            or "backup" in d.lower())

files = {}
for dp, dns, fns in os.walk(root):
    dns[:] = [d for d in dns if not skip_dir(d)]
    if len(pathlib.Path(dp).relative_to(root).parts) > 5:
        dns[:] = []; continue
    for fn in fns:
        if fn.endswith((".swift", ".h")):
            files.setdefault(fn, []).append(pathlib.Path(dp) / fn)

def active_paths(name):
    return sorted(files.get(name, []))

def ensure_import(text, mod):
    needle = f"import {mod}"
    if any(ln.strip() == needle for ln in text.splitlines()):
        return text, False
    lines = text.splitlines(True)
    for i, ln in enumerate(lines):
        if ln.lstrip().startswith("import "):
            lines.insert(i + 1, needle + "\n")
            return "".join(lines), True
    return needle + "\n" + text, True

PATCHES = [
    ("R4-01a", "PhotoCommanderEngine.swift",
     """        hasher.combine(r.dehaze); hasher.combine(r.rating)
        if !r.strokes.isEmpty || !r.spots.isEmpty || !r.aiMasks.isEmpty || !r.colorSlices.isEmpty || !r.keywords.isEmpty || !r.effectLayers.isEmpty { return false }""",
     """        hasher.combine(r.dehaze)
        if !r.strokes.isEmpty || !r.spots.isEmpty || !r.aiMasks.isEmpty || !r.colorSlices.isEmpty || !r.effectLayers.isEmpty { return false }""",
     None),
    ("R4-01b", "PhotoCommanderEngine.swift",
     "        hasher.combine(r.isRejected); hasher.combine(r.colorSlices.count)",
     "        hasher.combine(r.colorSlices.count)",
     None),
    ("R4-01c", "PhotoCommanderEngine.swift",
     """        let result = (r == EditRecipe())
        lastDefaultRecipeCheck = (sig, result)
        return result
    }""",
     """        var visualOnly = r
        visualOnly.rating = 0; visualOnly.isRejected = false; visualOnly.keywords = []
        let result = (visualOnly == EditRecipe())
        lastDefaultRecipeCheck = (sig, result)
        return result
    }

    private func hasMetadataEdits(_ r: EditRecipe) -> Bool {
        r.rating != 0 || r.isRejected || !r.keywords.isEmpty
    }

    private func hasAnyRecipeData(_ r: EditRecipe) -> Bool {
        !isDefaultRecipe(r) || hasMetadataEdits(r)
    }""",
     None),
    ("R4-01d", "PhotoCommanderEngine.swift",
     "if let prev = selectedAsset, !isDefaultRecipe(recipe) { saveSidecar(for: prev.localIdentifier, overrideRecipe: recipe) }",
     "if let prev = selectedAsset, hasAnyRecipeData(recipe) { saveSidecar(for: prev.localIdentifier, overrideRecipe: recipe) }",
     None),
    ("R4-01e", "PhotoCommanderEngine.swift",
     "if let prevID = selectedAsset?.localIdentifier, !isDefaultRecipe(recipe) {",
     "if let prevID = selectedAsset?.localIdentifier, hasAnyRecipeData(recipe) {",
     None),
    ("R4-01f", "PhotoCommanderEngine.swift",
     """                item.videoComposition = makeVideoComposition(for: item.asset, recipeBox: currentVideoRecipeBox)
            }
            if !skipAutoSave && !isInteractive && autoSaveEnabled && !isLoadingAsset && !isDefaultRecipe(recipe) { scheduleAutoSave() }""",
     """                item.videoComposition = makeVideoComposition(for: item.asset, recipeBox: currentVideoRecipeBox)
            }
            if !skipAutoSave && !isInteractive && autoSaveEnabled && !isLoadingAsset && hasAnyRecipeData(recipe) { scheduleAutoSave() }""",
     None),
    ("R4-01g", "PhotoCommanderEngine.swift",
     """            self.metalRenderer?.update(image: source, edr: SceneReferredProcessor.isEnabled)
            return
        }
        if !skipAutoSave && !isInteractive && autoSaveEnabled && !isLoadingAsset && !isDefaultRecipe(recipe) { scheduleAutoSave() }""",
     """            if !skipAutoSave && !isInteractive && autoSaveEnabled && !isLoadingAsset && hasMetadataEdits(recipe) { scheduleAutoSave() }
            self.metalRenderer?.update(image: source, edr: SceneReferredProcessor.isEnabled)
            return
        }
        if !skipAutoSave && !isInteractive && autoSaveEnabled && !isLoadingAsset && hasAnyRecipeData(recipe) { scheduleAutoSave() }""",
     None),
    ("R4-01h", "PhotoCommanderEngine.swift",
     "else if !skipAutoSave && !isInteractive && !self.isLoadingAsset && !self.isDefaultRecipe(self.recipe) { if self.autoSaveEnabled { self.scheduleAutoSave() } }",
     "else if !skipAutoSave && !isInteractive && !self.isLoadingAsset && self.hasAnyRecipeData(self.recipe) { if self.autoSaveEnabled { self.scheduleAutoSave() } }",
     None),
    ("R4-01i", "PhotoCommanderEngine.swift",
     "guard !isLoadingAsset, selectedAsset != nil, !isDefaultRecipe(recipe) else { return }",
     "guard !isLoadingAsset, selectedAsset != nil, hasAnyRecipeData(recipe) else { return }",
     None),
    ("R4-01j", "PhotoCommanderEngine.swift",
     "if let curID = selectedAsset?.localIdentifier, !isDefaultRecipe(recipe) {",
     "if let curID = selectedAsset?.localIdentifier, hasAnyRecipeData(recipe) {",
     None),

    ("R4-02a", "PhotoCommanderEngine.swift",
     "    private let lamaWorkerLock = NSLock()",
     """    private let lamaWorkerLock = NSLock()
    private let retouchCacheLock = NSLock()
    private let rawForgeLock = NSLock()

    private func getSpotHeal(_ key: String) -> CIImage? {
        retouchCacheLock.lock(); defer { retouchCacheLock.unlock() }
        return spotHealCache[key]
    }
    private func setSpotHeal(_ img: CIImage, for key: String) {
        retouchCacheLock.lock(); defer { retouchCacheLock.unlock() }
        lastSpotHealKey = key
        spotHealCache[key] = img
    }
    private func clearSpotHealCache() {
        retouchCacheLock.lock(); defer { retouchCacheLock.unlock() }
        spotHealCache.removeAll()
    }
    private func getCleanUp(_ key: String) -> CIImage? {
        retouchCacheLock.lock(); defer { retouchCacheLock.unlock() }
        return cleanUpCache[key]
    }
    private func setCleanUp(_ img: CIImage, for key: String) {
        retouchCacheLock.lock(); defer { retouchCacheLock.unlock() }
        lastCleanUpKey = key
        cleanUpCache[key] = img
    }
    private func clearCleanUpCache() {
        retouchCacheLock.lock(); defer { retouchCacheLock.unlock() }
        cleanUpCache.removeAll(); cleanUpInFlight.removeAll()
    }
    private func rawForgeOverrideURL(for id: String) -> URL? {
        rawForgeLock.lock(); defer { rawForgeLock.unlock() }
        return rawForgeOverrides[id]
    }
    private func setRawForgeOverrideURL(_ url: URL, for id: String) {
        rawForgeLock.lock(); defer { rawForgeLock.unlock() }
        rawForgeOverrides[id] = url
    }
    private func removeRawForgeOverrideURL(for id: String) -> URL? {
        rawForgeLock.lock(); defer { rawForgeLock.unlock() }
        return rawForgeOverrides.removeValue(forKey: id)
    }
    private func rawForgeOverridesPathMap() -> [String: String] {
        rawForgeLock.lock(); defer { rawForgeLock.unlock() }
        return rawForgeOverrides.mapValues { $0.path }
    }""",
     None),
    ("R4-02b", "PhotoCommanderEngine.swift",
     "self.cleanUpCache.removeAll(); self.cleanUpInFlight.removeAll(); self.spotHealCache.removeAll()",
     "self.clearCleanUpCache(); self.clearSpotHealCache()",
     None),
    ("R4-02c", "PhotoCommanderEngine.swift",
     "                    self.spotHealCache.removeAll()\n                    self.recipe.spots = mapped",
     "                    self.clearSpotHealCache()\n                    self.recipe.spots = mapped",
     None),
    ("R4-02d", "PhotoCommanderEngine.swift",
     "    func removeSpot(id: UUID) {\n        self.spotHealCache.removeAll()",
     "    func removeSpot(id: UUID) {\n        self.clearSpotHealCache()",
     None),
    ("R4-02e", "PhotoCommanderEngine.swift",
     "    func clearAutoSpots() {\n        self.spotHealCache.removeAll()",
     "    func clearAutoSpots() {\n        self.clearSpotHealCache()",
     None),
    ("R4-02f", "PhotoCommanderEngine.swift",
     "if let cachedHealed = spotHealCache[spotSig] {",
     "if let cachedHealed = getSpotHeal(spotSig) {",
     None),
    ("R4-02g", "PhotoCommanderEngine.swift",
     "                            lastSpotHealKey = spotSig\n                            spotHealCache[spotSig] = bakedCI",
     "                            setSpotHeal(bakedCI, for: spotSig)",
     None),
    ("R4-02h", "PhotoCommanderEngine.swift",
     "if !sig.isEmpty, let resCI = cleanUpCache[sig] {",
     "if !sig.isEmpty, let resCI = getCleanUp(sig) {",
     None),
    ("R4-02i", "PhotoCommanderEngine.swift",
     "if let cached = spotHealCache[sig] {",
     "if let cached = getSpotHeal(sig) {",
     None),
    ("R4-02j", "PhotoCommanderEngine.swift",
     "        lastSpotHealKey = sig\n        spotHealCache[sig] = bakedCI",
     "        setSpotHeal(bakedCI, for: sig)",
     None),
    ("R4-02k", "PhotoCommanderEngine.swift",
     "        guard !cleanUpStrokes.isEmpty else {\n            cleanUpCache.removeAll()",
     "        guard !cleanUpStrokes.isEmpty else {\n            clearCleanUpCache()",
     None),
    ("R4-02l", "PhotoCommanderEngine.swift",
     "if !sig.isEmpty { self.lastCleanUpKey = sig; self.cleanUpCache[sig] = resCI }",
     "if !sig.isEmpty { self.setCleanUp(resCI, for: sig) }",
     None),
    ("R4-02m", "PhotoCommanderEngine.swift",
     "cleanUpCache.removeAll(); spotHealCache.removeAll(); strokeMaskCache.removeAllObjects()",
     "clearCleanUpCache(); clearSpotHealCache(); strokeMaskCache.removeAllObjects()",
     None),
    ("R4-02n", "PhotoCommanderEngine.swift",
     "                    rawForgeOverrides[k] = URL(fileURLWithPath: v)",
     "                    setRawForgeOverrideURL(URL(fileURLWithPath: v), for: k)",
     None),
    ("R4-02o", "PhotoCommanderEngine.swift",
     "                    self.storeEditingInput(input, for: id)\n                    let effURL = self.rawForgeOverrides[id] ?? url\n                    let recipe = self.loadSidecar(for: id) ?? EditRecipe()",
     "                    self.storeEditingInput(input, for: id)\n                    let effURL = self.rawForgeOverrideURL(for: id) ?? url\n                    let recipe = self.loadSidecar(for: id) ?? EditRecipe()",
     None),
    ("R4-02p", "PhotoCommanderEngine.swift",
     "                    if shouldDecodeNext {\n                        let effURL = self.rawForgeOverrides[id] ?? url",
     "                    if shouldDecodeNext {\n                        let effURL = self.rawForgeOverrideURL(for: id) ?? url",
     None),
    ("R4-02q", "PhotoCommanderEngine.swift",
     "            if let oldOut = rawForgeOverrides.removeValue(forKey: aid) {\n                try? FileManager.default.removeItem(at: oldOut)\n                lastRawKey = \"\"\n                hadDenoiseOverride = true\n            }\n            editedThumbnails.removeValue(forKey: aid)\n            resetVersionsForExternalChange(for: aid)\n            UserDefaults.standard.set(rawForgeOverrides.mapValues { $0.path }, forKey: \"rawForgeOverridesMap\")",
     "            if let oldOut = removeRawForgeOverrideURL(for: aid) {\n                try? FileManager.default.removeItem(at: oldOut)\n                lastRawKey = \"\"\n                hadDenoiseOverride = true\n            }\n            editedThumbnails.removeValue(forKey: aid)\n            resetVersionsForExternalChange(for: aid)\n            UserDefaults.standard.set(rawForgeOverridesPathMap(), forKey: \"rawForgeOverridesMap\")",
     None),
    ("R4-02r", "PhotoCommanderEngine.swift",
     "            if let oldOut = rawForgeOverrides.removeValue(forKey: aid) {\n                try? FileManager.default.removeItem(at: oldOut)\n            }",
     "            if let oldOut = removeRawForgeOverrideURL(for: aid) {\n                try? FileManager.default.removeItem(at: oldOut)\n            }",
     None),
    ("R4-02s", "PhotoCommanderEngine.swift",
     "UserDefaults.standard.set(rawForgeOverrides.mapValues { $0.path }, forKey: \"rawForgeOverridesMap\")",
     "UserDefaults.standard.set(rawForgeOverridesPathMap(), forKey: \"rawForgeOverridesMap\")",
     None),

    ("R4-03a", "PhotoCommanderEngine.swift",
     """    func healSingleSpotIncrementally(_ spot: SpotHeal) {
        let assetKey = selectedAsset?.localIdentifier ?? "mem"
        let prevSig = "\\(assetKey)_" + recipe.spots.map { String(format: "%.4f,%.4f,%.4f", $0.targetX, $0.targetY, $0.radius) }.joined(separator: ";")
        let prevCached = spotHealCache[prevSig]
        recipe.spots.append(spot)
        let newSig = "\\(assetKey)_" + recipe.spots.map { String(format: "%.4f,%.4f,%.4f", $0.targetX, $0.targetY, $0.radius) }.joined(separator: ";")

        if let baseCI = prevCached {
            let ext = baseCI.extent
            let mw = max(8, Int(ext.width.rounded()))
            let mh = max(8, Int(ext.height.rounded()))
            let maxSide = max(ext.width, ext.height)
            let r = max(5.0, CGFloat(spot.radius) * maxSide)
            let cs = CGColorSpaceCreateDeviceGray()
            let srgb = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
            if let mCtx = CGContext(data: nil, width: mw, height: mh, bitsPerComponent: 8, bytesPerRow: mw, space: cs, bitmapInfo: CGImageAlphaInfo.none.rawValue) {
                mCtx.setFillColor(gray: 0.0, alpha: 1.0)
                mCtx.fill(CGRect(x: 0, y: 0, width: mw, height: mh))
                mCtx.setFillColor(gray: 1.0, alpha: 1.0)
                let c = CGPoint(x: CGFloat(spot.targetX) * CGFloat(mw), y: (1.0 - CGFloat(spot.targetY)) * CGFloat(mh))
                mCtx.fillEllipse(in: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2))
                if let maskCG = mCtx.makeImage(),
                   let baseCG = ciContext.createCGImage(baseCI, from: ext, format: .RGBA8, colorSpace: srgb),
                   let healedCG = DustDetectorBridge.inpaintCGImage(baseCG, maskCGImage: maskCG, radius: Double(r)) {
                    let healedCI = CIImage(cgImage: healedCG).transformed(by: CGAffineTransform(translationX: ext.origin.x, y: ext.origin.y)).cropped(to: ext)
                    spotHealCache[newSig] = healedCI
                    return
                }
            }
        }
        spotHealCache.removeAll()
    }""",
     """    func healSingleSpotIncrementally(_ spot: SpotHeal, completion: (@Sendable @MainActor () -> Void)? = nil) {
        let assetKey = selectedAsset?.localIdentifier ?? "mem"
        let prevSig = "\\(assetKey)_" + recipe.spots.map { String(format: "%.4f,%.4f,%.4f", $0.targetX, $0.targetY, $0.radius) }.joined(separator: ";")
        let prevCached = getSpotHeal(prevSig)
        recipe.spots.append(spot)
        let newSig = "\\(assetKey)_" + recipe.spots.map { String(format: "%.4f,%.4f,%.4f", $0.targetX, $0.targetY, $0.radius) }.joined(separator: ";")

        guard let baseCI = prevCached else {
            clearSpotHealCache()
            if let completion { Task { @MainActor in completion() } }
            return
        }
        let ctx = self.ciContext
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let ext = baseCI.extent
            let mw = max(8, Int(ext.width.rounded()))
            let mh = max(8, Int(ext.height.rounded()))
            let maxSide = max(ext.width, ext.height)
            let r = max(5.0, CGFloat(spot.radius) * maxSide)
            let cs = CGColorSpaceCreateDeviceGray()
            let srgb = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
            var succeeded = false
            if let mCtx = CGContext(data: nil, width: mw, height: mh, bitsPerComponent: 8, bytesPerRow: mw, space: cs, bitmapInfo: CGImageAlphaInfo.none.rawValue) {
                mCtx.setFillColor(gray: 0.0, alpha: 1.0)
                mCtx.fill(CGRect(x: 0, y: 0, width: mw, height: mh))
                mCtx.setFillColor(gray: 1.0, alpha: 1.0)
                let c = CGPoint(x: CGFloat(spot.targetX) * CGFloat(mw), y: (1.0 - CGFloat(spot.targetY)) * CGFloat(mh))
                mCtx.fillEllipse(in: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2))
                if let maskCG = mCtx.makeImage(),
                   let baseCG = ctx.createCGImage(baseCI, from: ext, format: .RGBA8, colorSpace: srgb),
                   let healedCG = DustDetectorBridge.inpaintCGImage(baseCG, maskCGImage: maskCG, radius: Double(r)) {
                    let healedCI = CIImage(cgImage: healedCG).transformed(by: CGAffineTransform(translationX: ext.origin.x, y: ext.origin.y)).cropped(to: ext)
                    self?.setSpotHeal(healedCI, for: newSig)
                    succeeded = true
                }
            }
            if !succeeded { self?.clearSpotHealCache() }
            if let completion { Task { @MainActor in completion() } }
        }
    }""",
     None),
    ("R4-03b", "PhotoCommanderEngine.swift",
     """        healSingleSpotIncrementally(spot)
        self.showSpotPins = true
        self.renderPreview()""",
     """        self.showSpotPins = true
        healSingleSpotIncrementally(spot) { [weak self] in
            self?.renderPreview()
        }""",
     None),
    ("R4-03c", "PhotoCommanderEngine.swift",
     """        healSingleSpotIncrementally(spot)
        showSpotPins = true
        renderPreview()
        statusText = "Removed spot (\\(recipe.spots.count) total) ✓\"""",
     """        showSpotPins = true
        statusText = "Removing spot (\\(recipe.spots.count) total)..."
        healSingleSpotIncrementally(spot) { [weak self] in
            guard let self else { return }
            self.renderPreview()
            self.statusText = "Removed spot (\\(self.recipe.spots.count) total) ✓"
        }""",
     None),

    ("R4-04a", "PhotoCommanderEngine.swift",
     """    private func runPersistentLamaWorker(py: String, script: String, src: String, msk: String, out: String) {""",
     """    private func readPipeChunk(_ fh: FileHandle, timeoutMs: Int32) -> Data? {
        var pfd = pollfd(fd: fh.fileDescriptor, events: Int16(POLLIN), revents: 0)
        return poll(&pfd, 1, timeoutMs) > 0 ? fh.availableData : nil
    }

    private func runPersistentLamaWorker(py: String, script: String, src: String, msk: String, out: String) {""",
     None),
    ("R4-04b", "PhotoCommanderEngine.swift",
     """                var buf = Data()
                while true {
                    let chunk = outPipe.fileHandleForReading.availableData
                    if chunk.isEmpty { break }
                    buf.append(chunk)
                    if let s = String(data: buf, encoding: .utf8), s.contains("READY") { break }
                }""",
     """                var buf = Data()
                var ready = false
                while let chunk = readPipeChunk(outPipe.fileHandleForReading, timeoutMs: 30_000) {
                    if chunk.isEmpty { break }
                    buf.append(chunk)
                    if let s = String(data: buf, encoding: .utf8), s.contains("READY") { ready = true; break }
                }
                if !ready { proc.terminate(); lamaProcess = nil; lamaStdin = nil; lamaStdout = nil; return }""",
     None),
    ("R4-04c", "PhotoCommanderEngine.swift",
     """            var resp = Data()
            while true {
                let chunk = stdout.availableData
                if chunk.isEmpty {
                    lamaProcess = nil
                    break
                }
                resp.append(chunk)
                if let s = String(data: resp, encoding: .utf8), s.contains("\\n") { break }
            }""",
     """            var resp = Data()
            var gotLine = false
            while let chunk = readPipeChunk(stdout, timeoutMs: 120_000) {
                if chunk.isEmpty { break }
                resp.append(chunk)
                if let s = String(data: resp, encoding: .utf8), s.contains("\\n") { gotLine = true; break }
            }
            if !gotLine { lamaProcess?.terminate(); lamaProcess = nil; lamaStdin = nil; lamaStdout = nil }""",
     None),

    ("R4-05a", "PhotoCommanderAIDenoise.swift",
     "    private var stdoutPipe: FileHandle?\n",
     """    private var stdoutPipe: FileHandle?

    private func readPipeChunk(_ fh: FileHandle, timeoutMs: Int32) -> Data? {
        var pfd = pollfd(fd: fh.fileDescriptor, events: Int16(POLLIN), revents: 0)
        return poll(&pfd, 1, timeoutMs) > 0 ? fh.availableData : nil
    }
""",
     "Darwin"),
    ("R4-05b", "PhotoCommanderAIDenoise.swift",
     """                var buf = Data()
                while true {
                    let chunk = outP.fileHandleForReading.availableData
                    if chunk.isEmpty { break }
                    buf.append(chunk)
                    if let s = String(data: buf, encoding: .utf8), s.contains("READY") { break }
                }""",
     """                var buf = Data()
                var ready = false
                while let chunk = readPipeChunk(outP.fileHandleForReading, timeoutMs: 30_000) {
                    if chunk.isEmpty { break }
                    buf.append(chunk)
                    if let s = String(data: buf, encoding: .utf8), s.contains("READY") { ready = true; break }
                }
                if !ready { p.terminate(); process = nil; stdinPipe = nil; stdoutPipe = nil; return false }""",
     "Darwin"),
    ("R4-05c", "PhotoCommanderAIDenoise.swift",
     """        var dataBuf = Data()
        while true {
            let chunk = stdout.availableData
            if chunk.isEmpty { process = nil; return false }""",
     """        var dataBuf = Data()
        while true {
            guard let chunk = readPipeChunk(stdout, timeoutMs: 180_000), !chunk.isEmpty else {
                process?.terminate(); process = nil; stdinPipe = nil; stdoutPipe = nil; return false
            }""",
     "Darwin"),

    ("R4-06a", "PhotoCommanderSlideshow.swift",
     """            var energies: [Double] = []
            if let file = try? AVAudioFile(forReading: url), let buf = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)) {
                try? file.read(into: buf)
                let sr = file.processingFormat.sampleRate, total = Int(buf.frameLength)
                if let ch = buf.floatChannelData?[0], total > 0, sr > 0 {
                    let rms = chosen.map { b -> Double in
                        let lo = max(0, Int((b - 0.25) * sr)), hi = min(total, Int((b + 0.25) * sr))
                        guard hi > lo else { return 0.2 }
                        var sum = 0.0; for idx in lo..<hi { let v = Double(ch[idx]); sum += v * v }
                        return sqrt(sum / Double(hi - lo))
                    }
                    let loR = rms.min() ?? 0.0, span = max(0.0001, (rms.max() ?? 1.0) - loR)
                    energies = rms.map { ($0 - loR) / span }
                }
            }""",
     """            var energies: [Double] = []
            if !chosen.isEmpty, let file = try? AVAudioFile(forReading: url), file.processingFormat.sampleRate > 0 {
                let sr = file.processingFormat.sampleRate
                let totalFrames = Int(file.length)
                let windows = chosen.map { b -> (lo: Int, hi: Int) in
                    (max(0, Int((b - 0.25) * sr)), min(totalFrames, Int((b + 0.25) * sr)))
                }
                let maxHi = windows.map(\\.hi).max() ?? 0
                let chunkSize: AVAudioFrameCount = 65_536
                if maxHi > 0, let buf = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: chunkSize) {
                    var sums = [Double](repeating: 0.0, count: windows.count)
                    var counts = [Int](repeating: 0, count: windows.count)
                    var pos = 0
                    while pos < maxHi {
                        buf.frameLength = 0
                        if (try? file.read(into: buf, frameCount: chunkSize)) == nil || buf.frameLength == 0 { break }
                        let n = Int(buf.frameLength)
                        if let ch = buf.floatChannelData?[0] {
                            let cEnd = pos + n
                            for wi in 0..<windows.count {
                                let w = windows[wi]
                                if w.hi <= pos || w.lo >= cEnd { continue }
                                let s = max(w.lo, pos) - pos
                                let e = min(w.hi, cEnd) - pos
                                var acc = 0.0
                                for idx in s..<e { let v = Double(ch[idx]); acc += v * v }
                                sums[wi] += acc
                                counts[wi] += (e - s)
                            }
                        }
                        pos += n
                    }
                    let rms = zip(sums, counts).map { sum, cnt -> Double in cnt > 0 ? sqrt(sum / Double(cnt)) : 0.2 }
                    let loR = rms.min() ?? 0.0, span = max(0.0001, (rms.max() ?? 1.0) - loR)
                    energies = rms.map { ($0 - loR) / span }
                }
            }""",
     None),
    ("R4-06b", "PhotoCommanderSlideshow.swift",
     "static func exportMovie(images: [NSImage], slideDuration: Double, kenBurns: Bool, audioURL: URL?, outputURL: URL, progress: @escaping (Double) -> Void) async -> Bool {",
     "static func exportMovie(images: [NSImage], slideDuration: Double, kenBurns: Bool, audioURL: URL?, outputURL: URL, onWarning: (@Sendable (String) -> Void)? = nil, progress: @escaping (Double) -> Void) async -> Bool {",
     None),
    ("R4-06c", "PhotoCommanderSlideshow.swift",
     """        } catch {
            try? FileManager.default.moveItem(at: tempVideoURL, to: outputURL)
            return true
        }""",
     """        } catch {
            try? FileManager.default.moveItem(at: tempVideoURL, to: outputURL)
            onWarning?("Audio track could not be mixed — exported video without sound.")
            return true
        }""",
     None),
    ("R4-06d", "PhotoCommanderSlideshow.swift",
     """            let ok = await SlideshowVideoExporter.exportMovie(images: images, slideDuration: durationPerSlide, kenBurns: useKB, audioURL: audioURL, outputURL: outURL) { prog in
                Task { @MainActor in
                    self.exportProgress = 0.30 + 0.65 * prog
                    self.exportStatus = "Rendering 1080p MP4 (\\(Int(prog * 100))%)…"
                }
            }""",
     """            let ok = await SlideshowVideoExporter.exportMovie(images: images, slideDuration: durationPerSlide, kenBurns: useKB, audioURL: audioURL, outputURL: outURL, onWarning: { msg in
                Task { @MainActor in self.exportStatus = msg }
            }) { prog in
                Task { @MainActor in
                    self.exportProgress = 0.30 + 0.65 * prog
                    self.exportStatus = "Rendering 1080p MP4 (\\(Int(prog * 100))%)…"
                }
            }""",
     None),
    ("R4-06e", "PhotoCommanderSlideshow.swift",
     """            let ok = await SlideshowVideoExporter.exportMovie(images: images, slideDuration: durationPerSlide, kenBurns: useKB, audioURL: audioURL, outputURL: outURL) { prog in
                Task { @MainActor in
                    self.exportProgress = 0.30 + 0.70 * prog
                    self.exportStatus = "Encoding 1080p MP4 (\\(Int(prog * 100))%)…"
                }
            }""",
     """            let ok = await SlideshowVideoExporter.exportMovie(images: images, slideDuration: durationPerSlide, kenBurns: useKB, audioURL: audioURL, outputURL: outURL, onWarning: { msg in
                Task { @MainActor in self.exportStatus = msg }
            }) { prog in
                Task { @MainActor in
                    self.exportProgress = 0.30 + 0.70 * prog
                    self.exportStatus = "Encoding 1080p MP4 (\\(Int(prog * 100))%)…"
                }
            }""",
     None),

    ("R4-07", "PhotoCommanderMain.swift",
     """            cv.reloadData()
            cv.layoutSubtreeIfNeeded()
            // NSCollectionView can defer reconfiguring visible cells; force them onto the new
            // assets immediately so no image from the previous album lingers in the strip.
            for ip in cv.indexPathsForVisibleItems() {
                if let item = cv.item(at: ip) as? FilmstripCellItem {
                    if ip.item < safeAssets.count {
                        let a = safeAssets[ip.item]
                        item.configure(asset: a, store: store, isSelected: a.localIdentifier == selectedID)
                    } else {
                        item.clearImage()
                    }
                }
            }
            cv.collectionViewLayout?.invalidateLayout()""",
     """            cv.reloadData()
            cv.collectionViewLayout?.invalidateLayout()""",
     None),

    ("R4-08", "PhotoCommanderExternalEditor.swift",
     """    private func watchExternalEditSession(folderURL: URL, originalFileURL: URL, targetAsset: PHAsset, appName: String, initialModDate: Date) {
        Task.detached(priority: .userInitiated) {
            let validExts = Set(["tif", "tiff", "jpg", "jpeg", "png", "heic", "psd"])
            var lastCommittedMod = initialModDate
            for _ in 0..<2400 {
                try? await Task.sleep(nanoseconds: 500_000_000)""",
     """    private static let watchTaskLock = NSLock()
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
                if Task.isCancelled { break }""",
     None),

    ("R4-09", "PhotoCommanderPanorama.swift",
     """        if !others.isEmpty && isCancelled?() != true {
            DispatchQueue.concurrentPerform(iterations: others.count) { i in
                decodeOne(others[i], isAnchor: false)
            }
        }""",
     """        if !others.isEmpty && isCancelled?() != true {
            let decodeLimit = DispatchSemaphore(value: max(2, min(4, ProcessInfo.processInfo.activeProcessorCount / 2)))
            DispatchQueue.concurrentPerform(iterations: others.count) { i in
                decodeLimit.wait(); defer { decodeLimit.signal() }
                if isCancelled?() == true { return }
                decodeOne(others[i], isAnchor: false)
            }
        }""",
     None),
    ("R4-10", "PhotoCommanderFocusStack.swift",
     """        DispatchQueue.concurrentPerform(iterations: assets.count) { idx in
            let asset = assets[idx]
            autoreleasepool {""",
     """        let decodeLimit = DispatchSemaphore(value: max(2, min(4, ProcessInfo.processInfo.activeProcessorCount / 2)))
        DispatchQueue.concurrentPerform(iterations: assets.count) { idx in
            decodeLimit.wait(); defer { decodeLimit.signal() }
            let asset = assets[idx]
            autoreleasepool {""",
     None),
]

by_file = {}
for item in PATCHES:
    by_file.setdefault(item[1], []).append(item)

applied = skipped = missed = ambig = 0
modified_files = 0

for fname, items in by_file.items():
    paths = active_paths(fname)
    if not paths:
        print(f"  [MISS-FILE] {fname}")
        missed += len(items); continue
    if len(paths) > 1:
        print(f"  [AMBIG-FILE] {fname}: {[str(p.relative_to(root)) for p in paths]}")
        ambig += len(items); continue
    p = paths[0]
    orig = p.read_text(encoding="utf-8", errors="replace")
    cur = orig
    tags = []
    need_imports = []
    for pid, _, target, repl, imp in items:
        if repl and target in repl and repl in cur:
            skipped += 1
            continue
        t_cnt = cur.count(target)
        if t_cnt == 1:
            cur = cur.replace(target, repl, 1)
            tags.append(pid)
            applied += 1
            if imp and imp not in need_imports:
                need_imports.append(imp)
        elif t_cnt > 1:
            print(f"  [AMBIG] {pid} in {fname} ({t_cnt} matches)")
            ambig += 1
        else:
            if repl and repl in cur:
                skipped += 1
            elif pid in {"R4-01b"} and "hasher.combine(r.isRejected);" not in cur:
                skipped += 1
            else:
                print(f"  [MISS] {pid} in {fname}")
                missed += 1
    for imp in need_imports:
        cur, added = ensure_import(cur, imp)
        if added:
            tags.append(f"+import {imp}")
    if cur != orig:
        modified_files += 1
        print(f"  [{'APPLIED' if mode=='apply' else 'DRY-RUN'}] {p.relative_to(root)}: {', '.join(tags)}")
        if mode == "apply":
            dst = bak / p.relative_to(root)
            dst.parent.mkdir(parents=True, exist_ok=True)
            if not dst.exists():
                shutil.copy2(p, dst)
            p.write_text(cur, encoding="utf-8")

print(f"\nSummary: files={modified_files} applied={applied} already={skipped} miss={missed} ambig={ambig}")
PYEOF

if [[ "$MODE" == "apply" ]]; then
  echo "Backup: $BAK"
  echo "Rollback: bash pc_fix5.sh --rollback \"$BAK\" \"$DIR\""
fi
