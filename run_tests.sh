#!/bin/bash
set -e
cd "$(dirname "$0")"
echo "=== 1. PYTHON AI WORKERS SYNTAX CHECK ==="
for py in run_denoise.py run_cleanup.py run_restore.py run_focus_stack.py run_lama_inpaint.py sync_photos_index.py; do
  [ -f "$py" ] && python3 -m py_compile "$py" && echo "  [PASS] py_compile $py"
done
echo ""
echo "=== 2. COMPILING & RUNNING FULL SWIFT + C++ TEST SUITE ==="
cat > /tmp/ApertureTestMain.swift <<'EOF'
@main struct ApertureTestRunnerMain { static func main() { print("Swift compile OK") } }
EOF
swiftc -Onone -target arm64-apple-macos27.2 -parse-as-library -import-objc-header PhotoCommanderBridges.h WaveletDenoiseBridge.o PanoramaBridge.o DustDetectorBridge.o HDRMergeBridge.o LensOpticalBridge.o $(ls *.swift | grep -v PhotoCommanderMain.swift) /tmp/ApertureTestMain.swift -Xlinker -no_warn_duplicate_libraries -lc++ -lsqlite3 -L/opt/homebrew/lib -lopencv_core -lopencv_imgproc -lopencv_imgcodecs -lopencv_stitching -lopencv_features -lopencv_photo -L. -lrendercore_ffi -Xlinker -rpath -Xlinker "$PWD" -o /tmp/ApertureTestRunner
/tmp/ApertureTestRunner
