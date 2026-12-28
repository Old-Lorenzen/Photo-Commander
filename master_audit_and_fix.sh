#!/usr/bin/env bash
set -euo pipefail

MODE="dry-run"
ONLY=""
PROJECT_DIR="."

while [[ $# -gt 0 ]]; do
  case "$1" in
    --apply)    MODE="apply"; shift ;;
    --dry-run)  MODE="dry-run"; shift ;;
    --rollback) MODE="rollback"; BACKUP_DIR="${2:-}"; shift 2 ;;
    --only=*)   ONLY="${1#*=}"; shift ;;
    --help|-h)
      echo "Usage: $0 [--dry-run|--apply|--rollback <backup_dir>] [--only=crashes|perf|logic|hygiene] [PROJECT_DIR]"
      exit 0
      ;;
    *) PROJECT_DIR="$1"; shift ;;
  esac
done

if [[ "$MODE" == "rollback" ]]; then
  if [[ -z "${BACKUP_DIR:-}" || ! -d "$BACKUP_DIR" ]]; then
    echo "ERROR: Pass a valid backup directory to --rollback"
    exit 1
  fi
  cp -Rv "$BACKUP_DIR/"* "$PROJECT_DIR/"
  echo "Rollback complete."
  exit 0
fi

[[ -d "$PROJECT_DIR" ]] || { echo "ERROR: Directory not found: $PROJECT_DIR"; exit 1; }
command -v python3 >/dev/null 2>&1 || { echo "ERROR: python3 is required."; exit 1; }

TS="$(date +%Y%m%d_%H%M%S)"
BACKUP_ROOT="$PROJECT_DIR/.pc_audit_backup_$TS"
REPORT_FILE="$PROJECT_DIR/PHOTO_COMMANDER_AUDIT_REPORT_$TS.md"

echo "============================================================"
echo "Photo Commander Audit & Fix Runner"
echo "Mode:       $MODE"
echo "Target Dir: $PROJECT_DIR"
echo "Report:     $REPORT_FILE"
[[ -n "$ONLY" ]] && echo "Filter:     $ONLY"
echo "============================================================"

if [[ "$MODE" == "apply" ]]; then
  mkdir -p "$BACKUP_ROOT"
  echo "Creating Swift/header backup at $BACKUP_ROOT ..."
  find "$PROJECT_DIR" -type f \( -name "*.swift" -o -name "*.h" \) \
    -not -path "*/.*" -not -path "*/DerivedData/*" -not -path "*/build/*" \
    -exec sh -c 'for f; do rel="${f#'"$PROJECT_DIR"'/}"; mkdir -p "'"$BACKUP_ROOT"'/$(dirname "$rel")"; cp -p "$f" "'"$BACKUP_ROOT"'/$rel"; done' _ {} +
fi

should_run() {
  [[ -z "$ONLY" || "$ONLY" == "$1" ]]
}

run_python_patch() {
  local label="$1"
  local group="$2"
  local script="$3"
  should_run "$group" || return 0
  echo ""
  echo "--> [$group] $label"
  python3 - "$PROJECT_DIR" "$MODE" <<PYEOF
$script
PYEOF
}

run_python_patch "PC-001 Remove DispatchQueue.main.sync deadlock" "crashes" '
import sys, pathlib
root, mode = pathlib.Path(sys.argv[1]), sys.argv[2]
matches = [p for p in root.rglob("PhotoCommanderEngine*.swift") if "/." not in str(p)]
if not matches:
    print("  SKIP: PhotoCommanderEngine.swift not found")
    sys.exit(0)
p = matches[0]
src = p.read_text(encoding="utf-8")
old = "let stillSelected = DispatchQueue.main.sync { self.selectedAsset?.localIdentifier == assetID }"
if old not in src:
    print("  OK: already patched")
    sys.exit(0)
