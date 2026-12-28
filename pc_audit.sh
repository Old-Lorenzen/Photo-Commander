set -euo pipefail

PROJECT_DIR="${1:-.}"
QUARANTINE_LEGACY="${QUARANTINE_LEGACY:-0}"
cd "$PROJECT_DIR"

STAMP="$(date +%Y%m%d_%H%M%S)"
BACKUP_DIR=".pc_audit_backup_${STAMP}"
mkdir -p "$BACKUP_DIR"

echo "==> Project: $(pwd)"
echo "==> Backup:  $BACKUP_DIR"

echo ""
echo "[1/3] Scanning Swift sources..."
python3 - <<'PY'
import glob, re
from collections import defaultdict

files = sorted(glob.glob("**/*.swift", recursive=True))
files = [f for f in files if not f.startswith((".pc_audit_backup_", "_legacy_aperture_backup", "DerivedData"))]
decls = defaultdict(list)
mains = []
decl_re = re.compile(r'^(?:public |internal |private |fileprivate |final |open |nonisolated |@MainActor )*(?:class|struct|enum|actor|protocol)\s+([A-Za-z_][A-Za-z0-9_]*)\b')

counts = defaultdict(int)
checks = {
    "CIContext(": r'\bCIContext\s*\(',
    "tiffRepresentation": r'\.tiffRepresentation\b',
    "Greycard* refs": r'\bGreycard[A-Za-z0-9_]*',
    "iOS-only modifiers": r'\.(?:topBarTrailing|navigationBarDrawer|presentationDetents|toggleStyle\(\.checkmark\))\b',
    "force-unwrap subtype": r'PHAssetCollectionSubtype\(rawValue:\s*\d+\)!',
    "dscl -authonly": r'dscl.*-authonly',
    "KVC description": r'setValue\(.*forKey:\s*"description"',
}

for p in files:
    with open(p, encoding="utf-8", errors="replace") as f:
        for i, line in enumerate(f, 1):
            s = line.strip()
            if s.startswith("@main"):
                mains.append(f"{p}:{i}")
            if not line.startswith((" ", "\t")):
                m = decl_re.match(s)
                if m:
                    decls[m.group(1)].append(f"{p}:{i}")
            for k, pat in checks.items():
                if re.search(pat, line):
                    counts[k] += 1

dups = {k: v for k, v in decls.items() if len(set(x.split(":")[0] for x in v)) > 1}
print(f"  @main entries ({len(mains)}): {', '.join(mains)}")
print(f"  Duplicate top-level types: {len(dups)}")
for k, v in sorted(counts.items()):
    print(f"  {k}: {v}")
PY

echo ""
echo "[2/3] Applying safe automated patches..."
BACKUP_DIR="$BACKUP_DIR" python3 - <<'PY'
import glob, os, shutil

backup_dir = os.environ["BACKUP_DIR"]

def find_first(name):
    hits = [p for p in sorted(glob.glob(f"**/{name}", recursive=True))
            if not p.startswith((".pc_audit_backup_", "_legacy_aperture_backup", "DerivedData"))]
    return hits[0] if hits else None

def patch_file(filename, replacements):
    path = find_first(filename)
    if not path:
        print(f"  [skip] {filename} not found")
        return
    with open(path, encoding="utf-8", errors="replace") as f:
        orig = f.read()
    text = orig
    applied = 0
    for label, old, new in replacements:
        if old in text:
            text = text.replace(old, new, 1)
            print(f"  [ok]   {path}: {label}")
            applied += 1
        elif new in text:
            print(f"  [done] {path}: {label} (already patched)")
        else:
            print(f"  [miss] {path}: {label} (review manually)")
    if applied and text != orig:
        dest = os.path.join(backup_dir, path)
        os.makedirs(os.path.dirname(dest), exist_ok=True)
        shutil.copy2(path, dest)
        with open(path, "w", encoding="utf-8") as f:
            f.write(text)

patch_file("PhotoCommanderLibraryDoctor.swift", [
    ("Only trash missingOriginals",
     "let issues = missingOriginals + missingPreviews",
     "let issues = missingOriginals"),
])

patch_file("PhotoCommanderSceneReferred.swift", [
    ("Fix highlights neutral delta (0.0 instead of 1.0)",
     "let hlDelta = recipe.highlights - 1.0",
     "let hlDelta = recipe.highlights"),
])

