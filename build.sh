#!/bin/bash
cd "$(dirname "$0")"
set -e
START_TS=$SECONDS

bar() {
  local pct=$1 msg=$2
  local filled=$((pct / 5))
  printf "\r\033[K[%-20s] %3d%%  %s (%ds)" "$(printf "#%.0s" $(seq 1 $filled))" "$pct" "$msg" "$((SECONDS - START_TS))"
}

bar 5 "Stopping old instance..."
killall -9 ApertureStudio PhotoCommander 2>/dev/null || true
[ -f ./apple_photos_smart_index.json ] || python3 ./sync_photos_index.py

bar 15 "Checking C++ / OpenCV bridges..."
[ WaveletDenoiseBridge.mm -nt WaveletDenoiseBridge.o ] && clang++ -c -target arm64-apple-macos27.2 -O3 -mcpu=native -ffast-math -fno-math-errno -DNDEBUG -std=c++17 -fobjc-arc WaveletDenoiseBridge.mm -o WaveletDenoiseBridge.o
[ ! -f PanoramaBridge.o -o PanoramaBridge.mm -nt PanoramaBridge.o ] && clang++ -c -target arm64-apple-macos27.2 -O3 -mcpu=native -ffast-math -fno-math-errno -DNDEBUG -std=c++17 -fobjc-arc PanoramaBridge.mm -o PanoramaBridge.o -I/opt/homebrew/include/opencv5
[ DustDetectorBridge.mm -nt DustDetectorBridge.o ] && clang++ -c -target arm64-apple-macos27.2 -O3 -mcpu=native -ffast-math -fno-math-errno -DNDEBUG -std=c++17 -fobjc-arc DustDetectorBridge.mm -o DustDetectorBridge.o -I/opt/homebrew/include/opencv5
[ LensOpticalBridge.mm -nt LensOpticalBridge.o ] && clang++ -c -target arm64-apple-macos27.2 -O3 -mcpu=native -ffast-math -fno-math-errno -DNDEBUG -std=c++17 -fobjc-arc LensOpticalBridge.mm -o LensOpticalBridge.o -I/opt/homebrew/include/opencv5
[ HDRMergeBridge.mm -nt HDRMergeBridge.o ] && clang++ -c -target arm64-apple-macos27.2 -O3 -mcpu=native -ffast-math -fno-math-errno -DNDEBUG -std=c++17 -fobjc-arc HDRMergeBridge.mm -o HDRMergeBridge.o -I/opt/homebrew/include/opencv5
[ ! -f StylizeBridge.o -o StylizeBridge.mm -nt StylizeBridge.o ] && clang++ -c -target arm64-apple-macos27.2 -O3 -mcpu=native -ffast-math -fno-math-errno -DNDEBUG -std=c++17 -fobjc-arc StylizeBridge.mm -o StylizeBridge.o -I/opt/homebrew/include/opencv5
[ ! -f LibRawBridge.o -o LibRawBridge.mm -nt LibRawBridge.o ] && clang++ -c -target arm64-apple-macos27.2 -O3 -mcpu=native -ffast-math -fno-math-errno -DNDEBUG -std=c++17 -fobjc-arc LibRawBridge.mm -o LibRawBridge.o -I/opt/homebrew/include

bar 30 "Compiling Swift (true incremental)..."
mkdir -p .build_obj
# Build the output-file map without python3 (kept as a fallback if python3 exists).
if command -v python3 >/dev/null 2>&1; then
python3 -c "import json,glob; files=[f for f in sorted(glob.glob('*.swift')) if f!='TestRunner.swift']; m={f:{'object':f'.build_obj/{f[:-6]}.o','swift-dependencies':f'.build_obj/{f[:-6]}.swiftdeps'} for f in files}; m['']={'swift-dependencies':'.build_obj/build.swiftdeps'}; json.dump(m,open('.build_obj/map.json','w'))"
else
{
  printf '{"": {"swift-dependencies": ".build_obj/build.swiftdeps"}'
  for f in *.swift; do
    [ "$f" = "TestRunner.swift" ] && continue
    printf ', "%s": {"object": ".build_obj/%s.o", "swift-dependencies": ".build_obj/%s.swiftdeps"}' "$f" "${f%.swift}" "${f%.swift}"
  done
  printf '}'
} > .build_obj/map.json
fi

