#!/usr/bin/env bash
set -euo pipefail
D="${1:-$PWD}"
[[ -d "$D" ]] || { echo "Dir not found: $D"; exit 1; }
command -v python3 >/dev/null || { echo "python3 required"; exit 1; }
TS="$(date +%Y%m%d_%H%M%S)"
BAK="$D/.pc_bak2_$TS"
mkdir -p "$BAK"

python3 - "$D" "$BAK" <<'PY'
import os, pathlib, re, shutil, sys
root, bak = pathlib.Path(sys.argv[1]).resolve(), pathlib.Path(sys.argv[2])
SKIP = {".git", "DerivedData", "build", "node_modules"}

files = []
for dp, dns, fns in os.walk(root):
    dns[:] = [d for d in dns if d not in SKIP and not d.startswith(".") and not d.endswith(".photoslibrary")]
    if len(pathlib.Path(dp).relative_to(root).parts) > 5:
        dns[:] = []; continue
    for fn in fns:
        if fn.endswith(".swift"):
            files.append(pathlib.Path(dp) / fn)

def apply_reps(p, reps):
    old = p.read_text(encoding="utf-8", errors="ignore")
    s, hits = old, []
    for tag, a, b in reps:
        if a in s:
            n = s.count(a)
            s = s.replace(a, b)
            hits.append(f"{tag} x{n}")
    if s != old:
        dst = bak / p.relative_to(root)
        dst.parent.mkdir(parents=True, exist_ok=True)
        if not dst.exists(): shutil.copy2(p, dst)
        p.write_text(s, encoding="utf-8")
        print(f"  [FIXED] {p.name}: {', '.join(hits)}")

COMMON_UNWRAP = [
    ("selectedAsset!.id", "(selectedAsset != nil ? [selectedAsset!.localIdentifier] : [])", "(selectedAsset.map { [$0.localIdentifier] } ?? [])"),
    ("selectedAsset!", "(selectedAsset != nil ? [selectedAsset!] : [])", "(selectedAsset.map { [$0] } ?? [])"),
]

for p in files:
    reps = list(COMMON_UNWRAP)
    if p.name == "PhotoCommanderEngine.swift":
        reps += [
            ("fif typo", "fif let _d = line.data(using: .utf8) { try? h.write(contentsOf: _d) }", "if let _d = line.data(using: .utf8) { try? fh.write(contentsOf: _d) }"),
            ("applyFallback!", 'h.write("applyFallback SUCCESS baked=\\(bakedCI.extent)\\n".data(using: .utf8)!)', 'if let _d = "applyFallback SUCCESS baked=\\(bakedCI.extent)\\n".data(using: .utf8) { try? h.write(contentsOf: _d) }'),
            ("fh.write(data)", "fh.write(data);", "try? fh.write(contentsOf: data);"),
            ("fh.write(d)", "fh.write(d);", "try? fh.write(contentsOf: d);"),
        ]
    elif p.name == "PhotoCommanderMain.swift":
        reps += [("fh.write(d)", "fh.write(d);", "try? fh.write(contentsOf: d);")]
    elif p.name == "PhotoCommanderSmartSearch.swift":
        reps += [('assetCorpus concat', 'assetCorpus[u] = (assetCorpus[u] ?? "") + " " + low', 'if assetCorpus[u] == nil { assetCorpus[u] = low } else { assetCorpus[u]?.append(" "); assetCorpus[u]?.append(low) }')]
    elif p.name == "RenderBridge.swift":
        txt = p.read_text(encoding="utf-8", errors="ignore")
        if "RenderBridge.shared.invalidateAutoExposureCache()" not in txt:
            reps += [("PC-014 cache inv", "UserDefaults.standard.set(4, forKey: key)", "RenderBridge.shared.invalidateAutoExposureCache(); UserDefaults.standard.set(4, forKey: key)")]
        reps += [("fh.write(d)", "fh.write(d);", "try? fh.write(contentsOf: d);")]
    apply_reps(p, reps)

checks = {
    "fif_typo": r"\bfif\s+let\b",
    "selectedAsset!": r"selectedAsset!",
    "h/fh.write(!)": r"\bf?h\.write\(.*\.data\(using:\s*\.utf8\)!\)",
    "fh.write(raw)": r"\bf?h\.write\((d|data)\)",
    "assetCorpus+": r"\(assetCorpus\[u\]\s*\?\?\s*\"\"\)\s*\+",
    "PC-014 wired": r"RenderBridge\.shared\.invalidateAutoExposureCache\(\)",
}
print("\nPost-patch verification:")
for k, pat in checks.items():
    rx = re.compile(pat)
    cnt = sum(1 for p in files for l in p.read_text(encoding="utf-8", errors="ignore").splitlines() if rx.search(l))
    print(f"  {k:16s}: {cnt}")
PY
echo "Backup: $BAK"
