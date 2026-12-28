#!/usr/bin/env bash
set -euo pipefail
MODE="dry-run"; DIR="."
while [[ $# -gt 0 ]]; do
  case "$1" in
    --apply) MODE="apply"; shift ;;
    --dry-run) MODE="dry-run"; shift ;;
    --rollback) MODE="rollback"; BAK="${2:-}"; shift 2 ;;
    *) DIR="$1"; shift ;;
  esac
done
[[ "$MODE" == "rollback" ]] && { [[ -d "${BAK:-}" ]] || { echo "Bad backup dir"; exit 1; }; cp -Rv "$BAK/"* "$DIR/"; exit 0; }
[[ -d "$DIR" ]] || { echo "Dir not found: $DIR"; exit 1; }
command -v python3 >/dev/null || { echo "python3 required"; exit 1; }
TS="$(date +%Y%m%d_%H%M%S)"; BAK="$DIR/.pc_bak_$TS"; RPT="$DIR/PC_AUDIT_$TS.md"
[[ "$MODE" == "apply" ]] && mkdir -p "$BAK"
echo "Photo Commander Patch | mode=$MODE | dir=$DIR"

python3 - "$DIR" "$MODE" "$BAK" <<'PYEOF'
import os, pathlib, re, shutil, sys
root, mode, bak = pathlib.Path(sys.argv[1]).resolve(), sys.argv[2], pathlib.Path(sys.argv[3])
SKIP = {".git", "DerivedData", "build", "node_modules", ".pc_bak"}
swift_files = []
for dp, dns, fns in os.walk(root):
    dns[:] = [d for d in dns if d not in SKIP and not d.startswith(".pc_bak") and not d.endswith(".photoslibrary") and not d.startswith(".")]
    if len(pathlib.Path(dp).relative_to(root).parts) > 5:
        dns[:] = []; continue
    for fn in fns:
        if fn.endswith(".swift"):
            swift_files.append(pathlib.Path(dp) / fn)
print(f"Found {len(swift_files)} Swift file(s) (bounded depth=5).")

def save(p, old, new, tags):
    if new == old: return
    print(f"  [{'APPLIED' if mode=='apply' else 'DRY-RUN'}] {p.name}: {', '.join(tags)}")
    if mode == "apply":
        dst = bak / p.relative_to(root)
        dst.parent.mkdir(parents=True, exist_ok=True)
        if not dst.exists(): shutil.copy2(p, dst)
        p.write_text(new, encoding="utf-8")

sub_re = re.compile(r"PHAssetCollectionSubtype\(rawValue:\s*([^)]+)\)\!")
fh_re = re.compile(r"h\.write\(([^)]+)\.data\(using:\s*\.utf8\)!\)")
fh2_re = re.compile(r"fh\.write\(line\.data\(using:\s*\.utf8\)!\)")

GLOBAL_REPS = [
    ("PC-004 CGColorSpace", "CGColorSpace(name: CGColorSpace.sRGB)!", "(CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB())"),
    ("PC-006 favorite unwrap", "(store.selectedAsset != nil && store.isAssetFavorite(store.selectedAsset!))", "(store.selectedAsset.map { store.isAssetFavorite($0) } ?? false)"),
    ("PC-006 map min/max", "let minLat = lats.min()!, maxLat = lats.max()!, minLon = lons.min()!, maxLon = lons.max()!", "guard let minLat = lats.min(), let maxLat = lats.max(), let minLon = lons.min(), let maxLon = lons.max() else { return }"),
    ("PC-006 filmstrip cast", "let item = collectionView.makeItem(withIdentifier: FilmstripCellItem.reuseID, for: indexPath) as! FilmstripCellItem", "guard let item = collectionView.makeItem(withIdentifier: FilmstripCellItem.reuseID, for: indexPath) as? FilmstripCellItem else { return NSCollectionViewItem() }"),
    ("PC-006 grid cast", "let item = collectionView.makeItem(withIdentifier: PhotoGridCellItem.reuseID, for: indexPath) as! PhotoGridCellItem", "guard let item = collectionView.makeItem(withIdentifier: PhotoGridCellItem.reuseID, for: indexPath) as? PhotoGridCellItem else { return NSCollectionViewItem() }"),
    ("PC-010 vsync", "layer.displaySyncEnabled = false", "layer.displaySyncEnabled = true"),
    ("PC-010 drawable timeout", "layer.allowsNextDrawableTimeout = false", "layer.allowsNextDrawableTimeout = true"),
    ("PC-013 RenderBridge key", "edit.toJSON())", "edit.toJSONData().hashValue)"),
    ("PC-020 SmartSearch append", 'finalCorpus[u] = (finalCorpus[u] ?? "") + " " + low', 'if finalCorpus[u] == nil { finalCorpus[u] = low } else { finalCorpus[u]?.append(" "); finalCorpus[u]?.append(low) }'),
    ("PC-021 SQLite WAL", "?mode=ro&immutable=1", "?mode=ro"),
    ("PC-023 year 2026", '"This Year (2026)"', '"This Year"'),
    ("PC-023 year 2025", '"Last Year (2025)"', '"Last Year"'),
]

