#!/bin/bash
# Publishes this fork to the archive folder: builds the release DMG (scripts/release.sh, signed
# with this Mac's "Crisp Code Signing" identity when it exists) and a zip of the source as it is in
# the working tree (committed or not, .gitignore'd files left out). Whatever already sits in the
# folder moves into its Old/ subfolder first, so the folder itself only ever holds the latest pair:
#   Crisp-v<version>.dmg and Crisp-v<version>-source.zip
# The version is MARKETING_VERSION in project.yml.
#
# The folder comes from CRISP_PUBLISH_DIR, or else from the first line of .publish-dir at the repo
# root. That file is gitignored, so the folder's path stays on this Mac.
#
# Usage: scripts/publish-local.sh            (or: make publish)
#        CRISP_PUBLISH_DIR=/other/folder scripts/publish-local.sh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd -P)"
cd "$ROOT"
DEST="${CRISP_PUBLISH_DIR:-}"
if [ -z "$DEST" ] && [ -f .publish-dir ]; then DEST=$(head -1 .publish-dir); fi
[ -n "$DEST" ] || { echo "error: no publish folder: set CRISP_PUBLISH_DIR or put its path in .publish-dir" >&2; exit 1; }
VERSION=$(grep -E '^[[:space:]]*MARKETING_VERSION:' project.yml | head -1 | sed -E 's/.*"([^"]+)".*/\1/')
NAME="Crisp-v$VERSION"

[ -d "$DEST" ] || { echo "error: $DEST is not there (is the drive mounted?)" >&2; exit 1; }

echo "==> Building ${NAME}…"
./scripts/release.sh "v$VERSION"

TMP="$(mktemp -d -t crisp-publish)"
trap 'rm -rf "$TMP"' EXIT

echo "==> Packing the source…"
# A throwaway index holds every non-ignored file of the working tree, so the zip has the
# uncommitted work too while the real index and working tree stay untouched.
GIT_INDEX_FILE="$TMP/index" git read-tree HEAD
GIT_INDEX_FILE="$TMP/index" git add -A
TREE=$(GIT_INDEX_FILE="$TMP/index" git write-tree)
git archive --format=zip --prefix="$NAME/" -o "$TMP/$NAME-source.zip" "$TREE"

echo "==> Moving the previous release into Old/…"
mkdir -p "$DEST/Old"
shopt -s nullglob dotglob
for item in "$DEST"/*; do
    base=$(basename "$item")
    [ "$base" = "Old" ] && continue
    [ "$base" = ".DS_Store" ] && continue
    target="$DEST/Old/$base"
    # Same name already kept (a version published twice): keep both, newest stamped.
    if [ -e "$target" ]; then
        target="$DEST/Old/${base%.*}-replaced-$(date +%Y%m%d-%H%M%S).${base##*.}"
    fi
    mv "$item" "$target"
    echo "    $base -> Old/$(basename "$target")"
done

echo "==> Copying ${NAME}…"
cp "$ROOT/Crisp.dmg" "$DEST/$NAME.dmg"
cp "$TMP/$NAME-source.zip" "$DEST/$NAME-source.zip"

echo "==> Published to $DEST:"
ls -lh "$DEST" | sed '1d'
