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

SWIFT_FILES=($(ls *.swift | grep -v "^TestRunner.swift$"))
swiftc -O -incremental -target arm64-apple-macos27.2 -parse-as-library \
  -module-name PhotoCommander \
  -output-file-map .build_obj/map.json \
  -import-objc-header PhotoCommanderBridges.h \
  WaveletDenoiseBridge.o PanoramaBridge.o DustDetectorBridge.o HDRMergeBridge.o LensOpticalBridge.o \
  "${SWIFT_FILES[@]}" \
  -Xlinker -no_warn_duplicate_libraries -Xlinker -headerpad_max_install_names \
  -framework Foundation -framework CoreGraphics -framework AppKit -lobjc -lc++ -lsqlite3 -L/opt/homebrew/lib -lopencv_core -lopencv_imgproc -lopencv_imgcodecs -lopencv_stitching -lopencv_features -lopencv_photo -L. -lrendercore_ffi \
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
rsync -a --update ./models/ "/Applications/Photo Commander.app/Contents/Resources/models/" 2>/dev/null || true
rsync -a --update ./run_*.py "/Applications/Photo Commander.app/Contents/Resources/" 2>/dev/null || true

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
  done
fi
bar 92 "Signing binary..."
codesign --force --deep --sign - "/Applications/Photo Commander.app"

bar 100 "Build complete!"
echo ""
open "/Applications/Photo Commander.app"
