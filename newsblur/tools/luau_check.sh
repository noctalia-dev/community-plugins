#!/usr/bin/env bash
# tools/luau_check.sh — run luau-analyze on every .luau source file
#
# §14.5 requires luau-analyze (not lua5.4 loadfile) for the release checklist.
# The default luau-analyze mode runs both typechecking and linting.
#
# Usage:
#   bash tools/luau_check.sh
#
# Install luau-analyze first if needed:
#   bash tools/install_luau.sh

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$REPO_ROOT"

ANALYZE="${LUAU_ANALYZE:-luau-analyze}"

if ! command -v "$ANALYZE" &>/dev/null; then
  echo "error: luau-analyze not found on PATH" >&2
  echo "Run: bash tools/install_luau.sh" >&2
  exit 1
fi

echo "luau-analyze: $($ANALYZE 2>&1 | head -1 || true)"
echo ""

# Collect every .luau file in the package (excludes tools/ — mock_runtime.lua
# is plain Lua 5.4, not Luau).
mapfile -d '' SOURCES < <(find . \
  -not -path './.git/*' \
  -not -path './tools/*' \
  -not -path './docs/*' \
  -name '*.luau' -print0 | sort -z)

if [[ ${#SOURCES[@]} -eq 0 ]]; then
  echo "No .luau files found." >&2
  exit 1
fi

echo "Checking ${#SOURCES[@]} files…"

# Run all files in a single luau-analyze invocation so .luaurc is picked up
# from the repo root (the cwd). The default mode runs typecheck + lint.
OUTPUT="$("$ANALYZE" --formatter=plain "${SOURCES[@]}" 2>&1 || true)"

if [[ -z "$OUTPUT" ]]; then
  echo "All files passed."
  exit 0
fi

echo "$OUTPUT"
echo ""
echo "luau-analyze reported warnings/errors above." >&2
exit 1
