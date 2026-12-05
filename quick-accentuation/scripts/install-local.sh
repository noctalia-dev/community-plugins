#!/usr/bin/env bash
set -euo pipefail

# Symlink this plugin into Noctalia's local plugin sources so it is discovered
# as "fagdev07/quick-accentuation". Safe to re-run.

PROJECT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
NOCTALIA_STATE="${NOCTALIA_STATE_DIR:-$HOME/.local/state/noctalia}"
TARGET_DIR="$NOCTALIA_STATE/plugins/sources/fagdev07"
TARGET_LINK="$TARGET_DIR/quick-accentuation"

mkdir -p "$TARGET_DIR"
ln -sfn "$PROJECT_DIR" "$TARGET_LINK"

echo "Symlinked: $TARGET_LINK -> $PROJECT_DIR"
echo
echo "Next steps:"
echo "  1. Install dependencies: wtype and python3 (Python 3.11+)."
echo "  2. Make sure your user can read /dev/input/event* (input group):"
echo "       sudo usermod -aG input \"$USER\"   # then log out and back in"
echo "  3. Enable the plugin in Noctalia settings ([plugins].enabled):"
echo "       \"fagdev07/quick-accentuation\""
echo "  4. Reload Noctalia:  noctalia msg config-reload"
echo
echo "The 'helper' service starts the Python daemon automatically on plugin load."
echo "To run it manually instead (foreground, for debugging):"
echo "  python3 \"$PROJECT_DIR/helper/quick-accentuation-daemon.py\""