for p in swift_files:
    old = p.read_text(encoding="utf-8", errors="ignore")
    s, tags = old, []
    for tag, a, b in GLOBAL_REPS:
        if a in s: s = s.replace(a, b); tags.append(tag)
    s2, n = sub_re.subn(r"(PHAssetCollectionSubtype(rawValue: \1) ?? .any)", s)
    if n: s = s2; tags.append(f"PC-005 subtype x{n}")
    s2, n = fh_re.subn(r"if let _d = \1.data(using: .utf8) { try? h.write(contentsOf: _d) }", s)
    if n: s = s2; tags.append(f"PC-007 fh x{n}")
    s2, n = fh2_re.subn(r"if let _d = line.data(using: .utf8) { try? fh.write(contentsOf: _d) }", s)
    if n: s = s2; tags.append(f"PC-007 fh2 x{n}")

    if "PhotoCommanderEngine" in p.name:
        ms = "let stillSelected = DispatchQueue.main.sync { self.selectedAsset?.localIdentifier == assetID }"
        if ms in s:
            s = s.replace(ms, "let stillSelected = assetID.isEmpty || (self.selectedAssetIDSnapshot == assetID)", 1)
            s = s.replace("@Published var selectedAsset: PHAsset?", '@Published var selectedAsset: PHAsset? { didSet { selectedAssetIDSnapshot = selectedAsset?.localIdentifier ?? "" } }', 1)
            hlp = '    private let selectedIDLock = NSLock()\n    private var _selectedAssetIDSnapshot = ""\n    var selectedAssetIDSnapshot: String { get { selectedIDLock.lock(); defer { selectedIDLock.unlock() }; return _selectedAssetIDSnapshot } set { selectedIDLock.lock(); _selectedAssetIDSnapshot = newValue; selectedIDLock.unlock() } }\n    '
            if "selectedAssetIDSnapshot" in s and "private let selectedIDLock" not in s:
                s = s.replace("private var sidecarSaveTask:", hlp + "private var sidecarSaveTask:", 1)
            tags.append("PC-001 main.sync deadlock")
        if "stdin.write(cmdData)" in s:
            s = s.replace("stdin.write(cmdData)", "do { try stdin.write(contentsOf: cmdData) } catch { lamaProcess = nil; lamaStdin = nil; lamaStdout = nil; return }", 1)
            tags.append("PC-002 lama stdin")
        for d, k in [("cleanUpCache", "lastCleanUpKey"), ("spotHealCache", "lastSpotHealKey")]:
            a = f"didSet {{ if {d}.count > 4 {{ {d}.removeValue(forKey: {d}.keys.first(where: {{ $0 != {k} }}) ?? {d}.keys.first!) }} }}"
            b = f"didSet {{ if {d}.count > 4, let v = {d}.keys.first(where: {{ $0 != {k} }}) ?? {d}.keys.first {{ {d}.removeValue(forKey: v) }} }}"
            if a in s: s = s.replace(a, b); tags.append(f"PC-003 {d}")

    if "PhotoCommanderAIDenoise" in p.name and "stdin.write(cmdData)" in s:
        s = s.replace("stdin.write(cmdData)", "do { try stdin.write(contentsOf: cmdData) } catch { process = nil; stdinPipe = nil; stdoutPipe = nil; return false }", 1)
        tags.append("PC-002 denoise stdin")
    if "PhotoCommanderLayersPanel" in p.name:
        a = 'ApplePhotosGraySlider(title: "Feather", value: layerBinding(\\.mask.refine, default: 0.0), range: 0...1, defaultValue: 0, onInteractive: { store.renderPreview(isInteractive: true) }) { store.renderPreview(); refreshMaskIfShown() }'
        if a in s: s = s.replace(a, '// FIXME(PC-016): removed duplicate binding to \\.mask.refine'); tags.append("PC-016 Feather dup")
    if "ColorEditorActions" in p.name and "isInverted: true" in s:
        s = s.replace("isInverted: true", "isInverted: false"); tags.append("PC-017 isInverted")
    if "PhotoCommanderMain" in p.name:
        a = "private static let cachedEditors: [(String, URL)] = LibraryStore.shared?.installedExternalEditors() ?? []"
        b = "private static var cachedEditors: [(String, URL)] { LibraryStore.shared?.installedExternalEditors() ?? [] }"
        if a in s: s = s.replace(a, b, 1); tags.append("PC-018 cachedEditors")
    save(p, old, s, tags)

