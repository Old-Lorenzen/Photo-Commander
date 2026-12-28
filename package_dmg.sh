#!/bin/bash
ROOT="$(cd "$(dirname "$0")" && pwd)"
cd "$ROOT"
set -e
./build.sh

APP="/Applications/Photo Commander.app"
STAGING="/tmp/PhotoCommander_DMG"
rm -rf "$STAGING" && mkdir -p "$STAGING"
cp -R "$APP" "$STAGING/"

OUT_APP="$STAGING/Photo Commander.app"
FW="$OUT_APP/Contents/Frameworks"
RES="$OUT_APP/Contents/Resources"
BIN="$OUT_APP/Contents/MacOS/PhotoCommander"
mkdir -p "$FW" "$RES"

bundle_dylibs() {
    local target="$1"
    local deps
    deps=$(otool -L "$target" | tail -n +2 | awk '{print $1}' | grep -v "^@executable_path" | grep -v "^@rpath" | grep -v "^/System/Library" | grep -v "^/usr/lib" || true)
    for dep in $deps; do
        [ -f "$dep" ] || continue
        local name=$(basename "$dep")
        if [ ! -f "$FW/$name" ]; then
            cp -L "$dep" "$FW/$name"
            chmod 755 "$FW/$name"
            install_name_tool -id "@executable_path/../Frameworks/$name" "$FW/$name"
            bundle_dylibs "$FW/$name"
        fi
        install_name_tool -change "$dep" "@executable_path/../Frameworks/$name" "$target" 2>/dev/null || true
    done
}

echo "1/5 Pakker OpenCV & 3rd-party dylibs..."
bundle_dylibs "$BIN"

echo "2/5 Pakker librendercore_ffi.dylib..."
GC_DYLIB=$(find "$ROOT" "$HOME/ApertureStudio" /opt/homebrew /usr/local -maxdepth 5 -name "librendercore_ffi.dylib" 2>/dev/null | head -n 1)
if [ -n "$GC_DYLIB" ] && [ -f "$GC_DYLIB" ]; then
    cp -L "$GC_DYLIB" "$FW/librendercore_ffi.dylib"
    chmod 755 "$FW/librendercore_ffi.dylib"
    install_name_tool -id "@executable_path/../Frameworks/librendercore_ffi.dylib" "$FW/librendercore_ffi.dylib"
    bundle_dylibs "$FW/librendercore_ffi.dylib"
    OLD_GC=$(otool -L "$BIN" | awk '/librendercore_ffi\.dylib/ {print $1}')
    [ -n "$OLD_GC" ] && install_name_tool -change "$OLD_GC" "@executable_path/../Frameworks/librendercore_ffi.dylib" "$BIN"
else
    echo "ADVARSEL: librendercore_ffi.dylib ikke fundet!"
fi
for ortlib in libonnxruntime.dylib libwebgpu_dawn.dylib; do
    if [ -f "$ROOT/$ortlib" ]; then
        cp -Lf "$ROOT/$ortlib" "$OUT_APP/Contents/MacOS/$ortlib"
        chmod 755 "$OUT_APP/Contents/MacOS/$ortlib"
    fi
done

echo "3/5 Pakker ExifTool..."
EXIF_BIN=$(command -v exiftool || true)
if [ -n "$EXIF_BIN" ]; then
    REAL_EXIF=$(python3 -c 'import os,sys; print(os.path.realpath(sys.argv[1]))' "$EXIF_BIN")
    EXIF_DIR=$(dirname "$REAL_EXIF")
    mkdir -p "$RES/ExifTool"
    cp -f "$REAL_EXIF" "$RES/ExifTool/exiftool"
    [ -d "$EXIF_DIR/lib" ] && rsync -a "$EXIF_DIR/lib/" "$RES/ExifTool/lib/"
    [ -d "$EXIF_DIR/../libexec/lib" ] && rsync -a "$EXIF_DIR/../libexec/lib/" "$RES/ExifTool/lib/"
fi

if [[ "$*" == *"--no-ai"* ]]; then
    echo "4/5 Springer AI-modeller & .venv over (--no-ai)..."
    rm -rf "$RES/models" "$RES/venv"
    [ -f "$ROOT/apple_scene_taxonomy.json" ] && cp -f "$ROOT/apple_scene_taxonomy.json" "$RES/"
else
echo "4/5 Pakker AI-modeller og scene-taxonomy..."
for SRC_DIR in "$ROOT" "$HOME/ApertureStudio"; do
    if [ -d "$SRC_DIR/models" ] || [ -d "$SRC_DIR/Models" ]; then
        mkdir -p "$RES/models"
        cp -Rf "$SRC_DIR/models/"* "$RES/models/" 2>/dev/null || true
        cp -Rf "$SRC_DIR/Models/"* "$RES/models/" 2>/dev/null || true
    fi
    [ -f "$SRC_DIR/apple_scene_taxonomy.json" ] && cp -f "$SRC_DIR/apple_scene_taxonomy.json" "$RES/"
done

echo "5/5 Pakker Python AI-motor (.venv & run_*.py)..."
for SRC_DIR in "$ROOT" "$HOME/ApertureStudio"; do
    if [ -d "$SRC_DIR/.venv" ] && [ ! -d "$RES/venv" ]; then
        cp -Rf "$SRC_DIR/.venv" "$RES/venv"
    fi
    cp -f "$SRC_DIR/run_"*.py "$RES/" 2>/dev/null || true
done

fi