mkdir -p "/Applications/Photo Commander.app/Contents/MacOS"
SWIFT_FILES=($(ls *.swift | grep -v "^TestRunner.swift$"))
swiftc -O -incremental -target arm64-apple-macos27.2 -parse-as-library \
  -module-name PhotoCommander \
  -output-file-map .build_obj/map.json \
  -import-objc-header PhotoCommanderBridges.h \
  WaveletDenoiseBridge.o PanoramaBridge.o DustDetectorBridge.o HDRMergeBridge.o LensOpticalBridge.o LibRawBridge.o StylizeBridge.o \
  "${SWIFT_FILES[@]}" \
  -Xlinker -no_warn_duplicate_libraries -Xlinker -headerpad_max_install_names \
  -framework Foundation -framework CoreGraphics -framework AppKit -lobjc -lc++ -lsqlite3 -L/opt/homebrew/lib -lopencv_core -lopencv_imgproc -lopencv_imgcodecs -lopencv_stitching -lopencv_features -lopencv_photo -lraw_r -L. -lrendercore_ffi \
  -o "/Applications/Photo Commander.app/Contents/MacOS/PhotoCommander"

bar 78 "Embedding librendercore_ffi & ONNX Runtime..."
mkdir -p "/Applications/Photo Commander.app/Contents/Frameworks"
cp -f "./librendercore_ffi.dylib" "/Applications/Photo Commander.app/Contents/Frameworks/librendercore_ffi.dylib"
install_name_tool -id "@executable_path/../Frameworks/librendercore_ffi.dylib" "/Applications/Photo Commander.app/Contents/Frameworks/librendercore_ffi.dylib"
python3 -c '
import subprocess
bin_p = "/Applications/Photo Commander.app/Contents/MacOS/PhotoCommander"
for line in subprocess.check_output(["otool", "-L", bin_p], text=True).splitlines():
    if "libgreycard_ffi.dylib" in line or "librendercore_ffi.dylib" in line:
        old_p = line.strip().split(" (")[0]
        subprocess.run(["install_name_tool", "-change", old_p, "@executable_path/../Frameworks/librendercore_ffi.dylib", bin_p], check=True)
'
for ortlib in libonnxruntime.dylib libwebgpu_dawn.dylib; do
  [ -f "./$ortlib" ] && cp -Lf "./$ortlib" "/Applications/Photo Commander.app/Contents/MacOS/$ortlib" && chmod 755 "/Applications/Photo Commander.app/Contents/MacOS/$ortlib"
done

bar 80 "Syncing app resources..."
cp -f "./App/Info.plist" "/Applications/Photo Commander.app/Contents/Info.plist"
mkdir -p "/Applications/Photo Commander.app/Contents/Resources/models"
[ ./AppIcon.icns -nt "/Applications/Photo Commander.app/Contents/Resources/AppIcon.icns" ] && cp -f "./AppIcon.icns" "/Applications/Photo Commander.app/Contents/Resources/AppIcon.icns"
rsync -a --delete "./Resources/en.lproj/" "/Applications/Photo Commander.app/Contents/Resources/en.lproj/" 2>/dev/null || true
rsync -a --delete "./Resources/da.lproj/" "/Applications/Photo Commander.app/Contents/Resources/da.lproj/" 2>/dev/null || true
# AI models excluded from standalone bundle (downloaded on demand inside the app)
rsync -a --update ./run_*.py "/Applications/Photo Commander.app/Contents/Resources/" 2>/dev/null || true
cp -f "./dt_iop_schema.json" "/Applications/Photo Commander.app/Contents/Resources/dt_iop_schema.json"

if [ -d "./bin" ]; then
  mkdir -p "/Applications/Photo Commander.app/Contents/Resources/Hugin"
  rsync -a --delete "./bin/" "/Applications/Photo Commander.app/Contents/Resources/Hugin/"
  # Ensure Hugin tools can resolve bundled libs via @rpath -> bundled lib dir.
  for tool in "/Applications/Photo Commander.app/Contents/Resources/Hugin/"*; do
    [ -f "$tool" ] || continue
    file "$tool" | grep -q "Mach-O" || continue
    chmod 755 "$tool"
    install_name_tool -delete_rpath "@loader_path/lib" "$tool" 2>/dev/null || true
    install_name_tool -add_rpath "@loader_path/lib" "$tool" 2>/dev/null || true
    codesign --force --sign - "$tool" 2>/dev/null || true
  done
  for dylib in "/Applications/Photo Commander.app/Contents/Resources/Hugin/lib/"*.dylib; do
    [ -f "$dylib" ] && codesign --force --sign - "$dylib" 2>/dev/null || true
  done
fi
[ -x "./sync_darktable_runtime.sh" ] && ./sync_darktable_runtime.sh
bar 86 "Bundling standalone Homebrew dylibs & ExifTool..."
python3 - << 'INNER_PY'
import glob, re, shutil, subprocess, pathlib