helper = """    private let selectedIDLock = NSLock()
    private var _selectedAssetIDSnapshot: String = ""
    var selectedAssetIDSnapshot: String {
        get { selectedIDLock.lock(); defer { selectedIDLock.unlock() }; return _selectedAssetIDSnapshot }
        set { selectedIDLock.lock(); _selectedAssetIDSnapshot = newValue; selectedIDLock.unlock() }
    }
"""
updated = src.replace(old, "let stillSelected = assetID.isEmpty || (self.selectedAssetIDSnapshot == assetID)", 1)
if "@Published var selectedAsset: PHAsset?" in updated and "selectedAssetIDSnapshot = selectedAsset?.localIdentifier" not in updated:
    updated = updated.replace(
        "@Published var selectedAsset: PHAsset?",
        "@Published var selectedAsset: PHAsset? { didSet { selectedAssetIDSnapshot = selectedAsset?.localIdentifier ?? \"\" } }",
        1
    )
if "selectedAssetIDSnapshot" not in src:
    anchor = "private var sidecarSaveTask: Task<Void, Never>?"
    if anchor in updated:
        updated = updated.replace(anchor, helper + "    " + anchor, 1)
if mode == "apply":
    p.write_text(updated, encoding="utf-8")
    print("  APPLIED:", p)
else:
    print("  DRY-RUN: would patch DispatchQueue.main.sync in", p)
'

run_python_patch "PC-002 Guard stdin.write() against broken-pipe crash" "crashes" '
import sys, pathlib
root, mode = pathlib.Path(sys.argv[1]), sys.argv[2]
rules = [
    ("PhotoCommanderEngine*.swift", "stdin.write(cmdData)", "do { try stdin.write(contentsOf: cmdData) } catch { lamaProcess = nil; lamaStdin = nil; lamaStdout = nil; return }"),
    ("PhotoCommanderAIDenoise*.swift", "stdin.write(cmdData)", "do { try stdin.write(contentsOf: cmdData) } catch { process = nil; stdinPipe = nil; stdoutPipe = nil; return false }"),
]
for glob_pat, old, new in rules:
    for p in root.rglob(glob_pat):
        if "/." in str(p): continue
        src = p.read_text(encoding="utf-8")
        if old in src:
            if mode == "apply":
                p.write_text(src.replace(old, new, 1), encoding="utf-8")
                print("  APPLIED:", p)
            else:
                print("  DRY-RUN: would guard stdin.write in", p)
'

run_python_patch "PC-003 Remove keys.first! force unwraps in cache eviction" "crashes" '
import sys, pathlib
root, mode = pathlib.Path(sys.argv[1]), sys.argv[2]
repls = [
    ("didSet { if cleanUpCache.count > 4 { cleanUpCache.removeValue(forKey: cleanUpCache.keys.first(where: { $0 != lastCleanUpKey }) ?? cleanUpCache.keys.first!) } }",
     "didSet { if cleanUpCache.count > 4, let victim = cleanUpCache.keys.first(where: { $0 != lastCleanUpKey }) ?? cleanUpCache.keys.first { cleanUpCache.removeValue(forKey: victim) } }"),
    ("didSet { if spotHealCache.count > 4 { spotHealCache.removeValue(forKey: spotHealCache.keys.first(where: { $0 != lastSpotHealKey }) ?? spotHealCache.keys.first!) } }",
     "didSet { if spotHealCache.count > 4, let victim = spotHealCache.keys.first(where: { $0 != lastSpotHealKey }) ?? spotHealCache.keys.first { spotHealCache.removeValue(forKey: victim) } }"),
]
for p in root.rglob("PhotoCommanderEngine*.swift"):
    if "/." in str(p): continue
    src = p.read_text(encoding="utf-8")
    updated = src
    for old, new in repls:
        updated = updated.replace(old, new)
    if updated != src:
        if mode == "apply":
            p.write_text(updated, encoding="utf-8")
            print("  APPLIED:", p)
        else:
            print("  DRY-RUN: would remove keys.first! in", p)
'

