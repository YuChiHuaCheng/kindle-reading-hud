#!/bin/sh
# Deploy Kindle Reading HUD v1.3.0 to mounted Kindle volume (/Volumes/Kindle)
# Preserves existing user config.conf and daily.tsv on upgrade.

set -eu

SCRIPT_DIR="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
SRC_DIR="$SCRIPT_DIR/src"
KINDLE_VOL="${1:-/Volumes/Kindle}"

if [ ! -d "$KINDLE_VOL" ]; then
    echo "ERROR: Kindle volume not found at $KINDLE_VOL" >&2
    exit 1
fi

echo "==> Validating shell scripts..."
for f in "$SRC_DIR/extensions/reading-hud/bin/"*.sh "$SRC_DIR/documents/"*.sh; do
    sh -n "$f"
done

echo "==> Removing legacy PoC files (if any)..."
rm -rf "$KINDLE_VOL/extensions/reading-hud-poc" "$KINDLE_VOL/reading-hud-poc"
rm -f "$KINDLE_VOL/documents/poc-1-probe.sh" \
      "$KINDLE_VOL/documents/poc-2-start-hud.sh" \
      "$KINDLE_VOL/documents/poc-3-stop-hud.sh" \
      "$KINDLE_VOL/documents/poc-4-draw-once.sh"

echo "==> Installing Reading HUD v1.3.0 to $KINDLE_VOL..."
mkdir -p "$KINDLE_VOL/extensions/reading-hud/bin" "$KINDLE_VOL/reading-hud" "$KINDLE_VOL/documents"
cp "$SRC_DIR/extensions/reading-hud/config.xml" "$KINDLE_VOL/extensions/reading-hud/"
cp "$SRC_DIR/extensions/reading-hud/menu.json" "$KINDLE_VOL/extensions/reading-hud/"
cp "$SRC_DIR/extensions/reading-hud/bin/"*.sh "$KINDLE_VOL/extensions/reading-hud/bin/"
cp "$SRC_DIR/documents/reading-hud-start.sh" "$KINDLE_VOL/documents/"
cp "$SRC_DIR/documents/reading-hud-stop.sh" "$KINDLE_VOL/documents/"
rm -f "$KINDLE_VOL/documents/reading-hud-mode.sh" "$KINDLE_VOL/reading-hud/display_mode"
if [ "${INSTALL_AUTOSTART_ENTRY:-0}" = "1" ]; then
    cp "$SRC_DIR/documents/reading-hud-install-autostart.sh" "$KINDLE_VOL/documents/"
fi

# Copy default config.conf only if user has not customized one yet
if [ ! -f "$KINDLE_VOL/reading-hud/config.conf" ]; then
    cp "$SRC_DIR/reading-hud/config.conf" "$KINDLE_VOL/reading-hud/config.conf"
    echo "==> Created default /reading-hud/config.conf"
else
    echo "==> Preserved existing /reading-hud/config.conf"
fi

sync
echo "==> Done! Safely eject $KINDLE_VOL before unplugging."