patch_file("PhotoCommanderEngine.swift", [
    ("Fix favorite refresh album ID",
     'if self.selectedAlbumID == "SMART_FAVORITES" { self.loadAssets() }',
     'if self.selectedAlbumID == "OTHER_FAV" { self.loadAssets() }'),
    ("Remove useless || true guard",
     "guard Thread.isMainThread || true else { return }",
     "guard Thread.isMainThread else { DispatchQueue.main.async { self.runVisualLookUp() }; return }"),
    ("Bound strokeMaskCache memory",
     "nonisolated(unsafe) private var strokeMaskCache = NSCache<NSString, CIImage>()",
     "nonisolated(unsafe) private var strokeMaskCache: NSCache<NSString, CIImage> = { let c = NSCache<NSString, CIImage>(); c.countLimit = 24; return c }()"),
    ("Use unique temp filenames & .jpg extension for LaMa",
     '        let srcURL = tmpDir.appendingPathComponent("lama_src_unified.png")\n        let mskURL = tmpDir.appendingPathComponent("lama_msk_unified.png")\n        let outURL = tmpDir.appendingPathComponent("lama_out_unified.png")',
     '        let jobID = UUID().uuidString\n        let srcURL = tmpDir.appendingPathComponent("lama_src_\\(jobID).jpg")\n        let mskURL = tmpDir.appendingPathComponent("lama_msk_\\(jobID).png")\n        let outURL = tmpDir.appendingPathComponent("lama_out_\\(jobID).png")\n        defer { try? FileManager.default.removeItem(at: srcURL); try? FileManager.default.removeItem(at: mskURL); try? FileManager.default.removeItem(at: outURL) }'),
])

patch_file("PhotoCommanderColorGrading.swift", [
    ("Bound CubeLUTCache to 16 entries",
     "lock.lock(); cache[path] = (dim, data); lock.unlock()",
     "lock.lock(); if cache.count >= 16, let k = cache.keys.first { cache.removeValue(forKey: k) }; cache[path] = (dim, data); lock.unlock()"),
])

patch_file("PhotoCommanderViews.swift", [
    ("Rename ApertureHUDView -> PhotoCommanderHUDView",
     "struct ApertureHUDView: View {",
     "struct PhotoCommanderHUDView: View {"),
    ("Rename ApertureLoupeOverlay -> PhotoCommanderLoupeOverlay",
     "struct ApertureLoupeOverlay: View {",
     "struct PhotoCommanderLoupeOverlay: View {"),
])

for fn in ["PhotoCommanderEngine.swift", "PhotoCommanderMain.swift", "PhotoCommanderSmartSearch.swift"]:
    path = find_first(fn)
    if not path:
        continue
    with open(path, encoding="utf-8", errors="replace") as f:
        orig = f.read()
    new = orig.replace("PHAssetCollectionSubtype(rawValue: 1000000201)!",
                       "PHAssetCollectionSubtype.smartAlbumRecentlyDeleted")
    if new != orig:
        dest = os.path.join(backup_dir, path)
        os.makedirs(os.path.dirname(dest), exist_ok=True)
        shutil.copy2(path, dest)
        with open(path, "w", encoding="utf-8") as f:
            f.write(new)
        print(f"  [ok]   {path}: replaced force-unwrapped 1000000201! with .smartAlbumRecentlyDeleted")
PY

echo ""
echo "[3/3] Legacy Aperture* duplicate check..."
LEGACY_FILES=$(find . -maxdepth 3 -name 'Aperture*.swift' -not -path './.pc_audit_backup_*' -not -path './_legacy_aperture_backup/*' -not -path './DerivedData/*' | sort || true)
if [ -n "$LEGACY_FILES" ]; then
  if [ "$QUARANTINE_LEGACY" = "1" ]; then
    mkdir -p _legacy_aperture_backup
    echo "$LEGACY_FILES" | while read -r f; do
      mv "$f" _legacy_aperture_backup/
      echo "  [moved] $f -> _legacy_aperture_backup/"
    done
  else
    echo "  Found legacy Aperture*.swift files (dry-run). To move them out, run:"
    echo "    QUARANTINE_LEGACY=1 bash pc_audit.sh"
    echo "$LEGACY_FILES" | sed 's/^/    /'
  fi
else
  echo "  No legacy Aperture*.swift files found."
fi

echo ""
echo "Done. Check your build with:"
echo "  xcodebuild -scheme PhotoCommander -configuration Debug build"