run_python_patch "PC-004/005/006 Guard force unwraps & cell casts" "crashes" '
import sys, pathlib, re
root, mode = pathlib.Path(sys.argv[1]), sys.argv[2]
sub_pat = re.compile(r"PHAssetCollectionSubtype\(rawValue:\s*([^)]+)\)\!")
total = 0
for p in root.rglob("*.swift"):
    if "/." in str(p) or ".pc_audit_backup_" in str(p): continue
    src = p.read_text(encoding="utf-8")
    upd = src
    upd = upd.replace("CGColorSpace(name: CGColorSpace.sRGB)!", "(CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB())")
    upd = sub_pat.sub(r"(PHAssetCollectionSubtype(rawValue: \1) ?? .any)", upd)
    upd = upd.replace("(store.selectedAsset != nil && store.isAssetFavorite(store.selectedAsset!))", "(store.selectedAsset.map { store.isAssetFavorite($0) } ?? false)")
    upd = upd.replace("let minLat = lats.min()!, maxLat = lats.max()!, minLon = lons.min()!, maxLon = lons.max()!", "guard let minLat = lats.min(), let maxLat = lats.max(), let minLon = lons.min(), let maxLon = lons.max() else { return }")
    upd = upd.replace("let item = collectionView.makeItem(withIdentifier: FilmstripCellItem.reuseID, for: indexPath) as! FilmstripCellItem", "guard let item = collectionView.makeItem(withIdentifier: FilmstripCellItem.reuseID, for: indexPath) as? FilmstripCellItem else { return NSCollectionViewItem() }")
    upd = upd.replace("let item = collectionView.makeItem(withIdentifier: PhotoGridCellItem.reuseID, for: indexPath) as! PhotoGridCellItem", "guard let item = collectionView.makeItem(withIdentifier: PhotoGridCellItem.reuseID, for: indexPath) as? PhotoGridCellItem else { return NSCollectionViewItem() }")
    if upd != src:
        total += 1
        if mode == "apply":
            p.write_text(upd, encoding="utf-8")
            print("  APPLIED:", p)
        else:
            print("  DRY-RUN: would guard force unwraps in", p)
print(f"  Summary: {total} file(s) matched")
'

run_python_patch "PC-010/013/020 Performance: Metal vsync, RenderBridge key, SmartSearch append" "perf" '
import sys, pathlib
root, mode = pathlib.Path(sys.argv[1]), sys.argv[2]
checks = [
    ("PhotoCommanderMetalCanvas*.swift", "layer.displaySyncEnabled = false", "layer.displaySyncEnabled = true"),
    ("PhotoCommanderMetalCanvas*.swift", "layer.allowsNextDrawableTimeout = false", "layer.allowsNextDrawableTimeout = true"),
    ("RenderBridge*.swift", "edit.toJSON())", "edit.toJSONData().hashValue)"),
    ("PhotoCommanderSmartSearch*.swift", "finalCorpus[u] = (finalCorpus[u] ?? \"\") + \" \" + low", "if finalCorpus[u] == nil { finalCorpus[u] = low } else { finalCorpus[u]?.append(\" \"); finalCorpus[u]?.append(low) }"),
]
for pat, old, new in checks:
    for p in root.rglob(pat):
        if "/." in str(p): continue
        src = p.read_text(encoding="utf-8")
        if old in src:
            if mode == "apply":
                p.write_text(src.replace(old, new), encoding="utf-8")
                print("  APPLIED:", old[:40], "in", p)
            else:
                print("  DRY-RUN: would optimize", old[:40], "in", p)
'

run_python_patch "PC-014/016/017/018/021/023 Logic, SQLite WAL & UI fixes" "logic" '
import sys, pathlib
root, mode = pathlib.Path(sys.argv[1]), sys.argv[2]
file_rules = [
    ("PhotoCommanderLayersPanel*.swift",
     "ApplePhotosGraySlider(title: \"Feather\", value: layerBinding(\\.mask.refine, default: 0.0), range: 0...1, defaultValue: 0, onInteractive: { store.renderPreview(isInteractive: true) }) { store.renderPreview(); refreshMaskIfShown() }",
     "// FIXME(PC-016): Duplicate binding to \\.mask.refine removed"),
    ("PhotoComandorColorEditorActions*.swift", "isInverted: true", "isInverted: false"),
    ("PhotoCommanderMain*.swift",
     "private static let cachedEditors: [(String, URL)] = LibraryStore.shared?.installedExternalEditors() ?? []",
     "private static var cachedEditors: [(String, URL)] { LibraryStore.shared?.installedExternalEditors() ?? [] }"),
    ("PhotoCommanderModels*.swift", "\"This Year (2026)\"", "\"This Year\""),
    ("PhotoCommanderModels*.swift", "\"Last Year (2025)\"", "\"Last Year\""),
]
for pat, old, new in file_rules:
    for p in root.rglob(pat):
        if "/." in str(p): continue
        src = p.read_text(encoding="utf-8")
        if old in src:
            if mode == "apply":
                p.write_text(src.replace(old, new), encoding="utf-8")
                print("  APPLIED:", p.name)
            else:
                print("  DRY-RUN: would patch", p.name)
