#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
BRIDGE_SRC="$SCRIPT_DIR/noctalia-bridge.js"

if ! command -v spicetify >/dev/null 2>&1; then
  echo "spicetify-cli is not installed."
  echo "Install it first (e.g. 'paru -S spicetify-cli' or 'yay -S spicetify-cli'),"
  echo "then re-run this script."
  exit 1
fi

EXT_DIR="$(spicetify -c | xargs dirname)/Extensions"
mkdir -p "$EXT_DIR"
cp -f "$BRIDGE_SRC" "$EXT_DIR/noctalia-bridge.js"
spicetify config extensions noctalia-bridge.js
spicetify apply

echo "Noctalia Spotify bridge installed and applied! Restart Spotify if needed."
