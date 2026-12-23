#!/bin/bash
set -e
ROOT="$(cd "$(dirname "$0")" && pwd)"
APP="/Applications/Photo Commander.app"
OUT="$ROOT/Release"
SIGN_ID="${1:--}"
mkdir -p "$OUT"
rm -rf "$OUT/PhotoCommander.dmg" "$OUT/PhotoCommander.zip" "$OUT/dmg_staging"
xattr -cr "$APP"
if [ "$SIGN_ID" = "-" ]; then
  codesign --force --deep --sign - "$APP"
else
  codesign --force --deep --options runtime --timestamp --sign "$SIGN_ID" "$APP"
fi
mkdir -p "$OUT/dmg_staging"
cp -R "$APP" "$OUT/dmg_staging/"
ln -s /Applications "$OUT/dmg_staging/Applications"
hdiutil create -volname "Photo Commander" -srcfolder "$OUT/dmg_staging" -ov -format UDZO "$OUT/PhotoCommander.dmg"
rm -rf "$OUT/dmg_staging"
ditto -c -k --keepParent "$APP" "$OUT/PhotoCommander.zip"
echo "Færdig! Klar til internet i: $OUT"
