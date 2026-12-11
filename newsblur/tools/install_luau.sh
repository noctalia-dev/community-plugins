#!/usr/bin/env bash
# tools/install_luau.sh — install the Luau static analyser
#
# Downloads the latest luau and luau-analyze binaries from the official
# Luau GitHub releases and installs them to ~/.local/bin (or the first
# writable directory on PATH).
#
# Usage:
#   bash tools/install_luau.sh
#
# After installation, run the type/lint check with:
#   bash tools/luau_check.sh

set -euo pipefail

INSTALL_DIR="${LUAU_INSTALL_DIR:-$HOME/.local/bin}"
mkdir -p "$INSTALL_DIR"

OS="$(uname -s)"
case "$OS" in
  Linux)  PLATFORM="linux" ;;
  Darwin) PLATFORM="macos" ;;
  *)
    echo "error: unsupported platform: $OS" >&2
    echo "Download luau and luau-analyze manually from:" >&2
    echo "  https://github.com/luau-lang/luau/releases" >&2
    exit 1
    ;;
esac

LATEST_TAG="$(curl -fsSL https://api.github.com/repos/luau-lang/luau/releases/latest \
  | grep '"tag_name"' | sed 's/.*"tag_name": *"\([^"]*\)".*/\1/')"

if [[ -z "$LATEST_TAG" ]]; then
  echo "error: could not determine latest Luau release tag" >&2
  exit 1
fi

echo "Installing Luau ${LATEST_TAG} for ${PLATFORM} → ${INSTALL_DIR}"

BASE_URL="https://github.com/luau-lang/luau/releases/download/${LATEST_TAG}"

for BINARY in luau luau-analyze; do
  ASSET="${BINARY}-${PLATFORM}"
  echo "  Downloading ${ASSET}…"
  curl -fsSL "${BASE_URL}/${ASSET}" -o "${INSTALL_DIR}/${BINARY}"
  chmod +x "${INSTALL_DIR}/${BINARY}"
done

echo ""
echo "Done. Verify with:"
echo "  ${INSTALL_DIR}/luau --version"
echo "  ${INSTALL_DIR}/luau-analyze --version"
echo ""
echo "If ${INSTALL_DIR} is not on your PATH, add it:"
echo "  export PATH=\"${INSTALL_DIR}:\$PATH\""