echo "6/6 Pakker Hugin CLI-motor..."
if [ -d "$ROOT/bin" ]; then
    mkdir -p "$RES/Hugin"
    rsync -a --delete "$ROOT/bin/" "$RES/Hugin/"

    # Bundle local Hugin libs first (and rewrite their internal deps).
    for local_lib in "$RES/Hugin/lib/"*.dylib; do
        [ -f "$local_lib" ] || continue
        lname=$(basename "$local_lib")
        if [ ! -f "$FW/$lname" ]; then
            cp -L "$local_lib" "$FW/$lname"
            chmod 755 "$FW/$lname"
            install_name_tool -id "@executable_path/../Frameworks/$lname" "$FW/$lname"
            bundle_dylibs "$FW/$lname"
        fi
    done

    relink_macho() {
        local target="$1"
        [ -f "$target" ] || return 0
        file "$target" | grep -q "Mach-O" || return 0
        chmod 755 "$target"
        install_name_tool -delete_rpath "@loader_path/lib" "$target" 2>/dev/null || true
        install_name_tool -add_rpath "@loader_path/../../Frameworks" "$target" 2>/dev/null || true
        install_name_tool -add_rpath "@executable_path/../Frameworks" "$target" 2>/dev/null || true

        # Rewrite refs to bundled local libs (absolute source path or basename).
        for local_lib in "$ROOT/bin/lib/"*.dylib; do
            [ -f "$local_lib" ] || continue
            lname=$(basename "$local_lib")
            install_name_tool -change "$local_lib" "@executable_path/../Frameworks/$lname" "$target" 2>/dev/null || true
            install_name_tool -change "@rpath/$lname" "@executable_path/../Frameworks/$lname" "$target" 2>/dev/null || true
            install_name_tool -change "@loader_path/lib/$lname" "@executable_path/../Frameworks/$lname" "$target" 2>/dev/null || true
        done

        local deps
        deps=$(otool -L "$target" | tail -n +2 | awk '{print $1}' | grep -E "^(/opt/homebrew|/usr/local|/Users/|@rpath/|@loader_path/)" || true)
        for dep in $deps; do
            local dname
            dname=$(basename "$dep")
            # Keep system/@executable refs alone
            [[ "$dep" == /System/* || "$dep" == /usr/lib/* || "$dep" == @executable_path/* ]] && continue
            if [ -f "$dep" ]; then
                if [ ! -f "$FW/$dname" ]; then
                    cp -L "$dep" "$FW/$dname"
                    chmod 755 "$FW/$dname"
                    install_name_tool -id "@executable_path/../Frameworks/$dname" "$FW/$dname"
                    bundle_dylibs "$FW/$dname"
                fi
                install_name_tool -change "$dep" "@executable_path/../Frameworks/$dname" "$target" 2>/dev/null || true
            elif [ -f "$FW/$dname" ]; then
                install_name_tool -change "$dep" "@executable_path/../Frameworks/$dname" "$target" 2>/dev/null || true
            fi
        done
    }

    for pass in 1 2 3; do
        for tool in "$BIN" "$OUT_APP/Contents/MacOS/"*.dylib "$FW/"*.dylib "$RES/Hugin/"* "$RES/Hugin/lib/"*.dylib; do
            [ -f "$tool" ] || continue
            file "$tool" | grep -q "Mach-O" || continue
            chmod 755 "$tool"
            for dep in $(otool -L "$tool" | tail -n +2 | awk '{print $1}' | grep -E "^(/opt/homebrew|/usr/local|/Users/|@rpath/|@loader_path/)" || true); do
                [[ "$dep" == /System/* || "$dep" == /usr/lib/* || "$dep" == @executable_path/* ]] && continue
                dname=$(basename "$dep")
                cand=""
                for dir in "$FW" "$RES/Hugin/lib" "$ROOT/bin/lib" "/opt/homebrew/lib" "/usr/local/lib"; do
                    [ -f "$dir/$dname" ] && cand="$dir/$dname" && break
                done
                [ -z "$cand" ] && [ -f "$dep" ] && cand="$dep"
                if [ -n "$cand" ]; then
                    if [ ! -f "$FW/$dname" ]; then
                        cp -L "$cand" "$FW/$dname"
                        chmod 755 "$FW/$dname"
                        install_name_tool -id "@executable_path/../Frameworks/$dname" "$FW/$dname" 2>/dev/null || true
                    fi
                    install_name_tool -change "$dep" "@executable_path/../Frameworks/$dname" "$tool" 2>/dev/null || true
                fi
            done
        done
    done
fi

echo "Verificerer at ingen eksterne dylib-stier er lækket..."
LEAKS=$(otool -L "$BIN" "$OUT_APP/Contents/MacOS/"*.dylib "$FW"/*.dylib "$RES/Hugin"/* "$RES/Hugin/lib"/*.dylib 2>/dev/null | grep -E "/opt/homebrew|/usr/local|/Users/" || true)
if [ -n "$LEAKS" ]; then
    echo "FEJL: Følgende eksterne dylib-stier blev fundet:"
    echo "$LEAKS"
    exit 1
fi

codesign --force --deep --sign - "$OUT_APP"
ln -s /Applications "$STAGING/Applications"

APP_VER=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$ROOT/App/Info.plist" 2>/dev/null || echo "1.01")
DMG_OUT="$HOME/Desktop/PhotoCommander_${APP_VER}.dmg"
rm -f "$DMG_OUT"
hdiutil create -volname "Photo Commander" -srcfolder "$STAGING" -ov -format UDZO "$DMG_OUT"
ZIP_OUT="$HOME/Desktop/PhotoCommander_${APP_VER}.zip"
rm -f "$ZIP_OUT"
ditto -c -k --sequesterRsrc --keepParent "$OUT_APP" "$ZIP_OUT"
rm -rf "$STAGING"
echo "FÆRDIG! Komplet standalone installer ligger på: $DMG_OUT og $ZIP_OUT"
