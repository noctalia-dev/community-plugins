#!/usr/bin/env bash
# tools/install_luau.sh — install a pinned Luau toolchain
#
# Downloads the pinned luau and luau-analyze release archive, verifies its
# SHA-256 digest, and installs the binaries into ~/.local/bin (or
# LUAU_INSTALL_DIR). The release is pinned so lint results do not change when
# upstream publishes a new version.
#
# Usage:
#   bash tools/install_luau.sh [--force]
#
# Options:
#   --force   replace luau / luau-analyze if they already exist
#
# After installation, run the type/lint check with:
#   bash tools/luau_check.sh

set -euo pipefail

LUAU_VERSION="0.750"
INSTALL_DIR="${LUAU_INSTALL_DIR:-$HOME/.local/bin}"
FORCE=0

usage() {
  cat <<'EOF'
tools/install_luau.sh — install a pinned Luau toolchain

Usage:
  bash tools/install_luau.sh [--force]

Options:
  --force   replace luau / luau-analyze if they already exist

After installation, run the type/lint check with:
  bash tools/luau_check.sh
EOF
}

for arg in "$@"; do
  case "$arg" in
    --force)
      FORCE=1
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "error: unknown argument: $arg" >&2
      exit 2
      ;;
  esac
done

OS="$(uname -s)"
case "$OS" in
  Linux)
    ASSET="luau-ubuntu.zip"
    SHA256="4590dfc8af7dfcec163ab8a0947a5f90dbdca7bb5e12e2cb169dbe8f6e878cab"
    ;;
  Darwin)
    ASSET="luau-macos.zip"
    SHA256="e8f395aa1e9451e1d0fd24d5a4a24be98e54b525e3a38ac10ece717efe028e01"
    ;;
  *)
    echo "error: unsupported platform: $OS" >&2
    echo "Download Luau ${LUAU_VERSION} manually from:" >&2
    echo "  https://github.com/luau-lang/luau/releases/tag/${LUAU_VERSION}" >&2
    exit 1
    ;;
esac

for tool in curl unzip; do
  if ! command -v "$tool" >/dev/null 2>&1; then
    echo "error: $tool is required" >&2
    exit 1
  fi
done

if [[ -e "$INSTALL_DIR/luau" || -e "$INSTALL_DIR/luau-analyze" ]]; then
  if [[ "$FORCE" -ne 1 ]]; then
    echo "error: Luau binaries already exist in ${INSTALL_DIR}" >&2
    echo "Re-run with --force to replace them." >&2
    exit 1
  fi
fi

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

URL="https://github.com/luau-lang/luau/releases/download/${LUAU_VERSION}/${ASSET}"
echo "Installing Luau ${LUAU_VERSION} for ${OS} -> ${INSTALL_DIR}"
echo "  Downloading ${ASSET}..."
curl -fsSL --retry 3 "$URL" -o "$WORK/$ASSET"

if command -v sha256sum >/dev/null 2>&1; then
  printf '%s  %s\n' "$SHA256" "$WORK/$ASSET" | sha256sum -c -
else
  printf '%s  %s\n' "$SHA256" "$WORK/$ASSET" | shasum -a 256 -c -
fi

mkdir -p "$WORK/out"
unzip -q "$WORK/$ASSET" -d "$WORK/out"

for binary in luau luau-analyze; do
  if [[ ! -f "$WORK/out/$binary" ]]; then
    echo "error: ${ASSET} did not contain ${binary}" >&2
    exit 1
  fi
done

# Install only after the digest and archive layout are valid.
mkdir -p "$INSTALL_DIR"
install -m 0755 "$WORK/out/luau" "$WORK/out/luau-analyze" "$INSTALL_DIR/"

echo ""
echo "Done. Installed:"
echo "  ${INSTALL_DIR}/luau"
echo "  ${INSTALL_DIR}/luau-analyze"
echo ""
echo "If ${INSTALL_DIR} is not on your PATH, add it:"
echo "  export PATH=\"${INSTALL_DIR}:\$PATH\""
