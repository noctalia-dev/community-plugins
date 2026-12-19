#!/usr/bin/env bash
# tools/package.sh — build a release archive for snowballons/newsblur
#
# Usage:
#   bash tools/package.sh [VERSION]
#
# VERSION defaults to the value in plugin.toml.
# Output: newsblur-<VERSION>.tar.gz in the repo root.
#
# Package contents (§14.5 allowlist):
#   plugin.toml
#   *.luau  (entry points: auth, launcher, quick, reader, service, shortcut, widget)
#   lib/
#   translations/en.json
#   README.md
#   CHANGELOG.md
#   thumbnail.webp
#
# Excluded: PLAN.md, tools/, docs/

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$REPO_ROOT"

# Derive version from plugin.toml unless overridden.
VERSION="${1:-}"
if [[ -z "$VERSION" ]]; then
  VERSION="$(grep '^version' plugin.toml | head -1 | sed 's/version *= *"\(.*\)"/\1/')"
fi

if [[ -z "$VERSION" ]]; then
  echo "error: could not read version from plugin.toml" >&2
  exit 1
fi

ARCHIVE="newsblur-${VERSION}.tar.gz"

echo "Packaging snowballons/newsblur ${VERSION} → ${ARCHIVE}"

# Verify every required file exists before touching the archive.
REQUIRED=(
  plugin.toml
  auth.luau
  launcher.luau
  quick.luau
  reader.luau
  service.luau
  shortcut.luau
  widget.luau
  translations/en.json
  README.md
  CHANGELOG.md
  thumbnail.webp
)
for f in "${REQUIRED[@]}"; do
  if [[ ! -f "$f" ]]; then
    echo "error: required file missing: $f" >&2
    exit 1
  fi
done

tar -czf "$ARCHIVE" \
  plugin.toml \
  auth.luau \
  launcher.luau \
  quick.luau \
  reader.luau \
  service.luau \
  shortcut.luau \
  widget.luau \
  lib/ \
  translations/en.json \
  README.md \
  CHANGELOG.md \
  thumbnail.webp

echo "Created: ${ARCHIVE}"
echo ""
echo "Contents:"
tar -tzf "$ARCHIVE" | sort | sed 's/^/  /'