for p in root.rglob("*.swift"):
    if "/." in str(p): continue
    src = p.read_text(encoding="utf-8")
    if "?mode=ro&immutable=1" in src:
        if mode == "apply":
            p.write_text(src.replace("?mode=ro&immutable=1", "?mode=ro"), encoding="utf-8")
            print("  APPLIED WAL-aware SQLite read:", p.name)
        else:
            print("  DRY-RUN: would remove immutable=1 in", p.name)
'

run_python_patch "PC-007 Harden /tmp FileHandle debug log writes" "hygiene" '
import sys, pathlib, re
root, mode = pathlib.Path(sys.argv[1]), sys.argv[2]
for p in root.rglob("*.swift"):
    if "/." in str(p): continue
    src = p.read_text(encoding="utf-8")
    upd = re.sub(r"h\.write\(([^)]+)\.data\(using:\s*\.utf8\)!\)", r"if let _d = \1.data(using: .utf8) { try? h.write(contentsOf: _d) }", src)
    upd = re.sub(r"fh\.write\(line\.data\(using:\s*\.utf8\)!\)", r"if let _d = line.data(using: .utf8) { try? fh.write(contentsOf: _d) }", upd)
    if upd != src:
        if mode == "apply":
            p.write_text(upd, encoding="utf-8")
            print("  APPLIED:", p)
        else:
            print("  DRY-RUN: would harden /tmp FileHandle writes in", p)
'

BACKUP_DESC="none (dry-run)"
[[ "$MODE" == "apply" ]] && BACKUP_DESC="$BACKUP_ROOT"
{
  printf '# Photo Commander Live Audit Report\n'
  printf -- '- Timestamp: %s\n' "$TS"
  printf -- '- Target Directory: %s\n' "$PROJECT_DIR"
  printf -- '- Mode: %s\n' "$MODE"
  printf -- '- Backup: %s\n\n' "$BACKUP_DESC"
  printf '## Remaining Pattern Counts After Run\n\n'
  printf '| Check | Matches |\n'
  printf '| --- | ---: |\n'
} > "$REPORT_FILE"

CHECKS=(
  'DispatchQueue\.main\.sync|main.sync deadlocks'
  'stdin\.write\(|unchecked stdin.write'
  'keys\.first!|keys.first! force unwraps'
  'CGColorSpace\(name:[^)]*\)!|CGColorSpace force unwraps'
  'PHAssetCollectionSubtype\(rawValue:[^)]*\)!|Subtype force unwraps'
  'selectedAsset!|selectedAsset! unwraps'
  'tiffRepresentation|TIFF intermediates'
  'CIContext\(|CIContext allocations'
  'immutable=1|SQLite immutable=1'
  'Photo Comandor|Misspelled folder'
  '/Volumes/Master Foto Drive|Hardcoded volume'
  '"https://huggingface\.co"|Placeholder HF URLs'
  'nonisolated\(unsafe\)|nonisolated(unsafe)'
  'concurrentPerform|concurrentPerform'
)

for item in "${CHECKS[@]}"; do
  pat="${item%%|*}"
  label="${item##*|}"
  cnt="$({ grep -rnE "$pat" "$PROJECT_DIR" --include="*.swift" --exclude-dir=".*" 2>/dev/null || true; } | wc -l | tr -d ' ')"
  printf '| %s | %s |\n' "$label" "$cnt" >> "$REPORT_FILE"
done

echo ""
echo "Done. Report written to: $REPORT_FILE"
if [[ "$MODE" == "dry-run" ]]; then
  echo "Re-run with --apply to write fixes (automatic backup enabled)."
fi
