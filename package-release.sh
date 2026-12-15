#!/bin/sh
# Build distributable release zip for Kindle Reading HUD

set -eu

SCRIPT_DIR="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
VERSION="${1:-v1.3.0}"
DIST_DIR="$SCRIPT_DIR/dist"
STAGE="$DIST_DIR/kindle-reading-hud-$VERSION"
ZIP_PATH="$DIST_DIR/kindle-reading-hud-$VERSION.zip"

rm -rf "$STAGE" "$ZIP_PATH"
mkdir -p "$STAGE"

cp -R "$SCRIPT_DIR/src/extensions" "$STAGE/"
cp -R "$SCRIPT_DIR/src/reading-hud" "$STAGE/"
cp -R "$SCRIPT_DIR/src/documents" "$STAGE/"
cp "$SCRIPT_DIR/README.md" "$STAGE/"
cp "$SCRIPT_DIR/LICENSE" "$STAGE/"

(
    cd "$STAGE"
    zip -rq "$ZIP_PATH" .
)

rm -rf "$STAGE"
echo "Built: $ZIP_PATH"
ls -lh "$ZIP_PATH"
shasum -a 256 "$ZIP_PATH"
