#!/bin/zsh
# Ensure Photo Commander.app embeds a complete, self-contained darktable 5.8 runtime.
# darktable locates its data/lib dirs relative to the bundle root containing
# MacOS/darktable-cli, so share/, lib/, etc/ must exist at that root (symlinks
# to Resources/* are enough and avoid duplicating ~385 MB).
set -eu

DT_APP="/Applications/darktable.app/Contents"
TARGET="/Applications/Photo Commander.app/Contents/Resources/darktable"

if [ ! -d "$DT_APP/Resources/share/darktable" ]; then
  echo "sync_darktable_runtime: $DT_APP/Resources/share/darktable missing; skipping"
  exit 0
fi

mkdir -p "$TARGET"
# Replace empty placeholder directories left by older partial copies with symlinks.
for d in share lib etc; do
  if [ -d "$TARGET/$d" ] && [ ! -L "$TARGET/$d" ]; then
    rm -rf "$TARGET/$d"
  fi
  if [ ! -e "$TARGET/$d" ]; then
    ln -s "Resources/$d" "$TARGET/$d"
  fi
done

# Sync only what is missing so rebuilds stay fast.
rsync -a --ignore-existing "$DT_APP/MacOS/" "$TARGET/MacOS/" 2>/dev/null || true
rsync -a --ignore-existing "$DT_APP/Resources/" "$TARGET/Resources/" 2>/dev/null || true
echo "sync_darktable_runtime: ready at $TARGET"