app = pathlib.Path("/Applications/Photo Commander.app")
fw_dir = app / "Contents/Frameworks"
fw_dir.mkdir(parents=True, exist_ok=True)
main_bin = app / "Contents/MacOS/PhotoCommander"

def get_deps(macho_path: pathlib.Path):
    out = subprocess.check_output(["otool", "-L", str(macho_path)], text=True)
    deps = []
    for line in out.splitlines()[1:]:
        m = re.match(r"^\s+(\S+)\s+\(", line)
        if m:
            deps.append(m.group(1))
    return deps

def resolve_dep(dep: str):
    if dep.startswith("/opt/homebrew/") or dep.startswith("/usr/local/"):
        p = pathlib.Path(dep)
        if p.exists():
            return p.resolve()
    name = pathlib.Path(dep).name
    for c in [pathlib.Path("/opt/homebrew/lib") / name, pathlib.Path("/usr/local/lib") / name]:
        if c.exists():
            return c.resolve()
    for pat in [f"/opt/homebrew/opt/*/lib/{name}", f"/opt/homebrew/opt/*/lib/*/*/{name}", f"/opt/homebrew/Cellar/*/*/lib/{name}"]:
        hits = glob.glob(pat)
        if hits:
            return pathlib.Path(hits[0]).resolve()
    return None

queue = [main_bin] + sorted(fw_dir.glob("*.dylib"))
visited = set()

while queue:
    cur = queue.pop(0)
    if cur in visited or not cur.exists():
        continue
    visited.add(cur)
    changed = False
    for dep in get_deps(cur):
        if dep.startswith("/System/") or dep.startswith("/usr/lib/") or dep.startswith("@executable_path/"):
            continue
        if dep.startswith("@loader_path/") and (fw_dir / pathlib.Path(dep).name).exists():
            continue
        real = resolve_dep(dep)
        if real and real.exists():
            dest = fw_dir / real.name
            if not dest.exists():
                shutil.copy2(real, dest)
                dest.chmod(0o755)
                subprocess.run(["codesign", "--remove-signature", str(dest)], stderr=subprocess.DEVNULL)
                subprocess.run(["install_name_tool", "-id", f"@loader_path/{real.name}", str(dest)], check=True)
                queue.append(dest)
            new_ref = f"@executable_path/../Frameworks/{real.name}" if cur == main_bin else f"@loader_path/{real.name}"
            if dep != new_ref:
                if not changed:
                    subprocess.run(["codesign", "--remove-signature", str(cur)], stderr=subprocess.DEVNULL)
                    changed = True
                subprocess.run(["install_name_tool", "-change", dep, new_ref, str(cur)], check=True)

for dpath in sorted(fw_dir.glob("*.dylib")):
    subprocess.run(["codesign", "--remove-signature", str(dpath)], stderr=subprocess.DEVNULL)
    subprocess.run(["codesign", "--force", "--sign", "-", str(dpath)], check=True)
subprocess.run(["codesign", "--remove-signature", str(main_bin)], stderr=subprocess.DEVNULL)
subprocess.run(["codesign", "--force", "--sign", "-", str(main_bin)], check=True)
print(f"Bundled & signed {len(list(fw_dir.glob('*.dylib')))} standalone dylibs cleanly")
INNER_PY

# Bundle ExifTool if installed on build machine
if [ -x "/opt/homebrew/bin/exiftool" ]; then
  ET_REAL=$(python3 -c 'import os; print(os.path.realpath("/opt/homebrew/bin/exiftool"))')
  ET_DIR=$(dirname "$ET_REAL")
  mkdir -p "/Applications/Photo Commander.app/Contents/Resources/ExifTool"
  cp -f "$ET_REAL" "/Applications/Photo Commander.app/Contents/Resources/ExifTool/exiftool"
  chmod 755 "/Applications/Photo Commander.app/Contents/Resources/ExifTool/exiftool"
  [ -d "$ET_DIR/lib" ] && rsync -a --delete "$ET_DIR/lib/" "/Applications/Photo Commander.app/Contents/Resources/ExifTool/lib/"
fi

bar 92 "Signing binary..." 
codesign --force --deep --sign - "/Applications/Photo Commander.app"

bar 96 "Exporting standalone app to Desktop..."
rm -rf "/Users/henrik/Desktop/Photo Commander.app"
ditto "/Applications/Photo Commander.app" "/Users/henrik/Desktop/Photo Commander.app"
codesign --force --deep --sign - "/Users/henrik/Desktop/Photo Commander.app"

bar 100 "Build complete!"
echo ""
open "/Applications/Photo Commander.app"
