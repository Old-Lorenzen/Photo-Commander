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
TS="$(date +%Y%m%d_%H%M%S)"; BAK="$DIR/.pc_bak4_$TS"
[[ "$MODE" == "apply" ]] && mkdir -p "$BAK"
echo "Photo Commander Patch R3 (Speed + Safety) | mode=$MODE | dir=$DIR"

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
    rel_parts = pathlib.Path(dp).relative_to(root).parts
    if len(rel_parts) > 5:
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
    ("R3-01a", "PhotoCommanderViews.swift",
     """    static let shared: NSCache<NSString, NSImage> = {
        let c = NSCache<NSString, NSImage>()
        c.countLimit = 1500
        c.totalCostLimit = 350 * 1024 * 1024
        return c
    }()
}""",
     """    static let shared: NSCache<NSString, NSImage> = {
        let c = NSCache<NSString, NSImage>()
        c.countLimit = 1500
        c.totalCostLimit = 350 * 1024 * 1024
        return c
    }()
    static let imageManager = PHCachingImageManager()
    static func thumbRequestOptions() -> PHImageRequestOptions {
        let o = PHImageRequestOptions()
        o.deliveryMode = .opportunistic
        o.resizeMode = .exact
        o.isNetworkAccessAllowed = true
        return o
    }
}""",
     None),
    ("R3-01b", "PhotoCommanderNativeGrid.swift",
     "        private let prefetcher = PHCachingImageManager()",
     "        private let prefetcher = GridThumbCache.imageManager",
     None),
    ("R3-01c", "PhotoCommanderNativeGrid.swift",
     "            let opts = PHImageRequestOptions(); opts.deliveryMode = .highQualityFormat; opts.resizeMode = .fast; opts.isNetworkAccessAllowed = true",
     "            let opts = GridThumbCache.thumbRequestOptions()",
     None),
    ("R3-01d", "PhotoCommanderNativeGrid.swift",
     "            let px = GridThumbCache.requestPixels; if !stop.isEmpty { prefetcher.stopCachingImages(for: stop, targetSize: CGSize(width: px, height: px), contentMode: .aspectFit, options: nil) }",
     "            let px = GridThumbCache.requestPixels; if !stop.isEmpty { prefetcher.stopCachingImages(for: stop, targetSize: CGSize(width: px, height: px), contentMode: .aspectFit, options: GridThumbCache.thumbRequestOptions()) }",
     None),
    ("R3-01e", "PhotoGridCellItem.swift",
     "            if requestID != PHInvalidImageRequestID { PHImageManager.default().cancelImageRequest(requestID); requestID = PHInvalidImageRequestID }",
     "            if requestID != PHInvalidImageRequestID { GridThumbCache.imageManager.cancelImageRequest(requestID); requestID = PHInvalidImageRequestID }",
     None),
    ("R3-01f", "PhotoGridCellItem.swift",
     """                let opts = PHImageRequestOptions(); opts.deliveryMode = .opportunistic; opts.resizeMode = .fast; opts.isNetworkAccessAllowed = true
                let px = GridThumbCache.requestPixels
                self.requestID = PHImageManager.default().requestImage(for: asset, targetSize: CGSize(width: px, height: px), contentMode: .aspectFit, options: opts)""",
     """                let opts = GridThumbCache.thumbRequestOptions()
                let px = GridThumbCache.requestPixels
                self.requestID = GridThumbCache.imageManager.requestImage(for: asset, targetSize: CGSize(width: px, height: px), contentMode: .aspectFit, options: opts)""",
     None),
    ("R3-01g1", "PhotoCommanderViews.swift",
     """            if reqID != PHInvalidImageRequestID {
                PHImageManager.default().cancelImageRequest(reqID)
                reqID = PHInvalidImageRequestID
            }
            self.img = nil""",
     """            if reqID != PHInvalidImageRequestID {
                GridThumbCache.imageManager.cancelImageRequest(reqID)
                reqID = PHInvalidImageRequestID
            }
            self.img = nil""",
     None),
    ("R3-01g2", "PhotoCommanderViews.swift",
     """.onDisappear {
            if reqID != PHInvalidImageRequestID {
                PHImageManager.default().cancelImageRequest(reqID)
                reqID = PHInvalidImageRequestID
            }""",
     """.onDisappear {
            if reqID != PHInvalidImageRequestID {
                GridThumbCache.imageManager.cancelImageRequest(reqID)
                reqID = PHInvalidImageRequestID
            }""",
     None),
    ("R3-01h", "PhotoCommanderViews.swift",
     """                    let opts = PHImageRequestOptions()
                    opts.deliveryMode = .opportunistic
                    // .fast skips interpolation, which is what made the grid look blurry at any
                    // size above the old 220 px request. .exact scales properly.
                    opts.resizeMode = .exact
                    opts.isNetworkAccessAllowed = true
                    // Ask for a retina-sharp thumbnail for the largest grid cell (260 pt).
                    let px: CGFloat = GridThumbCache.requestPixels
                    reqID = PHImageManager.default().requestImage(for: asset, targetSize: CGSize(width: px, height: px), contentMode: .aspectFit, options: opts)""",
     """                    let opts = GridThumbCache.thumbRequestOptions()
                    // Ask for a retina-sharp thumbnail for the largest grid cell (260 pt).
                    let px: CGFloat = GridThumbCache.requestPixels
                    reqID = GridThumbCache.imageManager.requestImage(for: asset, targetSize: CGSize(width: px, height: px), contentMode: .aspectFit, options: opts)""",
     None),

    ("R3-02a", "PhotoCommanderWelcomeView.swift",
     "    @State private var hoveredCard: String? = nil\n    var onOpenLatestRAW: () -> Void",
     "    @State private var hoveredCard: String? = nil\n    @State private var totalLibraryAssets: Int = 0\n    var onOpenLatestRAW: () -> Void",
     None),
    ("R3-02b", "PhotoCommanderWelcomeView.swift",
     "    private var totalLibraryAssets: Int {\n        PHAsset.fetchAssets(with: nil).count\n    }\n\n    private var totalAlbumNodes: Int {",
     "    private var totalAlbumNodes: Int {",
     None),
    ("R3-02c", "PhotoCommanderWelcomeView.swift",
     'Text("Lorenzen Photo Library • \\(totalLibraryAssets.formatted()) Master Photos • \\(totalAlbumNodes) Folders/Albums")',
     'Text("Lorenzen Photo Library • \\(totalLibraryAssets > 0 ? totalLibraryAssets.formatted() : "…") Master Photos • \\(totalAlbumNodes) Folders/Albums")',
     None),
    ("R3-02d", "PhotoCommanderWelcomeView.swift",
     """            withAnimation(.easeInOut(duration: 2.2).repeatForever(autoreverses: true)) {
                glowPulse = true
            }
        }""",
     """            withAnimation(.easeInOut(duration: 2.2).repeatForever(autoreverses: true)) {
                glowPulse = true
            }
            if totalLibraryAssets == 0 {
                DispatchQueue.global(qos: .utility).async {
                    let count = PHAsset.fetchAssets(with: nil).count
                    DispatchQueue.main.async { totalLibraryAssets = count }
                }
            }
        }""",
     None),

    ("R3-03", "PhotoCommanderMain.swift",
     "    private static var cachedEditors: [(String, URL)] { LibraryStore.shared?.installedExternalEditors() ?? [] }",
     """    private static var _cachedEditors: [(String, URL)]? = nil
    private static var _cachedEditorsAt: CFTimeInterval = 0
    private static var cachedEditors: [(String, URL)] {
        let now = CACurrentMediaTime()
        if let list = _cachedEditors, (now - _cachedEditorsAt) < 30 { return list }
        guard let shared = LibraryStore.shared else { return _cachedEditors ?? [] }
        let list = shared.installedExternalEditors()
        _cachedEditors = list; _cachedEditorsAt = now
        return list
    }""",
     None),

    ("R3-04", "PhotoCommanderEngine.swift",
     """enum SharedMetalContext {
    static let device: MTLDevice? = MTLCreateSystemDefaultDevice()
    static let queue: MTLCommandQueue? = device?.makeCommandQueue()
}""",
     """enum SharedMetalContext {
    static let device: MTLDevice? = MTLCreateSystemDefaultDevice()
    static let queue: MTLCommandQueue? = device?.makeCommandQueue()
    static let sharedCIContext: CIContext = {
        let opts: [CIContextOption: Any] = [.useSoftwareRenderer: false, .cacheIntermediates: false]
        if let queue { return CIContext(mtlCommandQueue: queue, options: opts) }
        return device.map { CIContext(mtlDevice: $0, options: opts) } ?? CIContext(options: opts)
    }()
}""",
     "ImageIO"),
    ("R3-05", "PhotoCommanderEngine.swift",
     "        let ctx: CIContext = SharedMetalContext.device.map { CIContext(mtlDevice: $0) } ?? CIContext()",
     "        let ctx = SharedMetalContext.sharedCIContext",
     None),
    ("R3-06", "PhotoCommanderEngine.swift",
     """            guard let img, let tiff = img.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
                  let jpg = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.95]) else { return }
            let out = FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask).first!.appendingPathComponent("PhotoComandor_Wallpaper_\\(Int(Date().timeIntervalSince1970)).jpg")
            try? jpg.write(to: out)""",
     """            guard let img, let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil),
                  let picDir = FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask).first else { return }
            let out = picDir.appendingPathComponent("PhotoComandor_Wallpaper_\\(Int(Date().timeIntervalSince1970)).jpg")
            guard let dst = CGImageDestinationCreateWithURL(out as CFURL, "public.jpeg" as CFString, 1, nil) else { return }
            CGImageDestinationAddImage(dst, cg, [kCGImageDestinationLossyCompressionQuality: 0.95] as CFDictionary)
            guard CGImageDestinationFinalize(dst) else { return }""",
     "ImageIO"),
    ("R3-07", "PhotoCommanderEngine.swift",
     """            guard let img, let tiff = img.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
                  let jpg = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.96]) else { return }
            let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("dup_\\(UUID().uuidString).jpg")
            try? jpg.write(to: tmp)""",
     """            guard let img, let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return }
            let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("dup_\\(UUID().uuidString).jpg")
            guard let dst = CGImageDestinationCreateWithURL(tmp as CFURL, "public.jpeg" as CFString, 1, nil) else { return }
            CGImageDestinationAddImage(dst, cg, [kCGImageDestinationLossyCompressionQuality: 0.96] as CFDictionary)
            guard CGImageDestinationFinalize(dst) else { return }""",
     "ImageIO"),
    ("R3-08", "PhotoCommanderEngine.swift",
     """                if let tiff = rotated.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
                   let jpg = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.85]) {
                    try? jpg.write(to: dURL, options: .atomic)
                }""",
     """                if let cg = rotated.cgImage(forProposedRect: nil, context: nil, hints: nil),
                   let buf = CFDataCreateMutable(nil, 0),
                   let dst = CGImageDestinationCreateWithData(buf, "public.jpeg" as CFString, 1, nil) {
                    CGImageDestinationAddImage(dst, cg, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
                    if CGImageDestinationFinalize(dst) { try? (buf as Data).write(to: dURL, options: .atomic) }
                }""",
     "ImageIO"),
    ("R3-09", "PhotoCommanderEngine.swift",
     """                if let data = img.tiffRepresentation, let rep = NSBitmapImageRep(data: data),
                   let jpg = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.85]) {
                    let dURL = GridThumbCache.diskURL(assetID)
                    DispatchQueue.global(qos: .utility).async { try? jpg.write(to: dURL, options: .atomic) }
                }""",
     """                let dURL = GridThumbCache.diskURL(assetID)
                DispatchQueue.global(qos: .utility).async {
                    if let buf = CFDataCreateMutable(nil, 0),
                       let dst = CGImageDestinationCreateWithData(buf, "public.jpeg" as CFString, 1, nil) {
                        CGImageDestinationAddImage(dst, cg, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
                        if CGImageDestinationFinalize(dst) { try? (buf as Data).write(to: dURL, options: .atomic) }
                    }
                }""",
     "ImageIO"),
    ("R3-10", "PhotoCommanderEngine.swift",
     """        guard panel.runModal() == .OK, let url = panel.url,
              let tiff = out.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff),
              let jpg = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.94]) else { return }
        try? jpg.write(to: url)""",
     """        guard panel.runModal() == .OK, let url = panel.url,
              let cg = out.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let dst = CGImageDestinationCreateWithURL(url as CFURL, "public.jpeg" as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(dst, cg, [kCGImageDestinationLossyCompressionQuality: 0.94] as CFDictionary)
        guard CGImageDestinationFinalize(dst) else { return }""",
     "ImageIO"),

    ("R3-11", "PhotoCommanderViews.swift",
     """                                if let tiff = im.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
                                   let jpg = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.82]) {
                                    try? jpg.write(to: dURL, options: .atomic)
                                }""",
     """                                if let cg = im.cgImage(forProposedRect: nil, context: nil, hints: nil),
                                   let buf = CFDataCreateMutable(nil, 0),
                                   let dst = CGImageDestinationCreateWithData(buf, "public.jpeg" as CFString, 1, nil) {
                                    CGImageDestinationAddImage(dst, cg, [kCGImageDestinationLossyCompressionQuality: 0.82] as CFDictionary)
                                    if CGImageDestinationFinalize(dst) { try? (buf as Data).write(to: dURL, options: .atomic) }
                                }""",
     "ImageIO"),

    ("R3-12", "PhotoCommanderRestoreAI.swift",
     """                guard let img = sourceImage,
                      let tiff = img.tiffRepresentation,
                      let rep = NSBitmapImageRep(data: tiff),
                      let pngData = rep.representation(using: .png, properties: [:]) else {
                    lastErr = "Could not decode image data"
                    continue
                }

                let inURL = cacheDir.appendingPathComponent("\\(safeID)_in.png")
                let outURL = cacheDir.appendingPathComponent("\\(safeID)_restored.png")
                try? pngData.write(to: inURL)""",
     """                let inURL = cacheDir.appendingPathComponent("\\(safeID)_in.png")
                let outURL = cacheDir.appendingPathComponent("\\(safeID)_restored.png")
                guard let img = sourceImage,
                      let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil),
                      let dst = CGImageDestinationCreateWithURL(inURL as CFURL, "public.png" as CFString, 1, nil) else {
                    lastErr = "Could not decode image data"
                    continue
                }
                CGImageDestinationAddImage(dst, cg, nil)
                guard CGImageDestinationFinalize(dst) else {
                    lastErr = "Could not encode image data"
                    continue
                }""",
     "ImageIO"),

    ("R3-13a", "PhotoCommanderProOpticsAndHDR.swift",
     """                    if let data, let ns = NSImage(data: data), let tiff = ns.tiffRepresentation {
                        let u = tmpDir.appendingPathComponent("hdr_\\(idx)_\\(UUID().uuidString).tif")
                        try? tiff.write(to: u)
                        lock.lock(); urls.append(u); lock.unlock()
                    }""",
     """                    if let data, let ns = NSImage(data: data),
                       let cg = ns.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                        let u = tmpDir.appendingPathComponent("hdr_\\(idx)_\\(UUID().uuidString).tif")
                        if let dst = CGImageDestinationCreateWithURL(u as CFURL, "public.tiff" as CFString, 1, nil) {
                            CGImageDestinationAddImage(dst, cg, nil)
                            if CGImageDestinationFinalize(dst) { lock.lock(); urls.append(u); lock.unlock() }
                        }
                    }""",
     "ImageIO"),
    ("R3-13b", "PhotoCommanderProOpticsAndHDR.swift",
     """        guard let img = mergedImage, let tiff = img.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff), let jpg = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.95]) else { return }
        let outURL = FileManager.default.temporaryDirectory.appendingPathComponent("HDR_Merge_\\(Int(Date().timeIntervalSince1970)).jpg")
        try? jpg.write(to: outURL)""",
     """        guard let img = mergedImage, let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return }
        let outURL = FileManager.default.temporaryDirectory.appendingPathComponent("HDR_Merge_\\(Int(Date().timeIntervalSince1970)).jpg")
        guard let dst = CGImageDestinationCreateWithURL(outURL as CFURL, "public.jpeg" as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(dst, cg, [kCGImageDestinationLossyCompressionQuality: 0.95] as CFDictionary)
        guard CGImageDestinationFinalize(dst) else { return }""",
     "ImageIO"),

    ("R3-14", "PhotoCommanderPanorama.swift",
     "        let ctx = CIContext(options: [.useSoftwareRenderer: false, .workingColorSpace: workingCS])",
     "        let ctx = LibraryStore.sharedPanoContext",
     None),
    ("R3-15", "PhotoCommanderFocusStack.swift",
     "        let sharedCtx = CIContext(options: [.useSoftwareRenderer: false, .cacheIntermediates: false])",
     "        let sharedCtx = SharedMetalContext.sharedCIContext",
     None),
    ("R3-16", "PhotoCommanderLibraryDoctor.swift",
     "            let ctx = SharedMetalContext.device.map { CIContext(mtlDevice: $0) } ?? CIContext()",
     "            let ctx = SharedMetalContext.sharedCIContext",
     None),
    ("R3-17", "SkyReplacementEngine.swift",
     "    private let ciCtx = CIContext(options: [.useSoftwareRenderer: false])",
     "    private let ciCtx = SharedMetalContext.sharedCIContext",
     None),

    ("R3-18", "PhotoCommanderTetheredCapture.swift",
     'let ext = (file.name as NSString?)?.pathExtension.isEmpty == false ? (file.name! as NSString).pathExtension : "JPG"',
     'let rawExt = (file.name as NSString?)?.pathExtension ?? ""; let ext = rawExt.isEmpty ? "JPG" : rawExt',
     None),
    ("R3-19", "PhotoCommanderTetheredCapture.swift",
     """        let targetAlbumID = attachedStore?.selectedAlbumID
        let targetAlbum: PHAssetCollection? = (targetAlbumID != nil && targetAlbumID != "ALL_PHOTOS" && !(targetAlbumID!.hasPrefix("SMART_")))
            ? PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [targetAlbumID!], options: nil).firstObject : nil""",
     """        let targetAlbumID = attachedStore?.selectedAlbumID
        let targetAlbum: PHAssetCollection? = targetAlbumID.flatMap { aid in
            (aid != "ALL_PHOTOS" && !aid.hasPrefix("SMART_"))
                ? PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [aid], options: nil).firstObject : nil
        }""",
     None),

    ("R3-20", "PhotoCommanderSlideshow.swift",
     'Text(track == .customFile && audio.customAudioURL != nil ? "Custom: \\(audio.customAudioURL!.lastPathComponent)" : track.rawValue)',
     'Text(track == .customFile ? (audio.customAudioURL.map { "Custom: \\($0.lastPathComponent)" } ?? track.rawValue) : track.rawValue)',
     None),
    ("R3-21", "PhotoCommanderSlideshow.swift",
     "let fileDur = (audioFile != nil && audioFile!.processingFormat.sampleRate > 0) ? (Double(audioFile!.length) / audioFile!.processingFormat.sampleRate) : 24.0",
     "let fileDur = audioFile.flatMap { $0.processingFormat.sampleRate > 0 ? Double($0.length) / $0.processingFormat.sampleRate : nil } ?? 24.0",
     None),
    ("R3-22", "PhotoCommanderSlideshow.swift",
     "(mapped.last == nil || near > mapped.last! + 0.5)",
     "(mapped.last.map { near > $0 + 0.5 } ?? true)",
     None),
    ("R3-23a", "PhotoCommanderSlideshow.swift",
     "let durationPerSlide = (beatSyncEnabled && beatTimestamps.count >= 2) ? max(1.5, min(8.0, (beatTimestamps.last! - beatTimestamps.first!) / Double(beatTimestamps.count - 1))) : slideDuration\n        let useKB = kenBurnsEnabled\n        let audioURL = audio.currentAudioURL()\n\n        exportTask?.cancel()",
     "let durationPerSlide = (beatSyncEnabled && beatTimestamps.count >= 2) ? { guard let lo = beatTimestamps.first, let hi = beatTimestamps.last else { return slideDuration }; return max(1.5, min(8.0, (hi - lo) / Double(beatTimestamps.count - 1))) }() : slideDuration\n        let useKB = kenBurnsEnabled\n        let audioURL = audio.currentAudioURL()\n\n        exportTask?.cancel()",
     None),
    ("R3-23b", "PhotoCommanderSlideshow.swift",
     "let durationPerSlide = (beatSyncEnabled && beatTimestamps.count >= 2) ? max(1.5, min(8.0, (beatTimestamps.last! - beatTimestamps.first!) / Double(beatTimestamps.count - 1))) : slideDuration\n        let useKB = kenBurnsEnabled\n        let audioURL = audio.currentAudioURL()\n        exportTask?.cancel()",
     "let durationPerSlide = (beatSyncEnabled && beatTimestamps.count >= 2) ? { guard let lo = beatTimestamps.first, let hi = beatTimestamps.last else { return slideDuration }; return max(1.5, min(8.0, (hi - lo) / Double(beatTimestamps.count - 1))) }() : slideDuration\n        let useKB = kenBurnsEnabled\n        let audioURL = audio.currentAudioURL()\n        exportTask?.cancel()",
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
        missed += len(items)
        continue
    if len(paths) > 1:
        print(f"  [AMBIG-FILE] {fname}: {[str(p.relative_to(root)) for p in paths]}")
        ambig += len(items)
        continue
    p = paths[0]
    orig = p.read_text(encoding="utf-8", errors="replace")
    cur = orig
    tags = []
    need_imports = []
    for pid, _, target, repl, imp in items:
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
            if pid == "R3-02b" and "@State private var totalLibraryAssets: Int = 0" in cur and "private var totalLibraryAssets: Int {" not in cur:
                skipped += 1
            elif repl and repl in cur:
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

all_active = [p for lst in files.values() for p in lst]
checks = [
    ("tiffRepresentation (active)", "tiffRepresentation", lambda l: "guard let img, let data = img.tiffRepresentation" in l),
    ("per-call CIContext allocs", "CIContext(", lambda l: any(k in l for k in ["sharedCIContext", "sharedPanoContext", "fallbackCtx", "overlayContext", "mtlCommandQueue: queue", "return CIContext(options: opts)", "CIContext(mtlDevice: $0, options: opts)"])),
    ("file.name!", "file.name!", None),
    ("targetAlbumID!", "targetAlbumID!", None),
    ("customAudioURL!", "customAudioURL!", None),
    ("audioFile!", "audioFile!", None),
    ("mapped.last!", "mapped.last!", None),
    ("beatTimestamps.last!", "beatTimestamps.last!", None),
    ("NativeGrid/Cell .fast", "resizeMode = .fast", None),
]
print("\n=== Active-source verification (backup dirs skipped) ===")
for label, needle, ignore in checks:
    hits = 0
    for p in all_active:
        if label == "NativeGrid/Cell .fast" and p.name not in {"PhotoCommanderNativeGrid.swift", "PhotoGridCellItem.swift"}:
            continue
        for ln in p.read_text(encoding="utf-8", errors="replace").splitlines():
            if needle in ln and (ignore is None or not ignore(ln)):
                hits += 1
    print(f"  {label:30s}: {hits} remaining")
PYEOF

if [[ "$MODE" == "apply" ]]; then
  echo "Backup: $BAK"
  echo "Rollback: bash pc_fix4.sh --rollback \"$BAK\" \"$DIR\""
fi