eng = next((p for p in swift_files if "PhotoCommanderEngine" in p.name), None)
if eng and mode == "apply":
    for name, body in [
        ("SharedCIContext.swift", 'import CoreImage\nimport Metal\nenum SharedCIContext {\n    static let device = MTLCreateSystemDefaultDevice()\n    static let queue = device?.makeCommandQueue()\n    static let shared: CIContext = {\n        let cs = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()\n        let o: [CIContextOption: Any] = [.workingColorSpace: cs, .cacheIntermediates: false, .useSoftwareRenderer: false]\n        return queue.map { CIContext(mtlCommandQueue: $0, options: o) } ?? CIContext(options: o)\n    }()\n}\n'),
        ("ImageIOFastCodec.swift", 'import AppKit\nimport ImageIO\nimport UniformTypeIdentifiers\nenum ImageIOFastCodec {\n    static func jpegData(from img: NSImage, quality: CGFloat = 0.92) -> Data? {\n        guard let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }\n        let d = NSMutableData()\n        guard let dst = CGImageDestinationCreateWithData(d, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }\n        CGImageDestinationAddImage(dst, cg, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)\n        return CGImageDestinationFinalize(dst) ? (d as Data) : nil\n    }\n}\n'),
    ]:
        out = eng.parent / name
        if not out.exists(): out.write_text(body, encoding="utf-8"); print("  [CREATED]", out.name)
PYEOF

CHECKS=(
  'DispatchQueue\.main\.sync|main.sync deadlocks'
  'keys\.first!|keys.first! unwraps'
  'CGColorSpace\(name:[^)]*\)!|CGColorSpace unwraps'
  'PHAssetCollectionSubtype\(rawValue:[^)]*\)!|Subtype unwraps'
  '\?mode=ro&immutable=1|SQLite immutable=1'
  'displaySyncEnabled = false|Metal vsync off'
  'tiffRepresentation|TIFF encodes (manual migrate)'
  'CIContext\(|CIContext allocs (manual migrate)'
  'concurrentPerform|concurrentPerform (manual review)'
  'Photo Comandor|Misspelled folder'
)
{
  printf '# Photo Commander Audit Report (%s)\n\n| Check | Matches |\n| --- | ---: |\n' "$TS"
  for item in "${CHECKS[@]}"; do
    pat="${item%%|*}"; lbl="${item##*|}"
    cnt="$({ grep -rnE "$pat" "$DIR" --include="*.swift" --exclude-dir=".*" --exclude-dir="DerivedData" --exclude-dir=".pc_bak_*" 2>/dev/null || true; } | wc -l | tr -d ' ')"
    printf '| %s | %s |\n' "$lbl" "$cnt"
  done
} > "$RPT"
echo "Report: $RPT"
if [[ "$MODE" == "apply" ]]; then echo "Backup: $BAK"; else echo "Dry-run only. Re-run with --apply to save changes."; fi
